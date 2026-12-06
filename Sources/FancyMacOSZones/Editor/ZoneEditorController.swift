import AppKit
import ZonesCore

/// Opens and manages the on-screen zone editor (one screen at a time).
///
/// The editor is a borderless, key-capable window exactly covering the screen's work area
/// (`visibleFrame`, Cocoa global coordinates) at `.floating` level, plus a toolbar panel attached as a
/// child window at the top center.
@MainActor
final class ZoneEditorController {
    /// Distance of the toolbar from the top of the work area.
    private static let toolbarTopMargin: CGFloat = 14
    /// Padding between the toolbar's HUD background and its controls (draggable margin).
    private static let toolbarPadding = NSSize(width: 10, height: 7)
    private static let fadeInDuration: TimeInterval = 0.16
    private static let fadeOutDuration: TimeInterval = 0.12

    private let model: AppModel
    private var session: EditorSession?
    private var editorWindow: EditorWindow?
    private var editorView: ZoneEditorView?
    private var toolbarPanel: EditorToolbarPanel?
    /// Work area (Cocoa global) the open editor is laid out for; the editor follows changes of it.
    private var editedVisibleFrameCocoa: CGRect = .null
    /// App that was frontmost before the editor opened; reactivated when it closes.
    private var previousApplication: NSRunningApplication?
    /// Our own key window (for example the settings) when the editor was opened from it.
    private weak var previousKeyWindow: NSWindow?
    /// True while the unsaved changes alert runs its modal loop (blocks a second alert).
    private var isAskingAboutUnsavedChanges = false
    /// A screen change arrived while the alert was up; checked again once it is answered.
    private var isScreenCheckPending = false

    init(model: AppModel) {
        self.model = model
    }

    var isOpen: Bool {
        session != nil
    }

    /// Opens the editor on a screen, starting from `layoutRef` or the screen's current layout. A session
    /// running on another screen is closed first, after asking about its unsaved changes.
    func open(screenID: String, startingFrom layoutRef: LayoutRef? = nil) {
        // The alert's modal loop still delivers menu and hotkey actions: answer the alert first.
        guard !isAskingAboutUnsavedChanges else { return }
        if layoutRef == nil, let session, session.screenID == screenID, editorWindow != nil {
            // Same request again (menu or hotkey while editing): keep the work, just bring it forward.
            bringToFront()
            return
        }
        if let running = session {
            editorView?.finishInteraction(commit: true)
            if running.hasChanges {
                bringToFront()
                let choice = askAboutUnsavedChanges(in: running)
                switch choice {
                case .save:
                    running.save(asNew: false)
                case .discard:
                    break
                case .keepEditing:
                    if self.session === running {
                        focusCanvas()
                    }
                    return
                }
            }
            Log.editor.info("Closing the running editor session to open another one")
            // Does nothing if the session ended while the alert was up.
            dismiss(restoringFocus: false, animated: false)
        } else {
            rememberFocus()
        }

        guard let screen = Screens.all().first(where: { $0.id == screenID }) else {
            Log.editor.error("Cannot open the editor: screen \(screenID, privacy: .public) is not connected")
            NSSound.beep()
            restorePreviousFocus()
            return
        }
        let visibleFrameCocoa = screen.visibleFrame
        guard EditorGeometry.isFinite(visibleFrameCocoa), visibleFrameCocoa.width >= 200, visibleFrameCocoa.height >= 200 else {
            Log.editor.error("Cannot open the editor: unusable work area on screen \(screenID, privacy: .public)")
            NSSound.beep()
            restorePreviousFocus()
            return
        }

        let config = model.config
        let reference = layoutRef ?? model.screenConfig(for: screenID).layout
        var editingCustomID: UUID?
        var name = ""
        if case .custom(let id)? = reference, let layout = config.customLayout(id: id) {
            editingCustomID = id
            name = layout.name
        }
        if editingCustomID == nil {
            name = model.nextCustomLayoutName()
        }
        let session = EditorSession(
            model: model,
            screenID: screenID,
            screenSize: visibleFrameCocoa.size,
            zones: config.zones(for: reference),
            name: name,
            editingCustomID: editingCustomID
        )

        let window = makeEditorWindow(frameCocoa: visibleFrameCocoa)
        let view = ZoneEditorView(session: session, frame: NSRect(origin: .zero, size: visibleFrameCocoa.size))
        view.autoresizingMask = [.width, .height]
        view.onSave = { [weak self] in self?.performSoon { $0.save(asNew: false) } }
        view.onCancel = { [weak self] in self?.performSoon { $0.requestCancel() } }
        window.contentView = view
        window.initialFirstResponder = view
        let panel = makeToolbarPanel(session: session, visibleFrameCocoa: visibleFrameCocoa)
        panel.forwardKey = { [weak view] event in view?.handleKeyEvent(event) ?? false }
        panel.onCancelOperation = { [weak self] in self?.performSoon { $0.focusCanvas() } }

        self.session = session
        editorWindow = window
        editorView = view
        toolbarPanel = panel
        editedVisibleFrameCocoa = visibleFrameCocoa

        show(window: window, panel: panel, view: view)
        Log.editor.info("Editor opened on screen \(screenID, privacy: .public) with \(session.zones.count) zones")
    }

