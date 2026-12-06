import AppKit
import ApplicationServices
import ZonesCore

/// Moves and resizes windows into zones and remembers pre-snap sizes.
@MainActor
final class WindowSnapper {
    /// Identifies a window across different `AXWindow` instances of the same window.
    private enum WindowKey: Hashable {
        case windowID(CGWindowID)
        case element(pid: pid_t, hash: CFHashCode)
    }

    /// What this app did to a window. Valid while the window stays where it was put.
    private struct SnapRecord {
        /// Size before the first snap of the current snapped streak (AX points).
        var originalSize: CGSize?
        /// Frame the window actually took (AX), read back after the snap.
        var snappedFrameAX: CGRect
        /// Frame that was requested (AX); re-applied once if the app drifts away from it.
        var requestedFrameAX: CGRect
        /// Target rect of the snap (Cocoa), used to check that the layout did not change since.
        var targetCocoa: CGRect
        var isResizable: Bool
        var screenID: String?
        var zoneIndices: [Int]
        var pid: pid_t
        /// Increasing counter, identifies the latest snap and orders records by age.
        var sequence: Int
    }

    /// Within this distance (pt, every edge) a window still sits at the frame it was snapped to.
    static let unchangedTolerance: CGFloat = 4
    /// Origin drift (pt) after which the snapped frame is re-applied once.
    private static let driftTolerance: CGFloat = 2
    /// Delay before the snapped frame is checked for drift.
    private static let driftCheckDelay: Duration = .milliseconds(150)
    /// Size difference (pt) below which a restore is pointless.
    private static let sizeTolerance: CGFloat = 1
    private static let recordPruneThreshold = 128
    private static let recordPruneTarget = 96

    private let model: AppModel
    private var records: [WindowKey: SnapRecord] = [:]
    private var sequence = 0

    init(model: AppModel) {
        self.model = model
    }

    // MARK: - Snapping

    /// Snaps `window` to `rect` (Cocoa global). `originalFrame` (AX) is remembered for restore-on-unsnap.
    @discardableResult
    func snap(_ window: AXWindow, toCocoaRect rect: CGRect, originalFrame: CGRect?, screenID: String?, zoneIndices: [Int]) -> Bool {
        let targetCocoa = rect.standardized
        guard SnapMath.isUsable(targetCocoa) else {
            Log.drag.error("Snap rejected: unusable target rect")
            return false
        }
        let targetAX = Screens.toAX(targetCocoa)
        let key = key(for: window)
        // A busy app may not answer the query in time. Unknown counts as resizable (or as last time): the
        // frame writes are queued and apply when the app catches up, a fixed-size window only takes the
        // position. Treating it as fixed would center the old size in the zone instead of filling it.
        let isResizable = window.isResizableIfKnown ?? records[key]?.isResizable ?? true

        let requestedAX: CGRect
        let applied: Bool
        if isResizable {
            requestedAX = targetAX
            applied = window.setFrame(targetAX)
        } else {
            // Fixed size windows are only moved: centered in the target, kept inside the work area.
            guard let size = (window.frame ?? originalFrame)?.size, size.width >= 1, size.height >= 1 else {
                Log.ax.error("Snap failed: size of non-resizable window unavailable (pid \(window.pid))")
                return false
            }
            requestedAX = centeredFrameAX(size: size, inTargetAX: targetAX, targetCocoa: targetCocoa)
            applied = window.setPosition(requestedAX.origin)
        }

        let actualAX = window.frame ?? requestedAX
        let landed = SnapMath.maxEdgeDeviation(actualAX, requestedAX) <= Self.driftTolerance
        guard applied || landed else {
            Log.ax.error("Snap failed: window of pid \(window.pid) rejected the new frame")
            records[key] = nil
            return false
        }
        if !applied {
            Log.ax.debug("Snap: an AX call failed, but the window reached the target frame")
        }

        let usableOriginal = originalFrame.flatMap { SnapMath.isUsable($0) ? $0.size : nil }
        sequence += 1
        records[key] = SnapRecord(
            originalSize: records[key]?.originalSize ?? usableOriginal,
            snappedFrameAX: actualAX,
            requestedFrameAX: requestedAX,
            targetCocoa: targetCocoa,
            isResizable: isResizable,
            screenID: screenID,
            zoneIndices: zoneIndices.sorted(),
            pid: window.pid,
            sequence: sequence
        )
        pruneRecordsIfNeeded()
        scheduleDriftCheck(window, key: key, sequence: sequence)
        Log.drag.debug("Snapped window of pid \(window.pid) to zones \(zoneIndices, privacy: .public)")
        return true
    }

