import AppKit
import ZonesCore

/// Snapshot of a connected screen. Frames are Cocoa global coordinates.
struct ScreenInfo: Identifiable, Equatable {
    /// Stable identifier (display UUID), key into `AppConfig.screens`.
    let id: String
    let displayID: CGDirectDisplayID
    let name: String
    let frame: CGRect
    let visibleFrame: CGRect
    let isPrimary: Bool

    var isPortrait: Bool { frame.height > frame.width }
    var resolutionDescription: String { "\(Int(frame.width)) × \(Int(frame.height))" }
}

/// Screen lookup and coordinate conversion helpers.
@MainActor
enum Screens {
    /// Connected screens in `NSScreen.screens` order; the first one is the primary screen.
    static func all() -> [ScreenInfo] {
        NSScreen.screens.enumerated().map { index, screen in
            makeInfo(for: screen, isPrimary: index == 0)
        }
    }

    /// Stable identifier of a screen: the display UUID, which survives reboots and rearranging.
    /// Falls back to "<name>-<width>x<height>-<displayID>" when the UUID is unavailable.
    static func identifier(for screen: NSScreen) -> String {
        let displayID = displayID(of: screen)
        if let displayID, let uuid = displayUUIDString(for: displayID) {
            return uuid
        }
        let size = screen.frame.size
        return "\(screen.localizedName)-\(wholePoints(size.width))x\(wholePoints(size.height))-\(displayID ?? 0)"
    }

    static func info(for screen: NSScreen) -> ScreenInfo {
        makeInfo(for: screen, isPrimary: isPrimary(screen))
    }

    static func nsScreen(withID id: String) -> NSScreen? {
        NSScreen.screens.first { identifier(for: $0) == id }
    }

    /// Height of the primary screen (`NSScreen.screens[0]`), the reference for coordinate flipping.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// Current mouse location in Cocoa global coordinates.
    static var mouseLocation: CGPoint { NSEvent.mouseLocation }

    /// Screen under the mouse cursor (or the nearest one). nil only without screens.
    static var screenUnderMouse: ScreenInfo? {
        screen(containingCocoaPoint: mouseLocation)
    }

    /// Screen containing the point, else the nearest one. nil only without screens.
    static func screen(containingCocoaPoint point: CGPoint) -> ScreenInfo? {
        let screens = NSScreen.screens
        guard let index = indexOfScreen(containingCocoaPoint: point, inFrames: screens.map(\.frame)) else {
            return nil
        }
        return makeInfo(for: screens[index], isPrimary: index == 0)
    }

    /// Screen with the largest intersection, else the nearest one. nil only without screens.
    static func screen(containingCocoaRect rect: CGRect) -> ScreenInfo? {
        let screens = NSScreen.screens
        guard let index = indexOfScreen(containingCocoaRect: rect, inFrames: screens.map(\.frame)) else {
            return nil
        }
        return makeInfo(for: screens[index], isPrimary: index == 0)
    }

    static func toAX(_ rect: CGRect) -> CGRect {
        CoordinateConverter.flip(rect, primaryScreenHeight: primaryHeight)
    }

    static func toCocoa(_ rect: CGRect) -> CGRect {
        CoordinateConverter.flip(rect, primaryScreenHeight: primaryHeight)
    }

    static func toAX(_ point: CGPoint) -> CGPoint {
        CoordinateConverter.flip(point, primaryScreenHeight: primaryHeight)
    }

    static func toCocoa(_ point: CGPoint) -> CGPoint {
        CoordinateConverter.flip(point, primaryScreenHeight: primaryHeight)
    }

    // MARK: - Pure lookup (Cocoa global coordinates)

    /// Index of the frame containing `pointCocoa`, else of the nearest frame. nil only for no frames.
    ///
    /// Shared edges are resolved like the mouse cursor: Cocoa mouse coordinates cover `x` in
    /// `[minX, maxX)` and `y` in `(minY, maxY]` of a screen, so that test runs first. Then plain inclusive
    /// containment, then the smallest distance to a frame. Ties go to the earlier frame.
    nonisolated static func indexOfScreen(containingCocoaPoint pointCocoa: CGPoint, inFrames framesCocoa: [CGRect]) -> Int? {
        guard !framesCocoa.isEmpty else { return nil }
        guard pointCocoa.x.isFinite, pointCocoa.y.isFinite else { return 0 }

        if let index = framesCocoa.firstIndex(where: { frame in
            pointCocoa.x >= frame.minX && pointCocoa.x < frame.maxX
                && pointCocoa.y > frame.minY && pointCocoa.y <= frame.maxY
        }) {
            return index
        }
        if let index = framesCocoa.firstIndex(where: { frame in
            pointCocoa.x >= frame.minX && pointCocoa.x <= frame.maxX
                && pointCocoa.y >= frame.minY && pointCocoa.y <= frame.maxY
        }) {
            return index
        }
        var bestIndex = 0
        var bestDistance = CGFloat.infinity
        for (index, frame) in framesCocoa.enumerated() {
            let distance = distanceSquared(from: pointCocoa, to: frame)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Index of the frame with the largest intersection with `rectCocoa`, else of the frame nearest to the
    /// rect's center. nil only for no frames.
    nonisolated static func indexOfScreen(containingCocoaRect rectCocoa: CGRect, inFrames framesCocoa: [CGRect]) -> Int? {
        guard !framesCocoa.isEmpty else { return nil }
        let rect = rectCocoa.standardized
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite
        else { return 0 }

        var bestIndex: Int?
        var bestArea: CGFloat = 0
        for (index, frame) in framesCocoa.enumerated() {
            let intersection = frame.intersection(rect)
            guard !intersection.isNull else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        if let bestIndex { return bestIndex }
        return indexOfScreen(containingCocoaPoint: CGPoint(x: rect.midX, y: rect.midY), inFrames: framesCocoa)
    }

    // MARK: - Private

    private static func makeInfo(for screen: NSScreen, isPrimary: Bool) -> ScreenInfo {
        ScreenInfo(
            id: identifier(for: screen),
            displayID: displayID(of: screen) ?? 0,
            name: screen.localizedName,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            isPrimary: isPrimary
        )
    }

    private static func isPrimary(_ screen: NSScreen) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        if let id = displayID(of: screen), let primaryID = displayID(of: primary) {
            return id == primaryID
        }
        return screen === primary
    }

    /// `CGDirectDisplayID` from the screen's device description, nil if missing.
    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
        return number.uint32Value
    }

    private static func displayUUIDString(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let string = CFUUIDCreateString(kCFAllocatorDefault, uuid)
        else { return nil }
        return string as String
    }

    private nonisolated static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    private static func wholePoints(_ value: CGFloat) -> Int {
        guard value.isFinite else { return 0 }
        return Int(value.rounded())
    }
}
