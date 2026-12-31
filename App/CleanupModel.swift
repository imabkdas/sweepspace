import AppKit
import ScannerCore
import SwiftUI

/// One line of the review step: files that are removed together.
struct ReviewItem: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let after: String
    let bytes: UInt64
    let urls: [URL]
    /// Bundle IDs of apps that must be closed first.
    var usedBy: [String] = []
    /// Set for simulators, which skip the Trash.
    var simulatorIDs: [String] = []
    /// The copy that stays, for duplicates.
    var keptCopy: URL?
    
    /// Whether an open app with this bundle ID uses the files. Helpers and `com.maker` prefixes count too.
    func isUsed(by bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return usedBy.contains { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") }
    }
}

/// Finds things to clean, and runs every cleanup through one review step (F11, F12, F13).
@MainActor
@Observable
final class CleanupModel {
    enum Stage: Equatable {
        case review
        case working
        case done(CleanupRecord?, deletedBytes: UInt64, problems: [String])
        case deleting
        case deleted(bytes: UInt64)
    }
    
    // What was found
    private(set) var targets: [CleanupTarget] = []
    private(set) var projects: [DeveloperProject] = []
    private(set) var dockerBytes: UInt64 = 0
    private(set) var isInspecting = false
    private(set) var hasInspected = false
    var selected: Set<String> = []
    
    // The review step
    private(set) var items: [ReviewItem] = []
    private(set) var stage = Stage.review
    var isReviewing = false
    var allowsPermanent = false
    
    // Deleting for good
    private(set) var deletionFraction = 0.0
    private(set) var isStoppingDeletion = false
    private var deletion: Task<DeletionResult, Never>?
    private var isDeleting: Bool { stage == .deleting }
    
    /// Cleanups whose files are still in the Trash, newest first.
    private(set) var records: [CleanupRecord] = []
    var message: String?
    
    var excluded: [String] {
        didSet { UserDefaults.standard.set(excluded, forKey: Self.excludedKey) }
    }
    
    /// Called with the original places of everything that was removed or put back.
    var onRemoved: ([URL]) -> Void = { _ in }
    var onRestored: () -> Void = {}
    
    private static let excludedKey = "excludedPaths"
    private let recordFile = JSONFile<[CleanupRecord]>(AppFiles.folder.appendingPathComponent("cleanups.json"))
    private var inspection: Task<Void, Never>?
    
    init() {
        excluded = UserDefaults.standard.stringArray(forKey: Self.excludedKey) ?? []
        records = (recordFile.load() ?? []).compactMap { record in
            var record = record
            record.items.removeAll { TrashActions.isGone($0.trashed) }
            return record.items.isEmpty ? nil : record
        }
    }
    
    // MARK: Finding
    
    func inspectIfNeeded() {
        if !hasInspected && !isInspecting { inspect() }
    }
    
    /// Looks when the app opens. Not on battery, and gently, because nobody asked for it (F12.5).
    func inspectOnLaunch() {
        if !hasInspected && !isInspecting && !SystemMonitor.isOnBattery() { inspect(priority: .utility) }
    }
    
    func inspect(priority: TaskPriority = .userInitiated) {
        inspection?.cancel()
        isInspecting = true
        let excluded = excluded
        let open = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        // The outer task has the same priority, because waiting for a task raises its priority.
        inspection = Task(priority: priority) {
            let work = Task.detached(priority: priority) {
                let simulators = SimulatorService.list()
                return await CleanupInspector(excluded: excluded, openApps: open).inspect(simulators: simulators)
            }
            let report = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if Task.isCancelled { return }
            let known = Set(targets.map(\.id))
            targets = report.targets
            projects = report.projects
            dockerBytes = report.dockerBytes
            // Only what is safe is ticked for the user, and only the first time it shows up (F12.2).
            let ids = Set(targets.map(\.id))
            selected = selected.intersection(ids).union(targets.filter { $0.risk == .safe && !known.contains($0.id) }.map(\.id))
            isInspecting = false
            hasInspected = true
        }
    }
    
