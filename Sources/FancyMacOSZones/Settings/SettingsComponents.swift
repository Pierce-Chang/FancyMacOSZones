import SwiftUI

/// Secondary explanatory line below a settings control label.
struct SettingsHelpText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

/// Section footer text, leading aligned (grouped forms align footers trailing by default).
struct SettingsFooterText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        SettingsHelpText(text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
    }
}

/// Form row with a title, optional help text, a slider and its formatted value.
struct SettingsSliderRow: View {
    let title: String
    let help: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Values are rounded to multiples of `step`. The slider itself stays continuous, because a
    /// stepped SwiftUI slider draws one tick mark per step.
    let step: Double
    let format: (Double) -> String

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: steppedValue, in: range)
                    .frame(minWidth: 140, idealWidth: 220, maxWidth: 260)
                    .accessibilityLabel(title)
                    .accessibilityValue(format(value))
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Text(title)
            if let help {
                SettingsHelpText(help)
            }
        }
    }

    private var steppedValue: Binding<Double> {
        Binding(
            get: { value },
            set: { newValue in
                let rounded = Self.rounded(newValue, step: step, range: range)
                if rounded != value {
                    value = rounded
                }
            }
        )
    }

    /// Nearest multiple of `step` inside `range`, trimmed to four decimals (0.3 instead of 0.30000000000000004).
    static func rounded(_ value: Double, step: Double, range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard step > 0, step.isFinite else { return clamped }
        let stepped = (clamped / step).rounded() * step
        let trimmed = (stepped * 10_000).rounded() / 10_000
        return min(max(trimmed, range.lowerBound), range.upperBound)
    }
}

/// Key combination shown like a key cap, e.g. "⌃⌥⌘←".
struct SettingsKeyCap: View {
    let keys: String

    var body: some View {
        Text(keys)
            .font(.system(.body, design: .rounded).weight(.medium))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
    }
}

/// Capsule shaped tag such as "Hauptbildschirm".
struct SettingsBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
    }
}

/// Formatting helpers for settings values.
enum SettingsFormat {
    static func points(_ value: Double) -> String {
        "\(Int(value.rounded())) pt"
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded())) %"
    }

    static func zoneCount(_ count: Int) -> String {
        count == 1 ? "1 Zone" : "\(count) Zonen"
    }
}
