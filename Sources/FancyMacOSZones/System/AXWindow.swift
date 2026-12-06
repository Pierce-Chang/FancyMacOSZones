import AppKit
import ApplicationServices

/// Private HIServices function that returns the `CGWindowID` backing an AX window element.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Accessibility wrapper around a window of another application.
/// All frames are AX/Quartz global coordinates (origin top-left of the primary screen, y down).
@MainActor
final class AXWindow {
    let element: AXUIElement
    let pid: pid_t

    init(element: AXUIElement, pid: pid_t) {
        self.element = element
        self.pid = pid
    }

    /// Sets the global AX messaging timeout so unresponsive apps cannot block the main thread for long.
    static func configureMessagingTimeout(_ seconds: Float = 0.5) {
        // 0 resets to the system default; negative or NaN values are invalid arguments.
        let timeout = seconds.isFinite ? max(0, seconds) : 0
        let error = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), timeout)
        if error != .success {
            Log.ax.error("Setting the AX messaging timeout failed: \(error.logName, privacy: .public)")
        }
    }

    /// Outcome of a window lookup that tells a missing window apart from an app that did not answer.
    enum Lookup {
        case found(AXWindow)
        case notFound
        /// The app did not answer within the messaging timeout (`cannotComplete`): it is busy or hangs.
        case timedOut
    }

    /// Topmost window of another process at `point` (AX coordinates). Never returns windows of this process.
    static func window(atAXPoint point: CGPoint) -> AXWindow? {
        if case .found(let window) = lookUpWindow(atAXPoint: point) {
            return window
        }
        return nil
    }

    /// `window(atAXPoint:)` that reports an app that did not answer in time. After such a timeout no further
    /// request is sent (the window list fallback would message the same app again and wait once more).
    static func lookUpWindow(atAXPoint point: CGPoint) -> Lookup {
        let pointAX = point
        guard pointAX.x.isFinite, pointAX.y.isFinite else { return .notFound }
        let ownPID = ProcessInfo.processInfo.processIdentifier

        var hitElement: AXUIElement?
        let hitError = AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(pointAX.x), Float(pointAX.y), &hitElement
        )
        if hitError == .success, let hitElement {
            let hitPID = AXAccess.pid(of: hitElement)
            if hitPID == ownPID {
                // One of our own windows is on top. A real window of ours means the user is dragging it;
                // a click-through window (overlay) must not hide the window underneath.
                if ownMouseAcceptingWindowContains(pointAX: pointAX) { return .notFound }
            } else if let windowElement = resolveWindowElement(from: hitElement) {
                let windowPID = AXAccess.pid(of: windowElement) ?? hitPID
                if let windowPID {
                    return windowPID == ownPID ? .notFound : .found(AXWindow(element: windowElement, pid: windowPID))
                }
            }
        } else if hitError == .cannotComplete {
            Log.ax.debug("AX hit test timed out")
            return .timedOut
        } else {
            Log.ax.debug("AX hit test failed: \(hitError.logName, privacy: .public)")
        }
        return windowFromWindowList(atAXPoint: pointAX, ownPID: ownPID)
    }

    /// Focused window of the frontmost application (not this process), if any.
    static func focusedWindow() -> AXWindow? {
        let ownPID = ProcessInfo.processInfo.processIdentifier

        if let appElement = AXAccess.element(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute),
           let appPID = AXAccess.pid(of: appElement),
           appPID != ownPID,
           let windowElement = AXAccess.element(appElement, kAXFocusedWindowAttribute) {
            let windowPID = AXAccess.pid(of: windowElement) ?? appPID
            if windowPID != ownPID {
                return AXWindow(element: windowElement, pid: windowPID)
            }
        }

        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return nil }
        let appPID = frontmost.processIdentifier
        guard appPID > 0, appPID != ownPID else { return nil }
        let appElement = AXUIElementCreateApplication(appPID)
        guard let windowElement = AXAccess.element(appElement, kAXFocusedWindowAttribute)
            ?? AXAccess.element(appElement, kAXMainWindowAttribute)
        else { return nil }
        return AXWindow(element: windowElement, pid: appPID)
    }

    /// All AX windows of a process (current Space only, as reported by the app). Empty for this process.
    static func windows(ofPID pid: pid_t) -> [AXWindow] {
        lookUpWindows(ofPID: pid).windows
    }

    /// `windows(ofPID:)` plus whether the app did not answer in time (then `windows` is empty).
    static func lookUpWindows(ofPID pid: pid_t) -> (windows: [AXWindow], timedOut: Bool) {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return ([], false) }
        let appElement = AXUIElementCreateApplication(pid)
        let (value, error) = AXAccess.copyValue(appElement, kAXWindowsAttribute)
        guard let value else {
            if error != .success, error != .noValue {
                Log.ax.debug("Reading windows of pid \(pid, privacy: .public) failed: \(error.logName, privacy: .public)")
            }
            return ([], error == .cannotComplete)
        }
        guard CFGetTypeID(value) == CFArrayGetTypeID(), let items = value as? [AnyObject] else { return ([], false) }
        let windows = items.compactMap { item -> AXWindow? in
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return AXWindow(element: unsafeBitCast(item, to: AXUIElement.self), pid: pid)
        }
        return (windows, false)
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        let error = _AXUIElementGetWindow(element, &id)
        guard error == .success, id != kCGNullWindowID else { return nil }
        return id
    }

    var bundleIdentifier: String? {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    var title: String? {
        AXAccess.string(element, kAXTitleAttribute)
    }

    /// AX role, e.g. "AXWindow".
    var role: String? {
        AXAccess.string(element, kAXRoleAttribute)
    }

    /// AX subrole, e.g. "AXStandardWindow"; nil when the window has none.
    var subrole: String? {
        AXAccess.string(element, kAXSubroleAttribute)
    }

    var isMinimized: Bool {
        AXAccess.bool(element, kAXMinimizedAttribute) == true
    }

    /// Native macOS full screen (own Space).
    var isFullScreen: Bool {
        AXAccess.bool(element, AXAccess.fullScreenAttribute) == true
    }

    /// Current frame in AX coordinates, nil if unavailable.
    var frame: CGRect? {
        AXAccess.frame(of: element)
    }

    /// False also when the app did not answer in time; see `isResizableIfKnown`.
    var isResizable: Bool {
        isResizableIfKnown ?? false
    }

    /// Whether the size can be set; nil when the app did not answer in time (busy), so a caller can tell
    /// "fixed size" apart from "unknown".
    var isResizableIfKnown: Bool? {
        AXAccess.settable(element, kAXSizeAttribute)
    }

    /// Standard, movable, not minimized, not full screen.
    var isSnappable: Bool {
        guard role == kAXWindowRole else { return false }
        if let subrole, !subrole.isEmpty,
           subrole != kAXStandardWindowSubrole, subrole != kAXDialogSubrole {
            return false
        }
        if isFullScreen || isMinimized { return false }
        return AXAccess.isSettable(element, kAXPositionAttribute)
    }

    /// Applies `rect` (AX coordinates): size, position, size again. The size is re-applied because size
    /// constraints change when a window crosses screens. "AXEnhancedUserInterface" is switched off for the
    /// duration, otherwise Chromium, Electron and VoiceOver enhanced apps animate and ignore frames.
    /// Returns true if the position call and at least one size call succeeded (false for windows that
    /// cannot be resized; use `setPosition(_:)` for those).
    @discardableResult
    func setFrame(_ rect: CGRect) -> Bool {
        let targetAX = rect.standardized
        guard targetAX.origin.x.isFinite, targetAX.origin.y.isFinite,
              targetAX.width.isFinite, targetAX.height.isFinite,
              targetAX.width > 0, targetAX.height > 0
        else {
            Log.ax.error("Refusing to apply invalid frame \(String(describing: rect), privacy: .public)")
            return false
        }

        let appElement = pid > 0 ? AXUIElementCreateApplication(pid) : nil
        let enhancedUI = appElement.map { AXAccess.bool($0, AXAccess.enhancedUserInterfaceAttribute) == true } ?? false
        if enhancedUI, let appElement {
            AXAccess.setBool(appElement, AXAccess.enhancedUserInterfaceAttribute, false)
        }
        defer {
            if enhancedUI, let appElement {
                AXAccess.setBool(appElement, AXAccess.enhancedUserInterfaceAttribute, true)
            }
        }

        let firstSizeOK = setSize(targetAX.size)
        let positionOK = setPosition(targetAX.origin)
        let secondSizeOK = setSize(targetAX.size)
        let success = positionOK && (firstSizeOK || secondSizeOK)
        if !success {
            Log.ax.info("setFrame incomplete for pid \(self.pid, privacy: .public): position \(positionOK, privacy: .public), size \(firstSizeOK, privacy: .public)/\(secondSizeOK, privacy: .public)")
        }
        return success
    }

    @discardableResult
    func setPosition(_ point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        var pointAX = point
        guard let value = AXValueCreate(.cgPoint, &pointAX) else { return false }
        let error = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        if error != .success {
            Log.ax.debug("Setting position failed for pid \(self.pid, privacy: .public): \(error.logName, privacy: .public)")
        }
        return error == .success
    }

    @discardableResult
    func setSize(_ size: CGSize) -> Bool {
        guard size.width.isFinite, size.height.isFinite, size.width >= 0, size.height >= 0 else { return false }
        var sizeAX = size
        guard let value = AXValueCreate(.cgSize, &sizeAX) else { return false }
        let error = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        if error != .success {
            Log.ax.debug("Setting size failed for pid \(self.pid, privacy: .public): \(error.logName, privacy: .public)")
        }
        return error == .success
    }

    func isSameWindow(as other: AXWindow) -> Bool {
        CFEqual(element, other.element)
    }

    // MARK: - Window resolution

    /// The window that owns `element`: the element itself, its `AXWindow` attribute, or the nearest
    /// ancestor with role `AXWindow` (at most 25 levels).
    private static func resolveWindowElement(from element: AXUIElement) -> AXUIElement? {
        if AXAccess.string(element, kAXRoleAttribute) == kAXWindowRole { return element }
        if let window = AXAccess.element(element, kAXWindowAttribute) { return window }
        var current = element
        for _ in 0..<25 {
            guard let parent = AXAccess.element(current, kAXParentAttribute) else { return nil }
            if AXAccess.string(parent, kAXRoleAttribute) == kAXWindowRole { return parent }
            current = parent
        }
        return nil
    }

    /// True if a visible window of this process that receives mouse events covers the point.
    private static func ownMouseAcceptingWindowContains(pointAX: CGPoint) -> Bool {
        let pointCocoa = Screens.toCocoa(pointAX)
        return NSApplication.shared.windows.contains { window in
            window.isVisible && !window.ignoresMouseEvents && window.alphaValue > 0
                && window.frame.contains(pointCocoa)
        }
    }

    /// Fallback hit test through the window server: the frontmost normal-level window of another process
    /// containing the point, matched to its AX element by window id, else by frame (±2 pt).
    private static func windowFromWindowList(atAXPoint pointAX: CGPoint, ownPID: pid_t) -> Lookup {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID),
              let infoList = rawList as? [[String: Any]]
        else { return .notFound }

        for info in infoList {
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
                  let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha > 0,
                  let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID > 0, ownerPID != ownPID,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let boundsAX = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  boundsAX.contains(pointAX)
            else { continue }

            let windowNumber = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            return matchWindow(ofPID: ownerPID, windowNumber: windowNumber, boundsAX: boundsAX)
        }
        return .notFound
    }

    private static func matchWindow(ofPID pid: pid_t, windowNumber: CGWindowID?, boundsAX: CGRect) -> Lookup {
        let lookup = lookUpWindows(ofPID: pid)
        if lookup.timedOut { return .timedOut }
        let candidates = lookup.windows
        if let windowNumber, windowNumber != kCGNullWindowID,
           let match = candidates.first(where: { $0.windowID == windowNumber }) {
            return .found(match)
        }
        let tolerance: CGFloat = 2
        let match = candidates.first { candidate in
            guard let frameAX = candidate.frame else { return false }
            return abs(frameAX.minX - boundsAX.minX) <= tolerance
                && abs(frameAX.minY - boundsAX.minY) <= tolerance
                && abs(frameAX.width - boundsAX.width) <= tolerance
                && abs(frameAX.height - boundsAX.height) <= tolerance
        }
        return match.map { .found($0) } ?? .notFound
    }
}

