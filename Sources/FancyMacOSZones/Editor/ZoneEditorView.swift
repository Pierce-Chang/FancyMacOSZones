import AppKit
import Combine
import ZonesCore

/// Canvas of the zone editor: draws the zones and implements every mouse and keyboard interaction.
///
/// Coordinates with the suffix "View" are flipped view coordinates: origin top-left, y down, one unit
/// per point of the screen's work area. The editor window exactly covers `visibleFrame`, so
/// `ZoneGeometry.denormalize(_:in: bounds.size)` maps a normalized zone into this space and
/// `ZoneGeometry.normalize(_:in: bounds.size)` maps back.
///
/// Gestures (move, resize, rubber band) are previewed locally and written to the session once on
/// mouse up, so every gesture is exactly one undo step and only the touched area is redrawn.
@MainActor
final class ZoneEditorView: NSView {
    /// Pointer travel in points before a press turns into a drag.
    private static let dragThreshold: CGFloat = 3
    /// Area around a zone that its drawing can touch (border, handles).
    private static let zoneRedrawMargin: CGFloat = 8
    /// Height of the bottom strip that holds the hint line and notices.
    private static let statusAreaHeight: CGFloat = 90
    /// Consecutive arrow key nudges within this interval form one undo step.
    private static let nudgeMergeInterval: TimeInterval = 1.0

    let session: EditorSession
    /// ↩ or ⌘S.
    var onSave: (() -> Void)?
    /// Esc (or ⌘.) with nothing selected.
    var onCancel: (() -> Void)?

    private var observers: Set<AnyCancellable> = []
    private var trackingArea: NSTrackingArea?
    private var interaction: Interaction = .idle
    /// View rects that replace the session's zones while a move or resize is in progress.
    private var previewRectsView: [Int: CGRect] = [:]
    private var rubberBandView: CGRect?
    private var guidesXView: [CGFloat] = []
    private var guidesYView: [CGFloat] = []
    private var hoveredIndex: Int?
    private var splitPreview: SplitPreview?
    private var lastPointerView: CGPoint?
    private var visibleNotice: EditorNotice?
    private var noticeTask: Task<Void, Never>?
    private var nudgeRun: NudgeRun?
    private var hoverRefreshScheduled = false
    /// After an ⌥-click split the pointer sits on the new edge; no new split line until it moves.
    private var suppressSplitPreviewUntilMove = false
    /// One accessibility element per zone, reused so VoiceOver keeps its place across changes.
    private var zoneAccessibilityElements: [NSAccessibilityElement] = []
    /// Zones and selection last announced to assistive apps.
    private var announcedZones: [CGRect] = []
    private var announcedSelection: Set<Int> = []

    // MARK: - Types

    private enum Interaction {
        case idle
        /// Mouse is down; becomes a drag once the pointer travelled `dragThreshold`.
        case pressed(Press)
        case moving(Move)
        case resizing(Resize)
        case creating(Create)
    }

    private struct Press {
        enum Target {
            case zone(Int)
            case handle(Int, ResizeHandle)
            case empty
        }

        var target: Target
        var startView: CGPoint
        /// Plain click on a member of a multi-selection: on mouse up without a drag, select only it.
        var collapseSelectionTo: Int?
        /// ⌥-click: on mouse up without a drag, split here.
        var pendingSplit: SplitPreview?
        /// False after a ⇧-click removed the zone from the selection.
        var allowsDrag: Bool
        /// ⌥ over a zone: a drag draws a new zone (rubber band) instead of moving the zone, so layouts
        /// without free space (every template but Fokus) still get overlapping zones.
        var createsOnDrag = false
    }

    private struct Move {
        var indices: [Int]
        var originalRectsView: [Int: CGRect]
        var originalGroupView: CGRect
        var startView: CGPoint
    }

    private struct Resize {
        var index: Int
        var handle: ResizeHandle
        var originalRectView: CGRect
        /// Pointer minus the grabbed edges at mouse down, so the edge does not jump to the pointer.
        var grabOffset: CGSize
    }

    private struct Create {
        var startView: CGPoint
    }

    private struct SplitPreview: Equatable {
        var index: Int
        var vertically: Bool
        var positionView: CGFloat
        var isValid: Bool
    }

    private struct NudgeRun {
        var generation: Int
        var selection: Set<Int>
        var time: TimeInterval
    }

    private struct StatusLayout {
        var text: NSAttributedString
        var rect: CGRect
        var isNotice: Bool
    }

    // MARK: - Setup

