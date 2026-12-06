import AppKit
import ZonesCore

/// Short feedback shown on the editor canvas, e.g. why an action had no effect.
struct EditorNotice: Equatable {
    let id = UUID()
    let text: String
}

/// State of one zone editor run: zones, selection, layout name and undo history.
///
/// Zones are normalized to the screen's work area (unit square of `visibleFrame`, origin top-left,
/// y down) and their array order is the zone number (index + 1). Discrete operations record their own
/// undo checkpoint. Continuous canvas gestures record exactly one checkpoint per gesture through
/// `applyGesture(_:)`, or call `checkpoint()` once and then `updateZone(at:to:)` / `updateZones(_:)`.
@MainActor
final class EditorSession: ObservableObject {
    /// Maximum number of undo steps (and redo steps).
    static let historyLimit = 100

    /// Normalized zones in zone number order.
    @Published private(set) var zones: [CGRect]
    /// Indices into `zones`.
    @Published private(set) var selection: Set<Int> = []
    /// Layout name as typed in the toolbar.
    @Published var name: String
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Latest feedback message for the canvas (a new value for every message).
    @Published private(set) var notice: EditorNotice?

    let screenID: String
    /// Size of the screen's work area (`visibleFrame`) in points. The editor canvas has exactly this size.
    private(set) var screenSize: CGSize
    /// The custom layout being edited; nil when saving creates a new layout.
    let editingCustomID: UUID?
    /// Name of the edited layout (or the proposed name of a new one) when the editor opened.
    let initialName: String

    /// Incremented on every undo history change. Lets the canvas merge consecutive keyboard nudges
    /// into a single undo step.
    private(set) var historyGeneration = 0

    private let model: AppModel
    private let initialZones: [CGRect]
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    private struct Snapshot {
        var zones: [CGRect]
        var selection: Set<Int>
    }

    private static let unitSquare = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Offset of duplicated zones, as a fraction of the work area.
    private static let duplicateOffset: CGFloat = 0.02

    init(model: AppModel, screenID: String, screenSize: CGSize, zones: [CGRect], name: String, editingCustomID: UUID?) {
        let cleanZones = zones.filter(EditorGeometry.isFinite).map { ZoneGeometry.clampNormalized($0) }
        self.model = model
        self.screenID = screenID
        self.screenSize = screenSize
        self.zones = cleanZones
        self.initialZones = cleanZones
        self.name = name
        self.initialName = name
        self.editingCustomID = editingCustomID
    }

    /// Follows a changed work area of the screen. The zones are normalized and stay as they are.
    func updateScreenSize(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        screenSize = size
    }

    // MARK: - Derived state

    /// True when zones or name differ from the state the editor opened with.
    var hasChanges: Bool {
        zones != initialZones || trimmedName != initialName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Name used in dialogs: the typed name, else the initial one.
    var displayName: String {
        let typed = trimmedName
        if !typed.isEmpty { return typed }
        let initial = initialName.trimmingCharacters(in: .whitespacesAndNewlines)
        return initial.isEmpty ? "Neues Layout" : initial
    }

    /// Smallest zone edge in points. At least `EditorMath.minimumZoneSize` and never below the 1 %
    /// that `ZoneGeometry.clampNormalized` enforces when the layout is loaded again.
    var minimumZoneSizePoints: CGFloat {
        let longestSide = max(screenSize.width, screenSize.height)
        return max(EditorMath.minimumZoneSize, (longestSide * 0.01).rounded(.up))
    }

    /// Selected indices that exist, ascending.
    var sortedSelection: [Int] {
        selection.filter { zones.indices.contains($0) }.sorted()
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Undo history

    /// Records the current zones and selection as an undo step and clears the redo stack.
    func checkpoint() {
        undoStack.append(currentSnapshot)
        if undoStack.count > Self.historyLimit {
            undoStack.removeFirst(undoStack.count - Self.historyLimit)
        }
        redoStack.removeAll()
        historyDidChange()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot)
        if redoStack.count > Self.historyLimit {
            redoStack.removeFirst(redoStack.count - Self.historyLimit)
        }
        restore(previous)
        historyDidChange()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot)
        if undoStack.count > Self.historyLimit {
            undoStack.removeFirst(undoStack.count - Self.historyLimit)
        }
        restore(next)
        historyDidChange()
    }

