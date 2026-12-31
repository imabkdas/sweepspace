import ScannerCore
import SwiftUI

/// The first screen: free space, what can go, and what changed.
struct DashboardView: View {
    @Bindable var app: AppModel
    
    private var cleanup: CleanupModel { app.cleanup }
    private var history: HistoryModel { app.history }
    private var developer: [CleanupTarget] { cleanup.targets.filter { $0.toolkit != nil } }
    
    var body: some View {
        Page(title: "Macintosh HD", subtitle: lastScan) {
            Button(history.history.snapshots.isEmpty ? "Scan" : "Scan again") { app.scanStartupDisk() }
                .buttonStyle(SecondaryButtonStyle())
        } content: {
            if !app.hasFDA { AccessNote() }
            if let volume = history.volume { space(volume) }
            HStack(alignment: .top, spacing: 18) {
                safeCard
                historyCard
                developerCard
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            app.updateAccess()
            cleanup.inspectOnLaunch()
        }
    }
    
    private var notChecked: String { cleanup.isInspecting ? "Checking…" : "Not checked yet" }
    
    private var lastScan: String {
        guard let date = history.history.snapshots.last?.date else { return "Not scanned yet" }
        return "Last scanned \(date.formatted(.relative(presentation: .named)))"
    }
    
    private func space(_ volume: VolumeInfo) -> some View {
        let shares = StorageShare.shares(
            volume: volume, folders: history.history.snapshots.last?.folders, developerBytes: developer.reduce(0) { $0 + $1.bytes }
        )
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(formatSize(volume.free)) free").font(.system(size: 40, weight: .semibold)).monospacedDigit()
                Text("of \(formatSize(volume.capacity))").foregroundStyle(Palette.secondary)
            }
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(shares) { share in
                        Rectangle().fill(share.color)
                            .frame(width: max(2, (geometry.size.width - Double(shares.count - 1) * 2) * Double(share.bytes) / Double(volume.capacity)))
                    }
                }
            }
            .frame(height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(shares) { share in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3).fill(share.color)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Palette.secondary.opacity(0.5)))
                            .frame(width: 10, height: 10)
                        Text(share.name)
                        Text(formatSize(share.bytes)).foregroundStyle(Palette.secondary).monospacedDigit()
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(22)
        .card()
    }
    
    private var safeCard: some View {
        DashboardCard(title: "Safe to clean now", value: cleanup.hasInspected ? formatSize(cleanup.bytes(of: .safe)) : notChecked, tint: Palette.safe) {
            Text("Build files and app caches that your Mac makes again by itself.")
                .foregroundStyle(Palette.secondary)
            let rest = cleanup.bytes(of: .download) + cleanup.bytes(of: .decision)
            if rest > 0 { Text("Another \(formatSize(rest)) needs your review.").foregroundStyle(Palette.secondary) }
        } button: {
            Button { app.screen = .smartCleanup } label: { Text("Review cleanup").frame(maxWidth: .infinity) }
                .buttonStyle(PrimaryButtonStyle())
        }
    }
    
    private var historyCard: some View {
        let samples = history.history.samples(lastDays: 7)
        let change = samples.count > 1 ? Int64(samples[samples.count - 1].free) - Int64(samples[0].free) : 0
        return DashboardCard(
            title: "Where your space went",
            value: samples.count > 1 ? "\(formatSize(change.magnitude)) \(change < 0 ? "less" : "more")" : "No history yet"
        ) {
            Text("Free space in the last 7 days").foregroundStyle(Palette.secondary)
            ForEach((history.history.comparison(lastDays: 7)?.changes ?? []).prefix(3)) { change in
                DashboardLine(
                    name: KnownFolder.name(for: change.path) ?? URL(fileURLWithPath: change.path).lastPathComponent,
                    value: formatChange(change.bytes)
                )
            }
        } button: {
            Button { app.screen = .history } label: { Text("Open history").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryButtonStyle())
        }
    }
    
    private var developerCard: some View {
        let toolkits = Dictionary(grouping: developer) { $0.toolkit ?? "" }
            .map { (name: $0.key, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.bytes > $1.bytes }
        return DashboardCard(
            title: "Developer files", value: cleanup.hasInspected ? formatSize(developer.reduce(0) { $0 + $1.bytes }) : notChecked
        ) {
            Text("That can be cleaned").foregroundStyle(Palette.secondary)
            ForEach(toolkits.prefix(3), id: \.name) { DashboardLine(name: $0.name, value: formatSize($0.bytes)) }
        } button: {
            Button { app.screen = .developer } label: { Text("Open developer files").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryButtonStyle())
        }
    }
}

private struct DashboardLine: View {
    let name: String
    let value: String
    
    var body: some View {
        VStack(spacing: 8) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                Text(value).fontWeight(.semibold).monospacedDigit()
            }
        }
    }
}

struct DashboardCard<Content: View, Action: View>: View {
    let title: String
    let value: String
    var tint: Color = .primary
    @ViewBuilder var content: Content
    @ViewBuilder var button: Action
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text(value).font(.system(size: 30, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            content
            Spacer(minLength: 6)
            button
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }
}

/// Explains Full Disk Access while it is missing (F8).
struct AccessNote: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock").font(.title2).foregroundStyle(Palette.download).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Some folders are hidden from SpaceSweep").fontWeight(.medium)
                Text("Turn on Full Disk Access to see everything, including the Trash. Then open SpaceSweep again.")
                    .font(.callout).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Button("Open System Settings") { Permissions.openFDASettings() }.buttonStyle(SecondaryButtonStyle())
        }
        .padding(16)
        .card()
    }
}
