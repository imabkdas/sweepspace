import AppKit
import ScannerCore
import ServiceManagement
import SwiftUI
import UserNotifications

/// Shows notifications, also while SpaceSweep is in front.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// Called when the user clicks a notification, with its identifier.
    var onOpen: (String) -> Void = { _ in }
    
    func start() { UNUserNotificationCenter.current().delegate = self }
    
    /// Asks the first time. Returns whether notifications can be shown.
    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
    }
    
    /// Returns whether macOS took the notification.
    @discardableResult
    static func send(_ title: String, _ body: String, id: String) async -> Bool {
        guard await requestPermission() else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            NSApp.activate()
            onOpen(id)
        }
    }
}

/// Checks memory and storage on a schedule, and tells the user about major changes (F18).
@MainActor
@Observable
final class CheckModel {
    enum Schedule: Int, CaseIterable, Identifiable {
        case off = 0, hourly = 1, sixHourly = 6, daily = 24, weekly = 168
        
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .off: "Off"
            case .hourly: "Every hour"
            case .sixHourly: "Every 6 hours"
            case .daily: "Every day"
            case .weekly: "Every week"
            }
        }
    }
    
    private(set) var history: HealthHistory
    private(set) var isChecking = false
    /// False once macOS has refused notifications.
    private(set) var canNotify = true
    private(set) var opensAtLogin = false
    private(set) var loginProblem: String?
    
    var schedule: Schedule {
        didSet {
            guard schedule != oldValue else { return }
            UserDefaults.standard.set(schedule.rawValue, forKey: "checkHours")
            if schedule != .off && oldValue == .off {
                // Without the menu bar item, SpaceSweep quits when its window closes.
                UserDefaults.standard.set(true, forKey: "showsMenuBar")
                Task {
                    canNotify = await Notifier.requestPermission()
                    await checkIfDue()
                }
            }
        }
    }
    
    private let file = JSONFile<HealthHistory>(AppFiles.folder.appendingPathComponent("checks.json"))
    private var timer: Task<Void, Never>?
    
    init() {
        UserDefaults.standard.register(defaults: ["largeDropGB": 10])
        history = file.load() ?? HealthHistory()
        schedule = Schedule(rawValue: UserDefaults.standard.integer(forKey: "checkHours")) ?? .off
    }
    
    /// Looks every few minutes whether a check is due, which also catches up after sleep.
    func start() {
        guard timer == nil else { return }
        Notifier.shared.start()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(60))
            }
        }
    }
    
    private func checkIfDue() async {
        guard schedule != .off, history.isDue(every: Double(schedule.rawValue) * 3600) else { return }
        await check()
    }
    
    /// Reads memory and free space once, and notifies about what changed.
    func check() async {
        guard !isChecking, var memory = SystemMonitor.memory(), let volume = VolumeService.info(for: HistoryModel.root),
              volume.capacity > 0 else { return }
        isChecking = true
        defer { isChecking = false }
        if memory.pressure == .critical {
            // A peak of a moment is not worth a notification.
            try? await Task.sleep(for: .seconds(10))
            memory = SystemMonitor.memory() ?? memory
        }
        
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 }
        let pids = Set(running.map(\.processIdentifier))
        let usage = await Task.detached(priority: .utility) { SystemMonitor.memory(ofApps: pids) }.value
        var apps: [String: UInt64] = [:]
        for app in running { apps[app.localizedName ?? "Unknown", default: 0] += usage[app.processIdentifier] ?? 0 }
        
        let reading = HealthReading(
            date: Date(), freeStorage: volume.free, memoryTotal: memory.total, memoryUsed: memory.used, swapUsed: memory.swapUsed,
            isMemoryCritical: memory.pressure == .critical, apps: apps
        )
        let drop = UInt64(max(1, UserDefaults.standard.integer(forKey: "largeDropGB"))) * 1_000_000_000
        let findings = history.add(reading, storageDrop: drop)
        let history = history, file = file
        // Losing this list only delays the next report, so a full disk must not interrupt the user.
        Task.detached(priority: .utility) { try? file.save(history) }
        await notify(findings)
    }
    
    private func notify(_ findings: [HealthFinding]) async {
        let storage = findings.filter(\.isAboutStorage), memory = findings.filter { !$0.isAboutStorage }
        if let finding = storage.first {
            canNotify = await Notifier.send(finding.title, finding.text, id: "storage-check")
        }
        if let first = memory.first {
            let title = memory.count == 1 ? first.title : "\(memory.count) changes in memory use"
            canNotify = await Notifier.send(title, memory.map(\.text).joined(separator: " "), id: "memory-check")
        }
    }
    
    func sendTest() async {
        canNotify = await Notifier.send("Notifications work", "SpaceSweep will tell you about major changes here.", id: "test")
    }
    
    // MARK: Login
    
    func updateState() async {
        opensAtLogin = SMAppService.mainApp.status == .enabled
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        canNotify = status != .denied
    }
    
    func setOpensAtLogin(_ value: Bool) {
        loginProblem = nil
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginProblem = "macOS did not allow this: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if value && !opensAtLogin && loginProblem == nil {
            loginProblem = "Allow SpaceSweep in System Settings, under Login Items."
        }
    }
}

extension HealthFinding {
    var isAboutStorage: Bool {
        if case .storageDropped = self { true } else { false }
    }
    
    var title: String {
        switch self {
        case .memoryCritical: "Your Mac is almost out of memory"
        case .swapGrew: "Your Mac uses the disk as memory"
        case .appGrew(let name, _, _): "\(name) uses much more memory"
        case .storageDropped(let bytes, _): "\(formatSize(bytes)) of storage is gone"
        }
    }
    
    var text: String {
        switch self {
        case .memoryCritical: "Memory pressure is critical. Close an app that you do not need."
        case .swapGrew(let bytes, let since): "\(memorySize(bytes)) more is swapped to disk than on \(Self.moment(since))."
        case .appGrew(let name, let bytes, let usual): "\(name) uses \(memorySize(bytes)). It usually uses about \(memorySize(usual))."
        case .storageDropped(_, let since): "That is the difference in free space since \(Self.moment(since)). Open Storage History to see where it went."
        }
    }
    
    private static func moment(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().hour().minute())
    }
}