// MARK: - Type-checked AX attribute access

/// Low-level attribute helpers. Every CF value is type-checked before it is used, errors become nil.
private enum AXAccess {
    static let fullScreenAttribute = "AXFullScreen"
    static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"

    static func copyValue(_ element: AXUIElement, _ attribute: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyValue(element, attribute).value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let value = copyValue(element, attribute).value,
              CFGetTypeID(value) == CFStringGetTypeID()
        else { return nil }
        return value as? String
    }

    /// Accepts CFBoolean and CFNumber values.
    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        guard let value = copyValue(element, attribute).value else { return nil }
        let typeID = CFGetTypeID(value)
        if typeID == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeBitCast(value, to: CFBoolean.self))
        }
        if typeID == CFNumberGetTypeID() {
            return (value as? NSNumber)?.boolValue
        }
        return nil
    }

    @discardableResult
    static func setBool(_ element: AXUIElement, _ attribute: String, _ newValue: Bool) -> Bool {
        guard let value: CFBoolean = newValue ? kCFBooleanTrue : kCFBooleanFalse else { return false }
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        if error != .success {
            Log.ax.debug("Setting \(attribute, privacy: .public) failed: \(error.logName, privacy: .public)")
        }
        return error == .success
    }

    /// False on any error.
    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        settable(element, attribute) == true
    }

    /// nil when the app did not answer in time (`cannotComplete`), false for other errors.
    static func settable(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        switch error {
        case .success: return settable.boolValue
        case .cannotComplete: return nil
        default: return false
        }
    }

    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    static func point(from value: CFTypeRef) -> CGPoint? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeBitCast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    static func size(from value: CFTypeRef) -> CGSize? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeBitCast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Position and size in one round trip, with a per-attribute fallback for apps that do not answer
    /// the batched request. A timeout (`cannotComplete`) is not retried, the app is unresponsive.
    static func frame(of element: AXUIElement) -> CGRect? {
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values)
        if error == .success, let items = values as? [AnyObject], items.count == 2,
           let position = point(from: items[0]), let size = size(from: items[1]) {
            return makeFrame(position: position, size: size)
        }
        if error == .cannotComplete {
            Log.ax.debug("Reading frame timed out")
            return nil
        }
        guard let positionValue = copyValue(element, kAXPositionAttribute).value,
              let position = point(from: positionValue),
              let sizeValue = copyValue(element, kAXSizeAttribute).value,
              let size = size(from: sizeValue)
        else { return nil }
        return makeFrame(position: position, size: size)
    }

    private static func makeFrame(position: CGPoint, size: CGSize) -> CGRect? {
        guard position.x.isFinite, position.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width >= 0, size.height >= 0
        else { return nil }
        return CGRect(origin: position, size: size)
    }
}

private extension AXError {
    /// Readable name for log messages.
    var logName: String {
        switch self {
        case .success: return "success"
        case .failure: return "failure"
        case .illegalArgument: return "illegalArgument"
        case .invalidUIElement: return "invalidUIElement"
        case .invalidUIElementObserver: return "invalidUIElementObserver"
        case .cannotComplete: return "cannotComplete"
        case .attributeUnsupported: return "attributeUnsupported"
        case .actionUnsupported: return "actionUnsupported"
        case .notificationUnsupported: return "notificationUnsupported"
        case .notImplemented: return "notImplemented"
        case .notificationAlreadyRegistered: return "notificationAlreadyRegistered"
        case .notificationNotRegistered: return "notificationNotRegistered"
        case .apiDisabled: return "apiDisabled"
        case .noValue: return "noValue"
        case .parameterizedAttributeUnsupported: return "parameterizedAttributeUnsupported"
        case .notEnoughPrecision: return "notEnoughPrecision"
        @unknown default: return "AXError \(rawValue)"
        }
    }
}
