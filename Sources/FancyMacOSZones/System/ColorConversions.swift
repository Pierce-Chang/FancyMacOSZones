import AppKit
import SwiftUI
import ZonesCore

/// Conversions between the persisted sRGB color, `NSColor` and SwiftUI `Color`.
///
/// Incoming colors are converted to sRGB, clamped to 0...1 and rounded to four decimals, so round trips
/// are stable and the config file stays readable. Colors without RGB components (pattern colors)
/// become opaque black.
extension RGBAColor {
    /// sRGB `NSColor` with the stored components (clamped to 0...1).
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(Self.unitComponent(red)),
            green: CGFloat(Self.unitComponent(green)),
            blue: CGFloat(Self.unitComponent(blue)),
            alpha: CGFloat(Self.unitComponent(alpha))
        )
    }

    init(nsColor: NSColor) {
        if let components = Self.srgbComponents(of: nsColor) {
            self.init(components)
        } else {
            Log.app.debug("Color without sRGB representation, using black")
            self.init(red: 0, green: 0, blue: 0, alpha: 1)
        }
    }

    var color: Color {
        Color(nsColor: nsColor)
    }

    init(color: Color) {
        if let components = Self.srgbComponents(of: NSColor(color)) {
            self.init(components)
        } else {
            // SwiftUI colors that have no AppKit counterpart: resolve them directly (sRGB components).
            let resolved = color.resolve(in: EnvironmentValues())
            self.init((
                red: Double(resolved.red),
                green: Double(resolved.green),
                blue: Double(resolved.blue),
                alpha: Double(resolved.opacity)
            ))
        }
    }

    // MARK: - Private

    private typealias Components = (red: Double, green: Double, blue: Double, alpha: Double)

    private init(_ components: Components) {
        self.init(
            red: Self.storedComponent(components.red),
            green: Self.storedComponent(components.green),
            blue: Self.storedComponent(components.blue),
            alpha: Self.storedComponent(components.alpha)
        )
    }

    /// sRGB components of any color that can be converted (catalog colors resolve with the current
    /// appearance), nil otherwise.
    private static func srgbComponents(of nsColor: NSColor) -> Components? {
        if let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingType(.componentBased)?.usingColorSpace(.sRGB) {
            return (
                red: Double(srgb.redComponent),
                green: Double(srgb.greenComponent),
                blue: Double(srgb.blueComponent),
                alpha: Double(srgb.alphaComponent)
            )
        }
        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = nsColor.cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil),
              let values = converted.components, values.count >= 4
        else { return nil }
        return (
            red: Double(values[0]),
            green: Double(values[1]),
            blue: Double(values[2]),
            alpha: Double(values[3])
        )
    }

    /// Clamped to 0...1, NaN becomes 0.
    private static func unitComponent(_ value: Double) -> Double {
        guard !value.isNaN else { return 0 }
        return min(max(value, 0), 1)
    }

    /// Clamped and rounded to four decimals for storage.
    private static func storedComponent(_ value: Double) -> Double {
        (unitComponent(value) * 10_000).rounded() / 10_000
    }
}
