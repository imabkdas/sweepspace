import AppKit
import ScannerCore
import SwiftUI

/// Reads memory, processor and battery, only while something shows them (F17).
@MainActor
@Observable
final class MonitorModel {
    struct AppUsage: Identifiable {
        let id: Int32
        let name: String
        let icon: NSImage?
        let bytes: UInt64
        /// False for Finder, which macOS opens again, and for SpaceSweep itself.
        let canQuit: Bool
    }
    
    private(set) var memory: MemoryReading?
    private(set) var load: Double?
    private(set) var battery: BatteryReading?
    private(set) var apps: [AppUsage] = []
    private var ticks: ProcessorTicks?
    
    /// Takes readings until the task is cancelled, which SwiftUI does when the view disappears.
    func run(includingApps: Bool) async {
        battery = SystemMonitor.battery()
        ticks = SystemMonitor.processor()
        while !Task.isCancelled {
            memory = SystemMonitor.memory()
            if includingApps { await readApps() }
            try? await Task.sleep(for: .seconds(load == nil ? 1 : 3))
            if let ticks, let now = SystemMonitor.processor() {
                load = now.load(since: ticks)
                self.ticks = now
            }
        }
    }
    
    private func readApps() async {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 }
        let pids = Set(running.map(\.processIdentifier))
        let usage = await Task.detached { SystemMonitor.memory(ofApps: pids) }.value
        apps = running.map {
            AppUsage(
                id: $0.processIdentifier, name: $0.localizedName ?? "Unknown", icon: $0.icon, bytes: usage[$0.processIdentifier] ?? 0,
                canQuit: $0.bundleIdentifier != "com.apple.finder" && $0 != .current
            )
        }.sorted { $0.bytes > $1.bytes }
    }
    
    /// Asks an app to quit, as its own Quit command does. Never forces it.
    func quit(_ app: AppUsage) {
        NSRunningApplication(processIdentifier: app.id)?.terminate()
    }
}

struct MonitorView: View {
    @State private var model = MonitorModel()
    
    var body: some View {
        Page(title: "Memory and Battery", subtitle: "Measured only while this screen is open") {
            HStack(alignment: .top, spacing: 18) {
                stat("Memory", model.memory.map { "\(memorySize($0.used)) of \(memorySize($0.total))" } ?? "…",
                     model.memory.map { "\(pressure($0.pressure)) \(memorySize($0.compressed)) compressed, \(memorySize($0.swapUsed)) swapped to disk." } ?? "")
                stat("Processor", model.load.map { "\(Int(($0 * 100).rounded()))%" } ?? "…",
                     "Average of \(ProcessInfo.processInfo.activeProcessorCount) cores")
                if let battery = model.battery {
                    stat("Battery", "\(battery.health)%", "Estimated maximum capacity, \(battery.cycles) cycles")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Using the most memory").font(.headline)
                    Text("Quit asks the app to close normally, so you can still save your work.").foregroundStyle(Palette.secondary)
                }
                .padding(18)
                ForEach(model.apps.prefix(12)) { app in
                    CardRow {
                        if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24).accessibilityHidden(true) }
                        Text(app.name)
                        Spacer()
                        Text(memorySize(app.bytes)).monospacedDigit()
                        Button("Quit") { model.quit(app) }
                            .buttonStyle(SecondaryButtonStyle())
                            .accessibilityLabel("Quit \(app.name)")
                            .opacity(app.canQuit ? 1 : 0)
                            .disabled(!app.canQuit)
                            .accessibilityHidden(!app.canQuit)
                    }
                }
            }
            .card()
        }
        .task { await model.run(includingApps: true) }
    }
    
    private func stat(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(value).font(.system(size: 28, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(note).foregroundStyle(Palette.secondary)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }
    
    private func pressure(_ pressure: MemoryReading.Pressure) -> String {
        switch pressure {
        case .normal: "Pressure is normal."
        case .warning: "Pressure is high."
        case .critical: "Pressure is critical."
        }
    }
}

/// Memory is counted in units of 1,024, unlike storage.
func memorySize(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
}

/// The small panel in the menu bar, off by default (F17.4).
struct MenuBarPanel: View {
    let app: AppModel
    @State private var model = MonitorModel()
    @Environment(\.openWindow) private var openWindow
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            line("Free storage", app.history.volume.map { formatSize($0.free) } ?? "…")
            line("Memory", model.memory.map { "\(memorySize($0.used)) of \(memorySize($0.total))" } ?? "…")
            line("Processor", model.load.map { "\(Int(($0 * 100).rounded()))%" } ?? "…")
            if let battery = model.battery { line("Battery health", "\(battery.health)%") }
            Divider()
            HStack {
                Button("Open SpaceSweep") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 270)
        .task {
            app.history.sample()
            await model.run(includingApps: false)
        }
    }
    
    private func line(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
    }
}
