import AppKit
import ApplicationServices
import ZonesCore

/// Watches global mouse events, detects window drags and snaps windows into zones.
///
/// State machine, everything on the main thread:
/// `idle` → left mouse down → `pressed` → first drag event → `tracking` → the window moved with the
/// cursor → `moving` (overlay, 30 Hz timer) → left mouse up → snap → `idle`. Drags that are not window
/// moves (resizes, text selection, excluded windows, Esc) end in `ignored` until the next mouse down.
/// A normal window of another app is tracked through the window server only: the first Accessibility call
/// happens when it really moves, so other drags never wait for the app. Windows the window server cannot
/// name are resolved through Accessibility at the first drag event. `moving` is cheap per event.
@MainActor
final class DragSnapController {
    /// Snapshot of the current drag for diagnostics (self-test, logs).
    struct Diagnostics {
        let phase: String
        let isActive: Bool
        let highlighted: [Int]
        let screenID: String?
        /// Snaps requested since the controller was created.
        let snapRequests: Int
        let lastIgnoreReason: String?
    }

    private static let escapeKeyCode: UInt16 = 53
    private static let maxTrackingAttempts = 40
    private static let timerInterval: TimeInterval = 1.0 / 30.0
    private static let primaryButtonMask = 1 << 0
    private static let secondaryButtonMask = 1 << 1
    /// Size changes up to this many points are measurement noise, not a resize.
    private static let sizeTolerance: CGFloat = 1
    /// Minimal origin change (pt) that counts as a window move.
    private static let moveThreshold: CGFloat = 1
    /// Cursor travel (pt, along either axis) from the mouse-down point before a window move counts as a
    /// drag. The window server moves a window from the first point of travel, so a click whose pointer
    /// slips a point or two must not unsnap or snap the window (like the drag threshold of Windows).
    private static let minimumDragDistance: CGFloat = 4
    /// Band (pt) around a window's edges where a mouse down can start a resize.
    private static let resizeEdgeMargin: CGFloat = 10
    /// Consecutive polls without the primary button before a missed mouse up is assumed.
    private static let releasedPollsForMouseUp = 2
    /// How long (s) the windows of an app that did not answer an Accessibility request in time are left
    /// alone. Every request to a hanging app blocks the main thread for the whole messaging timeout.
    private static let unresponsiveAppPause: TimeInterval = 5

    private let model: AppModel
    private let permission: AccessibilityPermission
    private let overlay: ZoneOverlayController
    private let snapper: WindowSnapper
    /// Keeps the right click that toggles the zones away from the app under the cursor.
    private let secondaryClicks = SecondaryClickInterceptor()

    private var monitors: [Any] = []
    private var phase: Phase = .idle
    private var timer: Timer?
    private var snapRequests = 0
    private var lastIgnoreReason: String?
    /// Apps that did not answer in time, with the system uptime until which their windows are skipped.
    private var unresponsiveUntil: [pid_t: TimeInterval] = [:]

    init(model: AppModel, permission: AccessibilityPermission, overlay: ZoneOverlayController, snapper: WindowSnapper) {
        self.model = model
        self.permission = permission
        self.overlay = overlay
        self.snapper = snapper
        secondaryClicks.onSecondaryDown = { [weak self] in
            self?.secondaryClicked()
        }
    }

    var isRunning: Bool {
        !monitors.isEmpty
    }

