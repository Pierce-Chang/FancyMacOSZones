import AppKit
import SwiftUI

/// Borderless window that covers one screen's work area and hosts the editor canvas.
/// Borderless windows refuse key status by default; the editor needs it for its shortcuts.
final class EditorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// The window is placed exactly on the work area (Cocoa global); never let AppKit move it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Floating toolbar panel above the editor window. It becomes key only when a control needs the
/// keyboard (the name field), so the canvas keeps receiving the editor shortcuts.
final class EditorToolbarPanel: NSPanel {
    /// Handles keys the panel itself does not use while no text is being edited (the canvas
    /// shortcuts). Returns true when the key was used.
    var forwardKey: ((NSEvent) -> Bool)?
    /// Esc pressed while the panel is key (leaves the name field).
    var onCancelOperation: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEditingText {
            // Menu bar apps have no Edit menu, so the standard text commands are routed by hand.
            if let action = Self.textEditingAction(for: event), NSApp.sendAction(action, to: nil, from: self) {
                return true
            }
            // ⌘W, ⌘, ⌘H and ⌘M act on the editor, not on the main menu, also while the name is edited.
            if Self.isWindowCommand(event), let forwardKey, forwardKey(event) {
                return true
            }
        } else if event.modifierFlags.contains(.command), let forwardKey, forwardKey(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !isEditingText, let forwardKey, forwardKey(event) { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCancelOperation {
            onCancelOperation()
        } else {
            super.cancelOperation(sender)
        }
    }

    /// True while the field editor of a text field is first responder.
    private var isEditingText: Bool {
        firstResponder is NSText
    }

    /// ⌘W, ⌘, (settings), ⌘H and ⌘M: window and app commands the canvas handles itself.
    private static func isWindowCommand(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == [.command], let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        return ["w", ",", "h", "m"].contains(key)
    }

    private static func textEditingAction(for event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        if flags == [.command] {
            switch key {
            case "x": return #selector(NSText.cut(_:))
            case "c": return #selector(NSText.copy(_:))
            case "v": return #selector(NSText.paste(_:))
            case "a": return #selector(NSText.selectAll(_:))
            case "z": return Selector(("undo:"))
            default: return nil
            }
        }
        if flags == [.command, .shift], key == "z" {
            return Selector(("redo:"))
        }
        return nil
    }
}

/// HUD background of the toolbar panel. Dragging its margin moves the panel.
final class EditorToolbarBackgroundView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Hosts the SwiftUI toolbar. Its controls must not drag the panel (selecting text in the name field
/// would move the window instead); the grip and the panel margin do that.
final class EditorToolbarHostingView: NSHostingView<EditorToolbarView> {
    override var mouseDownCanMoveWindow: Bool { false }

    /// SwiftUI buttons hit this view itself; they must not take keyboard focus from the canvas. The
    /// name field is an AppKit text field subview and still makes the panel key.
    override var needsPanelToBecomeKey: Bool { false }
}