    // MARK: - Restore on unsnap

    /// Result of the restore check at the start of a drag (AX coordinates).
    struct UnsnapResult {
        /// The window's frame after its pre-snap size was restored; nil when nothing was restored.
        var restoredFrameAX: CGRect?
        /// Pre-snap size of the snap record this drag used up, also when the restore was not needed or
        /// failed. The next snap must remember this size, not the zone size the window still has.
        var originalSize: CGSize?
        /// Set when the app limited the restored size during the drag (typically the height, because
        /// the window would reach below the screen). `completeRestore` applies it once the drag ended.
        var pendingSize: CGSize?
    }

    /// Called when a drag of `window` begins (frames in AX). Restores the pre-snap size if the window is
    /// still where it was snapped and the setting is on. Returns true when restored.
    @discardableResult
    func restoreSizeIfSnapped(_ window: AXWindow, currentFrame: CGRect, cursorAX: CGPoint) -> Bool {
        restoreFrameIfSnapped(window, dragStartFrames: [currentFrame], currentFrame: currentFrame, cursorAX: cursorAX)
            .restoredFrameAX != nil
    }

    /// Drag-start variant used by the drag controller (all frames AX).
    /// `dragStartFrames` are estimates of the frame before the drag moved the window (measured at mouse
    /// down, or compensated for the cursor travel); the window still sits at its snapped frame when one of
    /// them matches it. `currentFrame` (latest read, the window may already have moved with the cursor)
    /// anchors the restored frame under the cursor.
    func restoreFrameIfSnapped(_ window: AXWindow, dragStartFrames: [CGRect], currentFrame: CGRect, cursorAX: CGPoint) -> UnsnapResult {
        let key = key(for: window)
        guard let record = records[key] else { return UnsnapResult() }

        let stillSnapped = dragStartFrames.contains { frameAX in
            SnapMath.maxEdgeDeviation(frameAX, record.snappedFrameAX) <= Self.unchangedTolerance
        }
        guard stillSnapped else {
            // Moved or resized by other means since the snap: the record is stale.
            records[key] = nil
            return UnsnapResult()
        }
        guard model.settings.restoreSizeOnUnsnap else { return UnsnapResult() }

        // The window leaves its zone now, whether or not a size is restored.
        records[key] = nil
        guard let originalSize = record.originalSize, originalSize.width >= 1, originalSize.height >= 1 else {
            return UnsnapResult()
        }
        let consumed = UnsnapResult(restoredFrameAX: nil, originalSize: originalSize)
        guard SnapMath.isUsable(currentFrame) else { return consumed }
        if abs(originalSize.width - currentFrame.width) <= Self.sizeTolerance,
           abs(originalSize.height - currentFrame.height) <= Self.sizeTolerance {
            return consumed
        }

        // Keep the cursor at the same relative horizontal position inside the window, keep the top edge.
        let relativeX = SnapMath.clamp((cursorAX.x - currentFrame.minX) / currentFrame.width, 0, 1)
        let newMinX = cursorAX.x - relativeX * originalSize.width
        let restoredAX = SnapMath.roundedOrigin(CGRect(origin: CGPoint(x: newMinX, y: currentFrame.minY), size: originalSize))
        let applied = window.setFrame(restoredAX)
        let actualAX = window.frame ?? restoredAX
        let reachedSize = abs(actualAX.width - originalSize.width) <= 2 && abs(actualAX.height - originalSize.height) <= 2
        guard reachedSize else {
            // Apps keep a window inside the screen while it is dragged, so a tall window taken out of a
            // lower zone gets its full height only after the drag (see completeRestore).
            Log.ax.info("Restore on unsnap limited for pid \(window.pid): wanted \(Int(originalSize.width)) x \(Int(originalSize.height)), got \(Int(actualAX.width)) x \(Int(actualAX.height)) (applied: \(applied))")
            var limited = consumed
            limited.pendingSize = originalSize
            return limited
        }
        Log.drag.debug("Restored pre-snap size \(originalSize.width) x \(originalSize.height) for pid \(window.pid)")
        return UnsnapResult(restoredFrameAX: actualAX, originalSize: originalSize)
    }

