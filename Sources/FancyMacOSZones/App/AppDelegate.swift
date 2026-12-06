import AppKit
import Combine
import ZonesCore

/// Creates and wires all components.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate {
        guard let delegate = NSApp.delegate as? AppDelegate else {
            preconditionFailure("NSApp.delegate is not the AppDelegate created in main.swift")
        }
        return delegate
    }

    let model = AppModel.shared
    let permission = AccessibilityPermission.shared

    private(set) var overlay: ZoneOverlayController?
    private(set) var snapper: WindowSnapper?
    private(set) var dragController: DragSnapController?
    private(set) var editor: ZoneEditorController?

    private var statusMenu: StatusMenuController?
    private var settingsWindow: SettingsWindowController?
    private var onboarding: OnboardingWindowController?
    private var hotKeys: HotKeyManager?
    private var cancellables = Set<AnyCancellable>()
    /// Self-test mode from the command line; nil for a normal app start.
    private let selfTestMode = SelfTest.mode(from: CommandLine.arguments)
    /// `--login-item on|off|status` from the command line; nil for a normal app start.
    private let loginItemAction = LoginItemCommand.action(from: CommandLine.arguments)

    override init() {
        super.init()
        // Self tests and their helper process never write the user's configuration. `AppModel.shared`
        // already loads without persistence in these modes; this keeps it off whatever created the model.
        if selfTestMode != nil || loginItemAction != nil {
            model.isPersistenceEnabled = false
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let loginItemAction {
            // Command line login item switch: nothing else starts.
            LoginItemCommand.run(loginItemAction, arguments: CommandLine.arguments)
            return
        }
        if selfTestMode == .testWindow {
            // Helper process for the self test: a plain window and nothing else.
            SelfTest.runTestWindow()
            return
        }

        permission.refresh()
        AXWindow.configureMessagingTimeout()

        let overlay = ZoneOverlayController(model: model)
        let snapper = WindowSnapper(model: model)
        let dragController = DragSnapController(
            model: model,
            permission: permission,
            overlay: overlay,
            snapper: snapper
        )
        self.overlay = overlay
        self.snapper = snapper
        self.dragController = dragController

        if let selfTestMode {
            // No status item, onboarding, hotkeys or editor; the self test drives the drag controller itself.
            Log.app.info("Launching in self test mode")
            SelfTest.run(selfTestMode, app: self)
            return
        }

        installMainMenu()
        editor = ZoneEditorController(model: model)
        // Both controllers create their windows lazily on first show.
        settingsWindow = SettingsWindowController(model: model, permission: permission)
        onboarding = OnboardingWindowController(permission: permission)

        let statusMenu = StatusMenuController(model: model, permission: permission)
        statusMenu.install()
        // Starts remembering external displays (also while they are disconnected) for display profiles.
        _ = DisplayProfileManager.shared
        self.statusMenu = statusMenu

        setUpHotKeys()
        observePermission()
        observeScreens()

        // The controller checks the permission on every drag, so it is started even when untrusted.
        dragController.start()

        let trusted = permission.isTrusted
        Log.app.info("Launched, accessibility trusted: \(trusted)")
        if !trusted {
            showOnboarding()
        }
    }

    /// ⌘Q, "Beenden", the quit Apple Event and logout: unsaved work in the zone editor is not dropped
    /// silently. The editor asks first; "Weiter bearbeiten" cancels the quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let editor, editor.isOpen else { return .terminateNow }
        return editor.confirmCloseForTermination() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        dragController?.stop()
        hotKeys?.unregisterAll()
        hotKeys?.unregisterProfiles()
        model.saveNow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Self test processes keep the default behavior.
        guard statusMenu != nil else { return true }
        openSettings()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// Opens the zone editor; nil means the screen under the mouse cursor.
    func openEditor(screenID: String?) {
        let targetScreenID = screenID ?? Screens.screen(containingCocoaPoint: Screens.mouseLocation)?.id
        guard let targetScreenID else {
            Log.app.error("Cannot open the editor: no screen found")
            NSSound.beep()
            return
        }
        let editor = self.editor ?? ZoneEditorController(model: model)
        self.editor = editor
        editor.open(screenID: targetScreenID)
    }

    func openSettings(tab: SettingsTab = .general) {
        let controller = settingsWindow ?? SettingsWindowController(model: model, permission: permission)
        settingsWindow = controller
        controller.show(tab: tab)
    }

    func showOnboarding() {
        let controller = onboarding ?? OnboardingWindowController(permission: permission)
        onboarding = controller
        controller.show()
    }

    func togglePaused() {
        model.config.settings.paused.toggle()
        let paused = model.config.settings.paused
        if paused {
            overlay?.hide()
        }
        Log.app.info("Paused: \(paused)")
    }

    // MARK: - Hotkeys

    /// The parts of the settings that decide which global hotkeys are registered.
    private struct HotKeyRegistration: Equatable {
        let enabled: Bool
        let preset: HotkeyModifierPreset
    }

    private func setUpHotKeys() {
        let manager = HotKeyManager()
        manager.handler = { [weak self] action in
            self?.handleHotKey(action)
        }
        hotKeys = manager

        // @Published emits before the property changes, so the sink works with the emitted value only.
        model.$config
            .map { HotKeyRegistration(enabled: $0.settings.hotkeysEnabled, preset: $0.settings.hotkeyModifiers) }
            .removeDuplicates()
            .sink { [weak self] registration in
                self?.applyHotKeys(registration)
            }
            .store(in: &cancellables)

        model.$config
            .map { ProfileHotKeyRegistration(
                enabled: $0.settings.profileHotkeysEnabled,
                preset: $0.settings.profileHotkeyModifiers,
                numbers: $0.displayProfiles.compactMap(\.hotkeyNumber).sorted()
            ) }
            .removeDuplicates()
            .sink { [weak self] registration in
                guard let hotKeys = self?.hotKeys else { return }
                if registration.enabled {
                    hotKeys.registerProfiles(modifiers: registration.preset.keys, numbers: registration.numbers)
                } else {
                    hotKeys.unregisterProfiles()
                }
            }
            .store(in: &cancellables)
    }

    /// Settings that decide which display profile shortcuts are registered.
    private struct ProfileHotKeyRegistration: Equatable {
        let enabled: Bool
        let preset: HotkeyModifierPreset
        let numbers: [Int]
    }

    private func applyHotKeys(_ registration: HotKeyRegistration) {
        guard let hotKeys else { return }
        if registration.enabled {
            hotKeys.register(modifiers: registration.preset.keys)
            Log.hotkeys.info("Hotkeys registered with \(registration.preset.symbols, privacy: .public)")
        } else {
            hotKeys.unregisterAll()
            Log.hotkeys.info("Hotkeys disabled")
        }
    }

    private func handleHotKey(_ action: HotKeyManager.Action) {
        if case .displayProfile(let number) = action {
            // Display profiles work while paused and without the Accessibility permission.
            let profiles = DisplayProfileManager.shared
            if let profile = profiles.profile(forHotkeyNumber: number) {
                profiles.apply(profile)
            }
            return
        }
        if action == .openEditor {
            // The editor hotkey works even while paused.
            openEditor(screenID: nil)
            return
        }
        guard !model.settings.paused else {
            Log.hotkeys.debug("Window hotkey ignored while paused")
            return
        }
        permission.refresh()
        guard permission.isTrusted else {
            Log.hotkeys.notice("Window hotkey needs the Accessibility permission")
            NSSound.beep()
            showOnboarding()
            return
        }
        guard let snapper else { return }
        switch action {
        case .previousZone:
            snapper.moveFocusedWindow(forward: false)
        case .nextZone:
            snapper.moveFocusedWindow(forward: true)
        case .zone(let index):
            snapper.snapFocusedWindow(toZone: index)
        case .openEditor, .displayProfile:
            break
        }
    }

    // MARK: - Observation

    private func observePermission() {
        // Delivered on the next run loop turn so `permission.isTrusted` already holds the new value
        // when the drag controller restarts.
        permission.$isTrusted
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] trusted in
                self?.accessibilityTrustDidChange(trusted)
            }
            .store(in: &cancellables)
    }

    private func accessibilityTrustDidChange(_ trusted: Bool) {
        guard trusted else {
            Log.app.notice("Accessibility permission is no longer granted")
            return
        }
        Log.app.info("Accessibility permission granted, restarting the drag controller")
        // Key event monitors only work once the process is trusted.
        dragController?.stop()
        dragController?.start()
        // The onboarding window shows the granted state and closes itself about 1.5 s later.
        onboarding?.closeAfterPermissionGranted()
    }

    private func observeScreens() {
        model.$screens
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.screensDidChange()
            }
            .store(in: &cancellables)
    }

    private func screensDidChange() {
        overlay?.rebuild()
        editor?.screensDidChange()
    }

    // MARK: - Main menu

    /// Menu bar apps have no visible main menu, but its key equivalents still route the standard
    /// editing shortcuts (⌘C, ⌘V, ⌘Z, …) to text fields and let ⌘W close windows.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu(title: "FancyMacOSZones")
        let about = appMenu.addItem(withTitle: "Über FancyMacOSZones", action: #selector(showAboutPanel(_:)), keyEquivalent: "")
        about.target = self
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "Einstellungen…", action: #selector(showSettingsWindow(_:)), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "FancyMacOSZones ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "FancyMacOSZones beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addSubmenu(appMenu, to: mainMenu)

        let editMenu = NSMenu(title: "Bearbeiten")
        editMenu.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        addSubmenu(editMenu, to: mainMenu)

        let windowMenu = NSMenu(title: "Fenster")
        windowMenu.addItem(withTitle: "Im Dock ablegen", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        addSubmenu(windowMenu, to: mainMenu)

        NSApp.mainMenu = mainMenu
    }

    private func addSubmenu(_ submenu: NSMenu, to menu: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    @objc private func showAboutPanel(_ sender: Any?) {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func showSettingsWindow(_ sender: Any?) {
        openSettings()
    }
}
