import AppKit
import ScannerCore
import SwiftUI
import UserNotifications

/// Remembers free space and folder sizes, and warns when space runs low (F14).
@MainActor
@Observable
final class HistoryModel {
    private(set) var history: StorageHistory
    private(set) var volume: VolumeInfo?
    private(set) var isMeasuring = false
    
    private let file = JSONFile<StorageHistory>(AppFiles.folder.appendingPathComponent("history.json"))
    private var sampling: Task<Void, Never>?
    private var hasWarned = false
    private var scheduler: NSBackgroundActivityScheduler?
    
    static let root = URL(fileURLWithPath: "/")
    
    init() {
        history = file.load() ?? StorageHistory()
        UserDefaults.standard.register(defaults: ["warnsWhenLow": true, "lowSpaceGB": 15])
    }
    
    /// Notes the free space now and once an hour while the app runs. Costs next to nothing.
    func start() {
        guard sampling == nil else { return }
        updateDailyMeasurement()
        sampling = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
    
    func sample() {
        guard let info = VolumeService.info(for: Self.root), info.capacity > 0 else { return }
        volume = info
        history.add(SpaceSample(date: Date(), free: info.free))
        save()
        warnIfLow(info)
    }
    
    /// Saves the folder sizes of a full scan of the startup disk.
    func record(_ store: TreeStore) async {
        let folders = await Task.detached { store.folderSizes(root: "/") }.value
        history.add(FolderSnapshot(date: Date(), folders: folders))
        sample()
    }
    
    private func save() {
        let history = history, file = file
        // History is a convenience, so a full disk must not interrupt the user.
        Task.detached(priority: .utility) { try? file.save(history) }
    }
    
    // MARK: Low space
    
    private func warnIfLow(_ info: VolumeInfo) {
        let limit = UInt64(max(1, UserDefaults.standard.integer(forKey: "lowSpaceGB"))) * 1_000_000_000
        guard info.free < limit else {
            hasWarned = false
            return
        }
        guard !hasWarned, UserDefaults.standard.bool(forKey: "warnsWhenLow") else { return }
        hasWarned = true
        let text = "\(formatSize(info.free)) left on your Mac. Open SpaceSweep to see what can go."
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "Storage is running low"
            content.body = text
            try? await center.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
        }
    }
    
    // MARK: Daily measurement
    
    /// Starts or stops the daily scan, as set in Settings (F14.5).
    func updateDailyMeasurement() {
        scheduler?.invalidate()
        scheduler = nil
        guard UserDefaults.standard.bool(forKey: "measuresDaily") else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "SpaceSweep.daily-measurement")
        scheduler.repeats = true
        scheduler.interval = 24 * 3600
        scheduler.tolerance = 6 * 3600
        scheduler.qualityOfService = .background
        scheduler.schedule { [weak self] completion in
            // The scheduler calls on its own queue, and only wants to know when the work is over.
            nonisolated(unsafe) let completion = completion
            Task { @MainActor in
                await self?.measureInBackground()
                completion(.finished)
            }
        }
        self.scheduler = scheduler
    }
    
    private func measureInBackground() async {
        // A Mac without a battery is always plugged in.
        guard !isMeasuring, SystemMonitor.battery()?.isPluggedIn ?? true else { return }
        if let last = history.snapshots.last?.date, Date().timeIntervalSince(last) < 18 * 3600 { return }
        isMeasuring = true
        defer { isMeasuring = false }
        for await event in Scanner().scan(root: Self.root, options: ScanOptions()) {
            if case .done(let store) = event { await record(store) }
        }
    }
}

/// How the disk is divided on the Dashboard.
struct StorageShare: Identifiable {
    let name: String
    let bytes: UInt64
    let color: Color
    var id: String { name }
    
    /// Splits the disk by the last full scan. The shares always add up to the capacity.
    static func shares(volume: VolumeInfo, folders: [String: UInt64]?, developerBytes: UInt64) -> [StorageShare] {
        let used = volume.capacity > volume.free ? volume.capacity - volume.free : 0
        let purgeable = min(volume.purgeable, used)
        var left = used - purgeable
        func take(_ bytes: UInt64) -> UInt64 {
            let taken = min(bytes, left)
            left -= taken
            return taken
        }
        let free = StorageShare(name: "Free", bytes: volume.free, color: Palette.track)
        let purge = StorageShare(name: "Purgeable", bytes: purgeable, color: Palette.purgeable)
        guard let folders else {
            return [StorageShare(name: "Used", bytes: left, color: Palette.accent), purge, free]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func size(_ paths: [String]) -> UInt64 { paths.reduce(0) { $0 + (folders[$1] ?? 0) } }
        let developer = take(developerBytes)
        let apps = take(size(["/Applications"]))
        let media = take(size(["Pictures", "Movies", "Music", "Downloads"].map { "\(home)/\($0)" }))
        let other = take(size(["/Users"]) > developer + media ? size(["/Users"]) - developer - media : 0)
        return [
            StorageShare(name: "Developer files", bytes: developer, color: Palette.accent),
            StorageShare(name: "Apps", bytes: apps, color: Palette.apps),
            StorageShare(name: "Photos, videos, downloads", bytes: media, color: Palette.download),
            StorageShare(name: "Other files", bytes: other, color: Palette.decision),
            StorageShare(name: "macOS and system", bytes: left, color: Palette.system),
            purge, free
        ].filter { $0.bytes > 0 }
    }
}
