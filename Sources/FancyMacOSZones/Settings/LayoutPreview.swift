import SwiftUI
import ZonesCore

/// Colors and options for `LayoutPreview`.
struct LayoutPreviewStyle {
    enum Backdrop {
        /// Subtle neutral screen that adapts to light and dark mode (thumbnails).
        case neutral
        /// Colored wallpaper, used to show the real overlay colors.
        case desktop
    }

    var backdrop: Backdrop
    var zoneFill: Color
    var zoneOpacity: Double
    var zoneBorder: Color
    var zoneBorderOpacity: Double
    var highlightFill: Color
    var highlightOpacity: Double
    var numberColor: Color
    var numberShadow: Bool
    var showNumbers: Bool

    /// Accent tinted thumbnails for layout pickers and cards.
    static let standard = LayoutPreviewStyle(
        backdrop: .neutral,
        zoneFill: .accentColor,
        zoneOpacity: 0.18,
        zoneBorder: .accentColor,
        zoneBorderOpacity: 0.75,
        highlightFill: .accentColor,
        highlightOpacity: 0.55,
        numberColor: .primary.opacity(0.75),
        numberShadow: false,
        showNumbers: true
    )

    /// Mirrors the drag overlay drawn with the user's appearance settings.
    static func overlay(_ settings: AppSettings) -> LayoutPreviewStyle {
        LayoutPreviewStyle(
            backdrop: .desktop,
            zoneFill: settings.zoneColor.color,
            zoneOpacity: settings.zoneOpacity,
            zoneBorder: settings.borderColor.color,
            zoneBorderOpacity: 0.6,
            highlightFill: settings.highlightColor.color,
            highlightOpacity: settings.highlightOpacity,
            numberColor: .white,
            numberShadow: true,
            showNumbers: settings.showZoneNumbers
        )
    }
}

/// Draws normalized zones (unit square, origin top-left) into an aspect correct rounded "screen"
/// with zone numbers (index + 1). Zones are laid out like `ZoneGeometry.frame(forNormalized:in:spacing:)`.
struct LayoutPreview: View {
    var zones: [CGRect]
    var aspectRatio: CGFloat
    var highlighted: Set<Int>
    /// Zone spacing as a fraction of the screen width; nil uses a small default gap.
    var spacingFraction: CGFloat?
    var style: LayoutPreviewStyle

