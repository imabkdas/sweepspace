import ScannerCore
import SwiftUI

/// Everything that can be cleaned, sorted by what it costs to get it back (F12).
struct SmartCleanupView: View {
    @Bindable var model: CleanupModel
    
    private var chosen: [CleanupTarget] { model.targets.filter { model.selected.contains($0.id) } }
    
    var body: some View {
        VStack(spacing: 0) {
            Page(title: "Smart Cleanup", subtitle: "Only what is safe is ticked for you. Nothing is removed until you review it.") {
                CheckAgainButton(model: model)
            } content: {
                ForEach(model.records) { RecordCard(record: $0, model: model) }
                if model.targets.isEmpty {
                    CleanupEmptyNote(model: model)
                }
                ForEach(CleanupRisk.allCases, id: \.self) { risk in
                    let groups = CleanupGroup.allCases.filter { group in
                        group.risk == risk && model.targets.contains { $0.group == group }
                    }
                    if !groups.isEmpty { section(risk, groups) }
                }
            }
            if !chosen.isEmpty {
                SelectionBar(
                    title: "\(formatSize(chosen.reduce(0) { $0 + $1.bytes })) selected",
                    detail: "\(chosen.count) \(chosen.count == 1 ? "item" : "items")",
                    onClear: { model.selected = [] }, onReview: { model.review(chosen) }
                )
            }
        }
        .onAppear { model.inspectIfNeeded() }
    }
    
    private func section(_ risk: CleanupRisk, _ groups: [CleanupGroup]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(risk.color).frame(width: 9, height: 9)
                Text(risk.title).font(.headline)
                Text(risk.note).foregroundStyle(Palette.secondary)
                Spacer()
                Text(formatSize(model.bytes(of: risk))).fontWeight(.semibold).monospacedDigit()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            ForEach(groups) { GroupRow(group: $0, model: model) }
        }
        .card()
    }
}

private struct GroupRow: View {
    let group: CleanupGroup
    @Bindable var model: CleanupModel
    @State private var isOpen = false
    
    var body: some View {
        let targets = model.targets.filter { $0.group == group }
        let ids = targets.map(\.id)
        VStack(spacing: 0) {
            CardRow {
                TickBox(state: model.tickState(ids), label: group.title) { model.toggle(ids) }
                Button { isOpen.toggle() } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title).fontWeight(.medium)
                            Text(group.detail).font(.callout).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Text(formatSize(targets.reduce(0) { $0 + $1.bytes })).monospacedDigit()
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(Palette.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isOpen ? "Hides the items" : "Shows the items")
            }
            if isOpen {
                ForEach(targets) { TargetRow(target: $0, model: model, showsRisk: false).padding(.leading, 30) }
            }
        }
    }
}

/// One thing that can be cleaned.
struct TargetRow: View {
    let target: CleanupTarget
    @Bindable var model: CleanupModel
    let showsRisk: Bool
    
    var body: some View {
        CardRow {
            TickBox(state: model.tickState([target.id]), label: target.name) { model.toggle([target.id]) }
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).fontWeight(.medium)
                (showsRisk ? Text(target.risk.title + ". ").foregroundStyle(target.risk.color) : Text(""))
                    + Text(target.detail).foregroundStyle(Palette.secondary)
            }
            .font(.callout)
            Spacer()
            Text(formatSize(target.bytes)).monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture { model.toggle([target.id]) }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(target.urls) }
        }
        .help(target.urls.prefix(12).map(displayPath).joined(separator: "\n"))
    }
}

struct CheckAgainButton: View {
    let model: CleanupModel
    
    var body: some View {
        HStack(spacing: 10) {
            if model.isInspecting { ProgressView().controlSize(.small) }
            Button("Check again") { model.inspect() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isInspecting)
        }
    }
}

struct CleanupEmptyNote: View {
    let model: CleanupModel
    
    var body: some View {
        if model.isInspecting || !model.hasInspected {
            EmptyNote(title: "Looking for files…", text: "This can take a minute the first time.", isWorking: true)
        } else {
            EmptyNote(title: "Nothing to clean", text: "SpaceSweep found no build files, caches or old installers.")
        }
    }
}

