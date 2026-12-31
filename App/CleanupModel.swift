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
        guard !items.isEmpty, stage != .working else { return }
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
        let results = await Task.detached { TrashActions.putBack(record.items) }.value
        await finish(record, results, verb: "put back")
        if hasInspected { inspect() }
        onRestored()
    }
    
    func deleteForGood(_ record: CleanupRecord) async {
        let results = await Task.detached { TrashActions.deleteForGood(record.items) }.value
        await finish(record, results, verb: "deleted")
    }
    
    private func finish(_ record: CleanupRecord, _ results: [ItemResult], verb: String) async {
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
        isReviewing = false
        if let reason {
            let shown = left.prefix(3).map(\.original.lastPathComponent) + (left.count > 3 ? ["\(left.count - 3) more"] : [])
            let names = shown.formatted(.list(type: .and))
            let failed = results.count { if case .failure = $0 { true } else { false } }
            message = "\(failed) of \(results.count) items could not be \(verb).\n\n\(reason)"
                + (left.isEmpty ? "" : "\n\nStill in the Trash: \(names).")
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