    func bytes(of risk: CleanupRisk) -> UInt64 {
        targets.filter { $0.risk == risk }.reduce(0) { $0 + $1.bytes }
    }
    
    func toggle(_ ids: [String]) {
        if selected.isSuperset(of: ids) { selected.subtract(ids) } else { selected.formUnion(ids) }
    }
    
    func tickState(_ ids: [String]) -> TickBox.State {
        let count = ids.filter(selected.contains).count
        return count == 0 ? .off : (count == ids.count ? .on : .some)
    }
    
    // MARK: Review
    
    func review(_ targets: [CleanupTarget]) {
        review(targets.map { target in
            let parents = Set(target.urls.map { $0.deletingLastPathComponent().path })
            let first = target.urls.first.map(displayPath) ?? ""
            let path = if target.urls.count < 2 {
                first
            } else if parents.count == 1, let folder = target.urls.first?.deletingLastPathComponent() {
                "\(target.urls.count) items in \(displayPath(folder))"
            } else {
                "\(first) and \(target.urls.count - 1) more"
            }
            return ReviewItem(
                id: target.id, name: target.name,
                path: path,
                after: target.after, bytes: target.bytes, urls: target.urls,
                usedBy: target.usedBy, simulatorIDs: target.simulatorIDs
            )
        })
    }
    
    func review(_ items: [ReviewItem]) {
        guard !items.isEmpty, stage != .working, !isDeleting else { return }
        self.items = items
        stage = .review
        allowsPermanent = false
        isReviewing = true
    }
    
    /// Items that the current cleanup will move to the Trash.
    var trashItems: [ReviewItem] { items.filter { $0.simulatorIDs.isEmpty } }
    var simulatorItems: [ReviewItem] { items.filter { !$0.simulatorIDs.isEmpty } }
    
    /// Names of open apps that use some of the items.
    var openApps: [String] {
        Array(Set(items.flatMap { Self.appNames(using: $0) })).sorted()
    }
    
    /// The open apps that use an item. Names a background helper only if its main app is closed.
    private static func appNames(using item: ReviewItem) -> [String] {
        let apps = NSWorkspace.shared.runningApplications.filter { item.isUsed(by: $0.bundleIdentifier) }
        let main = apps.filter { $0.activationPolicy == .regular }
        return (main.isEmpty ? apps : main).map { $0.localizedName ?? "An app" }
    }
    
    func confirm() async {
        guard stage == .review else { return }
        stage = .working
        var problems: [String] = []
        
        func blocker(_ item: ReviewItem) -> String? {
            if let app = Self.appNames(using: item).first {
                return "\(item.name): skipped, because \(app) is open."
            }
            if item.urls.contains(where: { RunningApps.use($0) }) {
                return "\(item.name): skipped, because it is part of an open app."
            }
            return nil
        }
        
        let excluded = excluded
        var trashed: [TrashedItem] = []
        var record: CleanupRecord?
        for item in trashItems {
            if let reason = blocker(item) {
                problems.append(reason)
                continue
            }
            let result = await Task.detached { () -> (records: [TrashedItem], bytes: UInt64, failures: [String]) in
                if let kept = item.keptCopy, !item.urls.allSatisfy({ DuplicateFinder.areIdentical(kept, $0) }) {
                    return ([], 0, ["the copies are no longer the same"])
                }
                let (results, records) = FileActions.trashRecording(item.urls, excluding: excluded)
                let failures = results.compactMap { result -> String? in
                    if case .failure(let url, let reason) = result { return "\(url.lastPathComponent): \(reason)" }
                    return nil
                }
                // After a partial failure, measure what did move.
                let bytes = failures.isEmpty ? item.bytes : records.reduce(0) { $0 + DiskUsage.allocatedSize(of: $1.trashed) }
                return (records, bytes, failures)
            }.value
            trashed += result.records
            if !result.records.isEmpty {
                // Saved after every item, so that Put Back still works if the app stops halfway.
                var current = record ?? CleanupRecord(date: Date(), bytes: 0, items: [])
                current.items += result.records
                current.bytes += result.bytes
                if let index = records.firstIndex(where: { $0.id == current.id }) {
                    records[index] = current
                } else {
                    records.insert(current, at: 0)
                }
                record = current
                saveRecords()
            }
            if let first = result.failures.first {
                let more = result.failures.count > 1 ? " (\(result.failures.count) items could not be moved)" : ""
                problems.append("\(item.name): \(first)\(more)")
            }
        }
        
        var deletedBytes: UInt64 = 0
        var deleted: [URL] = []
        if allowsPermanent {
            for item in simulatorItems {
                if let reason = blocker(item) {
                    problems.append(reason)
                    continue
                }
                let error = await Task.detached { item.simulatorIDs.compactMap(SimulatorService.delete).first }.value
                if let error {
                    problems.append("\(item.name): \(error)")
                } else {
                    deletedBytes += item.bytes
                    deleted += item.urls
                }
            }
        }
        
        selected.subtract(items.map(\.id))
        stage = .done(record, deletedBytes: deletedBytes, problems: problems)
        removed(trashed.map(\.original) + deleted)
    }
    
