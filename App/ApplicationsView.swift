import AppKit
import ScannerCore
import SwiftUI

@MainActor
@Observable
final class ApplicationsModel {
    private(set) var apps: [InstalledApp] = []
    private(set) var leftovers: [RelatedFile] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    var selected: Set<String> = []
    
    func loadIfNeeded() {
        if !hasLoaded && !isLoading { load() }
    }
    
    func load() {
        isLoading = true
        Task {
            let own = Bundle.main.bundleURL.standardizedFileURL
            let result = await Task.detached(priority: .userInitiated) {
                let inspector = ApplicationInspector()
                let leftovers = inspector.leftovers { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
                return (inspector.apps().filter { $0.url.standardizedFileURL != own }, leftovers)
            }.value
            (apps, leftovers) = result
            let known = Set(apps.map(\.id) + apps.flatMap { $0.related.map(\.id) } + leftovers.map(\.id))
            selected.formIntersection(known)
            isLoading = false
            hasLoaded = true
        }
    }
    
    /// Ticks an app with its caches and settings. App data stays unticked, because it can hold documents (F15.2).
    func toggle(_ app: InstalledApp) {
        if selected.contains(app.id) {
            selected.remove(app.id)
            selected.subtract(app.related.map(\.id))
        } else {
            selected.insert(app.id)
            selected.formUnion(app.related.filter { !$0.holdsUserData }.map(\.id))
        }
    }
    
    func toggle(_ id: String) {
        if selected.remove(id) == nil { selected.insert(id) }
    }
    
    var reviewItems: [ReviewItem] {
        var items: [ReviewItem] = []
        var seen: Set<String> = []
        func add(_ file: RelatedFile, _ name: String, _ usedBy: [String]) {
            guard selected.contains(file.id), seen.insert(file.id).inserted else { return }
            items.append(ReviewItem(
                id: file.id, name: name, path: displayPath(file.url),
                after: (file.holdsUserData ? "Documents and accounts of the app may be in here." : "The app makes this again if you install it again.")
                    + (file.isReadable ? "" : " Its size is unknown without Full Disk Access."),
                bytes: file.bytes, urls: [file.url], usedBy: usedBy
            ))
        }
        for app in apps {
            if selected.contains(app.id) {
                items.append(ReviewItem(
                    id: app.id, name: app.name, path: displayPath(app.url), after: "Install the app again to use it.",
                    bytes: app.bytes, urls: [app.url], usedBy: [app.bundleID]
                ))
            }
            for file in app.related { add(file, "\(app.name), \(file.kind.lowercased())", [app.bundleID]) }
        }
        for file in leftovers { add(file, file.url.lastPathComponent, []) }
        return items
    }
    
    func removed(_ paths: Set<String>) {
        apps.removeAll { paths.contains($0.url.path) }
        for index in apps.indices { apps[index].related.removeAll { paths.contains($0.url.path) } }
        leftovers.removeAll { paths.contains($0.url.path) }
        selected.subtract(paths)
    }
}

/// Removes apps together with what they leave behind (F15).
struct ApplicationsView: View {
    @Bindable var model: ApplicationsModel
    let cleanup: CleanupModel
    @State private var open: Set<String> = []
    
    var body: some View {
        let items = model.reviewItems
        VStack(spacing: 0) {
            Page(title: "Applications", subtitle: "Removing an app also shows its caches, settings and data, so you choose what goes with it") {
                if model.isLoading { ProgressView().controlSize(.small) }
                Button("Check again") { model.load() }.buttonStyle(SecondaryButtonStyle()).disabled(model.isLoading)
            } content: {
                if model.apps.isEmpty {
                    EmptyNote(title: model.isLoading ? "Measuring your apps…" : "No apps found", text: "Apps in your Applications folders show here.", isWorking: model.isLoading)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(model.apps) { app in
                            row(app)
                            if open.contains(app.id) {
                                ForEach(app.related) { fileRow($0).padding(.leading, 30) }
                            }
                        }
                    }
                    .card()
                }
                if !model.leftovers.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Leftovers from removed apps").font(.headline)
                            Text("SpaceSweep found no installed app for these. Check the names before you remove them.")
                                .foregroundStyle(Palette.secondary)
                        }
                        .padding(18)
                        ForEach(model.leftovers) { fileRow($0, title: "\($0.url.lastPathComponent), \($0.kind.lowercased())") }
                    }
                    .card()
                }
            }
            if !items.isEmpty {
                SelectionBar(
                    title: "\(formatSize(items.reduce(0) { $0 + $1.bytes })) selected",
                    detail: "\(items.count) \(items.count == 1 ? "item" : "items")",
                    onClear: { model.selected = [] }, onReview: { cleanup.review(items) }
                )
            }
        }
        .onAppear { model.loadIfNeeded() }
    }
    
    private func row(_ app: InstalledApp) -> some View {
        CardRow {
            TickBox(state: model.selected.contains(app.id) ? .on : .off, label: app.name) {
                model.toggle(app)
                if model.selected.contains(app.id) { open.insert(app.id) }
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            Button {
                if open.remove(app.id) == nil { open.insert(app.id) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).fontWeight(.medium)
                        Text("App \(formatSize(app.bytes)), related files \(formatSize(app.relatedBytes))")
                            .font(.callout).foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                    Text(formatSize(app.bytes + app.relatedBytes)).monospacedDigit()
                    Image(systemName: open.contains(app.id) ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(Palette.secondary).opacity(app.related.isEmpty ? 0 : 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
    
    private func fileRow(_ file: RelatedFile, title: String? = nil) -> some View {
        CardRow {
            TickBox(state: model.selected.contains(file.id) ? .on : .off, label: "\(file.kind), \(file.url.lastPathComponent)") { model.toggle(file.id) }
            VStack(alignment: .leading, spacing: 2) {
                let title = title ?? file.kind
                Text(file.holdsUserData ? "\(title). May hold documents and accounts." : title)
                Text(displayPath(file.url)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
            }
            .font(.callout)
            Spacer()
            Text(file.isReadable ? formatSize(file.bytes) : "Size unknown").monospacedDigit()
                .help(file.isReadable ? "" : "SpaceSweep needs Full Disk Access to measure this.")
        }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        }
    }
}
