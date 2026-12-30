import SwiftUI

/// The screens in the sidebar.
public enum AppScreen: String, CaseIterable, Identifiable {
    case dashboard, storage, smartCleanup, developer, history, applications, duplicates, monitor, checks, settings
    
    public var id: String { rawValue }
    
    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .storage: "Storage"
        case .smartCleanup: "Smart Cleanup"
        case .developer: "Developer"
        case .history: "Storage History"
        case .applications: "Applications"
        case .duplicates: "Duplicates"
        case .monitor: "Memory and Battery"
        case .checks: "Scheduled Checks"
        case .settings: "Settings"
        }
    }
    
    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .storage: "chart.pie"
        case .smartCleanup: "checkmark.circle"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .history: "chart.line.uptrend.xyaxis"
        case .applications: "app.badge"
        case .duplicates: "square.on.square"
        case .monitor: "waveform.path.ecg"
        case .checks: "clock.badge.checkmark"
        case .settings: "gearshape"
        }
    }
    
    static let sections: [(title: String, screens: [AppScreen])] = [
        ("Overview", [.dashboard, .storage]),
        ("Clean up", [.smartCleanup, .developer, .applications, .duplicates]),
        ("Track", [.history, .monitor]),
        ("App", [.checks, .settings])
    ]
}

public struct ContentView: View {
    @Bindable var model: AppModel
    
    public init(model: AppModel) { self.model = model }
    
    public var body: some View {
        @Bindable var cleanup = model.cleanup
        NavigationSplitView {
            List(selection: Binding(get: { model.screen }, set: { if let screen = $0 { model.screen = screen } })) {
                ForEach(AppScreen.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.screens) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
                .navigationTitle(model.screen.title)
        }
        .frame(minWidth: 1000, minHeight: 640)
        .tint(Palette.accent)
        .sheet(isPresented: $cleanup.isReviewing) { ReviewSheet(model: model.cleanup) }
        .alert(
            "SpaceSweep",
            isPresented: Binding(
                get: { model.lastError != nil || (cleanup.message != nil && !cleanup.isReviewing) },
                set: {
                    if !$0 {
                        model.lastError = nil
                        cleanup.message = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? cleanup.message ?? "")
        }
        .onAppear {
            model.history.start()
            model.checks.start()
        }
    }
    
    @ViewBuilder
    private var detail: some View {
        switch model.screen {
        case .dashboard: DashboardView(app: model)
        case .storage: storage
        case .smartCleanup: SmartCleanupView(model: model.cleanup)
        case .developer: DeveloperView(model: model.cleanup)
        case .history: HistoryView(model: model.history, app: model)
        case .applications: ApplicationsView(model: model.applications, cleanup: model.cleanup)
        case .duplicates: DuplicatesView(model: model.duplicates, cleanup: model.cleanup)
        case .monitor: MonitorView()
        case .checks: ChecksView(model: model.checks, history: model.history)
        case .settings: SettingsView(cleanup: model.cleanup)
        }
    }
    
    @ViewBuilder
    private var storage: some View {
        switch model.currentState {
        case .start: StartView(model: model)
        case .scanning: ScanningView(model: model)
        case .results: ResultsView(model: model)
        }
    }
}
