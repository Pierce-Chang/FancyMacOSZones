import CoreGraphics
import Foundation

/// Helpers for keyboard navigation between zones.
public enum ZoneNavigator {
    /// Zone whose frame matches `windowFrame` within `tolerance` on every edge (best match), else nil.
    ///
    /// The deviation of a zone is the largest absolute difference of the four edges; the zone with the
    /// smallest deviation wins (the lower index on ties) if that deviation is at most `tolerance`.
    public static func matchingZoneIndex(windowFrame: CGRect, zoneFrames: [CGRect], tolerance: CGFloat = 12) -> Int? {
        var best: (index: Int, deviation: CGFloat)?
        for (index, zone) in zoneFrames.enumerated() {
            let deviation = max(
                abs(windowFrame.minX - zone.minX),
                abs(windowFrame.maxX - zone.maxX),
                abs(windowFrame.minY - zone.minY),
                abs(windowFrame.maxY - zone.maxY)
            )
            guard deviation.isFinite else { continue }
            if let current = best, deviation >= current.deviation { continue }
            best = (index, deviation)
        }
        guard let best, best.deviation <= tolerance else { return nil }
        return best.index
    }

    /// Zone whose center is closest to `point`; nil without zones. The lower index wins ties.
    public static func nearestZoneIndex(to point: CGPoint, zoneFrames: [CGRect]) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, zone) in zoneFrames.enumerated() {
            let dx = zone.midX - point.x
            let dy = zone.midY - point.y
            let distance = dx * dx + dy * dy
            guard distance.isFinite else { continue }
            if let current = best, distance >= current.distance { continue }
            best = (index, distance)
        }
        return best?.index
    }

    /// Previous / next index with wrap-around. nil current starts at the first (forward) or last zone.
    /// A current index outside `0..<count` is treated like nil.
    public static func adjacentIndex(from current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else {
            return forward ? 0 : count - 1
        }
        return (current + (forward ? 1 : -1) + count) % count
    }
}
