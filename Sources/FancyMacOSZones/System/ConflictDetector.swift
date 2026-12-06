import AppKit
import ZonesCore

/// Another feature or tool that may interfere with drag snapping.
struct SystemConflict: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let settingsURL: URL?
}

@MainActor
enum ConflictDetector {
    /// Conflicts for the current settings (`AppModel.shared.settings`).
    static func detect() -> [SystemConflict] {
        detect(settings: AppModel.shared.settings)
    }

    /// Conflicts for the given settings: macOS window tiling, Rectangle (dragging and shortcuts), other
    /// running window snappers.
    static func detect(settings: AppSettings) -> [SystemConflict] {
        var conflicts: [SystemConflict] = []
        if let tiling = macOSTilingConflict(settings: settings) {
            conflicts.append(tiling)
        }
        if let rectangle = rectangleConflict() {
            conflicts.append(rectangle)
        }
        if let shortcuts = rectangleShortcutConflict(settings: settings) {
            conflicts.append(shortcuts)
        }
        conflicts.append(contentsOf: otherSnapperConflicts(settings: settings))
        return conflicts
    }

    // MARK: - macOS window tiling (macOS 15 and later)

    private static let windowManagerDomain = "com.apple.WindowManager"
    private static let desktopSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")

    private static func macOSTilingConflict(settings: AppSettings) -> SystemConflict? {
        // Tiling by dragging exists since macOS 15; the keys are meaningless before.
        guard #available(macOS 15, *) else { return nil }

        synchronize(windowManagerDomain)
        // Absent keys mean enabled, the macOS default.
        let edgeDrag = preferenceBool("EnableTilingByEdgeDrag", domain: windowManagerDomain) ?? true
        let topEdgeDrag = preferenceBool("EnableTopTilingByEdgeDrag", domain: windowManagerDomain) ?? true
        let optionAccelerator = preferenceBool("EnableTilingOptionAccelerator", domain: windowManagerDomain) ?? true
        guard edgeDrag || topEdgeDrag || optionAccelerator else { return nil }

        var features: [String] = []
        if edgeDrag { features.append("Ziehen an den Bildschirmrand") }
        if topEdgeDrag { features.append("Ziehen an die Menüleiste") }
        if optionAccelerator { features.append("⌥ gedrückt halten beim Ziehen") }

        var detail = "macOS ordnet Fenster beim Ziehen selbst an (\(features.joined(separator: ", "))). "
            + "Das kann mit dem Einrasten in Zonen kollidieren, etwa wenn ein Fenster nahe am Bildschirmrand "
            + "losgelassen wird. Abschalten lässt sich das in den Systemeinstellungen unter "
            + "„Schreibtisch & Dock“ im Abschnitt „Fenster“."

        let usesOption = settings.activationModifier == .option || settings.spanModifier == .option
        if optionAccelerator && usesOption {
            let role = settings.activationModifier == .option ? "Aktivierungstaste" : "Taste für mehrere Zonen"
            detail += " Achtung: ⌥ (Wahltaste) ist hier als \(role) eingestellt, macOS zeigt beim Ziehen mit ⌥ "
                + "aber eine eigene Anordnungsvorschau an. Entweder das Anordnen mit ⌥ in macOS ausschalten oder "
                + "eine andere Taste wählen."
        }

        return SystemConflict(
            id: "macos-tiling",
            title: "macOS-Fensteranordnung ist aktiv",
            detail: detail,
            settingsURL: desktopSettingsURL
        )
    }

    // MARK: - Rectangle

    private static let rectangleBundleID = "com.knollsoft.Rectangle"

    private static func rectangleConflict() -> SystemConflict? {
        guard let app = runningApplication(bundleID: rectangleBundleID) else { return nil }
        synchronize(rectangleBundleID)
        // Rectangle snaps by dragging unless the user turned it off.
        guard preferenceBool("dragToSnap", domain: rectangleBundleID) != false else { return nil }
        let name = app.localizedName ?? "Rectangle"
        return SystemConflict(
            id: "rectangle",
            title: "Rectangle rastet Fenster beim Ziehen ebenfalls ein",
            detail: "\(name) läuft und reagiert auf dasselbe Ziehen von Fenstern. In den Einstellungen von "
                + "Rectangle die Option „Snap windows by dragging“ ausschalten oder Rectangle beenden.",
            settingsURL: nil
        )
    }

    // MARK: - Shortcuts of other tools

    /// Device independent flags of ⇧⌃⌥⌘, the part of a modifier mask that makes up a shortcut.
    private static let shortcutModifierMask: UInt = ModifierKey.allCases.reduce(0) { $0 | $1.flagMask }

    /// ⌃⌥⌘, the default modifiers of the display shortcuts of Rectangle and Magnet.
    private static let controlOptionCommandFlags: UInt = HotkeyModifierPreset.controlOptionCommand.keys.reduce(0) { $0 | $1.flagMask }

