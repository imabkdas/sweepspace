import AppKit
import SwiftUI

// Written out instead of `@Entry`, which needs Xcode. The Command Line Tools can then build the app too.
private struct GaugesKeepMovingKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the gauges keep moving between two readings. Off to save power.
    var gaugesKeepMoving: Bool {
        get { self[GaugesKeepMovingKey.self] }
        set { self[GaugesKeepMovingKey.self] = newValue }
    }
}

/// How much a gauge may move now.
enum GaugeMotion {
    case still
    /// Glides to each new reading, and then rests.
    case gliding
    case endless
}

/// Lets the gauges move only while the window is in front and the user has not asked for less motion (F17.5).
private struct Moving<Gauge: View>: View {
    @ViewBuilder let gauge: (GaugeMotion) -> Gauge
    @Environment(\.gaugesKeepMoving) private var keepsMoving
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    
    var body: some View {
        gauge(reduceMotion || activeState == .inactive ? .still : (keepsMoving ? .endless : .gliding))
            .accessibilityHidden(true)
    }
}

private struct GaugeLabel: View {
    let share: Double
    var isCharging = false
    
    var body: some View {
        let percent = Int((share * 100).rounded())
        // The image must be in the text itself: inside a nested string it becomes a description of its type.
        (isCharging ? Text("\(Image(systemName: "bolt.fill")) \(percent)%") : Text("\(percent)%"))
            .font(.system(size: 26, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
    }
}

/// A ring that fills with the memory in use, with a light that runs along it.
struct MemoryGauge: View {
    let used: Double
    /// From the top of the ring to the bottom.
    let colors: [Color]
    
    var body: some View {
        Moving { motion in
            GaugeLayers<MemoryGaugeView>(motion: motion) {
                $0.used = used
                $0.colors = colors
            }
            .overlay { GaugeLabel(share: used) }
        }
    }
}

/// One column of lights for each core.
struct ProcessorGauge: View {
    let cores: [Double]
    
    var body: some View {
        Moving { motion in
            GaugeLayers<ProcessorGaugeView>(motion: motion) { $0.cores = cores }
        }
    }
}

/// A battery filled with a moving liquid. Sparks run through it while it charges.
struct BatteryGauge: View {
    let charge: Double
    let isCharging: Bool
    
    var body: some View {
        Moving { motion in
            GaugeLayers<BatteryGaugeView>(motion: motion) {
                $0.charge = charge
                $0.isCharging = isCharging
            }
            // The cap on the right shifts the middle of the battery a little to the left.
            .overlay { GaugeLabel(share: charge, isCharging: isCharging).padding(.trailing, BatteryGaugeView.capWidth) }
        }
    }
}

private struct GaugeLayers<Content: GaugeView>: NSViewRepresentable {
    let motion: GaugeMotion
    let set: (Content) -> Void
    
    func makeNSView(context: Context) -> Content { Content(frame: .zero) }
    
    func updateNSView(_ view: Content, context: Context) {
        set(view)
        view.motion = motion
        view.show(gliding: true)
    }
}

/// Draws with Core Animation. macOS then moves the layers itself, so that SpaceSweep does not work for every frame.
class GaugeView: NSView {
    var motion = GaugeMotion.still {
        didSet { if motion != oldValue { restartMotion() } }
    }
    
    required override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        build()
    }
    
    required init?(coder: NSCoder) { nil }
    
    /// Adds the layers, once.
    func build() {}
    /// Places the layers for the current size and colors.
    func arrange() {}
    /// Shows the current figures.
    func showFigures() {}
    /// Starts the endless animations.
    func addMotion() {}
    /// Removes the endless animations, and hides what only makes sense while it moves.
    func removeMotion() {}
    
    final func show(gliding: Bool) {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!gliding || motion == .still)
        CATransaction.setAnimationDuration(1.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        effectiveAppearance.performAsCurrentDrawingAppearance { showFigures() }
        CATransaction.commit()
    }
    
    override func layout() {
        super.layout()
        rearrange()
    }
    
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rearrange()
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rearrange()
    }
    
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rearrange()
    }
    
    private func rearrange() {
        guard let layer, bounds.width > 0 else { return }
        withoutActions {
            effectiveAppearance.performAsCurrentDrawingAppearance { arrange() }
            Self.setScale(window?.backingScaleFactor ?? 2, of: layer)
        }
        show(gliding: false)
        restartMotion()
    }
    
    private func restartMotion() {
        withoutActions {
            removeMotion()
            if motion == .endless && window != nil && bounds.width > 0 { addMotion() }
        }
    }
    
    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
    
    private static func setScale(_ scale: CGFloat, of layer: CALayer) {
        layer.contentsScale = scale
        layer.sublayers?.forEach { setScale(scale, of: $0) }
        if let mask = layer.mask { setScale(scale, of: mask) }
    }
    
    /// An animation that repeats until it is removed.
    static func endless(_ key: String, from: Any, to: Any, seconds: Double, offset: Double = 0) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = seconds
        animation.timeOffset = offset
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}

