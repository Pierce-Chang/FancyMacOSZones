import AppKit
import ZonesCore

/// Shows the zones of one screen. View coordinates: origin bottom-left of the overlay panel, which
/// covers the screen's visible frame (Cocoa global minus the panel origin).
///
/// Every zone is a Core Animation layer (fill, border, rounded corners) with a text layer for its number.
/// The GPU composites them, so there is no screen-sized bitmap to rasterize and keep in memory, and a
/// highlight change only touches colors, border widths and the stacking order.
final class ZoneOverlayView: NSView {
    /// One zone in view coordinates.
    struct Zone: Equatable {
        var rectView: CGRect
        /// Zone number shown to the user (index + 1).
        var number: Int
        var isHighlighted: Bool
    }

    /// Appearance taken from the settings.
    struct Style: Equatable {
        var zoneColor: RGBAColor
        var zoneOpacity: Double
        var highlightColor: RGBAColor
        var highlightOpacity: Double
        var borderColor: RGBAColor
        var showNumbers: Bool

        init(settings: AppSettings) {
            zoneColor = settings.zoneColor
            zoneOpacity = settings.zoneOpacity
            highlightColor = settings.highlightColor
            highlightOpacity = settings.highlightOpacity
            borderColor = settings.borderColor
            showNumbers = settings.showZoneNumbers
        }
    }

    private static let cornerRadius: CGFloat = 10
    private static let borderWidth: CGFloat = 1.5
    private static let highlightBorderWidth: CGFloat = 3
    private static let borderOpacity: Double = 0.6

    private(set) var zones: [Zone] = []
    private(set) var style: Style?

    /// Layer of each zone (index = position in `zones`), with its number layer as the only sublayer.
    private var zoneLayers: [CALayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Nothing is drawn into the view's own layer, the zones are sublayers.
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// Updates the content; touches the layers only when something changed.
    func update(zones: [Zone], style: Style) {
        guard zones != self.zones || style != self.style else { return }
        let geometryChanged = zones.map(\.rectView) != self.zones.map(\.rectView)
            || zones.map(\.number) != self.zones.map(\.number)
            || style.showNumbers != self.style?.showNumbers
        self.zones = zones
        self.style = style

        CATransaction.begin()
        // Plain property changes, no implicit animations (the panel fades as a whole).
        CATransaction.setDisableActions(true)
        if geometryChanged || zoneLayers.count != zones.count {
            layOutZoneLayers()
        }
        applyStyle(style)
        CATransaction.commit()
    }

    override var isOpaque: Bool { false }

    override var wantsUpdateLayer: Bool { true }

    /// The view's own layer has no content; see `update(zones:style:)`.
    override func updateLayer() {}

    /// Never takes part in hit testing (the panel ignores mouse events anyway).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = backingScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for numberLayer in zoneLayers.compactMap(Self.numberLayer(of:)) {
            numberLayer.contentsScale = scale
        }
        CATransaction.commit()
    }

    // MARK: - Layers

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 2
    }

    /// Creates or removes zone layers to match `zones` and sets frames, corner radii and numbers.
    private func layOutZoneLayers() {
        guard let hostLayer = layer else { return }
        while zoneLayers.count > zones.count {
            zoneLayers.removeLast().removeFromSuperlayer()
        }
        while zoneLayers.count < zones.count {
            let zoneLayer = Self.makeZoneLayer(scale: backingScale)
            hostLayer.addSublayer(zoneLayer)
            zoneLayers.append(zoneLayer)
        }
        let showNumbers = style?.showNumbers ?? false
        for (zone, zoneLayer) in zip(zones, zoneLayers) {
            let rectView = zone.rectView.standardized
            zoneLayer.frame = rectView
            zoneLayer.cornerRadius = max(0, min(Self.cornerRadius, rectView.width / 2, rectView.height / 2))
            guard let numberLayer = Self.numberLayer(of: zoneLayer) else { continue }
            layOutNumber(numberLayer, number: zone.number, in: rectView.size, visible: showNumbers)
        }
    }

    /// Colors, border widths and stacking order. Highlighted zones lie on top of overlapping neighbours.
    private func applyStyle(_ style: Style) {
        let zoneFill = Self.color(style.zoneColor, opacity: style.zoneOpacity).cgColor
        let zoneBorder = Self.color(style.borderColor, opacity: Self.borderOpacity).cgColor
        let highlightFill = Self.color(style.highlightColor, opacity: style.highlightOpacity).cgColor
        let highlightBorder = Self.color(style.highlightColor, opacity: 1).cgColor
        for (zone, zoneLayer) in zip(zones, zoneLayers) {
            let lineWidth = zone.isHighlighted ? Self.highlightBorderWidth : Self.borderWidth
            let rectView = zone.rectView.standardized
            // Like the drawn version: a zone too small for its border is left out.
            zoneLayer.isHidden = !(rectView.width > lineWidth * 2 && rectView.height > lineWidth * 2)
            zoneLayer.backgroundColor = zone.isHighlighted ? highlightFill : zoneFill
            zoneLayer.borderColor = zone.isHighlighted ? highlightBorder : zoneBorder
            zoneLayer.borderWidth = lineWidth
            zoneLayer.zPosition = zone.isHighlighted ? 1 : 0
        }
    }

    /// Centers the zone number (bold, white, with a shadow) in a zone of `zoneSize`; hidden when it does
    /// not fit. Size `clamp(min(w, h) * 0.28, 18, 96)`.
    private func layOutNumber(_ numberLayer: CATextLayer, number: Int, in zoneSize: CGSize, visible: Bool) {
        let fontSize = SnapMath.clamp(min(zoneSize.width, zoneSize.height) * 0.28, 18, 96)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let text = String(number)
        let textSize = NSAttributedString(string: text, attributes: [.font: font]).size()
        guard visible, textSize.width < zoneSize.width, textSize.height < zoneSize.height else {
            numberLayer.isHidden = true
            return
        }
        numberLayer.isHidden = false
        numberLayer.string = text
        numberLayer.font = font
        numberLayer.fontSize = fontSize
        let width = ceil(textSize.width) + 2
        let height = ceil(textSize.height)
        numberLayer.frame = CGRect(
            x: ((zoneSize.width - width) / 2).rounded(),
            y: ((zoneSize.height - height) / 2).rounded(),
            width: width,
            height: height
        )
    }

    private static func makeZoneLayer(scale: CGFloat) -> CALayer {
        let zoneLayer = CALayer()
        zoneLayer.masksToBounds = false
        let numberLayer = CATextLayer()
        numberLayer.alignmentMode = .center
        numberLayer.isWrapped = false
        numberLayer.truncationMode = .none
        numberLayer.foregroundColor = NSColor.white.cgColor
        numberLayer.contentsScale = scale
        numberLayer.shadowColor = NSColor.black.cgColor
        numberLayer.shadowOpacity = 0.55
        numberLayer.shadowRadius = 3
        numberLayer.shadowOffset = CGSize(width: 0, height: -1)
        numberLayer.isHidden = true
        zoneLayer.addSublayer(numberLayer)
        return zoneLayer
    }

    private static func numberLayer(of zoneLayer: CALayer) -> CATextLayer? {
        zoneLayer.sublayers?.first as? CATextLayer
    }

    /// The color with its own alpha multiplied by `opacity` (clamped to 0...1).
    private static func color(_ color: RGBAColor, opacity: Double) -> NSColor {
        let base = color.nsColor
        let factor = opacity.isFinite ? min(max(opacity, 0), 1) : 1
        return base.withAlphaComponent(base.alphaComponent * CGFloat(factor))
    }
}
