import SwiftUI
import ZonesCore

/// "Tastatur": global hotkeys and their modifier combination.
struct KeyboardSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let settings = model.config.settings
        let shortcuts = HotKeyManager.shortcutList(modifiers: settings.hotkeyModifiers.keys)
        Form {
            Section {
                Toggle(isOn: $model.config.settings.hotkeysEnabled) {
                    Text("Tastenkürzel aktivieren")
                    SettingsHelpText("Globale Kürzel verschieben das aktive Fenster in Zonen und öffnen den Editor.")
                }
                Picker(selection: $model.config.settings.hotkeyModifiers) {
                    ForEach(HotkeyModifierPreset.allCases, id: \.self) { preset in
                        Text(Self.presetTitle(preset)).tag(preset)
                    }
                } label: {
                    Text("Modifikatortasten")
                    SettingsHelpText("Werden für alle Kürzel gemeinsam gehalten.")
                }
                .disabled(!settings.hotkeysEnabled)
            } header: {
                Text("Tastenkürzel")
            }

            Section {
                ForEach(Array(shortcuts.enumerated()), id: \.offset) { _, shortcut in
                    LabeledContent(shortcut.action) {
                        SettingsKeyCap(keys: shortcut.keys)
                    }
                }
            } header: {
                Text("Belegung")
            } footer: {
                SettingsFooterText("Während FancyMacOSZones pausiert ist, bleibt nur das Kürzel für den Zonen-Editor aktiv.")
            }
            .opacity(settings.hotkeysEnabled ? 1 : 0.45)

            Section {
                Label {
                    Text("Andere Programme können dieselben Tastenkombinationen belegen, etwa Rectangle und Magnet ⌃⌥⌘← und ⌃⌥⌘→ für den Bildschirmwechsel. macOS lehnt doppelte Kürzel nicht ab, dann reagieren beide Apps. Wähle in diesem Fall eine andere Kombination von Modifikatortasten. Erkannte Überschneidungen zeigt „Allgemein“ unter „Mögliche Konflikte“.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// e.g. "⌃⌥⌘  Control, Option, Befehl".
    static func presetTitle(_ preset: HotkeyModifierPreset) -> String {
        let names = ModifierKey.canonicalOrder
            .filter { preset.keys.contains($0) }
            .map(keyName)
        let description = preset == .hyper ? "Hyper (alle vier Tasten)" : names.joined(separator: ", ")
        return "\(preset.symbols)  \(description)"
    }

    private static func keyName(_ key: ModifierKey) -> String {
        switch key {
        case .shift: return "Umschalt"
        case .control: return "Control"
        case .option: return "Option"
        case .command: return "Befehl"
        }
    }
}
