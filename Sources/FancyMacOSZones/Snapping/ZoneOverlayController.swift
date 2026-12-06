import AppKit
import ZonesCore

/// Click-through overlay windows that show zones during a drag.
@MainActor
final class ZoneOverlayController {
    /// Overlay window and view of one screen.
    @MainActor
    private final class Entry {
        let panel: ZoneOverlayPanel
        let view: ZoneOverlayView
        /// Ordered in (or fading in). False while fading out or hidden.
        var isShown = false
        /// Bumped on every fade, so a stale fade-out completion cannot hide a re-shown panel.
        var fadeGeneration = 0

        init(panel: ZoneOverlayPanel, view: ZoneOverlayView) {
            self.panel = panel
            self.view = view
        }
    }

    private static let fadeDuration: TimeInterval = 0.08

    private let model: AppModel
    /// Keyed by screen id.
    private var entries: [String: Entry] = [:]
    private var lastActiveScreenID: String?
    private var lastHighlighted: [Int] = []

    init(model: AppModel) {
        self.model = model
        rebuild()
    }

    var isVisible: Bool {
        entries.values.contains { $0.isShown }
    }

    /// Shows zones of `activeScreenID` with `highlighted` indices (plus other screens if configured).
    func show(activeScreenID: String, highlighted: [Int]) {
        guard let screen = currentScreens().first(where: { $0.id == activeScreenID })
            ?? Screens.all().first(where: { $0.id == activeScreenID })
        else {
            hide()
            return
        }
        show(activeScreen: screen, zoneFramesCocoa: model.zoneFrames(for: screen), highlighted: highlighted)
    }

    /// Variant for callers that already computed the active screen's zone frames (Cocoa global), so the
    /// drawn zones are exactly the hit-tested ones.
    func show(activeScreen: ScreenInfo, zoneFramesCocoa: [CGRect], highlighted: [Int]) {
        lastActiveScreenID = activeScreen.id
        lastHighlighted = highlighted
        let settings = model.settings
        let style = ZoneOverlayView.Style(settings: settings)

        var presentedIDs = Set<String>()
        if present(activeScreen, zoneFramesCocoa: zoneFramesCocoa, highlighted: Set(highlighted), style: style) {
            presentedIDs.insert(activeScreen.id)
        }
        if settings.showZonesOnAllScreens {
            for screen in currentScreens() where screen.id != activeScreen.id {
                if present(screen, zoneFramesCocoa: model.zoneFrames(for: screen), highlighted: [], style: style) {
                    presentedIDs.insert(screen.id)
                }
            }
        }
        for (screenID, entry) in entries where entry.isShown && !presentedIDs.contains(screenID) {
            fadeOut(entry)
        }
    }

    func hide() {
        lastActiveScreenID = nil
        lastHighlighted = []
        for entry in entries.values where entry.isShown {
            fadeOut(entry)
        }
    }

    /// Recreates the overlay windows for the current screens.
    func rebuild() {
        let resumeScreenID = isVisible ? lastActiveScreenID : nil
        let resumeHighlighted = lastHighlighted
        for entry in entries.values {
            entry.fadeGeneration += 1
            entry.panel.orderOut(nil)
            entry.panel.close()
        }
        entries = [:]
        // Fresh snapshot: this runs from screen change notifications, possibly before the model's
        // published screen list holds the new value.
        for screen in Screens.all() where SnapMath.isUsable(screen.visibleFrame) {
            entries[screen.id] = makeEntry(for: screen)
        }
        if let resumeScreenID, let screen = Screens.all().first(where: { $0.id == resumeScreenID }) {
            show(activeScreen: screen, zoneFramesCocoa: model.zoneFrames(for: screen), highlighted: resumeHighlighted)
        }
    }

    // MARK: - Private

    /// Updates and shows the panel of one screen. Returns false (and shows nothing) without zones.
    private func present(_ screen: ScreenInfo, zoneFramesCocoa: [CGRect], highlighted: Set<Int>, style: ZoneOverlayView.Style) -> Bool {
        let panelFrameCocoa = screen.visibleFrame
        guard !zoneFramesCocoa.isEmpty, SnapMath.isUsable(panelFrameCocoa) else { return false }

        let entry: Entry
        if let existing = entries[screen.id] {
            entry = existing
        } else {
            entry = makeEntry(for: screen)
            entries[screen.id] = entry
        }
        if entry.panel.frame != panelFrameCocoa {
            entry.panel.setFrame(panelFrameCocoa, display: false)
        }

        let zones = zoneFramesCocoa.enumerated().map { index, frameCocoa in
            ZoneOverlayView.Zone(
                rectView: frameCocoa.offsetBy(dx: -panelFrameCocoa.minX, dy: -panelFrameCocoa.minY),
                number: index + 1,
                isHighlighted: highlighted.contains(index)
            )
        }
        entry.view.update(zones: zones, style: style)
        fadeIn(entry)
        return true
    }

    private func fadeIn(_ entry: Entry) {
        guard !entry.isShown else { return }
        entry.isShown = true
        entry.fadeGeneration += 1
        let panel = entry.panel
        if !panel.isVisible {
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 1
        }
    }

    private func fadeOut(_ entry: Entry) {
        guard entry.isShown else { return }
        entry.isShown = false
        entry.fadeGeneration += 1
        let generation = entry.fadeGeneration
        let panel = entry.panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak entry] in
            MainActor.assumeIsolated {
                guard let entry, entry.fadeGeneration == generation else { return }
                entry.panel.orderOut(nil)
            }
        })
    }

    private func makeEntry(for screen: ScreenInfo) -> Entry {
        let frameCocoa = screen.visibleFrame
        let panel = ZoneOverlayPanel(
            contentRect: frameCocoa,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.alphaValue = 0

        // Layer-backed, the zones are Core Animation sublayers (no screen-sized bitmap).
        let view = ZoneOverlayView(frame: CGRect(origin: .zero, size: frameCocoa.size))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        return Entry(panel: panel, view: view)
    }

    /// The model's screen list, or a fresh snapshot if the model has none yet.
    private func currentScreens() -> [ScreenInfo] {
        let screens = model.screens
        return screens.isEmpty ? Screens.all() : screens
    }
}

/// Borderless, click-through panel that never becomes key or main.
final class ZoneOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
