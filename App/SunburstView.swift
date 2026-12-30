import SwiftUI
import ScannerCore

public struct SunburstView: View {
    public var segments: [Segment]
    public var focusID: UInt32
    public var selectedID: UInt32?
    
    public var onHover: (UInt32?) -> Void
    public var onSelect: (UInt32) -> Void
    public var onUp: () -> Void
    public var onReveal: (UInt32) -> Void
    public var onCollect: (UInt32) -> Void
    public var onTrash: (UInt32) -> Void
    public var onDelete: (UInt32) -> Void
    /// Whether the actions of the context menu apply to an item.
    public var isActionable: (UInt32) -> Bool
    
    @State private var hovered: ChartHit?
    
    /// The item under the pointer. Nil for merged "smaller objects", which only know their parent.
    private var hoveredItemID: UInt32? {
        guard case .segment(let segment) = hovered, segment.kind != NodeKind.smallerObjects.rawValue else { return nil }
        return segment.nodeID
    }
    
    public init(
        segments: [Segment],
        focusID: UInt32,
        selectedID: UInt32? = nil,
        onHover: @escaping (UInt32?) -> Void = { _ in },
        onSelect: @escaping (UInt32) -> Void = { _ in },
        onUp: @escaping () -> Void = {},
        onReveal: @escaping (UInt32) -> Void = { _ in },
        onCollect: @escaping (UInt32) -> Void = { _ in },
        onTrash: @escaping (UInt32) -> Void = { _ in },
        onDelete: @escaping (UInt32) -> Void = { _ in },
        isActionable: @escaping (UInt32) -> Bool = { _ in true }
    ) {
        self.segments = segments
        self.focusID = focusID
        self.selectedID = selectedID
        self.onHover = onHover
        self.onSelect = onSelect
        self.onUp = onUp
        self.onReveal = onReveal
        self.onCollect = onCollect
        self.onTrash = onTrash
        self.onDelete = onDelete
        self.isActionable = isActionable
    }
    
    public var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            // Center disc plus 6 rings is 300 points. Shrink it to fit smaller windows.
            let scale = min(1, max(0.1, (min(geo.size.width, geo.size.height) / 2 - 4) / 300))
            let centerRadius = 60 * scale
            let ringWidth = 40 * scale
            let tester = HitTester(centerRadius: Double(centerRadius), ringWidth: Double(ringWidth))
            
            Canvas { context, size in
                var centerPath = Path()
                centerPath.addArc(
                    center: center,
                    radius: centerRadius,
                    startAngle: .degrees(0),
                    endAngle: .degrees(360),
                    clockwise: false
                )
                
                let isCenterHovered = (hovered == .center)
                context.fill(centerPath, with: .color(isCenterHovered ? .gray : .gray.opacity(0.8)))
                context.stroke(centerPath, with: .color(.black.opacity(0.5)), lineWidth: 1)
                
                for seg in segments {
                    let inner = centerRadius + CGFloat(seg.ring - 1) * ringWidth
                    let outer = inner + ringWidth
                    
                    var path = Path()
                    path.addArc(center: center, radius: inner, startAngle: .degrees(seg.startDegrees - 90), endAngle: .degrees(seg.endDegrees - 90), clockwise: false)
                    path.addArc(center: center, radius: outer, startAngle: .degrees(seg.endDegrees - 90), endAngle: .degrees(seg.startDegrees - 90), clockwise: true)
                    path.closeSubpath()
                    
                    let baseColor = Theme.color(for: seg.hueKey, ring: seg.ring, kind: seg.kind)
                    var finalColor = baseColor
                    
                    if case .segment(let hoveredSegment) = hovered {
                        if hoveredSegment == seg {
                            finalColor = baseColor
                        } else {
                            finalColor = baseColor.opacity(0.3)
                        }
                    } else if let sid = selectedID {
                        if sid == seg.nodeID {
                            finalColor = baseColor
                        } else {
                            finalColor = baseColor.opacity(0.5)
                        }
                    }
                    
                    context.fill(path, with: .color(finalColor))
                    context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 0.5)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    let hit = tester.hit(
                        x: Double(loc.x),
                        y: Double(loc.y),
                        centerX: Double(center.x),
                        centerY: Double(center.y),
                        segments: segments
                    )
                    
                    if hovered != hit {
                        hovered = hit
                        onHover(hoveredItemID)
                    }
                case .ended:
                    if hovered != nil {
                        hovered = nil
                        onHover(nil)
                    }
                }
            }
            .contextMenu {
                if let target = hoveredItemID, isActionable(target) {
                    Button("Reveal in Finder") {
                        onReveal(target)
                    }
                    Button("Move to Collector Tray") {
                        onCollect(target)
                    }
                    Divider()
                    Button("Move to Trash") {
                        onTrash(target)
                    }
                    Button("Delete Immediately...") {
                        onDelete(target)
                    }
                }
            }
            .gesture(
                SpatialTapGesture(count: 1).onEnded { event in
                    let hit = tester.hit(
                        x: Double(event.location.x),
                        y: Double(event.location.y),
                        centerX: Double(center.x),
                        centerY: Double(center.y),
                        segments: segments
                    )
                    
                    switch hit {
                    case .center: onUp()
                    case .segment(let segment): onSelect(segment.nodeID)
                    case nil: break
                    }
                }
            )
        }
    }
}