    init(
        zones: [CGRect],
        aspectRatio: CGFloat = 16.0 / 10.0,
        highlighted: Set<Int> = [],
        spacingFraction: CGFloat? = nil,
        style: LayoutPreviewStyle = .standard
    ) {
        self.zones = zones
        self.aspectRatio = aspectRatio
        self.highlighted = highlighted
        self.spacingFraction = spacingFraction
        self.style = style
    }

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .aspectRatio(Self.sanitizedAspectRatio(aspectRatio), contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityDescription)
    }

    // MARK: - Drawing (view coordinates, origin top-left)

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard size.width >= 4, size.height >= 4 else { return }

        let screenRectView = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
        let screenCornerRadius = min(8, max(3, min(size.width, size.height) * 0.05))
        let screenPath = Path(roundedRect: screenRectView, cornerRadius: screenCornerRadius, style: .continuous)
        drawBackdrop(screenPath, in: screenRectView, context: &context)

        let drawable = zones.enumerated().filter { Self.isDrawable($0.element) }
        guard !drawable.isEmpty else {
            drawEmptyHint(in: screenRectView, context: &context)
            return
        }

        let gap = gapLength(for: screenRectView.size)
        let areaView = screenRectView.insetBy(dx: gap / 2, dy: gap / 2)
        for (index, zone) in drawable {
            let zoneRectView = Self.zoneRect(zone, in: areaView, gap: gap)
            drawZone(index: index, rect: zoneRectView, context: &context)
        }
    }

    private func drawBackdrop(_ path: Path, in rect: CGRect, context: inout GraphicsContext) {
        switch style.backdrop {
        case .neutral:
            context.fill(path, with: .color(.primary.opacity(0.05)))
            context.stroke(path, with: .color(.primary.opacity(0.22)), lineWidth: 1)
        case .desktop:
            let gradient = Gradient(colors: [
                Color(red: 0.13, green: 0.27, blue: 0.50),
                Color(red: 0.40, green: 0.26, blue: 0.54),
            ])
            context.fill(
                path,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            context.stroke(path, with: .color(.black.opacity(0.25)), lineWidth: 1)
        }
    }

    private func drawZone(index: Int, rect: CGRect, context: inout GraphicsContext) {
        let cornerRadius = min(6, max(1.5, min(rect.width, rect.height) * 0.08))
        let path = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
        let isHighlighted = highlighted.contains(index)
        if isHighlighted {
            context.fill(path, with: .color(style.highlightFill.opacity(style.highlightOpacity)))
            context.stroke(path, with: .color(style.highlightFill), lineWidth: 2)
        } else {
            context.fill(path, with: .color(style.zoneFill.opacity(style.zoneOpacity)))
            context.stroke(path, with: .color(style.zoneBorder.opacity(style.zoneBorderOpacity)), lineWidth: 1)
        }
        if style.showNumbers {
            drawNumber(index + 1, in: rect, context: &context)
        }
    }

    private func drawNumber(_ number: Int, in rect: CGRect, context: inout GraphicsContext) {
        let fontSize = min(30, min(rect.width, rect.height) * 0.42)
        guard fontSize >= 7 else { return }
        var textContext = context
        if style.numberShadow {
            textContext.addFilter(.shadow(color: .black.opacity(0.55), radius: 1.5, x: 0, y: 0.5))
        }
        let text = Text("\(number)")
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
            .foregroundStyle(style.numberColor)
        textContext.draw(text, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    private func drawEmptyHint(in rect: CGRect, context: inout GraphicsContext) {
        let fontSize = min(13, max(8, rect.height * 0.14))
        let text = Text("Keine Zonen")
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(.secondary)
        context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    /// Gap between zones in view points. Real spacing scaled to a thumbnail is often below one point,
    /// so it is exaggerated on top of a minimum gap that keeps neighbouring zones apart.
    private func gapLength(for size: CGSize) -> CGFloat {
        let shortSide = min(size.width, size.height)
        let gap: CGFloat
        if let spacingFraction, spacingFraction.isFinite {
            gap = 1.5 + max(0, spacingFraction) * size.width * 2.5
        } else {
            gap = max(1.5, shortSide * 0.02)
        }
        return min(gap, shortSide * 0.2)
    }

    /// Same mapping as `ZoneGeometry.frame`: zone inside the inset area, then inset by half the gap.
    private static func zoneRect(_ zone: CGRect, in areaView: CGRect, gap: CGFloat) -> CGRect {
        let rawRect = CGRect(
            x: areaView.minX + zone.minX * areaView.width,
            y: areaView.minY + zone.minY * areaView.height,
            width: zone.width * areaView.width,
            height: zone.height * areaView.height
        )
        guard rawRect.width > gap + 1, rawRect.height > gap + 1 else { return rawRect }
        return rawRect.insetBy(dx: gap / 2, dy: gap / 2)
    }

    private static func isDrawable(_ zone: CGRect) -> Bool {
        zone.origin.x.isFinite && zone.origin.y.isFinite
            && zone.size.width.isFinite && zone.size.height.isFinite
            && zone.width > 0 && zone.height > 0
    }

    private static func sanitizedAspectRatio(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite, ratio > 0 else { return 16.0 / 10.0 }
        return min(max(ratio, 0.25), 4)
    }

    private var accessibilityDescription: String {
        let count = zones.filter(Self.isDrawable).count
        guard count > 0 else { return "Layoutvorschau ohne Zonen" }
        var description = "Layoutvorschau mit \(SettingsFormat.zoneCount(count))"
        let highlightedNumbers = highlighted.filter { $0 >= 0 && $0 < zones.count }.sorted().map { String($0 + 1) }
        if !highlightedNumbers.isEmpty {
            description += ", hervorgehoben: Zone \(highlightedNumbers.joined(separator: ", "))"
        }
        return description
    }
}
