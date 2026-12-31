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
    private(set) var power: PowerReading?
    private(set) var apps: [AppUsage] = []
    
    /// The load of each core, from 0 to 1.
    private(set) var coreLoads: [Double] = []
    /// Changes only when two readings in a row agree, because macOS can switch back and forth within a second.
    private(set) var pressure: MemoryReading.Pressure?
    private var ticks: ProcessorTicks?
    private var coreTicks: [ProcessorTicks] = []
    
    /// Takes readings until the task is cancelled, which SwiftUI does when the view disappears.
    func run(includingApps: Bool) async {
        battery = SystemMonitor.battery()
        ticks = SystemMonitor.processor()
        coreTicks = SystemMonitor.cores()
        while !Task.isCancelled {
            let isInFront = NSApp.isActive
            let now = SystemMonitor.memory()
            if pressure == nil || now?.pressure == memory?.pressure { pressure = now?.pressure }
            memory = now
            power = SystemMonitor.power()
            if includingApps { await readApps() }
            try? await Task.sleep(for: .seconds(load == nil ? 1 : (isInFront || !includingApps ? 3 : 60)))
            readProcessor()
        }
    }
    
    private func readProcessor() {
        if let ticks, let now = SystemMonitor.processor() {
            load = now.load(since: ticks)
            self.ticks = now
        }
        let now = SystemMonitor.cores()
        if now.count == coreTicks.count {
            coreLoads = zip(now, coreTicks).map { $0.load(since: $1) }
        }
        coreTicks = now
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
    @State private var hasJustOpened = true
    @Environment(\.controlActiveState) private var activeState
    
    var body: some View {
        Page(title: "Memory and Battery", subtitle: "Live while this window is in front") {
            HStack(alignment: .top, spacing: 18) {
                stat("Memory", model.memory.map { "\(memorySize($0.used)) of \(memorySize($0.total))" } ?? "…",
                     model.memory.map { "\(pressure(model.pressure ?? $0.pressure)) \(memorySize($0.compressed)) compressed, \(memorySize($0.swapUsed)) swapped to disk." } ?? "") {
                    MemoryGauge(used: model.memory.map { Double($0.used) / Double(max(1, $0.total)) } ?? 0, colors: pressureColors)
                }
                stat("Processor", model.load.map { "\(Int(($0 * 100).rounded()))%" } ?? "…",
                     "Average of \(ProcessInfo.processInfo.activeProcessorCount) cores") {
                    ProcessorGauge(cores: model.coreLoads)
                }
                if let power = model.power {
                    stat("Battery", "\(Int((power.charge * 100).rounded()))% \(power.isCharging ? "and charging" : (power.isPluggedIn ? "charged" : "left"))",
                         (power.isPluggedIn && !power.isCharging ? "Plugged in. " : "")
                            + (model.battery.map { "Estimated health \($0.health)%, \($0.cycles) cycles." } ?? "")) {
                        BatteryGauge(charge: power.charge, isCharging: power.isCharging)
                    }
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
                        VStack(alignment: .leading, spacing: 5) {
                            Text(app.name)
                            // Compared with the app that uses the most.
                            Capsule().fill(LinearGradient(colors: [Palette.neonCyan, Palette.neonViolet], startPoint: .leading, endPoint: .trailing)).frame(maxWidth: .infinity).frame(height: 3)
                                .scaleEffect(x: max(0.01, Double(app.bytes) / Double(max(1, model.apps.first?.bytes ?? 1))), anchor: .leading)
                                .accessibilityHidden(true)
                        }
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
        // Endless motion costs power, so on battery it stops after a moment.
        .environment(\.gaugesKeepMoving, hasJustOpened || model.power?.isPluggedIn != false)
        .task {
            try? await Task.sleep(for: .seconds(10))
            hasJustOpened = false
        }
        // Starts again when the window comes to the front, so that the figures are never old then.
        .task(id: activeState == .inactive) { await model.run(includingApps: true) }
    }
    
    private func stat<Gauge: View>(_ title: String, _ value: String, _ note: String, @ViewBuilder gauge: () -> Gauge) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            gauge().frame(maxWidth: .infinity).frame(height: 150).padding(.vertical, 6)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(note).foregroundStyle(Palette.secondary)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }
    
    private var pressureColors: [Color] {
        switch model.pressure {
        case .critical: [Palette.neonRed, Palette.neonPink]
        case .warning: [Palette.neonAmber, Palette.neonPink]
        default: [Palette.neonCyan, Palette.neonViolet]
        }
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