    /// Finishes a restore-on-unsnap the app limited during the drag: gives the window its pre-snap size
    /// where it was dropped, moved up just enough to fit into the work area of its screen.
    func completeRestore(_ window: AXWindow, size: CGSize) {
        guard let currentAX = window.frame, SnapMath.isUsable(currentAX) else { return }
        if abs(currentAX.width - size.width) <= Self.sizeTolerance, abs(currentAX.height - size.height) <= Self.sizeTolerance {
            return
        }
        var targetAX = CGRect(origin: currentAX.origin, size: size)
        if let screen = Screens.screen(containingCocoaRect: Screens.toCocoa(currentAX)) {
            let workAreaAX = Screens.toAX(screen.visibleFrame)
            if targetAX.maxY > workAreaAX.maxY {
                targetAX.origin.y = max(workAreaAX.minY, workAreaAX.maxY - targetAX.height)
            }
        }
        let applied = window.setFrame(SnapMath.roundedOrigin(targetAX))
        let actualAX = window.frame ?? targetAX
        Log.ax.info("Completed restore on unsnap for pid \(window.pid): \(Int(actualAX.width)) x \(Int(actualAX.height)) (applied: \(applied))")
    }

    // MARK: - Keyboard actions

    func moveFocusedWindow(forward: Bool) {
        guard let target = keyboardTarget() else {
            NSSound.beep()
            return
        }
        let zoneFramesCocoa = target.zoneFramesCocoa
        var currentIndex = currentZoneIndexFromRecord(for: target, forward: forward)
        if currentIndex == nil {
            currentIndex = ZoneNavigator.matchingZoneIndex(windowFrame: target.frameCocoa, zoneFrames: zoneFramesCocoa)
        }

        let nextIndex: Int?
        if let currentIndex {
            nextIndex = ZoneNavigator.adjacentIndex(from: currentIndex, count: zoneFramesCocoa.count, forward: forward)
        } else {
            let centerCocoa = CGPoint(x: target.frameCocoa.midX, y: target.frameCocoa.midY)
            nextIndex = ZoneNavigator.nearestZoneIndex(to: centerCocoa, zoneFrames: zoneFramesCocoa)
        }
        guard let nextIndex, zoneFramesCocoa.indices.contains(nextIndex) else {
            NSSound.beep()
            return
        }
        let snapped = snap(
            target.window,
            toCocoaRect: zoneFramesCocoa[nextIndex],
            originalFrame: target.frameAX,
            screenID: target.screen.id,
            zoneIndices: [nextIndex]
        )
        if !snapped { NSSound.beep() }
    }

    /// 0-based zone index on the focused window's screen.
    func snapFocusedWindow(toZone index: Int) {
        guard let target = keyboardTarget() else {
            NSSound.beep()
            return
        }
        guard target.zoneFramesCocoa.indices.contains(index) else {
            NSSound.beep()
            return
        }
        dropStaleRecord(for: target)
        let snapped = snap(
            target.window,
            toCocoaRect: target.zoneFramesCocoa[index],
            originalFrame: target.frameAX,
            screenID: target.screen.id,
            zoneIndices: [index]
        )
        if !snapped { NSSound.beep() }
    }

    /// Focused window plus everything the keyboard actions need.
    private struct KeyboardTarget {
        let window: AXWindow
        let key: WindowKey
        let frameAX: CGRect
        let frameCocoa: CGRect
        let screen: ScreenInfo
        let zoneFramesCocoa: [CGRect]
    }

    private func keyboardTarget() -> KeyboardTarget? {
        let settings = model.settings
        guard !settings.paused else { return nil }
        guard let window = AXWindow.focusedWindow() else {
            Log.drag.debug("Keyboard snap: no focused window")
            return nil
        }
        if let bundleID = window.bundleIdentifier, settings.excludedBundleIDs.contains(bundleID) {
            Log.drag.debug("Keyboard snap: \(bundleID, privacy: .public) is excluded")
            return nil
        }
        guard window.isSnappable, let frameAX = window.frame, SnapMath.isUsable(frameAX) else {
            Log.drag.debug("Keyboard snap: focused window is not snappable")
            return nil
        }
        let frameCocoa = Screens.toCocoa(frameAX)
        guard let screen = Screens.screen(containingCocoaRect: frameCocoa) else { return nil }
        let zoneFramesCocoa = model.zoneFrames(for: screen)
        guard !zoneFramesCocoa.isEmpty else {
            Log.drag.debug("Keyboard snap: screen has no zones")
            return nil
        }
        return KeyboardTarget(
            window: window,
            key: key(for: window),
            frameAX: frameAX,
            frameCocoa: frameCocoa,
            screen: screen,
            zoneFramesCocoa: zoneFramesCocoa
        )
    }

