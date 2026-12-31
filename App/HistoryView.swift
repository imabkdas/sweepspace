import Charts
import ScannerCore
import SwiftUI

/// What changed, and why space is disappearing (F14).
struct HistoryView: View {
    let model: HistoryModel
    let app: AppModel
    @State private var days = 7.0
    @AppStorage("lowSpaceGB") private var lowSpaceGB = 15
    
    var body: some View {
        let samples = model.history.samples(lastDays: days)
        Page(title: "Storage History", subtitle: "Folder names and sizes are saved on this Mac only") {
            Picker("Period", selection: $days) {
                Text("7 days").tag(7.0)
                Text("30 days").tag(30.0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } content: {
            if samples.count > 1, let first = samples.first, let last = samples.last {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(headline(first, last)).font(.title.weight(.semibold)).monospacedDigit()
                        if let left = StorageHistory.daysUntilFull(samples) {
                            Text("At this pace the disk is full in about \(left) \(left == 1 ? "day" : "days")")
                                .foregroundStyle(Palette.secondary)
                        }
                    }
                    chart(samples)
                }
                .padding(20)
                .card()
            } else {
                EmptyNote(title: "The history starts now", text: "SpaceSweep notes the free space every hour while it is open. Come back later to see a trend.")
            }
            changes
        }
    }
    
    private func headline(_ first: SpaceSample, _ last: SpaceSample) -> String {
        last.free < first.free
            ? "\(formatSize(first.free - last.free)) less free space"
            : "\(formatSize(last.free - first.free)) more free space"
    }
    
    private func chart(_ samples: [SpaceSample]) -> some View {
        Chart {
            ForEach(samples, id: \.date) { sample in
                LineMark(x: .value("Date", sample.date), y: .value("Free", Double(sample.free) / 1e9))
                    .foregroundStyle(Palette.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            RuleMark(y: .value("Alert", Double(lowSpaceGB)))
                .foregroundStyle(Palette.decision)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 5]))
                .annotation(position: .top, alignment: .leading) {
                    Text("Alert below \(lowSpaceGB) GB").font(.caption).foregroundStyle(Palette.decision)
                }
        }
        .chartYScale(domain: .automatic(includesZero: true))
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel { if let gb = value.as(Double.self) { Text("\(Int(gb)) GB") } }
            }
        }
        .frame(height: 230)
        .accessibilityLabel("Free space over the last \(Int(days)) days")
    }
    
    @ViewBuilder
    private var changes: some View {
        if let comparison = model.history.comparison(lastDays: days) {
            let largest = Double(comparison.changes.first?.bytes.magnitude ?? 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("What changed").font(.headline)
                    Spacer()
                    Text("Between scans on \(comparison.from.formatted(date: .abbreviated, time: .omitted)) and \(comparison.to.formatted(date: .abbreviated, time: .omitted))")
                        .foregroundStyle(Palette.secondary)
                }
                .padding(18)
                if comparison.changes.isEmpty {
                    CardRow { Text("No folder changed by more than 100 MB.").foregroundStyle(Palette.secondary) }
                }
                ForEach(comparison.changes.prefix(10)) { change in
                    CardRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(KnownFolder.name(for: change.path) ?? URL(fileURLWithPath: change.path).lastPathComponent)
                                .fontWeight(.medium)
                            Text(displayPath(URL(fileURLWithPath: change.path)))
                                .font(.callout).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Palette.track)
                                Capsule().fill(change.bytes > 0 ? Palette.accent : Palette.safe)
                                    .frame(width: max(4, geometry.size.width * Double(change.bytes.magnitude) / largest))
                            }
                        }
                        .frame(width: 180, height: 8)
                        .accessibilityHidden(true)
                        Text(formatChange(change.bytes)).fontWeight(.semibold).monospacedDigit().frame(width: 90, alignment: .trailing)
                        if KnownFolder.isDeveloper(change.path) {
                            Button("Clean") { app.screen = .developer }.buttonStyle(.link).frame(width: 46)
                        } else {
                            Button("Show") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: change.path)])
                            }
                            .buttonStyle(.link)
                            .frame(width: 46)
                        }
                    }
                }
            }
            .card()
        } else {
            VStack(spacing: 14) {
                EmptyNote(
                    title: "Which folders grew?",
                    text: model.history.snapshots.isEmpty
                        ? "Scan Macintosh HD once to set the starting point. The next scan shows what changed."
                        : "The starting point is saved. Scan Macintosh HD again on another day to see what changed."
                )
                Button("Scan Macintosh HD") { app.scanStartupDisk() }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }
}
