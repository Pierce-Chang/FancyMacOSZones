import AppKit
import CoreGraphics

/// Small geometry helpers shared by the snapping module. Every function works in whatever single
/// coordinate space its arguments share; callers name the space in their variables.
enum SnapMath {
    /// Finite, not null and at least 1 × 1 pt.
    static func isUsable(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite
            && rect.width >= 1 && rect.height >= 1
    }

    /// Largest absolute difference of the four edges (minX, minY, maxX, maxY).
    static func maxEdgeDeviation(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
    }

    /// Number of edges (minX, minY, maxX, maxY) that are equal within `tolerance`.
    static func sharedEdgeCount(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Int {
        [abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY)]
            .filter { $0 <= tolerance }
            .count
    }

    /// Containment including the max edges (`CGRect.contains` excludes them).
    static func containsInclusive(_ rect: CGRect, _ point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    /// Clamps `value` into `lower...upper`; returns `lower` when the range is empty.
    static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        guard upper >= lower else { return lower }
        return min(max(value, lower), upper)
    }

    /// Rounds the origin to whole points and keeps the size.
    static func roundedOrigin(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width, height: rect.height)
    }
}

/// Window server queries. Results are in Quartz global coordinates (origin top-left of the primary
/// screen, y down), the same space as the Accessibility API. No Accessibility calls are made, so these
/// stay fast even when the window's app is busy.
enum SnapWindowList {
    /// Info dictionary of one window, nil when the window server does not know the id.
    static func info(ofWindow windowID: CGWindowID) -> [String: Any]? {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]]
        else { return nil }
        return list.first
    }

    /// Current window server bounds of a window (AX / Quartz coordinates).
    static func boundsAX(ofWindow windowID: CGWindowID) -> CGRect? {
        guard let info = info(ofWindow: windowID),
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let boundsAX = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
              SnapMath.isUsable(boundsAX)
        else { return nil }
        return boundsAX
    }

    /// Process that owns a window, nil when the window is not on the normal window layer (desktop, Dock,
    /// menu bar, overlays and other system UI are never snapped).
    static func ownerPID(ofNormalWindow windowID: CGWindowID) -> pid_t? {
        guard let owner = owner(ofWindow: windowID), owner.layer == 0 else { return nil }
        return owner.pid
    }

    /// Process that owns a window and the window's layer (0 is the normal layer of document windows).
    static func owner(ofWindow windowID: CGWindowID) -> (pid: pid_t, layer: Int)? {
        guard let info = info(ofWindow: windowID),
              let layer = info[kCGWindowLayer as String] as? NSNumber,
              let number = info[kCGWindowOwnerPID as String] as? NSNumber
        else { return nil }
        return (number.int32Value, layer.intValue)
    }
}
