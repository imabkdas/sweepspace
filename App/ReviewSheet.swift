import ScannerCore
import SwiftUI

/// The one step that every cleanup goes through (F11.1).
struct ReviewSheet: View {
    @Bindable var model: CleanupModel
    @State private var confirmsDeletion = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.stage {
            case .review: review
            case .working:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Moving files to the Trash…")
                }
                .frame(maxWidth: .infinity)
                .padding(60)
            case .done(let record, let deletedBytes, let problems):
                done(record, deletedBytes, problems)
            case .deleting: deleting
            case .deleted(let bytes): deleted(bytes)
            }
        }
        .frame(width: 580)
        .background(Palette.bar)
        .overlay(alignment: .topTrailing) {
            if !isBusy { closeButton }
        }
        .interactiveDismissDisabled(isBusy)
    }
    
    private var isBusy: Bool { model.stage == .working || model.stage == .deleting }
    
    private var closeButton: some View {
        Button { model.isReviewing = false } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.secondary)
                .frame(width: 28, height: 28)
                .background(Palette.track, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close")
        .help("Close")
        .padding(12)
    }
    
    private var deleting: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().stroke(Palette.track, lineWidth: 10)
                Circle()
                    .trim(from: 0, to: max(0.02, model.deletionFraction))
                    .stroke(
                        LinearGradient(colors: [Palette.neonCyan, Palette.neonViolet], startPoint: .bottomLeading, endPoint: .topTrailing),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.15), value: model.deletionFraction)
                Text("\(Int((model.deletionFraction * 100).rounded()))%")
                    .font(.title.weight(.semibold)).monospacedDigit()
            }
            .frame(width: 120, height: 120)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Deleting")
            .accessibilityValue("\(Int((model.deletionFraction * 100).rounded())) percent")
            Text(model.isStoppingDeletion ? "Stopping…" : "Deleting files…").font(.title2.weight(.semibold))
            Text("Cancel stops the deletion. Files that are already deleted cannot be brought back.")
                .font(.callout).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            Button("Cancel") { model.stopDeleting() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isStoppingDeletion)
        }
        .frame(maxWidth: .infinity)
        .padding(36)
    }
    
    private func deleted(_ bytes: UInt64) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Palette.safe).accessibilityHidden(true)
            Text("\(formatSize(bytes)) deleted").font(.title2.weight(.semibold))
            Button("Done") { model.isReviewing = false }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
        .padding(36)
    }
    
    private var trashBytes: UInt64 { model.trashItems.reduce(0) { $0 + $1.bytes } }
    
    @ViewBuilder
    private var review: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.trashItems.isEmpty ? "Delete simulators?" : "Move \(formatSize(trashBytes)) to the Trash?")
                .font(.title2.weight(.semibold))
            if !model.trashItems.isEmpty {
                Text("You can put everything back until you empty the Trash.").foregroundStyle(Palette.secondary)
            }
        }
        .padding(24)
        .padding(.trailing, 28)
        
        ScrollView {
            VStack(spacing: 0) {
                ForEach(model.trashItems) { row($0) }
                ForEach(model.simulatorItems) { row($0) }
            }
        }
        .frame(maxHeight: 320)
        .fixedSize(horizontal: false, vertical: true)
        
        if !model.simulatorItems.isEmpty {
            notice {
                Toggle("Delete the simulators for good. They skip the Trash and cannot be put back.", isOn: $model.allowsPermanent)
            }
        }
        if !model.openApps.isEmpty {
            notice {
                Text("\(model.openApps.formatted(.list(type: .and))) \(model.openApps.count == 1 ? "is" : "are") open. Quit first, or those files will be skipped.")
            }
        }
        
        HStack {
            Spacer()
            Button("Cancel") { model.isReviewing = false }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(model.trashItems.isEmpty ? "Delete" : "Move to Trash") { Task { await model.confirm() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.trashItems.isEmpty && !model.allowsPermanent)
        }
        .padding(20)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
    
    private func row(_ item: ReviewItem) -> some View {
        CardRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).fontWeight(.medium)
                Text(item.path).font(.caption.monospaced()).foregroundStyle(Palette.secondary)
                    .lineLimit(2).truncationMode(.middle).help(item.urls.map(displayPath).joined(separator: "\n"))
                Text(item.after).font(.callout)
            }
            Spacer()
            Text(formatSize(item.bytes)).monospacedDigit()
        }
        .padding(.horizontal, 6)
    }
    
    private func notice<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.callout)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.download.opacity(0.16))
    }
    
    private func done(_ record: CleanupRecord?, _ deletedBytes: UInt64, _ problems: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let record {
                Text("\(formatSize(record.bytes)) is in the Trash").font(.title2.weight(.semibold))
                Text("It still takes up space until it is deleted. Keep it for a few days while you check that everything works, or free the space now.")
                Text("If Time Machine is on, macOS can hold on to deleted files for about a day before the space shows as free.")
            } else if deletedBytes == 0 {
                Text("Nothing was removed").font(.title2.weight(.semibold))
            }
            if deletedBytes > 0 {
                Text("\(formatSize(deletedBytes)) of simulators deleted").font(record == nil ? .title2.weight(.semibold) : .body)
            }
            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(problems.prefix(6), id: \.self) { Text($0) }
                    if problems.count > 6 { Text("And \(problems.count - 6) more.") }
                }
                .font(.callout)
                .foregroundStyle(Palette.download)
            }
            
            VStack(spacing: 10) {
                Button { model.isReviewing = false } label: {
                    Text(record == nil ? "Done" : "Keep them in the Trash for now").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                if let record {
                    Button { Task { await model.putBack(record) } } label: {
                        Text("Put everything back").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button { confirmsDeletion = true } label: {
                        Text("Delete these files for good…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: Palette.decision))
                    .deletionAlert(isPresented: $confirmsDeletion, record: record, model: model)
                }
            }
            .padding(.top, 4)
        }
        .foregroundStyle(.primary)
        .padding(26)
        .padding(.top, 8)
    }
}

extension View {
    /// Asks once more before files that are in the Trash are deleted (F11.3).
    func deletionAlert(isPresented: Binding<Bool>, record: CleanupRecord, model: CleanupModel) -> some View {
        alert("Delete \(formatSize(record.bytes)) for good?", isPresented: isPresented) {
            Button("Delete for Good", role: .destructive) { Task { await model.deleteForGood(record) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes only the files that SpaceSweep moved to the Trash in this cleanup. It cannot be undone.")
        }
    }
}

/// Offers to undo or finish an earlier cleanup.
struct RecordCard: View {
    let record: CleanupRecord
    let model: CleanupModel
    @State private var confirmsDeletion = false
    
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(formatSize(record.bytes)) in the Trash").fontWeight(.medium)
                Text("Cleaned \(record.date.formatted(.relative(presentation: .named)))")
                    .font(.callout).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Button("Put back") { Task { await model.putBack(record) } }.buttonStyle(SecondaryButtonStyle())
            Button("Delete for good…") { confirmsDeletion = true }
                .buttonStyle(SecondaryButtonStyle(tint: Palette.decision))
                .deletionAlert(isPresented: $confirmsDeletion, record: record, model: model)
        }
        .padding(18)
        .card()
    }
}