/// The color for the appearance that is being drawn.
private func cg(_ color: Color, _ opacity: CGFloat = 1) -> CGColor {
    NSColor(color).withAlphaComponent(opacity).cgColor
}

final class MemoryGaugeView: GaugeView {
    var used = 0.0
    var colors = [Palette.neonCyan, Palette.neonViolet]
    private let scale = CAShapeLayer(), marks = CAShapeLayer(), track = CAShapeLayer(), ring = CAShapeLayer()
    private let shine = CAGradientLayer(), shineMask = CAShapeLayer()
    private let light = CALayer(), beam = CALayer(), beamMask = CAShapeLayer()
    
    override func build() {
        for shape in [scale, marks, track, ring, shineMask, beamMask] { shape.fillColor = nil }
        for shape in [track, ring, shineMask, beamMask] {
            shape.lineWidth = 9
            shape.lineCap = .round
        }
        scale.lineWidth = 3
        marks.lineWidth = 6
        ring.shadowRadius = 5
        ring.shadowOpacity = 0.7
        ring.shadowOffset = .zero
        beamMask.strokeColor = .black
        // The ring below gives the glow, and this one the colors.
        shineMask.strokeColor = .black
        shine.mask = shineMask
        shine.startPoint = CGPoint(x: 0.2, y: 1)
        shine.endPoint = CGPoint(x: 0.8, y: 0)
        light.mask = beamMask
        light.addSublayer(beam)
        for step in 0..<10 {
            let part = CAShapeLayer()
            part.fillColor = nil
            part.lineWidth = 4
            part.lineCap = .round
            part.strokeColor = CGColor(gray: 1, alpha: 0.75 * (1 - Double(step) / 10))
            beam.addSublayer(part)
        }
        for item in [scale, marks, track, ring, shine, light] { layer?.addSublayer(item) }
    }
    
    override func arrange() {
        let side = min(bounds.width, bounds.height)
        let square = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let center = CGPoint(x: side / 2, y: side / 2)
        let radius = side / 2 - 16
        for item in [scale, marks, track, ring, shine, shineMask, light, beam, beamMask] { item.bounds = CGRect(origin: .zero, size: square.size) }
        for item in [scale, marks, track, ring, shine, light] { item.position = CGPoint(x: square.midX, y: square.midY) }
        for item in [beam, beamMask, shineMask] { item.position = center }
        
        let circle = Self.arc(center, radius, 0, 1)
        for item in [track, ring, shineMask, beamMask] { item.path = circle }
        for (item, count) in [(scale, 60), (marks, 12)] {
            let path = CGMutablePath()
            for index in 0..<count {
                let start = Double(index) / Double(count)
                path.addPath(Self.arc(center, radius + 11, start, start + 0.004))
            }
            item.path = path
        }
        for (step, part) in (beam.sublayers ?? []).enumerated() {
            let place = -Double(step) * 0.007
            (part as? CAShapeLayer)?.path = Self.arc(center, radius, place, place + 0.002)
        }
        track.strokeColor = cg(Palette.track)
    }
    
    override func showFigures() {
        for item in [ring, shineMask, beamMask] { item.strokeEnd = max(0.001, used) }
        guard let first = colors.first, let last = colors.last else { return }
        shine.colors = [cg(first), cg(last)]
        ring.strokeColor = cg(last)
        ring.shadowColor = cg(last)
        scale.strokeColor = cg(first, 0.45)
        marks.strokeColor = cg(last, 0.9)
    }
    
    override func addMotion() {
        light.isHidden = false
        for item in [scale, marks] { item.add(Self.endless("transform.rotation.z", from: 0, to: -2 * Double.pi, seconds: 90), forKey: "turn") }
        beam.add(Self.endless("transform.rotation.z", from: 0, to: -2 * Double.pi, seconds: 3), forKey: "turn")
    }
    
