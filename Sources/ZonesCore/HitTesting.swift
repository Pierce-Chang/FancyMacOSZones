import CoreGraphics
import Foundation

/// FancyZones compatible zone selection under the cursor.
public enum ZoneHitTester {
    /// Port of FancyZones `LayoutHitTest::ZonesFromPoint`. Returns zone indices, ascending.
    ///
    /// `point` and `frames` must share one coordinate space. A zone is captured when the point lies within
    /// `sensitivityRadius` of it and strictly captured when the point lies inside it (edges inclusive).
    /// A single capture that is not strict yields nothing. Captured zones that do not overlap by more than
    /// the radius are all returned (so a cursor near a shared border selects both neighbours). Otherwise one
    /// zone wins by `algorithm`, chosen among the strictly captured zones if there are any; ties go to the
    /// higher index (drawn on top). Frames without a positive finite size are ignored and a negative or
    /// non-finite radius counts as 0.
    public static func zones(
        at point: CGPoint,
        in frames: [CGRect],
        sensitivityRadius: CGFloat,
        algorithm: OverlapAlgorithm
    ) -> [Int] {
        guard point.x.isFinite, point.y.isFinite else { return [] }
        let radius = sensitivityRadius.isFinite ? max(0, sensitivityRadius) : 0

        var captured: [Int] = []
        var strict: [Int] = []
        for (index, frame) in frames.enumerated() where isUsable(frame) {
            guard frame.minX - radius <= point.x, point.x <= frame.maxX + radius,
                  frame.minY - radius <= point.y, point.y <= frame.maxY + radius
            else { continue }
            captured.append(index)
            if frame.minX <= point.x, point.x <= frame.maxX, frame.minY <= point.y, point.y <= frame.maxY {
                strict.append(index)
            }
        }

        if captured.count == 1 && strict.isEmpty { return [] }
        guard containsOverlap(captured, in: frames, radius: radius) else { return captured }

        let pool = strict.isEmpty ? captured : strict
        guard let winner = select(from: pool, in: frames, point: point, algorithm: algorithm) else { return [] }
        return [winner]
    }

    /// Port of FancyZones `GetCombinedZoneRange`: every zone fully inside the bounding box of
    /// `initial` and `current`. Ascending.
    ///
    /// Indices out of range and frames without a positive finite size are ignored. The containment test has a
    /// tolerance of 0.5 pt.
    public static func combinedRange(initial: [Int], current: [Int], in frames: [CGRect]) -> [Int] {
        let selected = Set(initial).union(current).filter { frames.indices.contains($0) && isUsable(frames[$0]) }
        guard !selected.isEmpty else { return [] }
        let box = ZoneGeometry.union(selected.map { frames[$0] })
        let tolerance: CGFloat = 0.5
        return frames.indices.filter { index in
            let frame = frames[index]
            return isUsable(frame)
                && frame.minX >= box.minX - tolerance && frame.maxX <= box.maxX + tolerance
                && frame.minY >= box.minY - tolerance && frame.maxY <= box.maxY + tolerance
        }
    }

    // MARK: - Helpers

    /// A frame that can be hit: finite with positive width and height.
    static func isUsable(_ frame: CGRect) -> Bool {
        ZoneGeometry.isFinite(frame) && frame.width > 0 && frame.height > 0
    }

    /// True if any pair of the given zones overlaps by more than `radius` in both dimensions.
    private static func containsOverlap(_ indices: [Int], in frames: [CGRect], radius: CGFloat) -> Bool {
        guard indices.count >= 2 else { return false }
        for first in 0..<(indices.count - 1) {
            let a = frames[indices[first]]
            for second in (first + 1)..<indices.count {
                let b = frames[indices[second]]
                if max(a.minY, b.minY) + radius < min(a.maxY, b.maxY)
                    && max(a.minX, b.minX) + radius < min(a.maxX, b.maxX) {
                    return true
                }
            }
        }
        return false
    }

    /// Picks the winning zone of `pool` (ascending indices). Ties go to the higher index.
    private static func select(
        from pool: [Int],
        in frames: [CGRect],
        point: CGPoint,
        algorithm: OverlapAlgorithm
    ) -> Int? {
        var best: (index: Int, score: CGFloat)?
        for index in pool {
            let frame = frames[index]
            let score: CGFloat
            switch algorithm {
            case .smallest:
                score = frame.width * frame.height
            case .largest:
                score = -(frame.width * frame.height)
            case .closestCenter:
                let dx = frame.midX - point.x
                let dy = frame.midY - point.y
                score = dx * dx + dy * dy
            }
            // Replacing on equal scores hands ties to the later, higher index.
            if let current = best, score > current.score { continue }
            best = (index, score)
        }
        return best?.index
    }
}
