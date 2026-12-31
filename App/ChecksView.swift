import AppKit
import ScannerCore
import SwiftUI

/// When SpaceSweep checks the Mac by itself, and what it found (F18).
struct ChecksView: View {
    @Bindable var model: CheckModel
    let history: HistoryModel
    @AppStorage("showsMenuBar") private var showsMenuBar = false
    @AppStorage("largeDropGB") private var largeDropGB = 10
    @AppStorage("warnsWhenLow") private var warnsWhenLow = true
    @AppStorage("lowSpaceGB") private var lowSpaceGB = 15
    @AppStorage("measuresDaily") private var measuresDaily = false
    
    var body: some View {
        Page(title: "Scheduled Checks", subtitle: "SpaceSweep looks at memory and storage by itself, and notifies you only about major changes") {
            Button("Check now") { Task { await model.check() } }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isChecking)
        } content: {
            if !model.canNotify {
                CardRow {
                    Text("Notifications from SpaceSweep are turned off, so it cannot tell you about changes.")
                    Spacer()
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                .card()
            }
            card("Schedule") {
                CardRow {
                    label("Check my Mac", "A check takes about a second")
                    Spacer()
                    Picker("Check my Mac", selection: $model.schedule) {
                        ForEach(CheckModel.Schedule.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                toggle("Keep running in the menu bar", "Checks run only while SpaceSweep is open. With this on, you can close the window.", $showsMenuBar)
                toggle("Open when I log in", model.loginProblem ?? "So that checks go on after a restart",
                       Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            }
            card("Notify me when") {
                CardRow { label("Memory is critical, or much more of it is on disk", "At least 4 GB more on disk than before") }
                CardRow { label("An app uses far more memory than usual", "At least 1 GB more, compared with earlier checks") }
                CardRow {
                    label("Free storage drops", "Since the last time it was reported")
                    Spacer()
                    Stepper("by \(largeDropGB) GB", value: $largeDropGB, in: 5...100, step: 5).monospacedDigit()
                }
                CardRow {
                    label("Storage is low", "Works without a schedule too")
                    Spacer()
                    Stepper("below \(lowSpaceGB) GB", value: $lowSpaceGB, in: 5...100, step: 5).monospacedDigit().disabled(!warnsWhenLow)
                    Toggle("Storage is low", isOn: $warnsWhenLow).labelsHidden().toggleStyle(.switch)
                }
                CardRow {
                    label("Try it", "Sends one notification now")
                    Spacer()
                    Button("Send a test") { Task { await model.sendTest() } }.buttonStyle(SecondaryButtonStyle())
                }
            }
            card("Folder sizes") {
                toggle("Measure all folders once a day", "So Storage History can name what grew. Takes longer, and waits until your Mac is plugged in.", $measuresDaily)
                    .onChange(of: measuresDaily) { history.updateDailyMeasurement() }
            }
            card("Last checks") {
                if model.history.entries.isEmpty {
                    CardRow { Text("No checks yet. The first one only notes how things are now.").foregroundStyle(Palette.secondary) }
                }
                ForEach(model.history.entries.suffix(10).reversed()) { row($0) }
            }
        }
        .task { await model.updateState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.updateState() }
        }
    }
    
    private func row(_ entry: HealthEntry) -> some View {
        CardRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.reading.date.formatted(date: .abbreviated, time: .shortened)).fontWeight(.medium)
                if entry.findings.isEmpty {
                    Text("No major changes").font(.callout).foregroundStyle(Palette.secondary)
                }
                ForEach(entry.findings.indices, id: \.self) { index in
                    Text(entry.findings[index].title).font(.callout).foregroundStyle(Palette.download).help(entry.findings[index].text)
                }
            }
            Spacer()
            Text("\(memorySize(entry.reading.memoryUsed)) memory used, \(formatSize(entry.reading.freeStorage)) storage free")
                .font(.callout).foregroundStyle(Palette.secondary).monospacedDigit()
        }
    }
    
    private func card<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding(18)
            content()
        }
        .card()
    }
    
    private func label(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.medium)
            Text(note).font(.callout).foregroundStyle(Palette.secondary)
        }
    }
    
    private func toggle(_ title: String, _ note: String, _ value: Binding<Bool>) -> some View {
        CardRow {
            label(title, note)
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch)
        }
    }
}
