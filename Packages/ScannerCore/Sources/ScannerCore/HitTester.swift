import Foundation

/// What lies under a point of the chart.
public enum ChartHit: Sendable, Equatable {
    case center
    case segment(Segment)
}

public struct HitTester: Sendable {
    public let centerRadius: Double
    public let ringWidth: Double
    
    public init(centerRadius: Double = 40.0, ringWidth: Double = 32.0) {
        self.centerRadius = centerRadius
        self.ringWidth = ringWidth
    }
    
    // Returns the nodeID hit by the coordinates, or 0 for the center disc, or nil for empty space.
    // A "smaller objects" segment carries its parent's ID. Use `hit` to tell the two apart.
    public func hitTest(x: Double, y: Double, centerX: Double, centerY: Double, segments: [Segment]) -> UInt32? {
        switch hit(x: x, y: y, centerX: centerX, centerY: centerY, segments: segments) {
        case .center: return 0
        case .segment(let segment): return segment.nodeID
        case nil: return nil
        }
    }
    
    /// Returns the part of the chart at the coordinates, or nil for empty space.
    public func hit(x: Double, y: Double, centerX: Double, centerY: Double, segments: [Segment]) -> ChartHit? {
        let dx = x - centerX
        let dy = y - centerY
        let radius = sqrt(dx*dx + dy*dy)
        
        if radius <= centerRadius { return .center }
        
        // Convert to polar. In UI, 0 degrees is often "top", so we adjust by +90.
        var angle = atan2(dy, dx) * 180 / .pi
        angle += 90 
        
        // Normalize angle to 0..<360
        if angle < 0 { angle += 360 }
        if angle >= 360 { angle -= 360 }
        
        let ringIndex = Int((radius - centerRadius) / ringWidth) + 1
        guard ringIndex > 0 else { return nil }
        
        for seg in segments where seg.ring == ringIndex {
            // Check boundary wrapping if start > end (edge case)
            if seg.startDegrees <= seg.endDegrees {
                if angle >= seg.startDegrees && angle < seg.endDegrees {
                    return .segment(seg)
                }
            } else {
                // Wraps across the 0/360 boundary
                if angle >= seg.startDegrees || angle < seg.endDegrees {
                    return .segment(seg)
                }
            }
        }
        
        return nil
    }
}