    override func removeMotion() {
        light.isHidden = true
        for item in [scale, marks, beam] { item.removeAnimation(forKey: "turn") }
    }
    
    /// A part of a circle that runs clockwise from the top. 1 is a full turn.
    private static func arc(_ center: CGPoint, _ radius: Double, _ from: Double, _ to: Double) -> CGPath {
        let path = CGMutablePath()
        path.addArc(center: center, radius: radius, startAngle: (0.25 - from) * 2 * .pi, endAngle: (0.25 - to) * 2 * .pi, clockwise: true)
        return path
    }
}

final class ProcessorGaugeView: GaugeView {
    var cores: [Double] = [] {
        didSet { if cores.count != oldValue.count { needsLayout = true } }
    }
    private static let rows = 14
    private let track = CAShapeLayer(), lights = CAGradientLayer(), bars = CALayer()
    private let sweepArea = CALayer(), sweep = CAGradientLayer(), sweepMask = CAShapeLayer(), gaps = CAShapeLayer()
    
    override func build() {
        lights.mask = bars
        lights.startPoint = CGPoint(x: 0.5, y: 0)
        lights.endPoint = CGPoint(x: 0.5, y: 1)
        sweepArea.mask = sweepMask
        sweepArea.addSublayer(sweep)
        sweep.startPoint = CGPoint(x: 0.5, y: 0)
        sweep.endPoint = CGPoint(x: 0.5, y: 1)
        for item in [track, lights, sweepArea, gaps] { layer?.addSublayer(item) }
    }
    
    override func arrange() {
        let area = bounds.insetBy(dx: 0, dy: 4)
        for item in [track, lights, sweepArea, gaps] { item.frame = area }
        for item in [bars, sweepMask] { item.frame = CGRect(origin: .zero, size: area.size) }
        
        let count = max(1, cores.count)
        let step = min(34, area.width / Double(count))
        let width = step * 0.68
        let left = (area.width - step * Double(count) + step - width) / 2
        let columns = CGMutablePath()
        while bars.sublayers?.count ?? 0 > cores.count { bars.sublayers?.last?.removeFromSuperlayer() }
        for index in cores.indices {
            let x = left + Double(index) * step
            columns.addRect(CGRect(x: x, y: 0, width: width, height: area.height))
            if bars.sublayers?.count ?? 0 <= index {
                let bar = CALayer()
                bar.backgroundColor = .black
                bar.anchorPoint = .zero
                bars.addSublayer(bar)
            }
            bars.sublayers?[index].position = CGPoint(x: x, y: 0)
            bars.sublayers?[index].bounds.size.width = width
        }
        track.path = columns
        track.fillColor = cg(Palette.track)
        sweepMask.path = columns
        
        // Lines in the color of the card cut the columns into lights.
        let lines = CGMutablePath()
        let height = area.height / Double(Self.rows)
        for row in 0..<Self.rows {
            lines.addRect(CGRect(x: 0, y: (Double(row) + 0.68) * height, width: area.width, height: height * 0.33))
        }
        gaps.path = lines
        gaps.fillColor = cg(Palette.card)
        
        lights.colors = [Palette.neonCyan, Palette.neonCyan, Palette.neonViolet, Palette.neonViolet, Palette.neonPink, Palette.neonPink].map { cg($0) }
        // Colors change between two lights, never inside one.
        let warm = NSNumber(value: 8 / Double(Self.rows)), hot = NSNumber(value: 12 / Double(Self.rows))
        lights.locations = [0, warm, warm, hot, hot, 1]
        sweep.colors = [cg(Palette.neonCyan, 0), cg(Palette.neonCyan, 0.35), cg(Palette.neonCyan, 0)]
        sweep.bounds = CGRect(x: 0, y: 0, width: area.width, height: area.height * 0.35)
        sweep.position = CGPoint(x: area.width / 2, y: -area.height * 0.2)
    }
    
    override func showFigures() {
        for (bar, load) in zip(bars.sublayers ?? [], cores) {
            // Whole lights only.
            bar.bounds.size.height = (load * Double(Self.rows)).rounded() / Double(Self.rows) * bars.bounds.height
        }
    }
    
    override func addMotion() {
        let height = sweepArea.bounds.height
        sweep.add(Self.endless("position.y", from: -height * 0.2, to: height * 1.4, seconds: 2.4), forKey: "sweep")
    }
    
