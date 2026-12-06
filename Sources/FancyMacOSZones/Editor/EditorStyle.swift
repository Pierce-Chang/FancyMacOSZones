import AppKit

/// Small geometry helpers shared by the editor files.
enum EditorGeometry {
    /// True when origin and size are finite numbers (no NaN, no infinity, not null).
    static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
    }

    /// Compares every edge with a tolerance (any coordinate space, both rects in the same one).
    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.5) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }
}

/// Colors, fonts and metrics of the editor canvas. The editor always renders dark and does not use
/// the overlay colors from the settings, so numbers, handles and guides stay legible on any wallpaper.
@MainActor
enum EditorStyle {
    static let backdrop = NSColor(white: 0, alpha: 0.5)
    static let zoneFill = NSColor(white: 1, alpha: 0.10)
    static let zoneHoverFill = NSColor(white: 1, alpha: 0.17)
    static let zoneBorder = NSColor(white: 1, alpha: 0.42)
    static let numberColor = NSColor(white: 1, alpha: 0.96)
    static let secondaryTextColor = NSColor(white: 1, alpha: 0.72)
    static let pillBackground = NSColor(white: 0.08, alpha: 0.78)
    static let pillBorder = NSColor(white: 1, alpha: 0.14)
    static let handleFill = NSColor.white

    /// Resolved at draw time so a changed system accent color is picked up.
    static var accent: NSColor { .controlAccentColor }
    static var selectedFill: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.30) }
    static var guide: NSColor { .systemPink }
    static var invalid: NSColor { .systemRed }

    /// Gap between the drawn tile and the zone's true rect, so adjacent zones read as separate tiles.
    static let tileInset: CGFloat = 2
    static let cornerRadius: CGFloat = 10
    /// Drawn size of a resize handle (its hit area is `EditorMath.handleSize`).
    static let handleKnobSize: CGFloat = 9

    static let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    static let hintFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let emptyTitleFont = NSFont.systemFont(ofSize: 22, weight: .semibold)
    static let emptyBodyFont = NSFont.systemFont(ofSize: 14, weight: .regular)

    static let textShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        return shadow
    }()

    private static var numberFonts: [Int: NSFont] = [:]

    /// Bold rounded font for zone numbers, cached per half point size.
    static func numberFont(size: CGFloat) -> NSFont {
        let key = Int((size * 2).rounded())
        if let cached = numberFonts[key] { return cached }
        let pointSize = CGFloat(key) / 2
        let base = NSFont.systemFont(ofSize: pointSize, weight: .bold)
        var font = base
        if let descriptor = base.fontDescriptor.withDesign(.rounded), let rounded = NSFont(descriptor: descriptor, size: pointSize) {
            font = rounded
        }
        if numberFonts.count > 64 { numberFonts.removeAll() }
        numberFonts[key] = font
        return font
    }
}

/// German UI texts shared by the canvas, its context menu and the toolbar.
enum EditorText {
    /// "1 Zone", "3 Zonen".
    static func zoneCount(_ count: Int) -> String {
        count == 1 ? "1 Zone" : "\(count) Zonen"
    }

    /// Size of a rect in whole points, e.g. "960 × 1080".
    static func size(of rect: CGRect) -> String {
        guard rect.width.isFinite, rect.height.isFinite else { return "" }
        return "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
    }

    /// Bottom hint line of the canvas, longest first; the first one that fits is shown.
    static let hintVariants = [
        "Ziehen auf freier Fläche oder ⌥-Ziehen: neue Zone   ·   Klick: auswählen, ⇧ für mehrere   ·   ⌥-Klick: vertikal teilen, ⇧⌥ horizontal   ·   Rechtsklick: Menü   ·   ⌘ beim Ziehen: ohne Einrasten   ·   ↩ Speichern   ·   Esc Abbrechen",
        "⌥-Ziehen: neue Zone   ·   ⌥-Klick: teilen   ·   Rechtsklick: Menü   ·   ↩ Speichern   ·   Esc Abbrechen",
        "↩ Speichern   ·   Esc Abbrechen",
    ]

    static func accessibilitySummary(zoneCount count: Int, selectedCount: Int) -> String {
        selectedCount == 0 ? zoneCount(count) : "\(zoneCount(count)), \(selectedCount) ausgewählt"
    }

    /// Value of the canvas for VoiceOver, e.g. "3 Zonen, Zone 2 ausgewählt, 504 × 944 pt, x 504, y 0".
    /// `rectsView` are the zones in canvas points, `selection` the selected indices (ascending).
    static func accessibilitySummary(rectsView: [CGRect], selection: [Int]) -> String {
        if selection.count == 1, let index = selection.first, rectsView.indices.contains(index) {
            return "\(zoneCount(rectsView.count)), Zone \(index + 1) ausgewählt, \(accessibilityGeometry(of: rectsView[index]))"
        }
        return accessibilitySummary(zoneCount: rectsView.count, selectedCount: selection.count)
    }

    /// Size and position of a zone in canvas points, e.g. "504 × 944 pt, x 504, y 0".
    static func accessibilityGeometry(of rectView: CGRect) -> String {
        guard rectView.minX.isFinite, rectView.minY.isFinite else { return size(of: rectView) }
        return "\(size(of: rectView)) pt, x \(Int(rectView.minX.rounded())), y \(Int(rectView.minY.rounded()))"
    }
}