    /// Installs the global event monitors. Calling it again reinstalls them (key events reach global
    /// monitors only once the Accessibility permission is granted).
    func start() {
        removeMonitors()
        reset()
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .flagsChanged, .keyDown,
        ]
        guard let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            // Global monitors are called on the main thread.
            MainActor.assumeIsolated {
                self?.handle(event)
            }
        }) else {
            Log.drag.error("Could not install the global event monitor")
            return
        }
        monitors.append(token)
        // Swallows the toggling right click during drags (needs the permission; retried on restart).
        secondaryClicks.install()
        Log.drag.info("Drag snapping started")
    }

    func stop() {
        let wasRunning = isRunning
        removeMonitors()
        reset()
        secondaryClicks.uninstall()
        if overlay.isVisible {
            overlay.hide()
        }
        if wasRunning {
            Log.drag.info("Drag snapping stopped")
        }
    }

    var diagnostics: Diagnostics {
        let name: String
        var session: MoveSession?
        switch phase {
        case .idle: name = "idle"
        case .pressed: name = "pressed"
        case .tracking(let tracking): name = "tracking (\(tracking.attempts) attempts)"
        case .moving(let moveSession):
            name = "moving"
            session = moveSession
        case .ignored: name = "ignored"
        }
        return Diagnostics(
            phase: name,
            isActive: session?.isActive ?? false,
            highlighted: session?.highlighted ?? [],
            screenID: session?.screen?.id,
            snapRequests: snapRequests,
            lastIgnoreReason: lastIgnoreReason
        )
    }

    // MARK: - State

    private enum Phase {
        case idle
        case pressed(PressInfo)
        case tracking(TrackingInfo)
        case moving(MoveSession)
        case ignored
    }

    private struct PressInfo {
        let downPointAX: CGPoint
        /// Window that received the mouse down according to the window server.
        let windowIDHint: CGWindowID?
        /// Window server bounds (AX coordinates) of `windowIDHint` at mouse down, before a drag moved it.
        let windowBoundsAtPressAX: CGRect?
        let secondaryDownAtPress: Bool
    }

    /// Where movement is measured. The window server knows the real position even when the app is busy
    /// or updates its AX frame late; AX is the fallback when the window id is unknown.
    private enum FrameSource {
        case windowServer(CGWindowID)
        case accessibility
    }

    /// The window watched while it is not yet known to move.
    private enum TrackedWindow {
        /// A normal window of another app, so far known only to the window server (no Accessibility call
        /// yet). Resolved through Accessibility once it really moves.
        case windowServer(pid: pid_t, windowID: CGWindowID, boundsAtPressAX: CGRect)
        /// Resolved through Accessibility at the first drag event. `frameAX` is its AX frame then,
        /// `dragStartFramesAX` estimate the frame before the drag moved it (restore-on-unsnap check).
        case accessibility(AXWindow, frameAX: CGRect, dragStartFramesAX: [CGRect])
    }

    private struct TrackingInfo {
        let target: TrackedWindow
        let downPointAX: CGPoint
        let source: FrameSource
        /// First measurement from `source` (AX coordinates), the reference for move and resize detection.
        let initialMeasuredAX: CGRect
        var attempts: Int
        /// AX position and size are read separately, so a single AX read can see a resize from the
        /// left or top half done. Moves measured through AX are confirmed by a second read.
        var unconfirmedMove = false
        let secondaryDownAtPress: Bool
    }

    /// Outcome of looking up the AX window of a drag.
    private enum Resolution {
        case window(AXWindow, windowID: CGWindowID?)
        case notFound
        /// The app did not answer in time; its pid when known.
        case unresponsive(pid_t?)
    }

    private enum DragKind {
        case undecided
        case move
        case resize
    }

    @MainActor
    private final class MoveSession {
        let window: AXWindow
        /// Frame (AX) to remember for restore-on-unsnap when this drag snaps.
        let originalFrameAX: CGRect
        /// Pre-snap size the app did not allow during the drag; applied when the drag ends without a snap.
        let pendingRestoreSize: CGSize?
        /// Settings snapshot for this drag.
        let settings: AppSettings
        var secondaryWasDown: Bool
        var secondaryToggled = false
        var releasedPolls = 0
        var isActive = false
        var screen: ScreenInfo?
        var highlighted: [Int] = []
        var spanAnchor: [Int] = []
        var overlayShown = false
        var shownScreenID: String?
        var shownHighlighted: [Int] = []
        private var zoneFramesCache: [String: [CGRect]] = [:]
        /// Keeps App Nap from throttling the 30 Hz timer and the deferred snap of a menu bar app without
        /// visible windows. Ended when the drag ends (after the snap when there is one).
        private var activity: NSObjectProtocol?

        init(window: AXWindow, originalFrameAX: CGRect, pendingRestoreSize: CGSize?, settings: AppSettings, secondaryWasDown: Bool) {
            self.window = window
            self.originalFrameAX = originalFrameAX
            self.pendingRestoreSize = pendingRestoreSize
            self.settings = settings
            self.secondaryWasDown = secondaryWasDown
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Moving a window into a zone"
            )
        }

        /// Ends the App Nap exemption; calling it again does nothing.
        func endActivity() {
            guard let activity else { return }
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }

        /// Zone frames (Cocoa global) of a screen, computed once per drag.
        func zoneFramesCocoa(for screen: ScreenInfo, model: AppModel) -> [CGRect] {
            if let cached = zoneFramesCache[screen.id] {
                return cached
            }
            let frames = model.zoneFrames(for: screen)
            zoneFramesCache[screen.id] = frames
            return frames
        }
    }

    // MARK: - Events

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            leftMouseDown(event)
        case .leftMouseDragged:
            leftMouseDragged()
        case .leftMouseUp:
            leftMouseUp()
        case .rightMouseDown, .otherMouseDown, .flagsChanged:
            if case .moving(let session) = phase {
                evaluate(session, primaryButtonKnownDown: false)
            }
        case .keyDown:
            if event.keyCode == Self.escapeKeyCode {
                escapePressed()
            }
        default:
            break
        }
    }

    private func leftMouseDown(_ event: NSEvent) {
        reset()
        let settings = model.settings
        guard !settings.paused else {
            ignore("paused")
            return
        }
        guard permission.isTrusted else {
            ignore("accessibility permission missing")
            return
        }
        // The event's own location is exact; the class property may already be a few points further.
        let cgEvent = event.cgEvent
        let downPointAX = cgEvent?.location ?? Screens.toAX(NSEvent.mouseLocation)
        var windowIDHint: CGWindowID?
        if let rawID = cgEvent?.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent),
           rawID > 0, rawID <= Int64(UInt32.max) {
            windowIDHint = CGWindowID(rawID)
        }
        phase = .pressed(PressInfo(
            downPointAX: downPointAX,
            windowIDHint: windowIDHint,
            // Window server query (no Accessibility, well below a millisecond), taken before any drag
            // event can move the window: the reference for the restore-on-unsnap check.
            windowBoundsAtPressAX: windowIDHint.flatMap { SnapWindowList.boundsAX(ofWindow: $0) },
            secondaryDownAtPress: NSEvent.pressedMouseButtons & Self.secondaryButtonMask != 0
        ))
    }

    private func leftMouseDragged() {
        switch phase {
        case .pressed(let press):
            beginTracking(press)
        case .tracking(let tracking):
            continueTracking(tracking)
        case .moving(let session):
            evaluate(session, primaryButtonKnownDown: true)
        case .idle, .ignored:
            break
        }
    }

    private func leftMouseUp() {
        switch phase {
        case .moving(let session):
            finishMove(session)
        case .pressed, .tracking, .ignored:
            phase = .idle
        case .idle:
            break
        }
    }

    private func escapePressed() {
        switch phase {
        case .moving(let session):
            stopTimer()
            if session.overlayShown || overlay.isVisible {
                overlay.hide()
            }
            ignore("cancelled with Esc")
        case .pressed, .tracking:
            ignore("cancelled with Esc")
        case .idle, .ignored:
            break
        }
    }

    private func timerFired() {
        guard case .moving(let session) = phase else {
            stopTimer()
            return
        }
        evaluate(session, primaryButtonKnownDown: false)
    }

    // MARK: - Pressed and tracking (Accessibility calls allowed here)

    private func beginTracking(_ press: PressInfo) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let owner = press.windowIDHint.flatMap { SnapWindowList.owner(ofWindow: $0) }
        if let owner {
            if owner.pid == ownPID {
                // The editor, the settings or another window of this app.
                ignore("window of this app")
                return
            }
            if isUnresponsive(owner.pid) {
                ignore("app not responding (pid \(owner.pid))")
                return
            }
        }
        // Window server first: a normal window of another app is watched without any Accessibility call
        // until it moves, so text selection, drawing or file drags never wait for the app.
        if let hint = press.windowIDHint, let owner, owner.layer == 0, let boundsAtPressAX = press.windowBoundsAtPressAX {
            if let bundleID = NSRunningApplication(processIdentifier: owner.pid)?.bundleIdentifier,
               model.settings.excludedBundleIDs.contains(bundleID) {
                ignore("excluded app \(bundleID)")
                return
            }
            phase = .tracking(TrackingInfo(
                target: .windowServer(pid: owner.pid, windowID: hint, boundsAtPressAX: boundsAtPressAX),
                downPointAX: press.downPointAX,
                source: .windowServer(hint),
                initialMeasuredAX: boundsAtPressAX,
                attempts: 0,
                secondaryDownAtPress: press.secondaryDownAtPress
            ))
            return
        }
        beginTrackingThroughAccessibility(press, ownerPID: owner?.pid)
    }

    /// Windows the window server cannot name for the click (no hint, other window layers such as
    /// always-on-top windows) are resolved through Accessibility right away.
    private func beginTrackingThroughAccessibility(_ press: PressInfo, ownerPID: pid_t?) {
        let window: AXWindow
        let windowID: CGWindowID?
        switch resolveWindow(press) {
        case .window(let resolved, let resolvedID):
            window = resolved
            windowID = resolvedID
        case .notFound:
            ignore("no window under the cursor")
            return
        case .unresponsive(let pid):
            if let pid = pid ?? ownerPID {
                markUnresponsive(pid)
            }
            ignore("app not responding")
            return
        }
        if let bundleID = window.bundleIdentifier, model.settings.excludedBundleIDs.contains(bundleID) {
            ignore("excluded app \(bundleID)")
            return
        }
        guard window.isSnappable else {
            ignore("window is not snappable")
            return
        }
        guard let frameAX = window.frame, SnapMath.isUsable(frameAX) else {
            ignore("window frame unavailable")
            return
        }
        // Sampled right after the frame read: the cursor travel the window may already have followed.
        let cursorAX = Screens.toAX(NSEvent.mouseLocation)
        var source = FrameSource.accessibility
        var measuredAX = frameAX
        if let windowID, let boundsAX = SnapWindowList.boundsAX(ofWindow: windowID) {
            source = .windowServer(windowID)
            measuredAX = boundsAX
        }
        let boundsAtPressAX = windowID != nil && windowID == press.windowIDHint ? press.windowBoundsAtPressAX : nil
        let dragStartFramesAX = Self.dragStartEstimates(
            frameAX: frameAX,
            boundsAtPressAX: boundsAtPressAX,
            downPointAX: press.downPointAX,
            cursorAX: cursorAX
        )
        phase = .tracking(TrackingInfo(
            target: .accessibility(window, frameAX: frameAX, dragStartFramesAX: dragStartFramesAX),
            downPointAX: press.downPointAX,
            source: source,
            initialMeasuredAX: measuredAX,
            attempts: 0,
            secondaryDownAtPress: press.secondaryDownAtPress
        ))
    }

    /// Window under the mouse down point (Accessibility path). The AX hit test is checked against the
    /// window id the window server reported for the click: if the window already moved away from the down
    /// point, or the app's AX hierarchy is odd, the clicked window is looked up by id instead. Stops at the
    /// first request an app does not answer in time.
    private func resolveWindow(_ press: PressInfo) -> Resolution {
        let candidate: AXWindow?
        switch AXWindow.lookUpWindow(atAXPoint: press.downPointAX) {
        case .found(let window):
            candidate = window
        case .notFound:
            candidate = nil
        case .timedOut:
            return .unresponsive(nil)
        }
        let candidateID = candidate?.windowID
        if let candidate {
            guard let hint = press.windowIDHint, let candidateID, candidateID != hint else {
                return .window(candidate, windowID: candidateID)
            }
        }
        guard let hint = press.windowIDHint,
              let ownerPID = SnapWindowList.ownerPID(ofNormalWindow: hint),
              ownerPID != ProcessInfo.processInfo.processIdentifier
        else {
            return candidate.map { .window($0, windowID: candidateID) } ?? .notFound
        }
        let lookup = AXWindow.lookUpWindows(ofPID: ownerPID)
        if lookup.timedOut {
            return .unresponsive(ownerPID)
        }
        if let match = lookup.windows.first(where: { $0.windowID == hint }) {
            return .window(match, windowID: hint)
        }
        return candidate.map { .window($0, windowID: candidateID) } ?? .notFound
    }

    /// AX window of a window the window server reported as moving: looked up by id among the app's
    /// windows, else the app's window under the cursor (a title bar drag keeps it there). The latter also
    /// covers a click on a separate window without an AX window of its own that moves with its parent
    /// (an overlay title bar, for example); the resolved id then names the parent.
    private func resolveMovingWindow(pid: pid_t, windowID: CGWindowID, cursorAX: CGPoint) -> Resolution {
        let lookup = AXWindow.lookUpWindows(ofPID: pid)
        if lookup.timedOut {
            return .unresponsive(pid)
        }
        if let match = lookup.windows.first(where: { $0.windowID == windowID }) {
            return .window(match, windowID: windowID)
        }
        switch AXWindow.lookUpWindow(atAXPoint: cursorAX) {
        case .found(let candidate):
            // Only a window of the app that owns the tracked window.
            guard candidate.pid == pid else { return .notFound }
            return .window(candidate, windowID: candidate.windowID)
        case .notFound:
            return .notFound
        case .timedOut:
            return .unresponsive(pid)
        }
    }

    /// Estimates (AX) of a window's frame before the drag moved it, for the restore-on-unsnap check. The
    /// window server bounds at mouse down with the AX size are exact unless the app's AX origin differs
    /// from its window server origin; the AX frame moved back by the cursor travel covers those (a title
    /// bar drag moves the window with the cursor); the AX frame as read covers a drag that barely started.
    private static func dragStartEstimates(frameAX: CGRect, boundsAtPressAX: CGRect?, downPointAX: CGPoint, cursorAX: CGPoint) -> [CGRect] {
        var estimatesAX: [CGRect] = []
        if let boundsAtPressAX, sameSize(boundsAtPressAX, frameAX) {
            estimatesAX.append(CGRect(origin: boundsAtPressAX.origin, size: frameAX.size))
        }
        estimatesAX.append(frameAX.offsetBy(dx: downPointAX.x - cursorAX.x, dy: downPointAX.y - cursorAX.y))
        estimatesAX.append(frameAX)
        return estimatesAX
    }

    private func continueTracking(_ tracking: TrackingInfo) {
        var tracking = tracking
        let currentAX: CGRect?
        switch (tracking.source, tracking.target) {
        case (.windowServer(let windowID), _):
            currentAX = SnapWindowList.boundsAX(ofWindow: windowID)
        case (.accessibility, .accessibility(let window, _, _)):
            currentAX = window.frame
        case (.accessibility, .windowServer):
            currentAX = nil
        }

        if let currentAX {
            switch Self.classify(initialAX: tracking.initialMeasuredAX, currentAX: currentAX, downPointAX: tracking.downPointAX) {
            case .resize:
                ignore("window is being resized")
                return
            case .move:
                if case .accessibility = tracking.source, !tracking.unconfirmedMove {
                    tracking.unconfirmedMove = true
                    phase = .tracking(tracking)
                    return
                }
                // A click whose pointer slipped a point or two moved the window a little, but is no drag:
                // keep waiting (attempts unchanged) until the cursor travelled far enough or the button
                // goes up.
                let cursorAX = Screens.toAX(NSEvent.mouseLocation)
                guard Self.axisDistance(cursorAX, tracking.downPointAX) >= Self.minimumDragDistance else {
                    phase = .tracking(tracking)
                    return
                }
                let sizeChanged = !Self.sameSize(currentAX, tracking.initialMeasuredAX)
                beginMoving(tracking, currentAX: currentAX, sizeChanged: sizeChanged, cursorAX: cursorAX)
                return
            case .undecided:
                tracking.unconfirmedMove = false
            }
        }

        tracking.attempts += 1
        if tracking.attempts >= Self.maxTrackingAttempts {
            ignore("window did not move")
        } else {
            phase = .tracking(tracking)
        }
    }

    /// Move or resize, judged from two measurements of the same source (AX coordinates).
    private static func classify(initialAX: CGRect, currentAX: CGRect, downPointAX: CGPoint) -> DragKind {
        if !sameSize(currentAX, initialAX) {
            // A one-sided resize keeps at least two edges in place.
            if SnapMath.sharedEdgeCount(currentAX, initialAX, tolerance: sizeTolerance) >= 2 {
                return .resize
            }
            // Fewer shared edges: a symmetric (Option) or proportional (Shift) resize, which always
            // starts at an edge or corner, or a move during which the app or the system changed the size
            // (for example macOS restoring a tiled window), which starts inside the window.
            let outerBandAX = initialAX.insetBy(dx: -resizeEdgeMargin, dy: -resizeEdgeMargin)
            let innerAreaAX = initialAX.insetBy(dx: resizeEdgeMargin, dy: resizeEdgeMargin)
            let startedAtEdge = SnapMath.containsInclusive(outerBandAX, downPointAX)
                && !(innerAreaAX.width > 0 && innerAreaAX.height > 0 && innerAreaAX.contains(downPointAX))
            return startedAtEdge ? .resize : .move
        }
        let originMoved = abs(currentAX.minX - initialAX.minX) >= moveThreshold
            || abs(currentAX.minY - initialAX.minY) >= moveThreshold
        return originMoved ? .move : .undecided
    }

    private static func sameSize(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.width - b.width) <= sizeTolerance && abs(a.height - b.height) <= sizeTolerance
    }

    /// Larger of the horizontal and the vertical distance.
    private static func axisDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        max(abs(a.x - b.x), abs(a.y - b.y))
    }

    private func beginMoving(_ tracking: TrackingInfo, currentAX measuredAX: CGRect, sizeChanged measuredSizeChange: Bool, cursorAX: CGPoint) {
        let window: AXWindow
        // AX frame of the window: its size is the window's real size.
        let frameAX: CGRect
        let dragStartFramesAX: [CGRect]
        var currentAX = measuredAX
        var sizeChanged = measuredSizeChange
        switch tracking.target {
        case .windowServer(let pid, let windowID, let boundsAtPressAX):
            // First Accessibility contact with this window: it really moves now.
            let resolvedID: CGWindowID?
            switch resolveMovingWindow(pid: pid, windowID: windowID, cursorAX: cursorAX) {
            case .window(let resolved, let id):
                window = resolved
                resolvedID = id
            case .notFound:
                ignore("moving window not found through Accessibility")
                return
            case .unresponsive:
                markUnresponsive(pid)
                ignore("app not responding (pid \(pid))")
                return
            }
            guard window.isSnappable else {
                ignore("window is not snappable")
                return
            }
            guard let readAX = window.frame, SnapMath.isUsable(readAX) else {
                ignore("window frame unavailable")
                return
            }
            frameAX = readAX
            var pressBoundsAX: CGRect? = boundsAtPressAX
            if let resolvedID, resolvedID != windowID {
                // The click hit another window that moves with this one: the measurements so far belong
                // to that window, so measure the dragged window itself.
                pressBoundsAX = nil
                currentAX = SnapWindowList.boundsAX(ofWindow: resolvedID) ?? readAX
                sizeChanged = false
            }
            dragStartFramesAX = Self.dragStartEstimates(
                frameAX: readAX,
                boundsAtPressAX: pressBoundsAX,
                downPointAX: tracking.downPointAX,
                cursorAX: Screens.toAX(NSEvent.mouseLocation)
            )
        case .accessibility(let resolved, let initialFrameAX, let estimatesAX):
            window = resolved
            frameAX = initialFrameAX
            dragStartFramesAX = estimatesAX
        }

        // Window server bounds can differ from the AX frame for unusual windows; keep the AX size
        // unless the size really changed.
        let currentFrameAX = sizeChanged ? currentAX : CGRect(origin: currentAX.origin, size: frameAX.size)
        let unsnap = snapper.restoreFrameIfSnapped(
            window,
            dragStartFrames: dragStartFramesAX,
            currentFrame: currentFrameAX,
            cursorAX: cursorAX
        )
        // Without a restore the window still has its zone size; a used-up snap record knows the real one.
        let originalFrameAX = unsnap.restoredFrameAX
            ?? CGRect(origin: currentFrameAX.origin, size: unsnap.originalSize ?? currentFrameAX.size)
        let session = MoveSession(
            window: window,
            originalFrameAX: originalFrameAX,
            pendingRestoreSize: unsnap.pendingSize,
            settings: model.settings,
            secondaryWasDown: tracking.secondaryDownAtPress
        )
        phase = .moving(session)
        secondaryClicks.setActive(session.settings.secondaryButtonToggles)
        Log.drag.debug("Window move detected (pid \(window.pid), restored: \(unsnap.restoredFrameAX != nil))")
        startTimer()
        evaluate(session, primaryButtonKnownDown: true)
    }

    // MARK: - Moving (no Accessibility calls)

    /// Recomputes activation, cursor screen and highlight. Called for drag events, modifier changes,
    /// secondary or other button presses and timer ticks.
    private func evaluate(_ session: MoveSession, primaryButtonKnownDown: Bool) {
        let buttons = NSEvent.pressedMouseButtons
        if primaryButtonKnownDown || buttons & Self.primaryButtonMask != 0 {
            session.releasedPolls = 0
        } else {
            session.releasedPolls += 1
            if session.releasedPolls >= Self.releasedPollsForMouseUp {
                Log.drag.debug("Missed mouse up, finishing the drag")
                finishMove(session)
                return
            }
        }

        let settings = session.settings
        // While the event tap swallows right clicks it reports them (secondaryClicked); otherwise edge
        // detection by polling only, so an event and a timer tick cannot toggle twice.
        let secondaryDown = buttons & Self.secondaryButtonMask != 0
        if secondaryDown, !session.secondaryWasDown, settings.secondaryButtonToggles, !secondaryClicks.isIntercepting {
            session.secondaryToggled.toggle()
        }
        session.secondaryWasDown = secondaryDown

        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
        let activationHeld = flags & settings.activationModifier.flagMask != 0
        var isActive = settings.activationMode == .holdModifier ? activationHeld : !activationHeld
        if session.secondaryToggled {
            isActive.toggle()
        }
        let spanHeld = flags & settings.spanModifier.flagMask != 0

        let cursorCocoa = NSEvent.mouseLocation
        let screen = screen(containing: cursorCocoa, cached: session.screen)
        if screen?.id != session.screen?.id {
            session.spanAnchor = []
        }

        var highlighted: [Int] = []
        if isActive, let screen {
            let framesCocoa = session.zoneFramesCocoa(for: screen, model: model)
            let hits = ZoneHitTester.zones(
                at: cursorCocoa,
                in: framesCocoa,
                sensitivityRadius: CGFloat(max(0, settings.sensitivityRadius)),
                algorithm: settings.overlapAlgorithm
            )
            if spanHeld {
                // The anchor is the selection at the moment the span modifier went down (the first
                // non-empty one if the cursor was outside every zone then).
                if session.spanAnchor.isEmpty {
                    session.spanAnchor = hits
                    highlighted = hits
                } else {
                    highlighted = ZoneHitTester.combinedRange(initial: session.spanAnchor, current: hits, in: framesCocoa)
                }
            } else {
                session.spanAnchor = []
                highlighted = hits
            }
        } else {
            session.spanAnchor = []
        }

        session.isActive = isActive
        session.screen = screen
        session.highlighted = highlighted
        updateOverlay(session)
    }

    /// Screen under the cursor; the cached screen is reused while the cursor stays inside it.
    private func screen(containing cursorCocoa: CGPoint, cached: ScreenInfo?) -> ScreenInfo? {
        if let cached, SnapMath.containsInclusive(cached.frame, cursorCocoa) {
            return cached
        }
        return Screens.screen(containingCocoaPoint: cursorCocoa)
    }

    /// Touches the overlay only when screen, highlight or activation changed.
    private func updateOverlay(_ session: MoveSession) {
        if session.isActive, let screen = session.screen {
            guard !session.overlayShown
                || session.shownScreenID != screen.id
                || session.shownHighlighted != session.highlighted
            else { return }
            overlay.show(
                activeScreen: screen,
                zoneFramesCocoa: session.zoneFramesCocoa(for: screen, model: model),
                highlighted: session.highlighted
            )
            session.overlayShown = true
            session.shownScreenID = screen.id
            session.shownHighlighted = session.highlighted
        } else if session.overlayShown {
            overlay.hide()
            session.overlayShown = false
            session.shownScreenID = nil
            session.shownHighlighted = []
        }
    }

    /// Mouse up (or a missed one) while moving: snaps when zones are active and highlighted.
    private func finishMove(_ session: MoveSession) {
        stopTimer()
        secondaryClicks.setActive(false)
        phase = .idle
        if session.overlayShown || overlay.isVisible {
            overlay.hide()
        }
        guard session.isActive, !session.highlighted.isEmpty, let screen = session.screen else {
            finishWithoutSnap(session)
            return
        }

        let framesCocoa = session.zoneFramesCocoa(for: screen, model: model)
        let indices = session.highlighted.filter { framesCocoa.indices.contains($0) }
        let targetCocoa = ZoneGeometry.union(indices.map { framesCocoa[$0] })
        guard !indices.isEmpty, SnapMath.isUsable(targetCocoa) else {
            finishWithoutSnap(session)
            return
        }

        snapRequests += 1
        let snapper = self.snapper
        let window = session.window
        let originalFrameAX = session.originalFrameAX
        let screenID = screen.id
        Log.drag.debug("Snapping to zones \(indices, privacy: .public) on screen \(screenID, privacy: .public)")
        // Let the app finish its own drag handling first. The session's activity lasts until the snap ran.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                _ = snapper.snap(window, toCocoaRect: targetCocoa, originalFrame: originalFrameAX, screenID: screenID, zoneIndices: indices)
                session.endActivity()
            }
        }
    }

    /// Drag ended outside the zones: completes a restore-on-unsnap the app limited during the drag.
    private func finishWithoutSnap(_ session: MoveSession) {
        guard let size = session.pendingRestoreSize else {
            session.endActivity()
            return
        }
        let snapper = self.snapper
        let window = session.window
        // After the app finished its own drag handling, like the snap.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                snapper.completeRestore(window, size: size)
                session.endActivity()
            }
        }
    }

    /// A right click swallowed by the event tap during a drag toggles the zones.
    private func secondaryClicked() {
        guard case .moving(let session) = phase, session.settings.secondaryButtonToggles else { return }
        session.secondaryToggled.toggle()
        evaluate(session, primaryButtonKnownDown: false)
    }

    // MARK: - Helpers

    private func ignore(_ reason: String) {
        stopTimer()
        secondaryClicks.setActive(false)
        if case .moving(let session) = phase {
            session.endActivity()
        }
        phase = .ignored
        lastIgnoreReason = reason
        Log.drag.debug("Drag ignored: \(reason, privacy: .public)")
    }

    /// Back to idle; hides the overlay of a running drag.
    private func reset() {
        stopTimer()
        secondaryClicks.setActive(false)
        if case .moving(let session) = phase {
            session.endActivity()
            if session.overlayShown {
                overlay.hide()
            }
        }
        phase = .idle
    }

    /// True while an app that recently did not answer in time is left alone.
    private func isUnresponsive(_ pid: pid_t) -> Bool {
        guard let until = unresponsiveUntil[pid] else { return false }
        if ProcessInfo.processInfo.systemUptime < until { return true }
        unresponsiveUntil[pid] = nil
        return false
    }

    /// Leaves the windows of an app that did not answer an Accessibility request in time alone for a few
    /// seconds, so repeated drags of a hanging app's window do not block the main thread each time.
    private func markUnresponsive(_ pid: pid_t) {
        let now = ProcessInfo.processInfo.systemUptime
        unresponsiveUntil = unresponsiveUntil.filter { $0.value > now }
        unresponsiveUntil[pid] = now + Self.unresponsiveAppPause
        Log.drag.notice("App with pid \(pid, privacy: .public) did not answer in time, skipping its windows for \(Int(Self.unresponsiveAppPause)) s")
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: Self.timerInterval, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop.
            MainActor.assumeIsolated {
                self?.timerFired()
            }
        }
        timer.tolerance = Self.timerInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func removeMonitors() {
        for token in monitors {
            NSEvent.removeMonitor(token)
        }
        monitors.removeAll()
    }
}