    /// Restores and drops the most recent checkpoint without making it redoable (cancelled gesture).
    func revertToLastCheckpoint() {
        guard let previous = undoStack.popLast() else { return }
        restore(previous)
        historyDidChange()
    }

    private var currentSnapshot: Snapshot {
        Snapshot(zones: zones, selection: selection)
    }

    private func restore(_ snapshot: Snapshot) {
        zones = snapshot.zones
        selection = snapshot.selection.filter { snapshot.zones.indices.contains($0) }
    }

    private func historyDidChange() {
        historyGeneration &+= 1
        let undoAvailable = !undoStack.isEmpty
        let redoAvailable = !redoStack.isEmpty
        if canUndo != undoAvailable { canUndo = undoAvailable }
        if canRedo != redoAvailable { canRedo = redoAvailable }
    }

    // MARK: - Selection

    func select(_ indices: Set<Int>) {
        let valid = indices.filter { zones.indices.contains($0) }
        if valid != selection { selection = valid }
    }

    /// Adds the zone to the selection or removes it (⇧-click).
    func toggleSelection(_ index: Int) {
        guard zones.indices.contains(index) else { return }
        if selection.contains(index) {
            selection.remove(index)
        } else {
            selection.insert(index)
        }
    }

    func clearSelection() {
        if !selection.isEmpty { selection = [] }
    }

    func selectAll() {
        let all = Set(zones.indices)
        if all != selection { selection = all }
    }

    /// Selects the next (or previous) zone in number order, wrapping around.
    func selectAdjacent(forward: Bool) {
        guard !zones.isEmpty else { return }
        let target: Int
        if selection.count == 1, let current = selection.first, zones.indices.contains(current) {
            target = (current + (forward ? 1 : -1) + zones.count) % zones.count
        } else {
            target = forward ? 0 : zones.count - 1
        }
        selection = [target]
    }

    // MARK: - Zone operations

    /// Replaces all zones with a template (undoable).
    func applyTemplate(_ kind: TemplateKind, count: Int) {
        let newZones = kind.zones(count: count).filter(EditorGeometry.isFinite).map { ZoneGeometry.clampNormalized($0) }
        guard newZones != zones else {
            clearSelection()
            return
        }
        checkpoint()
        zones = newZones
        selection = []
    }

    /// Appends a zone on top of all others and selects it. Returns its index.
    @discardableResult
    func addZone(_ normalizedRect: CGRect) -> Int? {
        guard EditorGeometry.isFinite(normalizedRect) else { return nil }
        checkpoint()
        zones.append(ZoneGeometry.clampNormalized(normalizedRect))
        let index = zones.count - 1
        selection = [index]
        return index
    }

    /// "Neue Zone": a zone of half the work area's width and height in its middle, on top of all others
    /// and selected. Cascades by the duplicate offset while that spot is already taken by a zone.
    @discardableResult
    func addNewZone() -> Int? {
        var zone = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var steps = 0
        while steps < 12, zones.contains(where: { EditorGeometry.approximatelyEqual($0, zone, tolerance: 1e-6) }) {
            zone = zone.offsetBy(dx: Self.duplicateOffset, dy: Self.duplicateOffset)
            steps += 1
        }
        return addZone(zone)
    }

    /// Sets one zone without recording an undo step (call `checkpoint()` once per gesture first).
    func updateZone(at index: Int, to normalizedRect: CGRect) {
        updateZones([index: normalizedRect])
    }

    /// Sets several zones at once without recording an undo step.
    func updateZones(_ updates: [Int: CGRect]) {
        var newZones = zones
        var changed = false
        for (index, rect) in updates where newZones.indices.contains(index) && EditorGeometry.isFinite(rect) {
            let clamped = ZoneGeometry.clampNormalized(rect)
            if newZones[index] != clamped {
                newZones[index] = clamped
                changed = true
            }
        }
        if changed { zones = newZones }
    }

    /// Commits the result of one canvas gesture: a single undo checkpoint plus the updates, but only
    /// if at least one zone actually changes.
    func applyGesture(_ updates: [Int: CGRect]) {
        let effective = updates.filter { index, rect in
            zones.indices.contains(index) && EditorGeometry.isFinite(rect) && zones[index] != ZoneGeometry.clampNormalized(rect)
        }
        guard !effective.isEmpty else { return }
        checkpoint()
        updateZones(effective)
    }

