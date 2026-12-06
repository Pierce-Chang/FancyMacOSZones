import AppKit
import ZonesCore

/// Cursors of the editor canvas.
@MainActor
enum EditorCursors {
    /// Empty space: a rubber band creates a zone. Also used while ⌥ shows a split line.
    static var create: NSCursor { .crosshair }
    /// Over a zone: it can be moved.
    static var movable: NSCursor { .openHand }
    /// While the selection is being moved.
    static var moving: NSCursor { .closedHand }

    /// Resize cursor for a handle. macOS 15 and later use the system frame resize cursors; macOS 14
    /// uses the classic edge cursors and drawn diagonal cursors for the corners (AppKit offers none).
    static func resize(_ handle: ResizeHandle) -> NSCursor {
        if #available(macOS 15.0, *) {
            return NSCursor.frameResize(position: framePosition(for: handle), directions: .all)
        }
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight: return diagonalDescending
        case .topRight, .bottomLeft: return diagonalAscending
        }
    }

    @available(macOS 15.0, *)
    private static func framePosition(for handle: ResizeHandle) -> NSCursor.FrameResizePosition {
        switch handle {
        case .topLeft: return .topLeft
        case .top: return .top
        case .topRight: return .topRight
        case .right: return .right
        case .bottomRight: return .bottomRight
        case .bottom: return .bottom
        case .bottomLeft: return .bottomLeft
        case .left: return .left
        }
    }

    /// Double arrow from top left to bottom right.
    private static let diagonalDescending = NSCursor(image: diagonalArrowImage(descending: true), hotSpot: NSPoint(x: 10, y: 10))
    /// Double arrow from bottom left to top right.
    private static let diagonalAscending = NSCursor(image: diagonalArrowImage(descending: false), hotSpot: NSPoint(x: 10, y: 10))

    /// 20 × 20 pt double arrow, black with a white outline like the system cursors. The drawing
    /// handler only uses Core Graphics, so it is safe on whatever thread AppKit renders the image.
    nonisolated private static func diagonalArrowImage(descending: Bool) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: 10, y: 10)
            // Image space is y up: the top-left to bottom-right diagonal points at -45 degrees.
            context.rotate(by: descending ? -.pi / 4 : .pi / 4)
            let half: CGFloat = 7.5
            let headLength: CGFloat = 4.5
            let headWidth: CGFloat = 4
            let shaft: CGFloat = 1.1
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -half, y: 0))
            path.addLine(to: CGPoint(x: -half + headLength, y: headWidth))
            path.addLine(to: CGPoint(x: -half + headLength, y: shaft))
            path.addLine(to: CGPoint(x: half - headLength, y: shaft))
            path.addLine(to: CGPoint(x: half - headLength, y: headWidth))
            path.addLine(to: CGPoint(x: half, y: 0))
            path.addLine(to: CGPoint(x: half - headLength, y: -headWidth))
            path.addLine(to: CGPoint(x: half - headLength, y: -shaft))
            path.addLine(to: CGPoint(x: -half + headLength, y: -shaft))
            path.addLine(to: CGPoint(x: -half + headLength, y: -headWidth))
            path.closeSubpath()
            context.setLineJoin(.round)
            context.setLineWidth(2.5)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.addPath(path)
            context.strokePath()
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path)
            context.fillPath()
            return true
        }
    }
}