    private func removed(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let paths = Set(urls.map(\.path))
        // Targets that lost only some of their files are measured again by the next inspection.
        targets.removeAll { !$0.urls.isEmpty && $0.urls.allSatisfy { paths.contains($0.path) } }
        projects.removeAll { paths.contains($0.artifact.path) }
        onRemoved(urls)
    }
    
    // MARK: After a cleanup
    
    func putBack(_ record: CleanupRecord) async {
        guard !isDeleting else { return }
        let results = await Task.detached { TrashActions.putBack(record.items) }.value
        await finish(record, results)
        if hasInspected { inspect() }
        onRestored()
    }
    
    /// Deletes a cleanup from the Trash, showing progress in the review sheet. Can be stopped (F11.7).
    func deleteForGood(_ record: CleanupRecord) async {
        guard !isDeleting, stage != .working, let started = records.first(where: { $0.id == record.id }) else { return }
        // Looked up again after every wait, because a Put Back of another cleanup can finish meanwhile.
        var index: Int? { records.firstIndex { $0.id == started.id } }
        stage = .deleting
        isReviewing = true
        isStoppingDeletion = false
        deletionFraction = 0
        
        let total = max(1, record.bytes)
        var freed: UInt64 = 0
        var left: [TrashedItem] = []
        var failures: [String] = []
        for (number, item) in started.items.enumerated() {
            guard !isStoppingDeletion else {
                left.append(item)
                continue
            }
            // Saved as partly deleted first, so that a quit halfway never leads to half a folder being put back.
            var marked = item
            marked.isPartial = true
            if let index { records[index].items[number] = marked }
            saveRecords()
            
            let (updates, continuation) = AsyncStream.makeStream(of: UInt64.self, bufferingPolicy: .bufferingNewest(1))
            let task = Task.detached(priority: .userInitiated) {
                var bytes: UInt64 = 0
                var reported = Date.distantPast
                let result = TrashActions.deleteForGood(item, freed: { size in
                    bytes += size
                    // A few times a second is enough for the ring.
                    if Date().timeIntervalSince(reported) > 0.1 {
                        reported = Date()
                        continuation.yield(bytes)
                    }
                })
                continuation.yield(bytes)
                continuation.finish()
                return result
            }
            deletion = task
            var itemBytes: UInt64 = 0
            for await bytes in updates {
                itemBytes = bytes
                deletionFraction = min(1, Double(freed + bytes) / Double(total))
            }
            let result = await task.value
            deletion = nil
            freed += itemBytes
            
            marked.isPartial = result.isPartial || item.isPartial == true ? true : nil
            if let index { records[index].items[number] = marked }
            if !result.isDeleted {
                if let reason = result.failure { failures.append("\(item.original.lastPathComponent): \(reason)") }
                if !TrashActions.isGone(item.trashed) { left.append(marked) }
            }
        }
        
        let remaining = left
        let bytes = await Task.detached { remaining.reduce(0) { $0 + DiskUsage.allocatedSize(of: $1.trashed) } }.value
        if let index {
            if remaining.isEmpty {
                records.remove(at: index)
            } else {
                records[index].items = remaining
                records[index].bytes = bytes
            }
        }
        saveRecords()
        
        if remaining.isEmpty && failures.isEmpty {
            stage = .deleted(bytes: record.bytes)
        } else {
            isReviewing = false
            stage = .review
            message = deletionSummary(left: remaining, failure: failures.first, wasStopped: isStoppingDeletion)
        }
        onRestored()
    }
    
