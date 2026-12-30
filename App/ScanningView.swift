import SwiftUI

public struct ScanningView: View {
    @Bindable var model: AppModel
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var sparks: [ScanSpark] = []
    
    public var body: some View {
        VStack(spacing: 16) {
            ZStack {
                animation
                    .accessibilityHidden(true)
                
                Text(model.scannedFiles == 0 ? "Starting…" : formatSize(model.scannedBytes))
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 92)
                    .accessibilityLabel("Size found: \(formatSize(model.scannedBytes))")
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(minWidth: 300, maxWidth: 520, minHeight: 300, maxHeight: 520)
            
            HStack(spacing: 8) {
                if reduceMotion {
                    ProgressView().controlSize(.small)
                }
                Text("Scanning… \(model.scannedFiles) items found")
                    .font(.title3.monospacedDigit())
            }
            
            Text(model.currentPath)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 400)
            
            Button("Stop") {
                model.stopScan()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.currentPath) { _, path in
            guard !reduceMotion else { return }
            let now = Date()
            sparks.removeAll { now.timeIntervalSince($0.born) > ScanSpark.lifetime }
            sparks.append(ScanSpark(path: path, born: now))
        }
    }
    
    @ViewBuilder
    private var animation: some View {
        if reduceMotion {
            ScanBurst(date: nil, startDate: startDate, scannedFiles: model.scannedFiles, sparks: [])
        } else {
            // 30 frames a second is smooth enough and leaves the processor to the scan.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                ScanBurst(
                    date: timeline.date,
                    startDate: startDate,
                    scannedFiles: model.scannedFiles,
                    sparks: sparks
                )
            }
        }
    }
    
    func formatSize(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

/// A folder the scanner has just read, drawn as a spark that flies into the centre.
struct ScanSpark {
    static let lifetime: TimeInterval = 1.0
    
    let born: Date
    /// Radians. Nearby folders share an angle, so sparks stream in from one side
    /// while the scanner works through one part of the disk.
    let angle: Double
    let hueKey: Int
    
    init(path: String, born: Date) {
        self.born = born
        let area = path.split(separator: "/").prefix(4).joined(separator: "/")
        let areaHash = Self.hash(area)
        let spread = Double(Self.hash(path) % 1000) / 1000 - 0.5
        angle = Double(areaHash % 3600) / 3600 * 2 * .pi + spread * 0.5
        hueKey = Int(areaHash % 10)
    }
    
    /// FNV-1a. `Hasher` is seeded differently on each launch.
    private static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }
}

/// One frame of the scanning animation: a sunburst in the colours of the results chart
/// that grows with the number of files found, lit by a rotating radar beam.
/// The slices are decorative, because folder sizes are not known until the scan ends.
struct ScanBurst: View {
    /// `nil` draws a still image, for people who turned on Reduce Motion.
    let date: Date?
    let startDate: Date
    let scannedFiles: Int
    let sparks: [ScanSpark]
    
    private static let secondsPerTurn = 3.6
    private static let centerFraction = 0.27
    private static let slices = ScanSlice.makeAll()
    
    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let elapsed = date.map { max(0, $0.timeIntervalSince(startDate)) }
            let beam = elapsed.map { $0 / Self.secondsPerTurn * 2 * .pi - .pi / 2 }
            