    override func removeMotion() { sweep.removeAnimation(forKey: "sweep") }
}

final class BatteryGaugeView: GaugeView {
    static let capWidth: CGFloat = 12
    private static let wave: CGFloat = 60
    
    var charge = 0.0
    var isCharging = false {
        didSet { if isCharging != oldValue { needsLayout = true } }
    }
    private let shell = CAShapeLayer(), cap = CAShapeLayer(), tank = CALayer()
    private let back = CAShapeLayer(), front = CAShapeLayer(), sparks = CALayer()
    
    override func build() {
        shell.fillColor = nil
        shell.lineWidth = 2.5
        tank.masksToBounds = true
        tank.cornerRadius = 13
        for item in [back, front] {
            item.anchorPoint = .zero
            tank.addSublayer(item)
        }
        sparks.anchorPoint = .zero
        tank.addSublayer(sparks)
        for _ in 0..<9 {
            let spark = CALayer()
            spark.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
            spark.cornerRadius = 2
            spark.opacity = 0
            sparks.addSublayer(spark)
        }
        for item in [tank, shell, cap] { layer?.addSublayer(item) }
    }
    
    override func arrange() {
        let width = min(200, bounds.width - 8), height = min(104, bounds.height - 8)
        let body = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width - Self.capWidth, height: height)
        shell.path = CGPath(roundedRect: body, cornerWidth: 19, cornerHeight: 19, transform: nil)
        shell.strokeColor = cg(Palette.secondary, 0.7)
        cap.path = CGPath(roundedRect: CGRect(x: body.maxX + 5, y: body.midY - 16, width: 6, height: 32), cornerWidth: 3, cornerHeight: 3, transform: nil)
        cap.fillColor = cg(Palette.secondary, 0.7)
        tank.frame = body.insetBy(dx: 6, dy: 6)
        tank.backgroundColor = cg(Palette.track)
        
        // The liquid is drawn with its right edge at 0, and one wave longer than the tank so that it can flow.
        for (item, swing) in [(back, 4.0), (front, 3.0)] {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -tank.bounds.width - 20, y: 0))
            for y in stride(from: 0, through: tank.bounds.height + Self.wave, by: 2) {
                path.addLine(to: CGPoint(x: sin(y / Self.wave * 2 * .pi) * swing, y: y))
            }
            path.addLine(to: CGPoint(x: -tank.bounds.width - 20, y: tank.bounds.height + Self.wave))
            path.closeSubpath()
            item.path = path
        }
        for (index, spark) in (sparks.sublayers ?? []).enumerated() {
            spark.position = CGPoint(x: 0, y: tank.bounds.height * (0.12 + 0.095 * Double(index * 4 % 9)))
            spark.backgroundColor = CGColor(gray: 1, alpha: 1)
        }
    }
    
    override func showFigures() {
        // A full battery has no edge to see.
        let edge = charge > 0.985 ? tank.bounds.width + 8 : tank.bounds.width * charge
        back.position.x = edge + 4
        front.position.x = edge
        let isLow = charge <= 0.2 && !isCharging
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        back.fillColor = cg(isLow ? Palette.neonPink : Palette.neonCyan, isDark ? 0.55 : 0.6)
        front.fillColor = cg(isLow ? Palette.neonRed : Palette.neonGreen, 0.8)
    }
    
    override func addMotion() {
        back.add(Self.endless("position.y", from: 0, to: -Self.wave, seconds: 3.7), forKey: "flow")
        front.add(Self.endless("position.y", from: -Self.wave, to: 0, seconds: 2.7), forKey: "flow")
        guard isCharging else { return }
        for (index, spark) in (sparks.sublayers ?? []).enumerated() {
            let seconds = 3 + Double(index % 4) * 0.6
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.8, 0]
            let run = CABasicAnimation(keyPath: "position.x")
            run.fromValue = 0
            run.toValue = tank.bounds.width * charge
            let group = CAAnimationGroup()
            group.animations = [run, fade]
            group.duration = seconds
            group.timeOffset = seconds * (Double(index) * 0.37).truncatingRemainder(dividingBy: 1)
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            spark.add(group, forKey: "run")
        }
    }
    
    override func removeMotion() {
        for item in [back, front] { item.removeAnimation(forKey: "flow") }
        for spark in sparks.sublayers ?? [] { spark.removeAnimation(forKey: "run") }
    }
}