    /// Stops after the current file. What is already deleted stays deleted.
    func stopDeleting() {
        isStoppingDeletion = true
        deletion?.cancel()
    }
    
    private func deletionSummary(left: [TrashedItem], failure: String?, wasStopped: Bool) -> String {
        var text = [wasStopped ? "Deleting was stopped." : "Not everything could be deleted."]
        if let failure { text.append(failure) }
        if !left.isEmpty { text.append("Still in the Trash: \(names(left)).") }
        let partial = left.filter { $0.isPartial == true }
        if !partial.isEmpty { text.append("Only part of \(names(partial)) is left, so it cannot be put back.") }
        return text.joined(separator: "\n\n")
    }
    
    private func names(_ items: [TrashedItem]) -> String {
        let shown = items.prefix(3).map(\.original.lastPathComponent) + (items.count > 3 ? ["\(items.count - 3) more"] : [])
        return shown.formatted(.list(type: .and))
    }
    
    private func finish(_ record: CleanupRecord, _ results: [ItemResult]) async {
        var left: [TrashedItem] = []
        var reason: String?
        for (item, result) in zip(record.items, results) {
            if case .failure(_, let why) = result {
                reason = reason ?? "\(item.original.lastPathComponent): \(why)"
                if !TrashActions.isGone(item.trashed) { left.append(item) }
            }
        }
        let remaining = left
        let bytes = await Task.detached { remaining.reduce(0) { $0 + DiskUsage.allocatedSize(of: $1.trashed) } }.value
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            if left.isEmpty {
                records.remove(at: index)
            } else {
                records[index].items = left
                records[index].bytes = bytes
            }
        }
        saveRecords()
        if !isDeleting { isReviewing = false }
        if let reason {
            let failed = results.count { if case .failure = $0 { true } else { false } }
            message = "\(failed) of \(results.count) items could not be put back.\n\n\(reason)"
                + (left.isEmpty ? "" : "\n\nStill in the Trash: \(names(left)).")
        }
    }
    
    private func saveRecords() {
        do {
            try recordFile.save(records)
        } catch {
            message = "SpaceSweep could not save its list of cleaned files, so Put Back will not work after you quit.\n\n\(error.localizedDescription)"
        }
    }
    
    // MARK: Exclusions
    
    func exclude(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !excluded.contains(path) else { return }
        excluded.append(path)
        if hasInspected { inspect() }
    }
    
    func include(_ path: String) {
        excluded.removeAll { $0 == path }
        if hasInspected { inspect() }
    }
}

/// Where SpaceSweep keeps its own files.
enum AppFiles {
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SpaceSweep", isDirectory: true)
    }
}

/// Checks files against the apps that are open.
@MainActor
enum RunningApps {
    /// Whether `url` is, is in, or contains an app that is open (F7.7).
    static func use(_ url: URL) -> Bool {
        let target = url.resolvingSymlinksInPath().path.lowercased()
        return NSWorkspace.shared.runningApplications.contains { app in
            guard let bundle = app.bundleURL?.resolvingSymlinksInPath().path.lowercased() else { return false }
            return FileActions.isPath(target, inside: bundle) || FileActions.isPath(bundle, inside: target)
        }
    }
}
