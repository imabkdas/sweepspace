import ScannerCore
import SwiftUI

@MainActor
@Observable
final class DuplicatesModel {
    private(set) var groups: [DuplicateGroup] = []
    private(set) var progress: (checked: Int, total: Int)?
    private(set) var isSearching = false
    private(set) var hasSearched = false
    /// Paths of the copies to remove. Never holds all copies of a group (F16.2).
    private(set) var selected: Set<String> = []
    private var search: Task<Void, Never>?
    
    func start() {
        search?.cancel()
        isSearching = true
        progress = nil
        groups = []
        selected = []
        search = Task {
            for await event in DuplicateFinder().find(in: [FileManager.default.homeDirectoryForCurrentUser]) {
                if Task.isCancelled { return }
                switch event {
                case .progress(let checked, let total): progress = (checked, total)
                case .done(let found):
                    groups = found
                    hasSearched = true
                }
            }
            if !Task.isCancelled { isSearching = false }
        }
    }
    
    func stop() {
        search?.cancel()
        isSearching = false
    }
    
    func canSelect(_ url: URL, in group: DuplicateGroup) -> Bool {
        selected.contains(url.path) || group.files.filter { !selected.contains($0.path) }.count > 1
    }
    
    func toggle(_ url: URL, in group: DuplicateGroup) {
        guard canSelect(url, in: group) else { return }
        if selected.remove(url.path) == nil { selected.insert(url.path) }
    }
    
    func selectExtraCopies() {
        selected = Set(groups.flatMap { $0.files.dropFirst().map(\.path) })
    }
    
    func clear() { selected = [] }
    
    var reviewItems: [ReviewItem] {
        groups.flatMap { group -> [ReviewItem] in
            guard let kept = group.files.first(where: { !selected.contains($0.path) }) else { return [] }
            return group.files.filter { selected.contains($0.path) }.map { url in
                ReviewItem(
                    id: url.path, name: url.lastPathComponent, path: displayPath(url), after: "The copy at \(displayPath(kept)) stays.",
                    bytes: group.bytes, urls: [url], keptCopy: kept
                )
            }
        }
    }
    
    func removed(_ paths: Set<String>) {
        groups = groups.compactMap { group in
            let files = group.files.filter { !paths.contains($0.path) }
            return files.count > 1 ? DuplicateGroup(files: files, bytes: group.bytes) : nil
        }
        selected.subtract(paths)
    }
}

/// Identical files, wherever they are and whatever they are called (F16).
struct DuplicatesView: View {
    @Bindable var model: DuplicatesModel
    let cleanup: CleanupModel
    
    var body: some View {
        let items = model.reviewItems
        VStack(spacing: 0) {
            Page(title: "Duplicates", subtitle: "Files with exactly the same contents, even if the names differ. One copy is always kept.") {
                if model.isSearching {
                    Button("Stop") { model.stop() }.buttonStyle(SecondaryButtonStyle())
                } else if model.hasSearched {
                    Button("Search again") { model.start() }.buttonStyle(SecondaryButtonStyle())
                    if !model.groups.isEmpty {
                        Button("Select extra copies") { model.selectExtraCopies() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            } content: {
                if model.isSearching {
                    EmptyNote(
                        title: "Comparing files…",
                        text: model.progress.map { "\($0.checked) of \($0.total) files with the same size checked" } ?? "Listing the files in your home folder",
                        isWorking: true
                    )
                } else if !model.hasSearched {
                    VStack(spacing: 14) {
                        EmptyNote(title: "Find identical files", text: "SpaceSweep compares files larger than 1 MB in your home folder. It reads them completely, so this can take several minutes.")
                        Button("Start search") { model.start() }.buttonStyle(PrimaryButtonStyle())
                    }
                } else if model.groups.isEmpty {
                    EmptyNote(title: "No duplicates left", text: "Every file larger than 1 MB is the only one of its kind.")
                } else {
                    LazyVStack(spacing: 18) { ForEach(model.groups) { card($0) } }
                }
                Text("Copies that already share space on disk are left out, because deleting them frees nothing.")
                    .foregroundStyle(Palette.secondary)
            }
            if !items.isEmpty {
                SelectionBar(
                    title: "\(formatSize(items.reduce(0) { $0 + $1.bytes })) selected",
                    detail: "\(items.count) \(items.count == 1 ? "copy" : "copies")",
                    onClear: { model.clear() }, onReview: { cleanup.review(items) }
                )
            }
        }
    }
    
    private func card(_ group: DuplicateGroup) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(group.files.first?.lastPathComponent ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("Can save \(formatSize(group.savedBytes))").monospacedDigit()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            ForEach(group.files, id: \.path) { url in
                let isSelected = model.selected.contains(url.path)
                CardRow {
                    TickBox(state: isSelected ? .on : .off, label: displayPath(url)) { model.toggle(url, in: group) }
                        .disabled(!model.canSelect(url, in: group))
                    Text(displayPath(url)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(isSelected ? "Remove" : "Keep").font(.callout).foregroundStyle(isSelected ? Palette.decision : Palette.safe)
                }
                .contextMenu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
        .card()
    }
}
