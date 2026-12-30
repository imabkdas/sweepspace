import SwiftUI

/// A figure that glides from its last value to the new one.
struct Glide {
    private(set) var target = 0.0
    private var start = 0.0
    private var date = Date.distantPast
    
    mutating func move(to value: Double) {
        let now = Date()
        start = self.value(at: now)
        target = value
        date = now
    }
    
    func value(at now: Date) -> Double {
        let progress = min(1, max(0, now.timeIntervalSince(date) / 1.2))
        return start + (target - start) * (1 - pow(1 - progress, 3))
    }
}

/// Draws up to 30 times a second while the window is in front. Stands still if the user prefers less motion (F17.5).
struct LiveCanvas: View {
    /// Gets the time in seconds, and a function that reads a gliding figure.
    let draw: (GraphicsContext, CGSize, Double, (Glide) -> Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    
    var body: some View {
        let isStill = reduceMotion || activeState == .inactive
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isStill)) { timeline in
            Canvas { context, size in
                let time = isStill ? 0 : timeline.date.timeIntervalSinceReferenceDate
                draw(context, size, time) { isStill ? $0.target : $0.value(at: timeline.date) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A ring that fills with the memory in use, with a light that runs along it.
struct MemoryGauge: View {
    let used: Glide
    let color: Color
    
    var body: some View {
        LiveCanvas { context, size, time, read in
            let value = read(used)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 14
            func arc(_ from: Double, _ to: Double, _ radius: Double) -> Path {
                Path { $0.addArc(center: center, radius: radius, startAngle: .degrees(from * 360 - 90), endAngle: .degrees(to * 360 - 90), clockwise: false) }
            }
            
            // The scale turns slowly around the ring.
            for index in 0..<60 {
                let start = Double(index) / 60 + time / 90
                let isLong = index % 5 == 0
                context.stroke(
                    arc(start, start + 0.004, radius + 10), with: .color(color.opacity(isLong ? 0.7 : 0.3)),
                    lineWidth: isLong ? 6 : 3
                )
            }
            
            let round = StrokeStyle(lineWidth: 9, lineCap: .round)
            context.stroke(arc(0, 1, radius), with: .color(Palette.track), style: round)
            var glow = context
            glow.addFilter(.shadow(color: color.opacity(0.7), radius: 6))
            glow.stroke(arc(0, max(0.001, value), radius), with: .color(color), style: round)
            
            if time > 0 {
                let head = value * (time / 2.6).truncatingRemainder(dividingBy: 1)
                for step in 0..<10 {
                    let place = head - Double(step) * 0.007
                    guard place >= 0 else { break }
                    context.stroke(arc(place, place + 0.002, radius), with: .color(.white.opacity(0.75 * (1 - Double(step) / 10))), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
            }
            context.draw(
                Text("\(Int((value * 100).rounded()))%").font(.system(size: 26, weight: .semibold).monospacedDigit()).foregroundStyle(.primary),
                at: center
            )
        }
    }
}

/// One column of lights for each core.
struct ProcessorGauge: View {
    let cores: [Glide]
    
    var body: some View {
        LiveCanvas { context, size, time, read in
            guard !cores.isEmpty else { return }
            let rows = 14
            let step = min(34, size.width / Double(cores.count))
            let width = step * 0.68
            let left = (size.width - step * Double(cores.count) + step - width) / 2
            let height = (size.height - 8) / Double(rows)
            // A faint line sweeps up over the lights.
            let sweep = (time / 2).truncatingRemainder(dividingBy: 1) * Double(rows + 6)
            for (index, core) in cores.enumerated() {
                let lit = read(core) * Double(rows)
                for row in 0..<rows {
                    let level = Double(row)
                    let rect = CGRect(
                        x: left + Double(index) * step, y: size.height - 4 - (level + 1) * height, width: width, height: height * 0.66
                    )
                    let light = Path(roundedRect: rect, cornerRadius: 1.5)
                    let share = (level + 1) / Double(rows)
                    let color = share > 0.85 ? Palette.decision : (share > 0.6 ? Palette.download : Palette.accent)
                    context.fill(light, with: .color(Palette.track))
                    let near = time > 0 ? max(0, 1 - abs(sweep - level) / 2) : 0
                    context.fill(light, with: .color(color.opacity(min(1, max(0, lit - level)) + near * 0.14)))
                }
            }
        }
    }
}

/// A battery filled with a moving liquid. Sparks rise in it while it charges.
struct BatteryGauge: View {
    let charge: Glide
    let isCharging: Bool
    
    var body: some View {
        LiveCanvas { context, size, time, read in
            let value = read(charge)
            let color = value <= 0.2 && !isCharging ? Palette.decision : Palette.safe
            let shell = CGRect(x: size.width / 2 - 78, y: size.height / 2 - 38, width: 148, height: 76)
            let outline = Path(roundedRect: shell, cornerRadius: 16)
            context.stroke(outline, with: .color(Palette.secondary.opacity(0.7)), lineWidth: 2.5)
            context.fill(
                Path(roundedRect: CGRect(x: shell.maxX + 4, y: shell.midY - 13, width: 6, height: 26), cornerRadius: 3),
                with: .color(Palette.secondary.opacity(0.7))
            )
            
            let tank = shell.insetBy(dx: 6, dy: 6)
            var inside = context
            inside.clip(to: Path(roundedRect: tank, cornerRadius: 10))
            inside.fill(Path(tank), with: .color(Palette.track))
            let edge = tank.minX + tank.width * value
            // The right edge of the liquid moves like water. A full battery has no edge to move.
            let swing = value < 0.99 ? 3.0 : 0
            func liquid(_ phase: Double, _ offset: Double) -> Path {
                Path { path in
                    path.move(to: CGPoint(x: tank.minX, y: tank.minY))
                    for y in stride(from: tank.minY, through: tank.maxY + 2, by: 2) {
                        path.addLine(to: CGPoint(x: edge + offset + sin((y - tank.minY) / 10 + phase) * swing, y: y))
                    }
                    path.addLine(to: CGPoint(x: tank.minX, y: tank.maxY + 2))
                    path.closeSubpath()
                }
            }
            inside.fill(liquid(time * 1.7 + 1.5, swing), with: .color(color.opacity(0.35)))
            inside.fill(liquid(time * 2.3, 0), with: .linearGradient(
                Gradient(colors: [color.opacity(0.55), color.opacity(0.9)]),
                startPoint: CGPoint(x: tank.minX, y: 0), endPoint: CGPoint(x: max(edge, tank.minX + 1), y: 0)
            ))
            if isCharging && time > 0 {
                for index in 0..<9 {
                    let seed = Double(index)
                    let way = (time * (0.22 + 0.03 * seed.truncatingRemainder(dividingBy: 4)) + seed * 0.37).truncatingRemainder(dividingBy: 1)
                    let x = tank.minX + (edge - tank.minX) * way
                    let y = tank.minY + tank.height * (0.12 + 0.095 * seed) + sin(time * 2 + seed) * 2
                    let dot = CGRect(x: x - 2, y: y - 2, width: 4, height: 4)
                    inside.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.8 * sin(way * .pi))))
                }
            }
            
            let label = Text("\(isCharging ? "\(Image(systemName: "bolt.fill")) " : "")\(Int((value * 100).rounded()))%")
            var text = context
            text.addFilter(.shadow(color: Palette.card, radius: 3))
            text.draw(
                label.font(.system(size: 26, weight: .semibold).monospacedDigit()).foregroundStyle(.primary),
                at: CGPoint(x: shell.midX, y: shell.midY)
            )
        }
    }
}
