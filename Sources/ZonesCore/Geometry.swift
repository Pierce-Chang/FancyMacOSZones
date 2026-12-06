import CoreGraphics
import Foundation

/// Converts between Cocoa global coordinates (origin bottom-left of the primary screen, y up) and
/// Quartz/AX global coordinates (origin top-left of the primary screen, y down). Self-inverse.
public enum CoordinateConverter {
    /// `y' = h - rect.maxY`, x and size unchanged. The rect is standardized first; null and infinite rects
    /// are returned unchanged.
    public static func flip(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        guard !rect.isNull, !rect.isInfinite else { return rect }
        let standardRect = rect.standardized
        return CGRect(
            x: standardRect.minX,
            y: primaryScreenHeight - standardRect.maxY,
            width: standardRect.width,
            height: standardRect.height
        )
    }

    /// `y' = h - y`.
    public static func flip(_ point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}

/// Mapping of normalized zones to real frames.
public enum ZoneGeometry {
    /// Cocoa frame of a normalized zone inside `visibleFrame` (Cocoa coordinates) with spacing applied.
    ///
    /// The work area is shrunk by half the spacing, the zone is mapped into it (normalized y runs downwards,
    /// Cocoa y upwards) and then inset by half the spacing again, so neighbours end up `spacing` apart and
    /// outer edges `spacing` away from the work area edge. Every edge is rounded to whole points (ties
    /// upwards, so the rounding is translation invariant and gaps stay exact on negative coordinates). If
    /// the result would be smaller than 1 x 1, a 1 x 1 rect centered on the zone before the final inset is
    /// returned (never a negative size).
    public static func frame(forNormalized zone: CGRect, in visibleFrame: CGRect, spacing: CGFloat) -> CGRect {
        let spacingPoints = spacing.isFinite ? max(0, spacing) : 0
        let halfSpacing = spacingPoints / 2
        let zoneNormalized = zone.standardized
        let workCocoa = visibleFrame.standardized

        // Work area inset by half the spacing on every side. A spacing larger than the work area collapses it
        // to its center line instead of turning it inside out.
        let insetX = min(halfSpacing, workCocoa.width / 2)
        let insetY = min(halfSpacing, workCocoa.height / 2)
        let areaMinXCocoa = workCocoa.minX + insetX
        let areaMaxYCocoa = workCocoa.maxY - insetY
        let areaWidth = workCocoa.width - 2 * insetX
        let areaHeight = workCocoa.height - 2 * insetY

        let x0Cocoa = areaMinXCocoa + zoneNormalized.minX * areaWidth
        let x1Cocoa = areaMinXCocoa + zoneNormalized.maxX * areaWidth
        let yTopCocoa = areaMaxYCocoa - zoneNormalized.minY * areaHeight
        let yBottomCocoa = areaMaxYCocoa - zoneNormalized.maxY * areaHeight

        let rawMinXCocoa = min(x0Cocoa, x1Cocoa)
        let rawMaxXCocoa = max(x0Cocoa, x1Cocoa)
        let rawMinYCocoa = min(yTopCocoa, yBottomCocoa)
        let rawMaxYCocoa = max(yTopCocoa, yBottomCocoa)

        let minXCocoa = rawMinXCocoa + halfSpacing
        let maxXCocoa = rawMaxXCocoa - halfSpacing
        let minYCocoa = rawMinYCocoa + halfSpacing
        let maxYCocoa = rawMaxYCocoa - halfSpacing

        // Comparisons with NaN fail, so non-finite input takes the fallback too.
        guard maxXCocoa - minXCocoa >= 1, maxYCocoa - minYCocoa >= 1 else {
            var center = CGPoint(x: (rawMinXCocoa + rawMaxXCocoa) / 2, y: (rawMinYCocoa + rawMaxYCocoa) / 2)
            if !(center.x.isFinite && center.y.isFinite) {
                center = isFinite(workCocoa) ? CGPoint(x: workCocoa.midX, y: workCocoa.midY) : .zero
            }
            return CGRect(x: center.x - 0.5, y: center.y - 0.5, width: 1, height: 1)
        }

        let left = roundToWholePoint(minXCocoa)
        let right = roundToWholePoint(maxXCocoa)
        let bottom = roundToWholePoint(minYCocoa)
        let top = roundToWholePoint(maxYCocoa)
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    public static func frames(forNormalized zones: [CGRect], in visibleFrame: CGRect, spacing: CGFloat) -> [CGRect] {
        zones.map { frame(forNormalized: $0, in: visibleFrame, spacing: spacing) }
    }

    /// Normalized rect to a rect in a flipped (top-left origin) view of `size`.
    /// Returns `.zero` for an empty or invalid size.
    public static func denormalize(_ zone: CGRect, in size: CGSize) -> CGRect {
        guard isUsable(size), !zone.isNull else { return .zero }
        let zoneNormalized = zone.standardized
        return CGRect(
            x: zoneNormalized.minX * size.width,
            y: zoneNormalized.minY * size.height,
            width: zoneNormalized.width * size.width,
            height: zoneNormalized.height * size.height
        )
    }

    /// Rect in a flipped (top-left origin) view of `size` to a normalized rect.
    /// Returns `.zero` for an empty or invalid size.
    public static func normalize(_ rect: CGRect, in size: CGSize) -> CGRect {
        guard isUsable(size), !rect.isNull else { return .zero }
        let rectView = rect.standardized
        return CGRect(
            x: rectView.minX / size.width,
            y: rectView.minY / size.height,
            width: rectView.width / size.width,
            height: rectView.height / size.height
        )
    }

    /// Bounding box of all rects, `.null` for an empty array. Null rects are ignored.
    public static func union(_ rects: [CGRect]) -> CGRect {
        rects.reduce(CGRect.null) { $0.union($1) }
    }

    /// Keeps a normalized rect inside the unit square with at least `minSize` width and height.
    ///
    /// The rect is standardized, its size limited to `minSize...1` and its origin moved (not clipped) so the
    /// rect lies inside the unit square; the size is preserved whenever possible. Valid rects are returned
    /// unchanged. Non-finite components are replaced (origin 0, size `minSize` or 1), so the result is never NaN.
    public static func clampNormalized(_ rect: CGRect, minSize: CGFloat = 0.01) -> CGRect {
        let minimum: CGFloat = minSize.isFinite ? min(max(minSize, 0), 1) : 0.01
        if rect.isNull { return CGRect(x: 0, y: 0, width: minimum, height: minimum) }
        let standardRect = rect.standardized
        if isFinite(standardRect),
           standardRect.minX >= 0, standardRect.minY >= 0,
           standardRect.maxX <= 1, standardRect.maxY <= 1,
           standardRect.width >= minimum, standardRect.height >= minimum {
            return standardRect
        }
        let width = clampedLength(standardRect.width, minimum: minimum)
        let height = clampedLength(standardRect.height, minimum: minimum)
        let x = clampedOrigin(standardRect.minX, length: width)
        let y = clampedOrigin(standardRect.minY, length: height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - Helpers

    /// Rounds to the nearest whole point, ties upwards (`floor(v + 0.5)`).
    static func roundToWholePoint(_ value: CGFloat) -> CGFloat {
        (value + 0.5).rounded(.down)
    }

    static func isFinite(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func clampedLength(_ length: CGFloat, minimum: CGFloat) -> CGFloat {
        if length.isNaN { return minimum }
        return min(max(length, minimum), 1)
    }

    private static func clampedOrigin(_ origin: CGFloat, length: CGFloat) -> CGFloat {
        if origin.isNaN { return 0 }
        return max(0, min(origin, 1 - length))
    }
}