    /// Closes without saving.
    func close() {
        dismiss(restoringFocus: true, animated: true)
    }

    /// Before the app quits: asks about unsaved changes. Returns false when the user keeps editing (the
    /// quit is cancelled then). Runs from menu actions and Apple Events, never inside a main queue block.
    func confirmCloseForTermination() -> Bool {
        guard let session else { return true }
        guard !isAskingAboutUnsavedChanges else { return false }
        editorView?.finishInteraction(commit: false)
        guard session.hasChanges else { return true }
        bringToFront()
        switch askAboutUnsavedChanges(in: session) {
        case .save:
            // `applicationWillTerminate` writes the configuration with the saved layout.
            session.save(asNew: false)
            dismiss(restoringFocus: false, animated: false)
            return true
        case .discard:
            dismiss(restoringFocus: false, animated: false)
            return true
        case .keepEditing:
            guard self.session === session else { return true }
            focusCanvas()
            return false
        }
    }

    /// Follows a changed work area of the editor's screen; closes the editor when the screen is gone.
    func screensDidChange() {
        guard session != nil else { return }
        // `model.screens` publishes before it stores the new value; check on the next turn with fresh data.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.closeIfScreenChanged()
            }
        }
    }

    // MARK: - Windows

    private func makeEditorWindow(frameCocoa: CGRect) -> EditorWindow {
        let window = EditorWindow(contentRect: frameCocoa, styleMask: [.borderless], backing: .buffered, defer: false)
        window.setFrame(frameCocoa, display: false)
        window.level = .floating
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.animationBehavior = .none
        window.tabbingMode = .disallowed
        window.isExcludedFromWindowsMenu = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = "Zonen-Editor"
        return window
    }

    private func makeToolbarPanel(session: EditorSession, visibleFrameCocoa: CGRect) -> EditorToolbarPanel {
        let actions = EditorToolbarActions(
            save: { [weak self] asNew in self?.performSoon { $0.save(asNew: asNew) } },
            cancel: { [weak self] in self?.performSoon { $0.requestCancel() } },
            focusCanvas: { [weak self] in self?.performSoon { $0.focusCanvas() } }
        )
        let padding = Self.toolbarPadding
        let availableWidth = visibleFrameCocoa.width - 16
        var hostingView = EditorToolbarHostingView(rootView: EditorToolbarView(session: session, actions: actions))
        hostingView.sizingOptions = [.intrinsicContentSize]
        var fittingSize = hostingView.fittingSize
        if fittingSize.width + 2 * padding.width > availableWidth {
            hostingView = EditorToolbarHostingView(rootView: EditorToolbarView(session: session, actions: actions, compact: true))
            hostingView.sizingOptions = [.intrinsicContentSize]
            fittingSize = hostingView.fittingSize
        }
        let contentSize = NSSize(
            width: ceil(fittingSize.width) + 2 * padding.width,
            height: ceil(fittingSize.height) + 2 * padding.height
        )

        let panel = EditorToolbarPanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = Self.toolbarLevel
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = "Zonen-Editor"

        let background = EditorToolbarBackgroundView(frame: NSRect(origin: .zero, size: contentSize))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        background.autoresizingMask = [.width, .height]

        hostingView.frame = NSRect(x: padding.width, y: padding.height, width: ceil(fittingSize.width), height: ceil(fittingSize.height))
        hostingView.autoresizingMask = [.width, .height]
        background.addSubview(hostingView)
        panel.contentView = background
        placeToolbar(panel, size: contentSize, in: visibleFrameCocoa)

        // SwiftUI can settle on a slightly different size once it lives in a window; follow it so no
        // control gets clipped.
        background.layoutSubtreeIfNeeded()
        let settledSize = hostingView.fittingSize
        if abs(settledSize.width - fittingSize.width) >= 1 || abs(settledSize.height - fittingSize.height) >= 1,
           settledSize.width > 0, settledSize.height > 0 {
            let settledContentSize = NSSize(
                width: ceil(settledSize.width) + 2 * padding.width,
                height: ceil(settledSize.height) + 2 * padding.height
            )
            placeToolbar(panel, size: settledContentSize, in: visibleFrameCocoa)
        }
        return panel
    }

    /// Sizes the toolbar panel and puts it at the top center of the work area (Cocoa global).
    private func placeToolbar(_ panel: EditorToolbarPanel, size: NSSize, in visibleFrameCocoa: CGRect) {
        // Centered when it fits, else aligned to the left edge (the user can still drag it).
        let fits = size.width <= visibleFrameCocoa.width
        let originCocoa = CGPoint(
            x: fits ? (visibleFrameCocoa.midX - size.width / 2).rounded() : visibleFrameCocoa.minX,
            y: visibleFrameCocoa.maxY - size.height - Self.toolbarTopMargin
        )
        panel.setFrame(NSRect(origin: originCocoa, size: size), display: false)
    }

    private static var toolbarLevel: NSWindow.Level {
        NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    }

    private var shouldAnimate: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func show(window: EditorWindow, panel: EditorToolbarPanel, view: ZoneEditorView) {
        let animate = shouldAnimate
        window.alphaValue = animate ? 0 : 1
        panel.alphaValue = animate ? 0 : 1
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.addChildWindow(panel, ordered: .above)
        panel.level = Self.toolbarLevel
        panel.orderFront(nil)
        panel.invalidateShadow()
        NSApp.activate()
        window.makeKey()
        window.makeFirstResponder(view)
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeInDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1
                panel.animator().alphaValue = 1
            }
        }
    }

    private func bringToFront() {
        guard let editorWindow else { return }
        editorWindow.orderFrontRegardless()
        if let toolbarPanel {
            toolbarPanel.orderFront(nil)
        }
        NSApp.activate()
        focusCanvas()
    }

    /// Makes the canvas key and first responder again (ends editing in the name field).
    private func focusCanvas() {
        // A request queued before an alert may run inside its modal loop; the alert keeps the keyboard.
        guard let editorWindow, let editorView, !isAskingAboutUnsavedChanges else { return }
        if let toolbarPanel, toolbarPanel.firstResponder !== toolbarPanel {
            toolbarPanel.makeFirstResponder(nil)
        }
        if !editorWindow.isKeyWindow {
            editorWindow.makeKey()
        }
        if editorWindow.firstResponder !== editorView {
            editorWindow.makeFirstResponder(editorView)
        }
    }

    /// Runs `action` on the next main loop turn: closing windows or ending text editing must not happen
    /// inside the event handler (key press, SwiftUI button, text field) that asked for it.
    ///
    /// A run loop block, not a main queue block: an alert `action` shows runs a modal loop, and inside a
    /// main queue block that loop would hold up every other main queue block and main actor task (a
    /// pending snap, saving, screen updates) until the alert is answered. Common modes, so a second request
    /// arriving meanwhile runs inside the modal loop and is turned away by the alert guard.
    private func performSoon(_ action: @escaping (ZoneEditorController) -> Void) {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
    }

    // MARK: - Save and cancel

    private func save(asNew: Bool) {
        // A request queued before an alert may run inside its modal loop; the alert offers saving itself.
        guard let session, !isAskingAboutUnsavedChanges else { return }
        editorView?.finishInteraction(commit: true)
        session.save(asNew: asNew)
        dismiss(restoringFocus: true, animated: true)
    }

    /// Cancel button, Esc with nothing selected: closes, asking first when there are unsaved changes.
    private func requestCancel() {
        guard let session, !isAskingAboutUnsavedChanges else { return }
        editorView?.finishInteraction(commit: false)
        guard session.hasChanges else {
            dismiss(restoringFocus: true, animated: true)
            return
        }
        let choice = askAboutUnsavedChanges(in: session)
        // Defensive: screen changes wait for the answer, nothing else closes the editor meanwhile.
        guard self.session === session else { return }
        switch choice {
        case .save:
            save(asNew: false)
        case .discard:
            dismiss(restoringFocus: true, animated: true)
        case .keepEditing:
            focusCanvas()
        }
    }

    private enum UnsavedChangesChoice {
        case save, discard, keepEditing
    }

    /// Asks whether to save. With `screenDisconnected` the editor cannot stay open, so there is no
    /// "Weiter bearbeiten" (the answer is `.save` or `.discard`).
    private func askAboutUnsavedChanges(in session: EditorSession, screenDisconnected: Bool = false) -> UnsavedChangesChoice {
        isAskingAboutUnsavedChanges = true
        defer {
            isAskingAboutUnsavedChanges = false
            if isScreenCheckPending {
                isScreenCheckPending = false
                screensDidChange()
            }
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Änderungen an „\(session.displayName)“ speichern?"
        alert.informativeText = screenDisconnected
            ? "Der Bildschirm des Editors ist nicht mehr verbunden, der Editor schließt sich. Ohne Speichern gehen die Änderungen verloren."
            : "Ohne Speichern gehen die Änderungen verloren."
        alert.addButton(withTitle: "Speichern")
        if !screenDisconnected {
            let keepEditing = alert.addButton(withTitle: "Weiter bearbeiten")
            keepEditing.keyEquivalent = "\u{1b}"
        }
        let discard = alert.addButton(withTitle: "Nicht speichern")
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = [.command]
        discard.hasDestructiveAction = true
        NSApp.activate()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            return .save
        }
        if screenDisconnected || response == .alertThirdButtonReturn {
            return .discard
        }
        return .keepEditing
    }

    // MARK: - Screen changes and closing

    /// The zones are normalized, so a changed work area (other screens attached or removed, a moved or
    /// resized Dock, another main screen) only needs a new layout. Only a screen that is gone closes the
    /// editor, after asking about unsaved changes.
    private func closeIfScreenChanged() {
        guard let session else { return }
        guard !isAskingAboutUnsavedChanges else {
            isScreenCheckPending = true
            return
        }
        if let screen = Screens.all().first(where: { $0.id == session.screenID }), Self.isUsableWorkArea(screen.visibleFrame) {
            if !EditorGeometry.approximatelyEqual(screen.visibleFrame, editedVisibleFrameCocoa) {
                relayout(to: screen.visibleFrame)
            }
            return
        }
        editorView?.finishInteraction(commit: false)
        guard session.hasChanges else {
            Log.editor.notice("Closing the editor: its screen was disconnected")
            dismiss(restoringFocus: true, animated: false)
            return
        }
        // This runs inside a main queue block; the alert's modal loop must not (see `performSoon`).
        performSoon { $0.closeAfterScreenDisconnected(session) }
    }

    /// Asks whether to save the work of an editor whose screen is gone, then closes it.
    private func closeAfterScreenDisconnected(_ session: EditorSession) {
        guard self.session === session else { return }
        guard !isAskingAboutUnsavedChanges else {
            // Another alert is up: check again once it is answered.
            isScreenCheckPending = true
            return
        }
        if let screen = Screens.all().first(where: { $0.id == session.screenID }), Self.isUsableWorkArea(screen.visibleFrame) {
            // Back again in the meantime.
            closeIfScreenChanged()
            return
        }
        let choice = askAboutUnsavedChanges(in: session, screenDisconnected: true)
        guard self.session === session else { return }
        if choice == .save {
            // The screen keeps its entry in the configuration, so the layout is assigned to it.
            session.save(asNew: false)
        }
        Log.editor.notice("Closing the editor: its screen was disconnected")
        dismiss(restoringFocus: true, animated: false)
    }

    /// Moves the editor onto the new work area of its screen (Cocoa global). A running gesture is
    /// cancelled, its preview was laid out for the old size.
    private func relayout(to visibleFrameCocoa: CGRect) {
        guard let session, let editorWindow else { return }
        editorView?.finishInteraction(commit: false)
        session.updateScreenSize(visibleFrameCocoa.size)
        // The canvas follows through its autoresizing mask.
        editorWindow.setFrame(visibleFrameCocoa, display: true)
        if let toolbarPanel {
            placeToolbar(toolbarPanel, size: toolbarPanel.frame.size, in: visibleFrameCocoa)
        }
        editedVisibleFrameCocoa = visibleFrameCocoa
        editorView?.needsDisplay = true
        Log.editor.info("Editor follows the changed work area of its screen")
    }

    /// Same minimum as for opening the editor.
    private static func isUsableWorkArea(_ visibleFrameCocoa: CGRect) -> Bool {
        EditorGeometry.isFinite(visibleFrameCocoa) && visibleFrameCocoa.width >= 200 && visibleFrameCocoa.height >= 200
    }

    /// Removes the editor windows. Unsaved changes are discarded.
    private func dismiss(restoringFocus: Bool, animated: Bool) {
        guard session != nil else { return }
        editorView?.finishInteraction(commit: false)
        session = nil
        let window = editorWindow
        let panel = toolbarPanel
        editorWindow = nil
        editorView = nil
        toolbarPanel = nil
        editedVisibleFrameCocoa = .null

        if let window {
            window.ignoresMouseEvents = true
            panel?.ignoresMouseEvents = true
            let tearDown = {
                if let panel {
                    window.removeChildWindow(panel)
                    panel.orderOut(nil)
                    panel.close()
                }
                window.orderOut(nil)
                window.close()
            }
            if animated, shouldAnimate {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = Self.fadeOutDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    window.animator().alphaValue = 0
                    panel?.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        tearDown()
                    }
                })
            } else {
                tearDown()
            }
        }
        if restoringFocus {
            restorePreviousFocus()
        }
        Log.editor.info("Editor closed")
    }

    // MARK: - Focus of other apps

    private func rememberFocus() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if let frontmost, frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication = frontmost
            previousKeyWindow = nil
        } else {
            previousApplication = nil
            previousKeyWindow = NSApp.keyWindow
        }
    }

    private func restorePreviousFocus() {
        let application = previousApplication
        let keyWindow = previousKeyWindow
        previousApplication = nil
        previousKeyWindow = nil
        if let application, !application.isTerminated {
            if !application.activate(from: NSRunningApplication.current, options: []) {
                application.activate(options: [])
            }
        } else if let keyWindow, keyWindow.isVisible {
            keyWindow.makeKeyAndOrderFront(nil)
        }
    }
}