    /// Moves the selection by a distance in points, kept inside the work area as a group.
    /// Returns false when nothing moved.
    @discardableResult
    func moveSelected(byPoints delta: CGSize, recordUndo: Bool) -> Bool {
        let indices = sortedSelection
        guard !indices.isEmpty, screenSize.width > 0, screenSize.height > 0 else { return false }
        let deltaNormalized = CGSize(width: delta.width / screenSize.width, height: delta.height / screenSize.height)
        let group = ZoneGeometry.union(indices.map { zones[$0] })
        guard !group.isNull else { return false }
        let moved = EditorMath.move(group, by: deltaNormalized, within: Self.unitSquare)
        let dx = moved.minX - group.minX
        let dy = moved.minY - group.minY
        guard dx.isFinite, dy.isFinite, abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return false }
        if recordUndo { checkpoint() }
        var newZones = zones
        for index in indices {
            newZones[index] = ZoneGeometry.clampNormalized(newZones[index].offsetBy(dx: dx, dy: dy))
        }
        zones = newZones
        return true
    }

    func deleteSelected() {
        let indices = sortedSelection
        guard !indices.isEmpty else { return }
        checkpoint()
        var newZones = zones
        for index in indices.reversed() {
            newZones.remove(at: index)
        }
        zones = newZones
        selection = []
    }

    func deleteAll() {
        guard !zones.isEmpty else { return }
        checkpoint()
        zones = []
        selection = []
    }

    /// Copies the selected zones, offset by 2 % of the work area (kept inside it), on top of all
    /// others, and selects the copies. All copies share one offset, chosen per axis for the selection as a
    /// whole (towards the bottom right where there is room, else the other way), so they stay arranged
    /// like the originals. Only a selection spanning the whole work area offsets each copy on its own.
    func duplicateSelected() {
        let indices = sortedSelection
        guard !indices.isEmpty else { return }
        let offset = CGSize(width: Self.duplicateOffset, height: Self.duplicateOffset)
        let group = ZoneGeometry.union(indices.map { zones[$0] })
        let groupOffset = EditorMath.groupOffset(group, preferred: offset, within: Self.unitSquare)
        let copies: [CGRect]
        if groupOffset != .zero {
            copies = indices.map { ZoneGeometry.clampNormalized(zones[$0].offsetBy(dx: groupOffset.width, dy: groupOffset.height)) }
        } else {
            copies = indices.map { index -> CGRect in
                let zone = zones[index]
                var copy = EditorMath.move(zone, by: offset, within: Self.unitSquare)
                if copy == zone {
                    // No room towards the bottom right: offset towards the top left instead.
                    copy = EditorMath.move(zone, by: CGSize(width: -offset.width, height: -offset.height), within: Self.unitSquare)
                }
                return ZoneGeometry.clampNormalized(copy)
            }
        }
        checkpoint()
        let firstCopy = zones.count
        zones.append(contentsOf: copies)
        selection = Set(firstCopy..<zones.count)
    }

    /// Splits every selected zone in half. The second piece gets the next zone number, so a split
    /// column reads left to right. Returns false if no zone could be split.
    @discardableResult
    func split(vertically: Bool) -> Bool {
        let indices = sortedSelection
        guard !indices.isEmpty else { return false }
        var newZones = zones
        var newSelection = Set<Int>()
        var inserted = 0
        for original in indices {
            let index = original + inserted
            let zone = newZones[index]
            let position = vertically ? zone.midX : zone.midY
            if let pieces = EditorMath.split(zone, vertically: vertically, at: position, minSize: minimumNormalizedSize(vertically: vertically)) {
                newZones[index] = ZoneGeometry.clampNormalized(pieces.0)
                newZones.insert(ZoneGeometry.clampNormalized(pieces.1), at: index + 1)
                newSelection.formUnion([index, index + 1])
                inserted += 1
            } else {
                newSelection.insert(index)
            }
        }
        guard inserted > 0 else {
            postSplitTooSmallNotice()
            return false
        }
        if inserted < indices.count {
            post("Einige Zonen sind zu klein zum Teilen.")
        }
        checkpoint()
        zones = newZones
        selection = newSelection
        return true
    }

    /// Splits one zone at a normalized position (x for a vertical cut, y for a horizontal one).
    @discardableResult
    func split(zoneAt index: Int, vertically: Bool, atNormalized position: CGFloat) -> Bool {
        guard zones.indices.contains(index), position.isFinite else { return false }
        guard let pieces = EditorMath.split(zones[index], vertically: vertically, at: position, minSize: minimumNormalizedSize(vertically: vertically)) else {
            postSplitTooSmallNotice()
            return false
        }
        checkpoint()
        var newZones = zones
        newZones[index] = ZoneGeometry.clampNormalized(pieces.0)
        newZones.insert(ZoneGeometry.clampNormalized(pieces.1), at: index + 1)
        zones = newZones
        selection = [index, index + 1]
        return true
    }

    /// Replaces the selected zones by their bounding box, stored at the lowest selected index.
    func mergeSelected() {
        let indices = sortedSelection
        guard indices.count >= 2, let first = indices.first else { return }
        let union = ZoneGeometry.union(indices.map { zones[$0] })
        guard !union.isNull, EditorGeometry.isFinite(union) else { return }
        checkpoint()
        var newZones = zones
        newZones[first] = ZoneGeometry.clampNormalized(union)
        for index in indices.dropFirst().reversed() {
            newZones.remove(at: index)
        }
        zones = newZones
        selection = [first]
    }

    /// Moves the selected zones to the end of the list: drawn on top, highest numbers.
    func bringToFront() {
        reorderSelection(toFront: true)
    }

    /// Moves the selected zones to the start of the list: drawn below, lowest numbers.
    func sendToBack() {
        reorderSelection(toFront: false)
    }

    /// Whether `bringToFront()` (or `sendToBack()`) would change anything.
    func canReorderSelection(toFront: Bool) -> Bool {
        let indices = sortedSelection
        guard !indices.isEmpty, indices.count < zones.count else { return false }
        let target = toFront ? Array((zones.count - indices.count)..<zones.count) : Array(0..<indices.count)
        return indices != target
    }

    private func reorderSelection(toFront: Bool) {
        guard canReorderSelection(toFront: toFront) else { return }
        let selected = Set(sortedSelection)
        let moving = zones.indices.filter { selected.contains($0) }.map { zones[$0] }
        let staying = zones.indices.filter { !selected.contains($0) }.map { zones[$0] }
        checkpoint()
        if toFront {
            zones = staying + moving
            selection = Set(staying.count..<zones.count)
        } else {
            zones = moving + staying
            selection = Set(0..<moving.count)
        }
    }

    // MARK: - Saving

    /// Writes the zones as a custom layout and assigns it to the screen. Editing an existing custom
    /// layout overwrites it unless `asNew`. Returns the layout id.
    @discardableResult
    func save(asNew: Bool) -> UUID {
        let targetID = asNew ? nil : editingCustomID
        let layoutName = resolvedName(asNew: asNew)
        let cleanZones = zones.filter(EditorGeometry.isFinite).map { ZoneGeometry.clampNormalized($0) }
        let id = model.saveCustomLayout(id: targetID, name: layoutName, zones: cleanZones)
        model.updateScreenConfig(screenID) { config in
            config.layout = .custom(id)
        }
        Log.editor.info("Saved layout \(id.uuidString, privacy: .public) with \(cleanZones.count) zones for screen \(self.screenID, privacy: .public)")
        return id
    }

    private func resolvedName(asNew: Bool) -> String {
        let typed = trimmedName
        let initial = initialName.trimmingCharacters(in: .whitespacesAndNewlines)
        if asNew, editingCustomID != nil, !initial.isEmpty, typed.isEmpty || typed == initial {
            // A second layout with an identical name would be indistinguishable in menus.
            return "\(initial) Kopie"
        }
        if !typed.isEmpty { return typed }
        if !asNew, editingCustomID != nil, !initial.isEmpty { return initial }
        return model.nextCustomLayoutName()
    }

    // MARK: - Notices

    func post(_ text: String) {
        notice = EditorNotice(text: text)
    }

    private func postSplitTooSmallNotice() {
        post("Zu klein zum Teilen: Jeder Teil braucht mindestens \(Int(minimumZoneSizePoints)) pt.")
    }

    private func minimumNormalizedSize(vertically: Bool) -> CGFloat {
        let extent = vertically ? screenSize.width : screenSize.height
        guard extent > 0 else { return 1 }
        return minimumZoneSizePoints / extent
    }
}
