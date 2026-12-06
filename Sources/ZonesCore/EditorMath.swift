import CoreGraphics
import Foundation

/// Resize handles of a zone in the editor.
public enum ResizeHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    public var movesMinX: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    public var movesMaxX: Bool { self == .topRight || self == .right || self == .bottomRight }
    public var movesMinY: Bool { self == .topLeft || self == .top || self == .topRight }
    public var movesMaxY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

/// Result of a snapping operation: the adjusted rect plus the guide lines that were used.
public struct SnapResult: Equatable, Sendable {
    public var rect: CGRect
    public var guidesX: [CGFloat]
    public var guidesY: [CGFloat]

    public init(rect: CGRect, guidesX: [CGFloat] = [], guidesY: [CGFloat] = []) {
        self.rect = rect
        self.guidesX = guidesX
        self.guidesY = guidesY
    }
}

/// Geometry for the zone editor. All values in flipped view coordinates (origin top-left, y down).
public enum EditorMath {
    public static let minimumZoneSize: CGFloat = 40
    public static let snapThreshold: CGFloat = 8
    public static let handleSize: CGFloat = 10

    /// The 8 handle squares of `rect` (side `handleSize`), centered on the corners and edge midpoints, in
    /// `ResizeHandle.allCases` order.
    public static func handleRects(for rect: CGRect, handleSize: CGFloat) -> [(handle: ResizeHandle, rect: CGRect)] {
        let rectView = rect.standardized
        let side = handleSize.isFinite ? max(0, handleSize) : 0
        return ResizeHandle.allCases.map { handle in
            let center = anchor(of: handle, in: rectView)
            return (handle, CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
        }
    }

    /// The corner or edge midpoint a handle sits on (minY is the top edge).
    public static func anchor(of handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        let rectView = rect.standardized
        let x = handle.movesMinX ? rectView.minX : (handle.movesMaxX ? rectView.maxX : rectView.midX)
        let y = handle.movesMinY ? rectView.minY : (handle.movesMaxY ? rectView.maxY : rectView.midY)
        return CGPoint(x: x, y: y)
    }

    /// Handle under `point`: corners first (Chebyshev distance to the corner at most `handleSize`), then edges
    /// (within `handleSize / 2` of the edge line and between the corners), else nil. The closest match wins
    /// when several qualify (tiny rects).
    public static func handle(at point: CGPoint, for rect: CGRect, handleSize: CGFloat) -> ResizeHandle? {
        guard point.x.isFinite, point.y.isFinite, handleSize >= 0, handleSize.isFinite,
              !rect.isNull, ZoneGeometry.isFinite(rect)
        else { return nil }
        let rectView = rect.standardized

        var bestCorner: (handle: ResizeHandle, distance: CGFloat)?
        for handle in [ResizeHandle.topLeft, .topRight, .bottomRight, .bottomLeft] {
            let corner = anchor(of: handle, in: rectView)
            let distance = max(abs(point.x - corner.x), abs(point.y - corner.y))
            guard distance <= handleSize else { continue }
            if let current = bestCorner, distance >= current.distance { continue }
            bestCorner = (handle, distance)
        }
        if let bestCorner { return bestCorner.handle }

        let band = handleSize / 2
        let betweenX = point.x >= rectView.minX && point.x <= rectView.maxX
        let betweenY = point.y >= rectView.minY && point.y <= rectView.maxY
        let edges: [(handle: ResizeHandle, distance: CGFloat, between: Bool)] = [
            (.top, abs(point.y - rectView.minY), betweenX),
            (.right, abs(point.x - rectView.maxX), betweenY),
            (.bottom, abs(point.y - rectView.maxY), betweenX),
            (.left, abs(point.x - rectView.minX), betweenY),
        ]
        var bestEdge: (handle: ResizeHandle, distance: CGFloat)?
        for edge in edges where edge.between && edge.distance <= band {
            if let current = bestEdge, edge.distance >= current.distance { continue }
            bestEdge = (edge.handle, edge.distance)
        }
        return bestEdge?.handle
    }

    /// Moves only the edges owned by `handle` to `point`, never closer than `minSize` to the opposite edge,
    /// and clamps the moved edges to `bounds`. The bounds win over the minimum size when both cannot hold.
    public static func resize(_ rect: CGRect, handle: ResizeHandle, to point: CGPoint, bounds: CGRect, minSize: CGFloat) -> CGRect {
        let rectView = rect.standardized
        guard point.x.isFinite, point.y.isFinite, ZoneGeometry.isFinite(rectView) else { return rectView }
        let minimum = sanitizedLength(minSize)
        let limits = usableBounds(bounds)
        var minX = rectView.minX
        var maxX = rectView.maxX
        var minY = rectView.minY
        var maxY = rectView.maxY
        if handle.movesMinX {
            minX = min(point.x, maxX - minimum)
            if let limits { minX = max(minX, limits.minX) }
            minX = min(minX, maxX)
        }
        if handle.movesMaxX {
            maxX = max(point.x, minX + minimum)
            if let limits { maxX = min(maxX, limits.maxX) }
            maxX = max(maxX, minX)
        }
        if handle.movesMinY {
            minY = min(point.y, maxY - minimum)
            if let limits { minY = max(minY, limits.minY) }
            minY = min(minY, maxY)
        }
        if handle.movesMaxY {
            maxY = max(point.y, minY + minimum)
            if let limits { maxY = min(maxY, limits.maxY) }
            maxY = max(maxY, minY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Translates `rect` by `delta`, keeping its size, clamped fully inside `bounds` (aligned to the
    /// top-left of the bounds along an axis where it is larger than the bounds).
    public static func move(_ rect: CGRect, by delta: CGSize, within bounds: CGRect) -> CGRect {
        let rectView = rect.standardized
        guard ZoneGeometry.isFinite(rectView) else { return rectView }
        var x = rectView.minX + (delta.width.isFinite ? delta.width : 0)
        var y = rectView.minY + (delta.height.isFinite ? delta.height : 0)
        if let limits = usableBounds(bounds) {
            x = max(limits.minX, min(x, limits.maxX - rectView.width))
            y = max(limits.minY, min(y, limits.maxY - rectView.height))
        }
        return CGRect(x: x, y: y, width: rectView.width, height: rectView.height)
    }

    /// Displacement for a copy of `group` that stays inside `bounds`, decided per axis: `offset` when there
    /// is room (or as much of it as fits), else the opposite direction, else 0. One displacement for a whole
    /// multi-selection keeps the copies arranged like the originals. Zero when the group cannot move at all.
    public static func groupOffset(_ group: CGRect, preferred offset: CGSize, within bounds: CGRect) -> CGSize {
        let groupRect = group.standardized
        guard !groupRect.isNull, ZoneGeometry.isFinite(groupRect), offset.width.isFinite, offset.height.isFinite else {
            return .zero
        }
        let forward = move(groupRect, by: offset, within: bounds)
        let backward = move(groupRect, by: CGSize(width: -offset.width, height: -offset.height), within: bounds)
        func axisOffset(forward: CGFloat, backward: CGFloat) -> CGFloat {
            if abs(forward) > offsetTolerance { return forward }
            return abs(backward) > offsetTolerance ? backward : 0
        }
        return CGSize(
            width: axisOffset(forward: forward.minX - groupRect.minX, backward: backward.minX - groupRect.minX),
            height: axisOffset(forward: forward.minY - groupRect.minY, backward: backward.minY - groupRect.minY)
        )
    }

    /// Standardized rect spanned by two points, intersected with `bounds`. When the span lies completely
    /// outside the bounds the result is an empty rect on the nearest bounds edge (never `.null`).
    public static func rect(from a: CGPoint, to b: CGPoint, within bounds: CGRect) -> CGRect {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return .zero }
        var minX = min(a.x, b.x)
        var maxX = max(a.x, b.x)
        var minY = min(a.y, b.y)
        var maxY = max(a.y, b.y)
        if let limits = usableBounds(bounds) {
            minX = clamp(minX, limits.minX, limits.maxX)
            maxX = clamp(maxX, limits.minX, limits.maxX)
            minY = clamp(minY, limits.minY, limits.maxY)
            maxY = clamp(maxY, limits.minY, limits.maxY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Vertical split cuts at x (left, right), horizontal at y (top, bottom). nil if a piece would be too small.
    /// Pieces must also have a positive size, so a cut on or outside an edge always fails.
    public static func split(_ rect: CGRect, vertically: Bool, at position: CGFloat, minSize: CGFloat) -> (CGRect, CGRect)? {
        let rectView = rect.standardized
        guard position.isFinite, ZoneGeometry.isFinite(rectView) else { return nil }
        let minimum = sanitizedLength(minSize)
        if vertically {
            let leftWidth = position - rectView.minX
            let rightWidth = rectView.maxX - position
            guard leftWidth > 0, rightWidth > 0, leftWidth >= minimum, rightWidth >= minimum else { return nil }
            return (
                CGRect(x: rectView.minX, y: rectView.minY, width: leftWidth, height: rectView.height),
                CGRect(x: position, y: rectView.minY, width: rightWidth, height: rectView.height)
            )
        }
        let topHeight = position - rectView.minY
        let bottomHeight = rectView.maxY - position
        guard topHeight > 0, bottomHeight > 0, topHeight >= minimum, bottomHeight >= minimum else { return nil }
        return (
            CGRect(x: rectView.minX, y: rectView.minY, width: rectView.width, height: topHeight),
            CGRect(x: rectView.minX, y: position, width: rectView.width, height: bottomHeight)
        )
    }

    /// Snap lines: x gets `bounds.minX`, `bounds.maxX` and minX/maxX of every other rect, y analog.
    /// Deduplicated and sorted ascending; null and non-finite rects are skipped.
    public static func snapCandidates(bounds: CGRect, others: [CGRect]) -> (xs: [CGFloat], ys: [CGFloat]) {
        var xs = Set<CGFloat>()
        var ys = Set<CGFloat>()
        for rect in [bounds] + others where !rect.isNull && ZoneGeometry.isFinite(rect) {
            xs.insert(rect.minX)
            xs.insert(rect.maxX)
            ys.insert(rect.minY)
            ys.insert(rect.maxY)
        }
        return (xs.sorted(), ys.sorted())
    }

    /// Snaps a moved rect: per axis the smallest alignment of either edge with a candidate within `threshold`
    /// is applied (size unchanged). Guides contain every candidate line an edge lies on after snapping.
    public static func snapMoved(_ rect: CGRect, candidatesX: [CGFloat], candidatesY: [CGFloat], threshold: CGFloat) -> SnapResult {
        let rectView = rect.standardized
        guard ZoneGeometry.isFinite(rectView) else { return SnapResult(rect: rectView) }
        var snapped = rectView
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if let alignment = closestAlignment(edges: [rectView.minX, rectView.maxX], candidates: candidatesX, threshold: threshold) {
            snapped.origin.x = alignment.edgeIndex == 0 ? alignment.candidate : alignment.candidate - rectView.width
            guidesX = alignedLines(edges: [snapped.minX, snapped.maxX], candidates: candidatesX, including: alignment.candidate)
        }
        if let alignment = closestAlignment(edges: [rectView.minY, rectView.maxY], candidates: candidatesY, threshold: threshold) {
            snapped.origin.y = alignment.edgeIndex == 0 ? alignment.candidate : alignment.candidate - rectView.height
            guidesY = alignedLines(edges: [snapped.minY, snapped.maxY], candidates: candidatesY, including: alignment.candidate)
        }
        return SnapResult(rect: snapped, guidesX: guidesX, guidesY: guidesY)
    }

    /// Snaps only the edges `handle` moves to the closest candidate within `threshold`; a snap that would make
    /// the rect smaller than `minSize` along that axis is skipped in favour of the next candidate (or none).
    public static func snapResized(
        _ rect: CGRect,
        handle: ResizeHandle,
        candidatesX: [CGFloat],
        candidatesY: [CGFloat],
        threshold: CGFloat,
        minSize: CGFloat
    ) -> SnapResult {
        let rectView = rect.standardized
        guard ZoneGeometry.isFinite(rectView) else { return SnapResult(rect: rectView) }
        let minimum = max(0, sanitizedLength(minSize) - sizeTolerance)
        var minX = rectView.minX
        var maxX = rectView.maxX
        var minY = rectView.minY
        var maxY = rectView.maxY
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if handle.movesMinX,
           let line = closestCandidate(to: minX, in: candidatesX, threshold: threshold, accepting: { maxX - $0 >= minimum }) {
            minX = line
            guidesX.append(line)
        }
        if handle.movesMaxX,
           let line = closestCandidate(to: maxX, in: candidatesX, threshold: threshold, accepting: { $0 - minX >= minimum }) {
            maxX = line
            guidesX.append(line)
        }
        if handle.movesMinY,
           let line = closestCandidate(to: minY, in: candidatesY, threshold: threshold, accepting: { maxY - $0 >= minimum }) {
            minY = line
            guidesY.append(line)
        }
        if handle.movesMaxY,
           let line = closestCandidate(to: maxY, in: candidatesY, threshold: threshold, accepting: { $0 - minY >= minimum }) {
            maxY = line
            guidesY.append(line)
        }
        return SnapResult(
            rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            guidesX: guidesX,
            guidesY: guidesY
        )
    }

    /// Snaps a free point (e.g. the moving corner of a rubber band). Guides contain the used lines.
    public static func snapPoint(_ point: CGPoint, candidatesX: [CGFloat], candidatesY: [CGFloat], threshold: CGFloat) -> (point: CGPoint, guidesX: [CGFloat], guidesY: [CGFloat]) {
        var snapped = point
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if let line = closestCandidate(to: point.x, in: candidatesX, threshold: threshold) {
            snapped.x = line
            guidesX = [line]
        }
        if let line = closestCandidate(to: point.y, in: candidatesY, threshold: threshold) {
            snapped.y = line
            guidesY = [line]
        }
        return (snapped, guidesX, guidesY)
    }

    // MARK: - Helpers

    /// Slack for minimum size comparisons after snapping (floating point noise).
    private static let sizeTolerance: CGFloat = 1e-9
    /// Distance under which an edge counts as lying on a guide line.
    private static let alignmentTolerance: CGFloat = 1e-6
    /// Displacements up to this size count as "cannot move" (floating point noise).
    private static let offsetTolerance: CGFloat = 1e-9

    private static func sanitizedLength(_ length: CGFloat) -> CGFloat {
        length.isFinite ? max(0, length) : 0
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }

    /// Standardized bounds, or nil if they are null or not finite (then nothing is clamped).
    private static func usableBounds(_ bounds: CGRect) -> CGRect? {
        guard !bounds.isNull, ZoneGeometry.isFinite(bounds) else { return nil }
        return bounds.standardized
    }

    /// Candidate closest to `value` within `threshold` that passes `accepting`; the first one wins ties.
    private static func closestCandidate(
        to value: CGFloat,
        in candidates: [CGFloat],
        threshold: CGFloat,
        accepting: (CGFloat) -> Bool = { _ in true }
    ) -> CGFloat? {
        guard value.isFinite, threshold >= 0 else { return nil }
        var best: (line: CGFloat, distance: CGFloat)?
        for line in candidates where line.isFinite {
            let distance = abs(line - value)
            guard distance <= threshold, accepting(line) else { continue }
            if let current = best, distance >= current.distance { continue }
            best = (line, distance)
        }
        return best?.line
    }

    /// Smallest alignment of any of `edges` with a candidate within `threshold`.
    private static func closestAlignment(
        edges: [CGFloat],
        candidates: [CGFloat],
        threshold: CGFloat
    ) -> (candidate: CGFloat, edgeIndex: Int)? {
        guard threshold >= 0 else { return nil }
        var best: (candidate: CGFloat, edgeIndex: Int, distance: CGFloat)?
        for line in candidates where line.isFinite {
            for (edgeIndex, edge) in edges.enumerated() {
                let distance = abs(line - edge)
                guard distance <= threshold else { continue }
                if let current = best, distance >= current.distance { continue }
                best = (line, edgeIndex, distance)
            }
        }
        guard let best else { return nil }
        return (best.candidate, best.edgeIndex)
    }

    /// Sorted, unique candidate lines that one of `edges` lies on, always including `line`.
    private static func alignedLines(edges: [CGFloat], candidates: [CGFloat], including line: CGFloat) -> [CGFloat] {
        var lines: Set<CGFloat> = [line]
        for candidate in candidates where candidate.isFinite {
            if edges.contains(where: { abs($0 - candidate) <= alignmentTolerance }) {
                lines.insert(candidate)
            }
        }
        return lines.sorted()
    }
}