            drawGuides(in: context, center: center, radius: radius)
            drawSlices(in: context, center: center, radius: radius, elapsed: elapsed, beam: beam)
            if let beam {
                drawBeam(in: context, center: center, radius: radius, angle: beam)
            }
            if let date {
                drawSparks(in: context, center: center, radius: radius, date: date)
            }
            drawCenter(in: context, center: center, radius: radius, elapsed: elapsed)
        }
    }
    
    private func drawGuides(in context: GraphicsContext, center: CGPoint, radius: Double) {
        for ring in 1...ScanSlice.ringCount {
            let path = circle(center, innerRadius(ofRing: ring, radius: radius))
            context.stroke(path, with: .color(.primary.opacity(0.07)), lineWidth: 1)
        }
    }
    
    private func drawSlices(
        in context: GraphicsContext, center: CGPoint, radius: Double, elapsed: Double?, beam: Double?
    ) {
        // Rises quickly at first, then keeps going until about 1.5 million items (a full disk).
        // The time limit makes the first slices unfold instead of popping in.
        let found = min(1, pow(Double(scannedFiles) / 1_500_000, 0.3))
        let growth = min(found, (elapsed ?? .infinity) / 2.5)
        
        for slice in Self.slices {
            let grown = min(1, max(0, (growth - slice.threshold) / 0.06))
            guard grown > 0 else { continue }
            
            let inner = innerRadius(ofRing: slice.ring, radius: radius)
            let outer = inner + (innerRadius(ofRing: slice.ring + 1, radius: radius) - inner) * grown
            var path = Path()
            path.addArc(
                center: center, radius: inner,
                startAngle: .radians(slice.start), endAngle: .radians(slice.end), clockwise: false)
            path.addArc(
                center: center, radius: outer,
                startAngle: .radians(slice.end), endAngle: .radians(slice.start), clockwise: true)
            path.closeSubpath()
            
            let glow = beam.map { Self.glow(at: (slice.start + slice.end) / 2, beam: $0) } ?? 0.6
            let color = Theme.color(for: slice.hueKey, ring: slice.ring, kind: 0)
            context.fill(path, with: .color(color.opacity(0.4 + 0.6 * glow)))
            context.stroke(path, with: .color(.black.opacity(0.35)), lineWidth: 0.5)
        }
    }
    
    /// 1 where the beam is, fading behind it, with a short ramp ahead so slices do not flash.
    private static func glow(at angle: Double, beam: Double) -> Double {
        let turn = 2 * Double.pi
        var behind = (beam - angle).truncatingRemainder(dividingBy: turn)
        if behind < 0 { behind += turn }
        let ramp = 0.35
        return max(exp(-behind * 1.1), (behind - (turn - ramp)) / ramp)
    }
    
    private func drawBeam(in context: GraphicsContext, center: CGPoint, radius: Double, angle: Double) {
        let trail = Gradient(stops: [
            .init(color: .white.opacity(0), location: 0),
            .init(color: .white.opacity(0), location: 0.8),
            .init(color: .white.opacity(0.25), location: 1),
        ])
        let rim = radius * 0.96
        context.fill(
            circle(center, rim),
            with: .conicGradient(trail, center: center, angle: .radians(angle)))
        
        var edge = Path()
        edge.move(to: point(center, radius * Self.centerFraction, angle))
        edge.addLine(to: point(center, rim, angle))
        context.stroke(edge, with: .color(.primary.opacity(0.55)), lineWidth: 1.5)
    }
    
    private func drawSparks(in context: GraphicsContext, center: CGPoint, radius: Double, date: Date) {
        let hole = radius * Self.centerFraction
        for spark in sparks {
            let age = date.timeIntervalSince(spark.born) / ScanSpark.lifetime
            guard age >= 0, age < 1 else { continue }
            
            // Accelerates towards the centre along a slight curve.
            func position(_ age: Double) -> CGPoint {
                point(center, radius * 0.96 - (radius * 0.96 - hole) * age * age, spark.angle + age * 0.5)
            }
            let color = Theme.color(for: spark.hueKey, ring: 5, kind: 0)
            let opacity = min(1, age * 6)
            var tail = Path()
            tail.move(to: position(max(0, age - 0.12)))
            tail.addLine(to: position(age))
            context.stroke(
                tail, with: .color(color.opacity(opacity * 0.8)),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            context.fill(circle(position(age), 6), with: .color(color.opacity(opacity * 0.3)))
            context.fill(circle(position(age), 2.5), with: .color(.white.opacity(opacity)))
        }
    }
    
    private func drawCenter(in context: GraphicsContext, center: CGPoint, radius: Double, elapsed: Double?) {
        let hole = radius * Self.centerFraction
        let breath = elapsed.map { (sin($0 * 3) + 1) / 2 } ?? 0
        context.fill(circle(center, hole + 3 + 4 * breath), with: .color(.primary.opacity(0.12)))
        context.fill(circle(center, hole), with: .color(Color(white: 0.38)))
    }
    
    private func innerRadius(ofRing ring: Int, radius: Double) -> Double {
        let ringWidth = (0.96 - Self.centerFraction) / Double(ScanSlice.ringCount)
        return radius * (Self.centerFraction + ringWidth * Double(ring - 1))
    }
    
    private func circle(_ center: CGPoint, _ radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
    
    private func point(_ center: CGPoint, _ radius: Double, _ angle: Double) -> CGPoint {
        CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    }
}

/// A slice of the decorative sunburst.
struct ScanSlice {
    static let ringCount = 5
    
    let ring: Int
    let start: Double
    let end: Double
    let hueKey: Int
    /// How far the scan must have grown, from 0 to 1, before the slice appears.
    let threshold: Double
    
    /// Builds the same irregular sunburst every time.
    static func makeAll() -> [ScanSlice] {
        var random = SeededRandom(state: 7)
        var slices: [ScanSlice] = []
        
        func split(ring: Int, start: Double, end: Double, parts: Int, hueKey: Int?) {
            let weights = (0..<parts).map { _ in random.next(in: 0.4...1.6) }
            let total = weights.reduce(0, +)
            var angle = start
            for (index, weight) in weights.enumerated() {
                let sliceEnd = angle + (end - start) * weight / total
                let hue = hueKey ?? index
                // Outer rings have gaps, like a real folder tree.
                if ring == 1 || random.next(in: 0...1) > 0.12 * Double(ring) {
                    let threshold = 0.16 * Double(ring - 1) + random.next(in: 0.02...0.16)
                    slices.append(ScanSlice(ring: ring, start: angle, end: sliceEnd, hueKey: hue, threshold: threshold))
                    if ring < ringCount {
                        let children = sliceEnd - angle > 0.25 ? 3 : (sliceEnd - angle > 0.1 ? 2 : 1)
                        split(ring: ring + 1, start: angle, end: sliceEnd, parts: children, hueKey: hue)
                    }
                }
                angle = sliceEnd
            }
        }
        
        split(ring: 1, start: -.pi / 2, end: 1.5 * .pi, parts: 7, hueKey: nil)
        return slices
    }
}

/// A small linear congruential generator, so the sunburst has the same shape each time.
private struct SeededRandom {
    var state: UInt64
    
    mutating func next(in range: ClosedRange<Double>) -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let unit = Double(state >> 33) / Double(UInt64(1) << 31)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}