    /// Zone index from the window's snap record if that record still describes the window: the window
    /// sits at its snapped frame and the zones it was snapped to are unchanged. Forward navigation continues
    /// after the last zone of a span, backward before the first one.
    private func currentZoneIndexFromRecord(for target: KeyboardTarget, forward: Bool) -> Int? {
        guard dropStaleRecord(for: target), let record = records[target.key] else { return nil }
        guard record.screenID == target.screen.id,
              !record.zoneIndices.isEmpty,
              record.zoneIndices.allSatisfy({ target.zoneFramesCocoa.indices.contains($0) })
        else { return nil }
        let unionCocoa = ZoneGeometry.union(record.zoneIndices.map { target.zoneFramesCocoa[$0] })
        guard SnapMath.isUsable(unionCocoa), SnapMath.maxEdgeDeviation(unionCocoa, record.targetCocoa) <= 1 else {
            return nil
        }
        return forward ? record.zoneIndices.last : record.zoneIndices.first
    }

    /// Removes the record when the window no longer sits at its snapped frame.
    /// Returns true when a valid record remains.
    @discardableResult
    private func dropStaleRecord(for target: KeyboardTarget) -> Bool {
        guard let record = records[target.key] else { return false }
        guard SnapMath.maxEdgeDeviation(record.snappedFrameAX, target.frameAX) <= Self.unchangedTolerance else {
            records[target.key] = nil
            return false
        }
        return true
    }

    // MARK: - Helpers

    private func key(for window: AXWindow) -> WindowKey {
        if let windowID = window.windowID, windowID != 0 {
            return .windowID(windowID)
        }
        return .element(pid: window.pid, hash: CFHash(window.element))
    }

    /// Frame of `size` centered in the target (AX), shifted to stay inside the work area of the target
    /// screen where it fits. A window taller than the work area keeps its title bar at the top.
    private func centeredFrameAX(size: CGSize, inTargetAX targetAX: CGRect, targetCocoa: CGRect) -> CGRect {
        var originAX = CGPoint(x: targetAX.midX - size.width / 2, y: targetAX.midY - size.height / 2)
        if let screen = Screens.screen(containingCocoaRect: targetCocoa) {
            let workAreaAX = Screens.toAX(screen.visibleFrame)
            originAX.x = SnapMath.clamp(originAX.x, workAreaAX.minX, workAreaAX.maxX - size.width)
            originAX.y = SnapMath.clamp(originAX.y, workAreaAX.minY, workAreaAX.maxY - size.height)
        }
        return SnapMath.roundedOrigin(CGRect(origin: originAX, size: size))
    }

    /// Apps that finish their own drag handling after the mouse up can move the window back a little.
    /// Checks once after a short delay and re-applies the frame once.
    private func scheduleDriftCheck(_ window: AXWindow, key: WindowKey, sequence: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.driftCheckDelay)
            self?.checkDrift(window, key: key, sequence: sequence)
        }
    }

    private func checkDrift(_ window: AXWindow, key: WindowKey, sequence: Int) {
        guard var record = records[key], record.sequence == sequence else { return }
        // A new drag of the window may already be running: never fight the user.
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        guard let currentAX = window.frame else { return }
        let drift = max(abs(currentAX.minX - record.snappedFrameAX.minX), abs(currentAX.minY - record.snappedFrameAX.minY))
        guard drift > Self.driftTolerance else { return }

        Log.drag.debug("Window of pid \(window.pid) drifted \(drift) pt after the snap, re-applying")
        if record.isResizable {
            window.setFrame(record.requestedFrameAX)
        } else {
            window.setPosition(record.requestedFrameAX.origin)
        }
        record.snappedFrameAX = window.frame ?? record.requestedFrameAX
        records[key] = record
    }

    /// Keeps the record table small: drops records of terminated apps, then the oldest ones.
    private func pruneRecordsIfNeeded() {
        guard records.count > Self.recordPruneThreshold else { return }
        records = records.filter { NSRunningApplication(processIdentifier: $0.value.pid) != nil }
        guard records.count > Self.recordPruneTarget else { return }
        let oldestFirst = records.sorted { $0.value.sequence < $1.value.sequence }
        for (key, _) in oldestFirst.prefix(records.count - Self.recordPruneTarget) {
            records[key] = nil
        }
    }
}
