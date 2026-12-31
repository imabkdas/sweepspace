import AppKit
import ScannerCore
import SwiftUI

/// Formats sizes the way Finder does.
func formatSize(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

/// A size with a sign, such as "+6.1 GB".
func formatChange(_ bytes: Int64) -> String {
    (bytes < 0 ? "−" : "+") + formatSize(bytes.magnitude)
}

/// Shortens a path in the home folder to one that starts with "~".
func displayPath(_ url: URL) -> String {
    (url.path as NSString).abbreviatingWithTildeInPath
}

/// The colors of the app, for dark and light mode.
enum Palette {
    static let background = dynamic(dark: 0x17181B, light: 0xF6F7F9)
    static let sidebar = dynamic(dark: 0x1F2024, light: 0xE9ECF0)
    static let card = dynamic(dark: 0x212328, light: 0xFFFFFF)
    static let bar = dynamic(dark: 0x26282E, light: 0xFFFFFF)
    static let line = dynamic(dark: 0x34373F, light: 0xD9DDE3)
    static let track = dynamic(dark: 0x2B2E35, light: 0xE3E6EB)
    static let secondary = dynamic(dark: 0xADB1BB, light: 0x5A606C)
    static let accent = dynamic(dark: 0x6FD0EE, light: 0x0B7A9E)
    static let onAccent = dynamic(dark: 0x0B1A20, light: 0xFFFFFF)
    static let selected = dynamic(dark: 0x34404A, light: 0xCFE3EB)
    static let safe = dynamic(dark: 0x7FDCC0, light: 0x14735A)
    static let download = dynamic(dark: 0xF0C061, light: 0x8A5B00)
    static let decision = dynamic(dark: 0xF39A78, light: 0xB3441B)
    static let apps = dynamic(dark: 0xA99BF0, light: 0x6A58CC)
    static let system = dynamic(dark: 0x8B93A3, light: 0x7C8494)
    static let purgeable = dynamic(dark: 0x4D5460, light: 0xB4BAC5)
    
    // Bright colors for the gauges. Too light for text.
    static let neonCyan = dynamic(dark: 0x22D3EE, light: 0x06B6D4)
    static let neonViolet = dynamic(dark: 0xA47BFF, light: 0x7C4DFF)
    static let neonPink = dynamic(dark: 0xFF4D9D, light: 0xF72585)
    static let neonAmber = dynamic(dark: 0xFFB52E, light: 0xFF9F0A)
    // Darker in dark mode, so that white text on it stays readable.
    static let neonGreen = dynamic(dark: 0x00B56E, light: 0x12D67E)
    static let neonRed = dynamic(dark: 0xFF4B5C, light: 0xFF3347)
    
    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}

extension CleanupRisk {
    var title: String {
        switch self {
        case .safe: "Safe"
        case .download: "Needs a download"
        case .decision: "Your decision"
        }
    }
    
    var note: String {
        switch self {
        case .safe: "Made again automatically"
        case .download: "Comes back, but you need internet"
        case .decision: "Cannot be made again, or holds your data"
        }
    }
    
    var color: Color {
        switch self {
        case .safe: Palette.safe
        case .download: Palette.download
        case .decision: Palette.decision
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 18)
            .frame(minHeight: 34)
            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .primary
    @Environment(\.isEnabled) private var isEnabled
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .background(Palette.track, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(tint == .primary ? Palette.line : tint.opacity(0.6)))
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

extension View {
    /// The rounded panel that groups content.
    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.line))
    }
}

/// A row with a line above it, for use in cards.
struct CardRow<Content: View>: View {
    @ViewBuilder var content: Content
    
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 14) { content }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }
}

/// Title, subtitle and optional controls at the top of a screen, with scrolling content below.
struct Page<Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        if !subtitle.isEmpty { Text(subtitle).foregroundStyle(Palette.secondary) }
                    }
                    Spacer()
                    trailing
                }
                content
            }
            .padding(28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

extension Page where Trailing == EmptyView {
    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }, content: content)
    }
}

/// The bar at the bottom of every screen where files can be picked. Hidden while nothing is picked (F7.1).
struct SelectionBar: View {
    let title: String
    let detail: String
    let onClear: () -> Void
    let onReview: () -> Void
    
    var body: some View {
        HStack(spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).monospacedDigit().fixedSize()
            Text(detail).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.tail)
            Spacer()
            Button("Clear", action: onClear).buttonStyle(SecondaryButtonStyle())
            Button("Review", action: onReview).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Palette.bar)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}

/// A checkbox that can also show that only a part is ticked.
struct TickBox: View {
    enum State { case off, some, on }
    let state: State
    let label: String
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Image(systemName: state == .on ? "checkmark.square.fill" : (state == .some ? "minus.square.fill" : "square"))
                .font(.title3)
                .foregroundStyle(state == .off ? Palette.secondary : Palette.accent)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(state == .on ? "Ticked" : (state == .some ? "Partly ticked" : "Not ticked"))
    }
}

/// Shown while a screen has nothing to list.
struct EmptyNote: View {
    let title: String
    let text: String
    var isWorking = false
    
    var body: some View {
        VStack(spacing: 8) {
            if isWorking { ProgressView().controlSize(.small) }
            Text(title).font(.headline)
            Text(text).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .card()
    }
}