    init(session: EditorSession, frame frameRect: NSRect) {
        self.session = session
        super.init(frame: frameRect)
        announcedZones = session.zones
        announcedSelection = session.selection
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Only zones and selection affect the canvas (typing a name must not redraw the screen).
        Publishers.Merge(session.$zones.dropFirst().map { _ in () }, session.$selection.dropFirst().map { _ in () })
            .sink { [weak self] in self?.sessionWillChange() }
            .store(in: &observers)
        session.$notice
            .dropFirst()
            .sink { [weak self] notice in self?.show(notice) }
            .store(in: &observers)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Session observation

    private func sessionWillChange() {
        needsDisplay = true
        scheduleHoverRefresh()
    }

    /// Re-evaluates hover, split preview and cursor after the zones changed under a resting pointer, and
    /// tells assistive apps about the change (the session publishes before it stores the new values).
    private func scheduleHoverRefresh() {
        guard !hoverRefreshScheduled else { return }
        hoverRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hoverRefreshScheduled = false
                self.refreshHover(at: self.currentPointerView(), flags: NSEvent.modifierFlags)
                self.postAccessibilityChanges()
            }
        }
    }

    private func show(_ notice: EditorNotice?) {
        guard let notice else { return }
        visibleNotice = notice
        invalidateStatusArea()
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled, let self, self.visibleNotice == notice else { return }
            self.visibleNotice = nil
            self.invalidateStatusArea()
        }
    }

    // MARK: - Geometry helpers

    private var isIdle: Bool {
        if case .idle = interaction { return true }
        return false
    }

    private var isCreating: Bool {
        if case .creating = interaction { return true }
        return false
    }

    /// Moving, resizing or drawing a rubber band (a plain press does not count).
    private var isDragging: Bool {
        switch interaction {
        case .moving, .resizing, .creating: return true
        case .idle, .pressed: return false
        }
    }

    private var resizingIndex: Int? {
        if case .resizing(let resize) = interaction { return resize.index }
        return nil
    }

    private var singleSelectedIndex: Int? {
        let selection = session.selection
        guard selection.count == 1, let index = selection.first, session.zones.indices.contains(index) else { return nil }
        return index
    }

    /// Session zones in view coordinates, without gesture previews.
    private func baseRectsView() -> [CGRect] {
        let size = bounds.size
        return session.zones.map { ZoneGeometry.denormalize($0, in: size) }
    }

    /// Zones as displayed: session zones with the active gesture's previews applied.
    private func currentRectsView() -> [CGRect] {
        var rects = baseRectsView()
        for (index, rect) in previewRectsView where rects.indices.contains(index) {
            rects[index] = rect
        }
        return rects
    }

    /// Topmost zone (highest index) containing the point, edges inclusive.
    private func topmostZoneIndex(at pointView: CGPoint, in rectsView: [CGRect]) -> Int? {
        rectsView.indices.reversed().first { index in
            let rect = rectsView[index]
            return pointView.x >= rect.minX && pointView.x <= rect.maxX && pointView.y >= rect.minY && pointView.y <= rect.maxY
        }
    }

    /// Resize handle of the single selected zone under the point: a drawn knob first (knobs of zones at the
    /// work area edge are pulled inside the canvas, away from the edge band), then a corner or edge band.
    private func resizeHandle(at pointView: CGPoint, rectsView: [CGRect]) -> (index: Int, handle: ResizeHandle)? {
        guard let index = singleSelectedIndex, rectsView.indices.contains(index) else { return nil }
        let knobHit = knobRects(around: rectsView[index])
            .filter { $0.rect.insetBy(dx: -Self.knobHitMargin, dy: -Self.knobHitMargin).contains(pointView) }
            .min { Self.axisDistance(pointView, $0.rect) < Self.axisDistance(pointView, $1.rect) }
        if let knobHit {
            return (index, knobHit.handle)
        }
        guard let handle = EditorMath.handle(at: pointView, for: rectsView[index], handleSize: EditorMath.handleSize) else {
            return nil
        }
        return (index, handle)
    }

    /// Extra margin (pt) around a drawn knob that still grabs it.
    private static let knobHitMargin: CGFloat = 2

    /// Larger of the horizontal and the vertical distance from the point to the rect's center.
    private static func axisDistance(_ pointView: CGPoint, _ rectView: CGRect) -> CGFloat {
        max(abs(pointView.x - rectView.midX), abs(pointView.y - rectView.midY))
    }

    /// The eight knobs as drawn around a zone's tile, kept on the canvas for zones at the work area edge.
    private func knobRects(around rectView: CGRect) -> [(handle: ResizeHandle, rect: CGRect)] {
        let knobSize = EditorStyle.handleKnobSize
        return EditorMath.handleRects(for: tileRect(for: rectView), handleSize: EditorMath.handleSize).map { entry in
            var knob = CGRect(x: entry.rect.midX - knobSize / 2, y: entry.rect.midY - knobSize / 2, width: knobSize, height: knobSize)
            knob.origin.x = min(max(knob.minX, bounds.minX + 1), bounds.maxX - knobSize - 1)
            knob.origin.y = min(max(knob.minY, bounds.minY + 1), bounds.maxY - knobSize - 1)
            return (entry.handle, knob)
        }
    }

    /// Event location in view coordinates, rounded to whole points and clamped to the canvas.
    private func pointerLocation(of event: NSEvent) -> CGPoint {
        clampedToCanvas(convert(event.locationInWindow, from: nil))
    }

    /// Current pointer location, nil when it is outside the canvas.
    private func currentPointerView() -> CGPoint? {
        guard let window else { return nil }
        let rawView = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard rawView.x.isFinite, rawView.y.isFinite, bounds.contains(rawView) else { return nil }
        return clampedToCanvas(rawView)
    }

    private func clampedToCanvas(_ pointView: CGPoint) -> CGPoint {
        guard pointView.x.isFinite, pointView.y.isFinite else { return CGPoint(x: bounds.midX, y: bounds.midY) }
        return CGPoint(
            x: min(max(pointView.x.rounded(), bounds.minX), bounds.maxX),
            y: min(max(pointView.y.rounded(), bounds.minY), bounds.maxY)
        )
    }

    /// False while the pointer is over another window (the toolbar), so the canvas leaves its cursor alone.
    private var isPointerOverCanvas: Bool {
        guard let window, window.isVisible else { return false }
        return NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    private func modifiers(of event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection([.command, .shift, .option, .control])
    }

    private func pixelAligned(_ value: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    // MARK: - Invalidation

    private func invalidate(_ rectView: CGRect) {
        guard EditorGeometry.isFinite(rectView) else { return }
        let clipped = rectView.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return }
        setNeedsDisplay(clipped)
    }

    private func invalidateZone(at index: Int, in rectsView: [CGRect]) {
        guard rectsView.indices.contains(index) else { return }
        invalidate(rectsView[index].insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin))
    }

    private func invalidateStatusArea() {
        invalidate(CGRect(x: bounds.minX, y: bounds.maxY - Self.statusAreaHeight, width: bounds.width, height: Self.statusAreaHeight))
    }

    /// Everything the current gesture draws: affected zones, rubber band, size badge and guides.
    private func interactionDirtyRects() -> [CGRect] {
        var rects: [CGRect] = []
        let current = currentRectsView()
        switch interaction {
        case .moving(let move):
            for index in move.indices where current.indices.contains(index) {
                rects.append(current[index].insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin))
            }
        case .resizing(let resize):
            if current.indices.contains(resize.index) {
                let rect = current[resize.index]
                rects.append(rect.insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin))
                rects.append(sizeBadgeRect(for: rect).insetBy(dx: -2, dy: -2))
            }
        case .creating:
            if let rubberBandView {
                rects.append(rubberBandView.insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin))
                rects.append(sizeBadgeRect(for: rubberBandView).insetBy(dx: -2, dy: -2))
            }
        case .idle, .pressed:
            break
        }
        for x in guidesXView {
            rects.append(CGRect(x: x - 2, y: bounds.minY, width: 4, height: bounds.height))
        }
        for y in guidesYView {
            rects.append(CGRect(x: bounds.minX, y: y - 2, width: bounds.width, height: 4))
        }
        return rects
    }

    // MARK: - Hover and cursor

    override func cursorUpdate(with event: NSEvent) {
        refreshHover(at: pointerLocation(of: event), flags: event.modifierFlags)
    }

    override func mouseMoved(with event: NSEvent) {
        let pointView = pointerLocation(of: event)
        if pointView != lastPointerView {
            suppressSplitPreviewUntilMove = false
        }
        lastPointerView = pointView
        refreshHover(at: pointView, flags: event.modifierFlags)
    }

    override func mouseEntered(with event: NSEvent) {
        refreshHover(at: pointerLocation(of: event), flags: event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        guard isIdle else { return }
        let rects = currentRectsView()
        setHovered(nil, rectsView: rects)
        setSplitPreview(nil, rectsView: rects)
    }

    /// Updates hover highlight, ⌥ split preview and cursor for a resting pointer.
    private func refreshHover(at pointView: CGPoint?, flags: NSEvent.ModifierFlags) {
        guard isIdle else { return }
        let rects = currentRectsView()
        let options = flags.intersection([.command, .shift, .option, .control])
        guard let pointView, isPointerOverCanvas else {
            setHovered(nil, rectsView: rects)
            setSplitPreview(nil, rectsView: rects)
            return
        }
        let hovered = topmostZoneIndex(at: pointView, in: rects)
        var preview: SplitPreview?
        if let hovered, options.contains(.option), !suppressSplitPreviewUntilMove {
            preview = makeSplitPreview(index: hovered, at: pointView, vertically: !options.contains(.shift), snapping: !options.contains(.command), rectsView: rects)
        }
        setHovered(hovered, rectsView: rects)
        setSplitPreview(preview, rectsView: rects)
        cursor(at: pointView, flags: options, rectsView: rects).set()
    }

    private func cursor(at pointView: CGPoint, flags: NSEvent.ModifierFlags, rectsView: [CGRect]) -> NSCursor {
        if flags.contains(.option) {
            return EditorCursors.create
        }
        if let hit = resizeHandle(at: pointView, rectsView: rectsView) {
            return EditorCursors.resize(hit.handle)
        }
        return topmostZoneIndex(at: pointView, in: rectsView) == nil ? EditorCursors.create : EditorCursors.movable
    }

    private func setHovered(_ index: Int?, rectsView: [CGRect]) {
        guard index != hoveredIndex else { return }
        if let hoveredIndex { invalidateZone(at: hoveredIndex, in: rectsView) }
        if let index { invalidateZone(at: index, in: rectsView) }
        hoveredIndex = index
    }

    private func setSplitPreview(_ preview: SplitPreview?, rectsView: [CGRect]) {
        guard preview != splitPreview else { return }
        if let splitPreview { invalidateZone(at: splitPreview.index, in: rectsView) }
        if let preview { invalidateZone(at: preview.index, in: rectsView) }
        splitPreview = preview
    }

    /// Split line for ⌥-click: at the pointer, snapped to other zones' edges, the work area edges and
    /// the zone's own center unless ⌘ is held. Invalid when a piece would be below the minimum size.
    private func makeSplitPreview(index: Int, at pointView: CGPoint, vertically: Bool, snapping: Bool, rectsView: [CGRect]) -> SplitPreview? {
        guard rectsView.indices.contains(index) else { return nil }
        let rect = rectsView[index]
        var snappedPoint = pointView
        if snapping {
            let others = rectsView.indices.filter { $0 != index }.map { rectsView[$0] }
            let candidates = EditorMath.snapCandidates(bounds: bounds, others: others)
            let snapped = EditorMath.snapPoint(
                pointView,
                candidatesX: (candidates.xs + [rect.midX]).sorted(),
                candidatesY: (candidates.ys + [rect.midY]).sorted(),
                threshold: EditorMath.snapThreshold
            )
            snappedPoint = snapped.point
        }
        let position = vertically ? snappedPoint.x : snappedPoint.y
        guard position.isFinite else { return nil }
        let lower = vertically ? rect.minX : rect.minY
        let upper = vertically ? rect.maxX : rect.maxY
        let minSize = session.minimumZoneSizePoints
        let isValid = position - lower >= minSize && upper - position >= minSize
        return SplitPreview(index: index, vertically: vertically, positionView: position, isValid: isValid)
    }

    override func flagsChanged(with event: NSEvent) {
        switch interaction {
        case .moving, .resizing, .creating:
            if let lastPointerView {
                updateDrag(to: lastPointerView, snapping: !event.modifierFlags.contains(.command))
            }
        case .idle:
            if !event.modifierFlags.contains(.option) {
                // Releasing ⌥ re-arms the split line suppressed after a split.
                suppressSplitPreviewUntilMove = false
            }
            refreshHover(at: currentPointerView(), flags: event.modifierFlags)
        case .pressed:
            break
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        if !isIdle {
            // A mouse up got lost (for example while another app took over); keep what was done.
            finishInteraction(commit: true)
        }
        let flags = modifiers(of: event)
        if flags.contains(.control) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        let pointView = pointerLocation(of: event)
        lastPointerView = pointView
        let rects = currentRectsView()
        if !flags.contains(.option) {
            setSplitPreview(nil, rectsView: rects)
        }

        if !flags.contains(.option), let hit = resizeHandle(at: pointView, rectsView: rects) {
            interaction = .pressed(Press(target: .handle(hit.index, hit.handle), startView: pointView, collapseSelectionTo: nil, pendingSplit: nil, allowsDrag: true))
            EditorCursors.resize(hit.handle).set()
            return
        }

        guard let index = topmostZoneIndex(at: pointView, in: rects) else {
            if !flags.contains(.shift) {
                session.clearSelection()
            }
            interaction = .pressed(Press(target: .empty, startView: pointView, collapseSelectionTo: nil, pendingSplit: nil, allowsDrag: true))
            EditorCursors.create.set()
            return
        }

        if flags.contains(.option) {
            // The dashed line stays where the split will happen while the button is down; dragging
            // instead draws a new zone on top.
            let preview = makeSplitPreview(index: index, at: pointView, vertically: !flags.contains(.shift), snapping: !flags.contains(.command), rectsView: rects)
            setSplitPreview(preview, rectsView: rects)
            interaction = .pressed(Press(target: .zone(index), startView: pointView, collapseSelectionTo: nil, pendingSplit: preview, allowsDrag: true, createsOnDrag: true))
            return
        }

        if flags.contains(.shift) {
            session.toggleSelection(index)
            let isSelected = session.selection.contains(index)
            interaction = .pressed(Press(target: .zone(index), startView: pointView, collapseSelectionTo: nil, pendingSplit: nil, allowsDrag: isSelected))
            return
        }

        var collapse: Int?
        if session.selection.contains(index) {
            if session.selection.count > 1 { collapse = index }
        } else {
            session.select([index])
        }
        interaction = .pressed(Press(target: .zone(index), startView: pointView, collapseSelectionTo: collapse, pendingSplit: nil, allowsDrag: true))
        EditorCursors.moving.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let pointView = pointerLocation(of: event)
        lastPointerView = pointView
        let snapping = !modifiers(of: event).contains(.command)
        switch interaction {
        case .idle:
            return
        case .pressed(let press):
            let travel = hypot(pointView.x - press.startView.x, pointView.y - press.startView.y)
            guard press.allowsDrag, travel >= Self.dragThreshold else { return }
            beginDrag(from: press)
            updateDrag(to: pointView, snapping: snapping)
        case .moving, .resizing, .creating:
            updateDrag(to: pointView, snapping: snapping)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pointView = pointerLocation(of: event)
        lastPointerView = pointView
        switch interaction {
        case .idle:
            break
        case .pressed(let press):
            interaction = .idle
            if let split = press.pendingSplit {
                performSplit(split)
            } else if let index = press.collapseSelectionTo {
                session.select([index])
            }
        case .moving, .resizing, .creating:
            finishInteraction(commit: true)
        }
        refreshHover(at: pointView, flags: event.modifierFlags)
    }

    private func beginDrag(from press: Press) {
        let rects = currentRectsView()
        setSplitPreview(nil, rectsView: rects)
        invalidateStatusArea()
        if press.createsOnDrag {
            interaction = .creating(Create(startView: press.startView))
            return
        }
        switch press.target {
        case .handle(let index, let handle):
            guard rects.indices.contains(index) else {
                interaction = .idle
                return
            }
            let rect = rects[index]
            var offset = CGSize.zero
            if handle.movesMinX { offset.width = press.startView.x - rect.minX }
            if handle.movesMaxX { offset.width = press.startView.x - rect.maxX }
            if handle.movesMinY { offset.height = press.startView.y - rect.minY }
            if handle.movesMaxY { offset.height = press.startView.y - rect.maxY }
            interaction = .resizing(Resize(index: index, handle: handle, originalRectView: rect, grabOffset: offset))
        case .zone(let index):
            if !session.selection.contains(index) {
                session.select([index])
            }
            let indices = session.sortedSelection.filter { rects.indices.contains($0) }
            guard !indices.isEmpty else {
                interaction = .idle
                return
            }
            var originals: [Int: CGRect] = [:]
            for selected in indices {
                originals[selected] = rects[selected]
            }
            let group = ZoneGeometry.union(indices.map { rects[$0] })
            guard EditorGeometry.isFinite(group) else {
                interaction = .idle
                return
            }
            interaction = .moving(Move(indices: indices, originalRectsView: originals, originalGroupView: group, startView: press.startView))
        case .empty:
            interaction = .creating(Create(startView: press.startView))
            if session.zones.isEmpty {
                needsDisplay = true
            }
        }
    }

    private func updateDrag(to pointerView: CGPoint, snapping: Bool) {
        let before = interactionDirtyRects()
        switch interaction {
        case .moving(let move):
            updateMove(move, pointerView: pointerView, snapping: snapping)
        case .resizing(let resize):
            updateResize(resize, pointerView: pointerView, snapping: snapping)
        case .creating(let create):
            updateCreate(create, pointerView: pointerView, snapping: snapping)
        case .idle, .pressed:
            return
        }
        for rect in before + interactionDirtyRects() {
            invalidate(rect)
        }
    }

    private func updateMove(_ move: Move, pointerView: CGPoint, snapping: Bool) {
        let delta = CGSize(width: pointerView.x - move.startView.x, height: pointerView.y - move.startView.y)
        var groupView = EditorMath.move(move.originalGroupView, by: delta, within: bounds)
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if snapping {
            let moving = Set(move.indices)
            let base = baseRectsView()
            let others = base.indices.filter { !moving.contains($0) }.map { base[$0] }
            let candidates = EditorMath.snapCandidates(bounds: bounds, others: others)
            let snapped = EditorMath.snapMoved(groupView, candidatesX: candidates.xs, candidatesY: candidates.ys, threshold: EditorMath.snapThreshold)
            if EditorGeometry.isFinite(snapped.rect) {
                // A snap can push the group past the work area edge; clamp and keep only guides that still touch it.
                let clamped = EditorMath.move(snapped.rect, by: .zero, within: bounds)
                groupView = clamped
                guidesX = snapped.guidesX.filter { abs($0 - clamped.minX) < 0.5 || abs($0 - clamped.maxX) < 0.5 }
                guidesY = snapped.guidesY.filter { abs($0 - clamped.minY) < 0.5 || abs($0 - clamped.maxY) < 0.5 }
            }
        }
        if EditorGeometry.isFinite(groupView) {
            let dx = groupView.minX - move.originalGroupView.minX
            let dy = groupView.minY - move.originalGroupView.minY
            previewRectsView = move.originalRectsView.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        }
        guidesXView = guidesX
        guidesYView = guidesY
        EditorCursors.moving.set()
    }

    private func updateResize(_ resize: Resize, pointerView: CGPoint, snapping: Bool) {
        let target = CGPoint(x: pointerView.x - resize.grabOffset.width, y: pointerView.y - resize.grabOffset.height)
        let minSize = session.minimumZoneSizePoints
        var rect = EditorMath.resize(resize.originalRectView, handle: resize.handle, to: target, bounds: bounds, minSize: minSize)
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if snapping {
            let base = baseRectsView()
            let others = base.indices.filter { $0 != resize.index }.map { base[$0] }
            let candidates = EditorMath.snapCandidates(bounds: bounds, others: others)
            let snapped = EditorMath.snapResized(
                rect,
                handle: resize.handle,
                candidatesX: candidates.xs,
                candidatesY: candidates.ys,
                threshold: EditorMath.snapThreshold,
                minSize: minSize
            )
            let clipped = snapped.rect.intersection(bounds)
            if EditorGeometry.isFinite(clipped), !clipped.isEmpty {
                rect = clipped
                guidesX = snapped.guidesX
                guidesY = snapped.guidesY
            }
        }
        if EditorGeometry.isFinite(rect), !rect.isEmpty {
            previewRectsView = [resize.index: rect]
        }
        guidesXView = guidesX
        guidesYView = guidesY
        EditorCursors.resize(resize.handle).set()
    }

    private func updateCreate(_ create: Create, pointerView: CGPoint, snapping: Bool) {
        var startView = create.startView
        var endView = pointerView
        var guidesX: [CGFloat] = []
        var guidesY: [CGFloat] = []
        if snapping {
            let candidates = EditorMath.snapCandidates(bounds: bounds, others: baseRectsView())
            let snappedStart = EditorMath.snapPoint(startView, candidatesX: candidates.xs, candidatesY: candidates.ys, threshold: EditorMath.snapThreshold)
            let snappedEnd = EditorMath.snapPoint(endView, candidatesX: candidates.xs, candidatesY: candidates.ys, threshold: EditorMath.snapThreshold)
            startView = snappedStart.point
            endView = snappedEnd.point
            guidesX = Array(Set(snappedStart.guidesX + snappedEnd.guidesX)).sorted()
            guidesY = Array(Set(snappedStart.guidesY + snappedEnd.guidesY)).sorted()
        }
        let rect = EditorMath.rect(from: startView, to: endView, within: bounds)
        rubberBandView = EditorGeometry.isFinite(rect) && !rect.isEmpty ? rect : nil
        guidesXView = guidesX
        guidesYView = guidesY
        EditorCursors.create.set()
    }

    /// Ends the current gesture. With `commit`, a move or resize becomes one undo step in the session
    /// and a rubber band of at least the minimum size becomes a new zone; otherwise all is discarded.
    func finishInteraction(commit: Bool) {
        let finished = interaction
        var dirty = interactionDirtyRects()
        let preview = previewRectsView
        let rubberBand = rubberBandView
        interaction = .idle
        previewRectsView = [:]
        rubberBandView = nil
        guidesXView = []
        guidesYView = []
        // Without a commit the zones jump back to their session rects, which need drawing too.
        let base = baseRectsView()
        for index in preview.keys where base.indices.contains(index) {
            dirty.append(base[index].insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin))
        }
        for rect in dirty {
            invalidate(rect)
        }
        invalidateStatusArea()
        if session.zones.isEmpty {
            needsDisplay = true
        }
        guard commit else { return }
        switch finished {
        case .moving, .resizing:
            let base = baseRectsView()
            let size = bounds.size
            var updates: [Int: CGRect] = [:]
            for (index, rectView) in preview where base.indices.contains(index) {
                if !EditorGeometry.approximatelyEqual(rectView, base[index], tolerance: 0.01) {
                    updates[index] = ZoneGeometry.normalize(rectView, in: size)
                }
            }
            session.applyGesture(updates)
        case .creating:
            guard let rubberBand else { return }
            let minSize = session.minimumZoneSizePoints
            if rubberBand.width >= minSize, rubberBand.height >= minSize {
                session.addZone(ZoneGeometry.normalize(rubberBand, in: bounds.size))
            } else {
                session.post("Zu klein: Eine Zone braucht mindestens \(Int(minSize)) × \(Int(minSize)) pt.")
            }
        case .idle, .pressed:
            break
        }
    }

    private func performSplit(_ preview: SplitPreview) {
        setSplitPreview(nil, rectsView: currentRectsView())
        let extent = preview.vertically ? bounds.width : bounds.height
        guard extent > 0 else { return }
        if session.split(zoneAt: preview.index, vertically: preview.vertically, atNormalized: preview.positionView / extent) {
            suppressSplitPreviewUntilMove = true
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if handleKeyEvent(event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, modifiers(of: event).contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        return handleKeyEvent(event) || super.performKeyEquivalent(with: event)
    }

    /// Editor shortcuts. Also used by the toolbar panel for keys it does not need itself.
    /// Returns false for keys the editor does not use.
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = modifiers(of: event)
        let isBusy = !isIdle
        if flags.contains(.command) {
            guard !flags.contains(.control), !flags.contains(.option) else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":
                if !isBusy {
                    if flags.contains(.shift) { session.redo() } else { session.undo() }
                }
                return true
            case "a":
                if !isBusy { session.selectAll() }
                return true
            case "d":
                if !isBusy { session.duplicateSelected() }
                return true
            case "s":
                if !isBusy { onSave?() }
                return true
            case ".":
                handleEscape()
                return true
            case "w":
                // Closes the editor like "Abbrechen" (asks about unsaved changes).
                if !isBusy { onCancel?() }
                return true
            case ",", "h", "m":
                // Main menu commands that would open the settings behind the editor, hide it or try to
                // minimize it. ⌘Q still quits, the app asks about unsaved changes first.
                return true
            default:
                return false
            }
        }
        switch event.keyCode {
        case 53:
            handleEscape()
            return true
        case 36, 76:
            if !isBusy { onSave?() }
            return true
        case 51, 117:
            if !isBusy {
                if session.selection.isEmpty { NSSound.beep() } else { session.deleteSelected() }
            }
            return true
        case 123, 124, 125, 126:
            if !isBusy { nudge(keyCode: event.keyCode, large: flags.contains(.shift)) }
            return true
        case 48:
            if !isBusy { session.selectAdjacent(forward: !flags.contains(.shift)) }
            return true
        default:
            return false
        }
    }

    /// Esc: cancel the running gesture, else clear the selection, else close the editor.
    private func handleEscape() {
        if !isIdle {
            finishInteraction(commit: false)
            refreshHover(at: currentPointerView(), flags: NSEvent.modifierFlags)
            return
        }
        if !session.selection.isEmpty {
            session.clearSelection()
            return
        }
        onCancel?()
    }

    override func cancelOperation(_ sender: Any?) {
        handleEscape()
    }

    /// Arrow keys move the selection by 1 pt (10 pt with ⇧). A quick series is one undo step.
    private func nudge(keyCode: UInt16, large: Bool) {
        guard !session.selection.isEmpty else {
            NSSound.beep()
            return
        }
        let step: CGFloat = large ? 10 : 1
        let delta: CGSize
        switch keyCode {
        case 123: delta = CGSize(width: -step, height: 0)
        case 124: delta = CGSize(width: step, height: 0)
        case 125: delta = CGSize(width: 0, height: step)
        default: delta = CGSize(width: 0, height: -step)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let continuesRun = nudgeRun.map { run in
            run.generation == session.historyGeneration && run.selection == session.selection && now - run.time < Self.nudgeMergeInterval
        } ?? false
        if session.moveSelected(byPoints: delta, recordUndo: !continuesRun) {
            nudgeRun = NudgeRun(generation: session.historyGeneration, selection: session.selection, time: now)
        }
    }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isIdle else { return nil }
        let pointView = pointerLocation(of: event)
        let rects = currentRectsView()
        setSplitPreview(nil, rectsView: rects)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let index = topmostZoneIndex(at: pointView, in: rects) {
            if !session.selection.contains(index) {
                session.select([index])
            }
            addZoneItems(to: menu)
        } else {
            addCanvasItems(to: menu)
        }
        return menu
    }

    private func addZoneItems(to menu: NSMenu) {
        let selectedCount = session.sortedSelection.count
        menu.addItem(menuItem("Vertikal teilen", action: #selector(splitVerticallyFromMenu(_:)), symbol: "rectangle.split.2x1"))
        menu.addItem(menuItem("Horizontal teilen", action: #selector(splitHorizontallyFromMenu(_:)), symbol: "rectangle.split.1x2"))
        if selectedCount >= 2 {
            menu.addItem(menuItem("Zusammenführen", action: #selector(mergeFromMenu(_:)), symbol: "arrow.triangle.merge"))
        }
        menu.addItem(menuItem("Duplizieren", action: #selector(duplicateFromMenu(_:)), key: "d", modifiers: .command, symbol: "plus.square.on.square"))
        menu.addItem(menuItem("Neue Zone", action: #selector(addZoneFromMenu(_:)), symbol: "plus.rectangle"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Nach vorne", action: #selector(bringToFrontFromMenu(_:)), enabled: session.canReorderSelection(toFront: true), symbol: "square.3.layers.3d.top.filled"))
        menu.addItem(menuItem("Nach hinten", action: #selector(sendToBackFromMenu(_:)), enabled: session.canReorderSelection(toFront: false), symbol: "square.3.layers.3d.bottom.filled"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Löschen", action: #selector(deleteFromMenu(_:)), key: "\u{8}", symbol: "trash"))
    }

    private func addCanvasItems(to menu: NSMenu) {
        menu.addItem(menuItem("Neue Zone", action: #selector(addZoneFromMenu(_:)), symbol: "plus.rectangle"))
        menu.addItem(menuItem("Alle auswählen", action: #selector(selectAllFromMenu(_:)), key: "a", modifiers: .command, enabled: !session.zones.isEmpty))
        menu.addItem(.separator())
        let templates = NSMenuItem(title: "Vorlage", action: nil, keyEquivalent: "")
        templates.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
        templates.submenu = templateMenu()
        menu.addItem(templates)
        menu.addItem(menuItem("Alle entfernen", action: #selector(deleteAllFromMenu(_:)), enabled: !session.zones.isEmpty, symbol: "xmark.rectangle"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Widerrufen", action: #selector(undoFromMenu(_:)), key: "z", modifiers: .command, enabled: session.canUndo, symbol: "arrow.uturn.backward"))
        menu.addItem(menuItem("Wiederholen", action: #selector(redoFromMenu(_:)), key: "z", modifiers: [.command, .shift], enabled: session.canRedo, symbol: "arrow.uturn.forward"))
    }

    private func templateMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for kind in TemplateKind.allCases {
            let kindItem = NSMenuItem(title: kind.displayName, action: nil, keyEquivalent: "")
            kindItem.image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)
            let counts = NSMenu()
            counts.autoenablesItems = false
            for count in kind.countRange {
                let item = menuItem(EditorText.zoneCount(count), action: #selector(applyTemplateFromMenu(_:)))
                item.representedObject = TemplateChoice(kind: kind, count: count)
                counts.addItem(item)
            }
            kindItem.submenu = counts
            menu.addItem(kindItem)
        }
        return menu
    }

    private struct TemplateChoice {
        var kind: TemplateKind
        var count: Int
    }

    private func menuItem(
        _ title: String,
        action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        enabled: Bool = true,
        symbol: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        item.isEnabled = enabled
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }

    @objc private func splitVerticallyFromMenu(_ sender: Any?) {
        session.split(vertically: true)
    }

    @objc private func splitHorizontallyFromMenu(_ sender: Any?) {
        session.split(vertically: false)
    }

    @objc private func mergeFromMenu(_ sender: Any?) {
        session.mergeSelected()
    }

    @objc private func duplicateFromMenu(_ sender: Any?) {
        session.duplicateSelected()
    }

    @objc private func addZoneFromMenu(_ sender: Any?) {
        session.addNewZone()
    }

    @objc private func bringToFrontFromMenu(_ sender: Any?) {
        session.bringToFront()
    }

    @objc private func sendToBackFromMenu(_ sender: Any?) {
        session.sendToBack()
    }

    @objc private func deleteFromMenu(_ sender: Any?) {
        session.deleteSelected()
    }

    @objc private func deleteAllFromMenu(_ sender: Any?) {
        session.deleteAll()
    }

    @objc private func selectAllFromMenu(_ sender: Any?) {
        session.selectAll()
    }

    @objc private func undoFromMenu(_ sender: Any?) {
        session.undo()
    }

    @objc private func redoFromMenu(_ sender: Any?) {
        session.redo()
    }

    @objc private func applyTemplateFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? TemplateChoice else { return }
        session.applyTemplate(choice.kind, count: choice.count)
    }

    // MARK: - Standard edit actions (used if the app ever gets an Edit menu)

    @objc func undo(_ sender: Any?) {
        if isIdle { session.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if isIdle { session.redo() }
    }

    override func selectAll(_ sender: Any?) {
        if isIdle { session.selectAll() }
    }

    @objc func delete(_ sender: Any?) {
        if isIdle { session.deleteSelected() }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        EditorStyle.backdrop.setFill()
        dirtyRect.fill(using: .copy)

        let rects = currentRectsView()
        let selection = session.selection
        for (index, rectView) in rects.enumerated() where needsToDraw(rectView.insetBy(dx: -Self.zoneRedrawMargin, dy: -Self.zoneRedrawMargin)) {
            drawZone(index: index, rectView: rectView, isSelected: selection.contains(index), isHovered: hoveredIndex == index)
        }
        if !isCreating, let index = singleSelectedIndex, rects.indices.contains(index) {
            drawHandles(around: rects[index])
        }
        if let resizing = resizingIndex, rects.indices.contains(resizing) {
            // The live size normally shows inside the zone; a zone too small for it gets a badge.
            let rectView = rects[resizing]
            if labelLayout(index: resizing, zoneRectView: rectView, tile: tileRect(for: rectView))?.size == nil {
                drawSizeBadge(for: rectView, isTooSmall: false)
            }
        }
        if !isDragging, let splitPreview, rects.indices.contains(splitPreview.index) {
            drawSplitPreview(splitPreview, in: rects[splitPreview.index])
        }
        if let rubberBandView {
            drawRubberBand(rubberBandView)
        }
        drawGuides()
        if rects.isEmpty, rubberBandView == nil {
            drawEmptyState()
        }
        drawStatus()
    }

    /// Drawn tile of a zone: its rect inset a little, so adjacent zones read as separate tiles.
    private func tileRect(for rectView: CGRect) -> CGRect {
        rectView.insetBy(dx: EditorStyle.tileInset, dy: EditorStyle.tileInset)
    }

    private func drawZone(index: Int, rectView: CGRect, isSelected: Bool, isHovered: Bool) {
        let tile = tileRect(for: rectView)
        guard tile.width >= 2, tile.height >= 2 else { return }
        let radius = min(EditorStyle.cornerRadius, tile.width / 4, tile.height / 4)
        let body = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
        let fill: NSColor
        if isSelected {
            fill = EditorStyle.selectedFill
        } else {
            fill = isHovered ? EditorStyle.zoneHoverFill : EditorStyle.zoneFill
        }
        fill.setFill()
        body.fill()

        let borderWidth: CGFloat = isSelected ? 2 : 1
        let borderRadius = max(radius - borderWidth / 2, 0)
        let border = NSBezierPath(roundedRect: tile.insetBy(dx: borderWidth / 2, dy: borderWidth / 2), xRadius: borderRadius, yRadius: borderRadius)
        border.lineWidth = borderWidth
        (isSelected ? EditorStyle.accent : EditorStyle.zoneBorder).setStroke()
        border.stroke()

        if let layout = labelLayout(index: index, zoneRectView: rectView, tile: tile) {
            drawLabels(layout)
        }
    }

    /// Text of a zone tile: the big number and, when there is room, the size below it.
    private struct LabelLayout {
        var number: NSAttributedString
        var numberFont: NSFont
        var numberWidth: CGFloat
        /// nil when the tile is too small for the size line.
        var size: NSAttributedString?
        var sizeWidth: CGFloat
        var gap: CGFloat
        var centerX: CGFloat
        var capTop: CGFloat
    }

    /// Lays out number and size as a group centered on their cap heights; nil if not even the number fits.
    private func labelLayout(index: Int, zoneRectView: CGRect, tile: CGRect) -> LabelLayout? {
        let numberFont = EditorStyle.numberFont(size: min(max(min(tile.width, tile.height) * 0.28, 18), 96))
        let number = NSAttributedString(string: "\(index + 1)", attributes: [
            .font: numberFont,
            .foregroundColor: EditorStyle.numberColor,
            .shadow: EditorStyle.textShadow,
        ])
        let numberWidth = number.size().width
        guard numberWidth + 8 <= tile.width, numberFont.capHeight + 8 <= tile.height else { return nil }

        let sizeFont = EditorStyle.sizeFont
        let sizeText = NSAttributedString(string: EditorText.size(of: zoneRectView), attributes: [
            .font: sizeFont,
            .foregroundColor: EditorStyle.secondaryTextColor,
            .shadow: EditorStyle.textShadow,
        ])
        let sizeWidth = sizeText.size().width
        let gap = max(7, numberFont.capHeight * 0.25)
        let combinedHeight = numberFont.capHeight + gap + sizeFont.capHeight
        let fitsSize = sizeWidth + 12 <= tile.width && combinedHeight + 16 <= tile.height
        let groupHeight = fitsSize ? combinedHeight : numberFont.capHeight
        return LabelLayout(
            number: number,
            numberFont: numberFont,
            numberWidth: numberWidth,
            size: fitsSize ? sizeText : nil,
            sizeWidth: sizeWidth,
            gap: gap,
            centerX: tile.midX,
            capTop: tile.midY - groupHeight / 2
        )
    }

    private func drawLabels(_ layout: LabelLayout) {
        draw(layout.number, font: layout.numberFont, width: layout.numberWidth, centerX: layout.centerX, capTop: layout.capTop)
        if let size = layout.size {
            let sizeTop = layout.capTop + layout.numberFont.capHeight + layout.gap
            draw(size, font: EditorStyle.sizeFont, width: layout.sizeWidth, centerX: layout.centerX, capTop: sizeTop)
        }
    }

    /// Draws single-line text so that its cap height box starts at `capTop`. In a flipped view the
    /// drawing origin is the top of the line and the baseline sits `ascender` below it.
    private func draw(_ text: NSAttributedString, font: NSFont, width: CGFloat, centerX: CGFloat, capTop: CGFloat) {
        let origin = CGPoint(x: pixelAligned(centerX - width / 2), y: pixelAligned(capTop - (font.ascender - font.capHeight)))
        text.draw(at: origin)
    }

    private func drawHandles(around rectView: CGRect) {
        for (_, knob) in knobRects(around: rectView) {
            let path = NSBezierPath(roundedRect: knob, xRadius: 2.5, yRadius: 2.5)
            EditorStyle.handleFill.setFill()
            path.fill()
            path.lineWidth = 1.5
            EditorStyle.accent.setStroke()
            path.stroke()
        }
    }

    private func drawSplitPreview(_ preview: SplitPreview, in rectView: CGRect) {
        let tile = tileRect(for: rectView)
        let path = NSBezierPath()
        if preview.vertically {
            path.move(to: CGPoint(x: preview.positionView, y: tile.minY + 6))
            path.line(to: CGPoint(x: preview.positionView, y: tile.maxY - 6))
        } else {
            path.move(to: CGPoint(x: tile.minX + 6, y: preview.positionView))
            path.line(to: CGPoint(x: tile.maxX - 6, y: preview.positionView))
        }
        path.lineWidth = 2
        path.lineCapStyle = .round
        path.setLineDash([7, 5], count: 2, phase: 0)
        (preview.isValid ? NSColor.white : EditorStyle.invalid).setStroke()
        path.stroke()
    }

    private func drawRubberBand(_ rectView: CGRect) {
        let minSize = session.minimumZoneSizePoints
        let isTooSmall = rectView.width < minSize || rectView.height < minSize
        let color = isTooSmall ? EditorStyle.invalid : EditorStyle.accent
        let radius = min(EditorStyle.cornerRadius, rectView.width / 4, rectView.height / 4)
        color.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: rectView, xRadius: radius, yRadius: radius).fill()
        let inset: CGFloat = 0.75
        let border = NSBezierPath(roundedRect: rectView.insetBy(dx: inset, dy: inset), xRadius: max(radius - inset, 0), yRadius: max(radius - inset, 0))
        border.lineWidth = 1.5
        border.setLineDash([6, 4], count: 2, phase: 0)
        color.setStroke()
        border.stroke()
        drawSizeBadge(for: rectView, isTooSmall: isTooSmall)
    }

    /// Size badge below the rect (above it at the bottom edge of the screen, inside as a last resort).
    private func sizeBadgeRect(for rectView: CGRect) -> CGRect {
        let textSize = sizeBadgeText(for: rectView).size()
        let width = ceil(textSize.width) + 14
        let height = ceil(textSize.height) + 6
        var badge = CGRect(x: rectView.midX - width / 2, y: rectView.maxY + 8, width: width, height: height)
        if badge.maxY > bounds.maxY - 4 {
            badge.origin.y = rectView.minY - height - 8
        }
        if badge.minY < bounds.minY + 4 {
            // Zone spans the full height: inside, above the bottom handle.
            badge.origin.y = rectView.maxY - height - 16
        }
        badge.origin.x = min(max(badge.minX, bounds.minX + 4), bounds.maxX - width - 4)
        return badge
    }

    private func sizeBadgeText(for rectView: CGRect) -> NSAttributedString {
        NSAttributedString(string: EditorText.size(of: rectView), attributes: [
            .font: EditorStyle.badgeFont,
            .foregroundColor: NSColor.white,
        ])
    }

    private func drawSizeBadge(for rectView: CGRect, isTooSmall: Bool) {
        let badge = sizeBadgeRect(for: rectView)
        let path = NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2)
        (isTooSmall ? EditorStyle.invalid : EditorStyle.accent).setFill()
        path.fill()
        sizeBadgeText(for: rectView).draw(at: CGPoint(x: badge.minX + 7, y: badge.minY + 3))
    }

    private func drawGuides() {
        guard !guidesXView.isEmpty || !guidesYView.isEmpty else { return }
        EditorStyle.guide.setFill()
        for x in guidesXView where x.isFinite {
            let lineX = min(max(x - 0.5, bounds.minX), bounds.maxX - 1)
            backingAlignedRect(CGRect(x: lineX, y: bounds.minY, width: 1, height: bounds.height), options: .alignAllEdgesNearest).fill(using: .sourceOver)
        }
        for y in guidesYView where y.isFinite {
            let lineY = min(max(y - 0.5, bounds.minY), bounds.maxY - 1)
            backingAlignedRect(CGRect(x: bounds.minX, y: lineY, width: bounds.width, height: 1), options: .alignAllEdgesNearest).fill(using: .sourceOver)
        }
    }

    private func drawEmptyState() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let title = NSAttributedString(string: "Noch keine Zonen", attributes: [
            .font: EditorStyle.emptyTitleFont,
            .foregroundColor: EditorStyle.numberColor,
            .paragraphStyle: paragraph,
        ])
        let body = NSAttributedString(
            string: "Ziehe auf der Fläche, um eine Zone zu erstellen, oder wähle oben eine Vorlage.\nSpeichern ohne Zonen schaltet das Einrasten auf diesem Bildschirm aus.",
            attributes: [
                .font: EditorStyle.emptyBodyFont,
                .foregroundColor: EditorStyle.secondaryTextColor,
                .paragraphStyle: paragraph,
            ]
        )
        let width = min(600, bounds.width - 48)
        guard width > 80 else { return }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let titleHeight = ceil(title.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: options).height)
        let bodyHeight = ceil(body.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: options).height)
        let spacing: CGFloat = 10
        let top = bounds.midY - (titleHeight + spacing + bodyHeight) / 2
        let x = bounds.midX - width / 2
        title.draw(with: CGRect(x: x, y: top, width: width, height: titleHeight), options: options)
        body.draw(with: CGRect(x: x, y: top + titleHeight + spacing, width: width, height: bodyHeight), options: options)
    }

    /// Bottom pill: the latest notice, else the gesture hint while nothing is being dragged.
    private func statusLayout() -> StatusLayout? {
        let maxWidth = bounds.width - 32
        if let visibleNotice {
            let text = NSAttributedString(string: visibleNotice.text, attributes: [
                .font: EditorStyle.hintFont,
                .foregroundColor: NSColor.white,
            ])
            return statusLayout(for: text, maxWidth: maxWidth, isNotice: true)
        }
        guard !isDragging else { return nil }
        for variant in EditorText.hintVariants {
            let text = NSAttributedString(string: variant, attributes: [
                .font: EditorStyle.hintFont,
                .foregroundColor: EditorStyle.secondaryTextColor,
            ])
            if let layout = statusLayout(for: text, maxWidth: maxWidth, isNotice: false) {
                return layout
            }
        }
        return nil
    }

    private func statusLayout(for text: NSAttributedString, maxWidth: CGFloat, isNotice: Bool) -> StatusLayout? {
        let textSize = text.size()
        let width = ceil(textSize.width) + 28
        let height = ceil(textSize.height) + 12
        guard width <= maxWidth, height + 18 <= Self.statusAreaHeight else { return nil }
        let rect = CGRect(x: (bounds.midX - width / 2).rounded(), y: (bounds.maxY - height - 18).rounded(), width: width, height: height)
        return StatusLayout(text: text, rect: rect, isNotice: isNotice)
    }

    private func drawStatus() {
        guard let layout = statusLayout(), needsToDraw(layout.rect) else { return }
        let radius = layout.rect.height / 2
        let path = NSBezierPath(roundedRect: layout.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        EditorStyle.pillBackground.setFill()
        path.fill()
        path.lineWidth = 1
        (layout.isNotice ? NSColor.systemOrange : EditorStyle.pillBorder).setStroke()
        path.stroke()
        layout.text.draw(at: CGPoint(x: layout.rect.minX + 14, y: layout.rect.minY + 6))
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .layoutArea
    }

    override func accessibilityLabel() -> String? {
        "Zonen-Editor"
    }

    override func accessibilityValue() -> Any? {
        EditorText.accessibilitySummary(rectsView: baseRectsView(), selection: session.sortedSelection)
    }

    override func accessibilityHelp() -> String? {
        EditorText.hintVariants.first
    }

    /// The zones as layout items (number, size, position, selection).
    override func accessibilityChildren() -> [Any]? {
        updateZoneAccessibilityElements()
        return zoneAccessibilityElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        updateZoneAccessibilityElements()
        return session.sortedSelection
            .filter { zoneAccessibilityElements.indices.contains($0) }
            .map { zoneAccessibilityElements[$0] }
    }

    private func updateZoneAccessibilityElements() {
        let rects = baseRectsView()
        while zoneAccessibilityElements.count < rects.count {
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.layoutItem)
            element.setAccessibilityParent(self)
            zoneAccessibilityElements.append(element)
        }
        if zoneAccessibilityElements.count > rects.count {
            zoneAccessibilityElements.removeLast(zoneAccessibilityElements.count - rects.count)
        }
        let selection = session.selection
        for (index, element) in zoneAccessibilityElements.enumerated() {
            let rectView = rects[index]
            element.setAccessibilityLabel("Zone \(index + 1)")
            element.setAccessibilityValue(EditorText.accessibilityGeometry(of: rectView))
            // The parent space counts y from the bottom even for a flipped view (checked: AppKit adds
            // it to the bottom-left of the parent's screen frame), so flip within the bounds.
            element.setAccessibilityFrameInParentSpace(CGRect(
                x: rectView.minX,
                y: bounds.height - rectView.maxY,
                width: rectView.width,
                height: rectView.height
            ))
            element.setAccessibilitySelected(selection.contains(index))
        }
    }

    /// Lets VoiceOver speak what ⇥, arrow keys, ⌫, ⌘D or undo changed.
    private func postAccessibilityChanges() {
        let zones = session.zones
        let selection = session.selection
        guard zones != announcedZones || selection != announcedSelection else { return }
        if zones != announcedZones {
            announcedZones = zones
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        if selection != announcedSelection {
            announcedSelection = selection
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }
}

extension ZoneEditorView: NSMenuItemValidation {
    /// Validates the standard edit actions; context menu items set their state explicitly.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)): return isIdle && session.canUndo
        case #selector(redo(_:)): return isIdle && session.canRedo
        case #selector(selectAll(_:)): return isIdle && !session.zones.isEmpty
        case #selector(delete(_:)): return isIdle && !session.selection.isEmpty
        default: return menuItem.isEnabled
        }
    }
}
