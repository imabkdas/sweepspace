import AppKit
import ScannerCore
import SwiftUI

struct SettingsView: View {
    @Bindable var cleanup: CleanupModel
    let history: HistoryModel
    @AppStorage("lookInsidePackages") private var lookInsidePackages = false
    @AppStorage("includeHiddenFiles") private var includeHiddenFiles = true
    @AppStorage("measuresDaily") private var measuresDaily = false
    @AppStorage("warnsWhenLow") private var warnsWhenLow = true
    @AppStorage("lowSpaceGB") private var lowSpaceGB = 15
    @AppStorage("showsMenuBar") private var showsMenuBar = false
    
    var body: some View {
        Page(title: "Settings", subtitle: "") {
            section("Never clean these") {
                if cleanup.excluded.isEmpty {
                    CardRow { Text("Folders you add here are never offered or removed.").foregroundStyle(Palette.secondary) }
                }
                ForEach(cleanup.excluded, id: \.self) { path in
                    CardRow {
                        Text(displayPath(URL(fileURLWithPath: path))).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { cleanup.include(path) }
                            .buttonStyle(SecondaryButtonStyle())
                            .accessibilityLabel("Remove \(path) from the list")
                    }
                }
                CardRow {
                    Button("Add folder…") { addFolder() }.buttonStyle(SecondaryButtonStyle())
                    Spacer()
                }
            }
            section("History and alerts") {
                toggle("Measure once a day", "Scans in the background while the app is open and your Mac is plugged in", $measuresDaily)
                    .onChange(of: measuresDaily) { history.updateDailyMeasurement() }
                toggle("Tell me when space is low", "macOS asks for permission the first time", $warnsWhenLow)
                CardRow {
                    Text("Low means below")
                    Spacer()
                    Stepper("\(lowSpaceGB) GB", value: $lowSpaceGB, in: 5...100, step: 5).monospacedDigit()
                }
            }
            section("Menu bar") {
                toggle("Show readings in the menu bar", "SpaceSweep keeps running after you close its window", $showsMenuBar)
            }
            section("Scanning") {
                toggle("Look inside packages", "Such as apps and photo libraries. Uses more memory.", $lookInsidePackages)
                toggle("Include hidden files", "Recommended for developers", $includeHiddenFiles)
            }
        }
    }
    
    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding(18)
            content()
        }
        .card()
    }
    
    private func toggle(_ title: String, _ note: String, _ value: Binding<Bool>) -> some View {
        CardRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(note).font(.callout).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch)
        }
    }
    
    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Never Clean"
        if panel.runModal() == .OK { panel.urls.forEach(cleanup.exclude) }
    }
}