    /// Rectangle's "Previous Display" and "Next Display" with their defaults ⌃⌥⌘← and ⌃⌥⌘→ (key codes of
    /// the arrow keys), the same keys as this app's zone hotkeys with the default modifiers.
    private static let rectangleDisplayShortcuts: [(key: String, keyCode: Int, symbol: String)] = [
        ("previousDisplay", 123, "←"),
        ("nextDisplay", 124, "→"),
    ]

    /// Carbon registers the same key combination for several apps without an error, and then every one
    /// of them reacts to it. Rectangle stores its shortcuts as MASShortcut dictionaries (`keyCode`,
    /// `modifierFlags`); a missing key means the default, an empty dictionary a removed shortcut.
    private static func rectangleShortcutConflict(settings: AppSettings) -> SystemConflict? {
        guard settings.hotkeysEnabled, let app = runningApplication(bundleID: rectangleBundleID) else { return nil }
        synchronize(rectangleBundleID)
        let ourModifiers = settings.hotkeyModifiers.keys.reduce(UInt(0)) { $0 | $1.flagMask }
        let ourKeyCodes = HotKeyManager.keyCodes
        let clashing = rectangleDisplayShortcuts.filter { shortcut in
            guard let stored = rectangleShortcut(shortcut.key, defaultKeyCode: shortcut.keyCode) else { return false }
            return stored.modifiers == ourModifiers && ourKeyCodes.contains(stored.keyCode)
        }
        guard !clashing.isEmpty else { return nil }
        let name = app.localizedName ?? "Rectangle"
        let keys = clashing.map { settings.hotkeyModifiers.symbols + $0.symbol }.joined(separator: " und ")
        return SystemConflict(
            id: "rectangle-shortcuts",
            title: "\(name) nutzt dieselben Tastenkürzel",
            detail: "\(name) belegt \(keys), um Fenster auf einen anderen Bildschirm zu schieben. macOS lehnt "
                + "doppelte Kürzel nicht ab, dann reagieren beide Apps. Wähle unter „Tastatur“ eine andere "
                + "Kombination oder entferne die Kürzel in den Einstellungen von \(name).",
            settingsURL: nil
        )
    }

    /// Key code and modifiers of a Rectangle shortcut; nil when it was removed or is unreadable.
    private static func rectangleShortcut(_ key: String, defaultKeyCode: Int) -> (keyCode: Int, modifiers: UInt)? {
        guard let value = CFPreferencesCopyAppValue(key as CFString, rectangleBundleID as CFString) else {
            return (defaultKeyCode, controlOptionCommandFlags)
        }
        guard let dictionary = value as? [String: Any],
              let keyCode = (dictionary["keyCode"] as? NSNumber)?.intValue,
              let flags = (dictionary["modifierFlags"] as? NSNumber)?.uintValue
        else { return nil }
        return (keyCode, flags & shortcutModifierMask)
    }

    // MARK: - Other window snappers (informational)

    private static let magnetBundleID = "com.crowdcafe.windowmagnet"

    private static let otherSnappers: [(bundleID: String, name: String)] = [
        (magnetBundleID, "Magnet"),
        ("com.hegenberg.BetterSnapTool", "BetterSnapTool"),
        ("com.MrKai77.Loop", "Loop"),
    ]

    private static func otherSnapperConflicts(settings: AppSettings) -> [SystemConflict] {
        otherSnappers.compactMap { snapper in
            guard let app = runningApplication(bundleID: snapper.bundleID) else { return nil }
            let name = app.localizedName ?? snapper.name
            var detail = "\(name) kann Fenster ebenfalls anordnen. Ist dort das Einrasten beim Ziehen aktiv, "
                + "können sich beide Apps beim Ziehen eines Fensters in die Quere kommen."
            if snapper.bundleID == magnetBundleID, settings.hotkeysEnabled, settings.hotkeyModifiers == .controlOptionCommand {
                // Magnet keeps its shortcuts in its own format; its defaults use the same keys.
                detail += " Außerdem belegt \(name) standardmäßig ⌃⌥⌘← und ⌃⌥⌘→ für den Bildschirmwechsel. macOS "
                    + "lehnt doppelte Kürzel nicht ab, dann reagieren beide Apps. Wähle unter „Tastatur“ eine "
                    + "andere Kombination oder ändere die Kürzel in \(name)."
            }
            return SystemConflict(id: snapper.bundleID, title: "\(name) läuft", detail: detail, settingsURL: nil)
        }
    }

    // MARK: - Helpers

    private static func runningApplication(bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    /// Drops the process-local preferences cache of `domain`, so changes made in other apps are seen.
    private static func synchronize(_ domain: String) {
        _ = CFPreferencesAppSynchronize(domain as CFString)
    }

    /// Boolean preference of another app's domain. nil when absent or not interpretable as a boolean.
    private static func preferenceBool(_ key: String, domain: String) -> Bool? {
        guard let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else { return nil }
        let typeID = CFGetTypeID(value)
        if typeID == CFBooleanGetTypeID() || typeID == CFNumberGetTypeID() {
            return (value as? NSNumber)?.boolValue
        }
        if typeID == CFStringGetTypeID(), let string = value as? String {
            switch string.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }
}