/// Files of developer tools, by tool or by project (F13).
struct DeveloperView: View {
    @Bindable var model: CleanupModel
    @State private var byProject = false
    
    private var targets: [CleanupTarget] { model.targets.filter { $0.toolkit != nil } }
    private var chosen: [CleanupTarget] { targets.filter { model.selected.contains($0.id) } }
    
    /// Tools with their files, largest first.
    private var toolkits: [(name: String, targets: [CleanupTarget], bytes: UInt64)] {
        Dictionary(grouping: targets) { $0.toolkit ?? "" }
            .map { (name: $0.key, targets: $0.value, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.bytes > $1.bytes }
    }
    
    var body: some View {
        let toolkits = toolkits
        VStack(spacing: 0) {
            Page(title: "Developer files", subtitle: "\(formatSize(targets.reduce(0) { $0 + $1.bytes })) in \(toolkits.count) \(toolkits.count == 1 ? "toolkit" : "toolkits")") {
                Picker("View", selection: $byProject) {
                    Text("By tool").tag(false)
                    Text("By project").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                CheckAgainButton(model: model)
            } content: {
                if byProject {
                    projects
                } else if targets.isEmpty {
                    CleanupEmptyNote(model: model)
                } else {
                    HStack(alignment: .top, spacing: 18) {
                        column(toolkits, 0)
                        column(toolkits, 1)
                    }
                    if model.dockerBytes > 0 {
                        Text("Docker uses \(formatSize(model.dockerBytes)). SpaceSweep does not clean it, because volumes can hold your data. Run docker system prune instead.")
                            .foregroundStyle(Palette.secondary)
                    }
                }
            }
            if !chosen.isEmpty && !byProject {
                SelectionBar(
                    title: "\(formatSize(chosen.reduce(0) { $0 + $1.bytes })) selected",
                    detail: "\(chosen.count) \(chosen.count == 1 ? "item" : "items")",
                    onClear: { model.selected.subtract(chosen.map(\.id)) }, onReview: { model.review(chosen) }
                )
            }
        }
        .onAppear { model.inspectIfNeeded() }
    }
    
    private func column(_ toolkits: [(name: String, targets: [CleanupTarget], bytes: UInt64)], _ index: Int) -> some View {
        VStack(spacing: 18) {
            ForEach(Array(toolkits.enumerated()).filter { $0.offset % 2 == index }, id: \.element.name) { _, toolkit in
                VStack(spacing: 0) {
                    HStack {
                        Text(toolkit.name).font(.headline)
                        Spacer()
                        Text(formatSize(toolkit.bytes)).fontWeight(.semibold).monospacedDigit()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    ForEach(toolkit.targets) { TargetRow(target: $0, model: model, showsRisk: true) }
                }
                .card()
            }
        }
        .frame(maxWidth: .infinity)
    }
    
    @ViewBuilder
    private var projects: some View {
        if model.projects.isEmpty {
            EmptyNote(
                title: model.isInspecting ? "Looking for projects…" : "No projects found",
                text: "Flutter, Node.js, Godot and Python projects in your home folder show here.", isWorking: model.isInspecting
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("Only build output and downloaded packages are counted. Your source code is never listed.")
                    .foregroundStyle(Palette.secondary)
                    .padding(18)
                ForEach(model.projects) { project in
                    CardRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(project.name).fontWeight(.medium)
                            Text("\(project.kind.toolkit), \(displayPath(project.artifact))")
                                .font(.callout).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(project.isActive
                             ? "In use. Skipped."
                             : "Last changed \(project.lastChange.formatted(.relative(presentation: .named)))")
                            .font(.callout)
                            .foregroundStyle(project.isActive ? Palette.accent : Palette.secondary)
                        Text(formatSize(project.bytes)).monospacedDigit().frame(minWidth: 72, alignment: .trailing)
                    }
                    .help(displayPath(project.folder))
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                        Button("Never clean this project") { model.exclude(project.folder) }
                    }
                }
            }
            .card()
        }
    }
}
