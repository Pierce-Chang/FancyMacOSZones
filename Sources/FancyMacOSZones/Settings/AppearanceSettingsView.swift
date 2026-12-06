import SwiftUI
import ZonesCore

/// "Darstellung": colors and opacities of the drag overlay with a live preview.
struct AppearanceSettingsView: View {
    @ObservedObject var model: AppModel

    /// Three zones in priority grid proportions; the middle one is shown highlighted.
    private static let previewZones: [CGRect] = [
        CGRect(x: 0, y: 0, width: 0.25, height: 1),
        CGRect(x: 0.25, y: 0, width: 0.5, height: 1),
        CGRect(x: 0.75, y: 0, width: 0.25, height: 1),
    ]

    var body: some View {
        Form {
            Section {
                ColorPicker(selection: colorBinding(\.zoneColor), supportsOpacity: false) {
                    Text("Zonenfarbe")
                    SettingsHelpText("Füllung aller Zonen während des Ziehens.")
                }
                ColorPicker(selection: colorBinding(\.highlightColor), supportsOpacity: false) {
                    Text("Hervorhebung")
                    SettingsHelpText("Zone unter dem Mauszeiger, in die das Fenster einrastet.")
                }
                ColorPicker(selection: colorBinding(\.borderColor), supportsOpacity: false) {
                    Text("Rahmen")
                    SettingsHelpText("Rand der übrigen Zonen.")
                }
            } header: {
                Text("Farben")
            }

            Section {
                SettingsSliderRow(
                    title: "Deckkraft Zonen",
                    help: nil,
                    value: $model.config.settings.zoneOpacity,
                    range: 0...1,
                    step: 0.05,
                    format: SettingsFormat.percent
                )
                SettingsSliderRow(
                    title: "Deckkraft Hervorhebung",
                    help: nil,
                    value: $model.config.settings.highlightOpacity,
                    range: 0...1,
                    step: 0.05,
                    format: SettingsFormat.percent
                )
                Toggle(isOn: $model.config.settings.showZoneNumbers) {
                    Text("Zonennummern anzeigen")
                    SettingsHelpText("Große Ziffern in jeder Zone, passend zu den Tastenkürzeln für Zone 1 bis 9.")
                }
            } header: {
                Text("Deckkraft und Nummern")
            }

            Section {
                LayoutPreview(
                    zones: Self.previewZones,
                    aspectRatio: 16.0 / 10.0,
                    highlighted: [1],
                    // A small gap keeps the preview zones apart (the real spacing defaults to 0).
                    spacingFraction: 0.005,
                    style: .overlay(model.config.settings)
                )
                .frame(height: 200)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            } header: {
                Text("Vorschau")
            } footer: {
                HStack {
                    Spacer()
                    Button("Standard wiederherstellen", action: restoreDefaults)
                        .disabled(isDefaultAppearance)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func colorBinding(_ keyPath: WritableKeyPath<AppSettings, RGBAColor>) -> Binding<Color> {
        Binding(
            get: { model.config.settings[keyPath: keyPath].color },
            set: { newColor in
                let rgba = RGBAColor(color: newColor)
                if model.config.settings[keyPath: keyPath] != rgba {
                    model.config.settings[keyPath: keyPath] = rgba
                }
            }
        )
    }

    private var isDefaultAppearance: Bool {
        let current = model.config.settings
        let defaults = AppSettings()
        return current.zoneColor == defaults.zoneColor
            && current.highlightColor == defaults.highlightColor
            && current.borderColor == defaults.borderColor
            && current.zoneOpacity == defaults.zoneOpacity
            && current.highlightOpacity == defaults.highlightOpacity
            && current.showZoneNumbers == defaults.showZoneNumbers
    }

    private func restoreDefaults() {
        let defaults = AppSettings()
        var settings = model.config.settings
        settings.zoneColor = defaults.zoneColor
        settings.highlightColor = defaults.highlightColor
        settings.borderColor = defaults.borderColor
        settings.zoneOpacity = defaults.zoneOpacity
        settings.highlightOpacity = defaults.highlightOpacity
        settings.showZoneNumbers = defaults.showZoneNumbers
        model.config.settings = settings
    }
}
