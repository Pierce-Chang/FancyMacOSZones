import AppKit
import SwiftUI
import ZonesCore

/// Callbacks from the toolbar into the editor controller.
struct EditorToolbarActions {
    /// Saves (`asNew` for "Als neues Layout speichern") and closes the editor.
    var save: @MainActor (_ asNew: Bool) -> Void
    /// Closes without saving (asks first when there are unsaved changes).
    var cancel: @MainActor () -> Void
    /// Gives keyboard focus back to the canvas after a toolbar action or when leaving the name field.
    var focusCanvas: @MainActor () -> Void
}

/// Floating toolbar of the zone editor, hosted in `EditorToolbarPanel`. The toolbar defines no
/// keyboard shortcuts: keys typed into the name field must never trigger editor actions, the canvas
/// handles all shortcuts itself.
struct EditorToolbarView: View {
    @ObservedObject var session: EditorSession
    let actions: EditorToolbarActions
    /// Narrower variant for small screens.
    var compact = false

    @State private var showsHelp = false
    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            EditorToolbarDragHandle()
                .frame(width: 12, height: 26)
                .help("Werkzeugleiste verschieben")
                .accessibilityHidden(true)
            nameField
            ToolbarDivider()
            templateMenu
            ToolbarDivider()
            HStack(spacing: 2) {
                editButtons
            }
            ToolbarDivider()
            HStack(spacing: 2) {
                historyButtons
                helpButton
            }
            ToolbarDivider()
            HStack(spacing: 8) {
                closeButtons
            }
        }
        .font(.system(size: 13))
        .fixedSize()
    }

    // MARK: - Name

    private var nameField: some View {
        TextField("Layoutname", text: $session.name)
            .textFieldStyle(.roundedBorder)
            .frame(width: compact ? 140 : 200)
            .focused($nameFieldFocused)
            .onSubmit(leaveNameField)
            .onExitCommand(perform: leaveNameField)
            .help("Name des Layouts")
            .accessibilityLabel("Layoutname")
    }

    private func leaveNameField() {
        nameFieldFocused = false
        actions.focusCanvas()
    }

    // MARK: - Template menu

    private var templateMenu: some View {
        Menu {
            ForEach(TemplateKind.allCases, id: \.self) { kind in
                Menu {
                    ForEach(Array(kind.countRange), id: \.self) { count in
                        Button(EditorText.zoneCount(count)) {
                            perform { session.applyTemplate(kind, count: count) }
                        }
                    }
                } label: {
                    Label(kind.displayName, systemImage: kind.symbolName)
                }
            }
        } label: {
            if compact {
                Label("Vorlage", systemImage: "square.grid.2x2")
                    .labelStyle(.iconOnly)
            } else {
                Label("Vorlage", systemImage: "square.grid.2x2")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
        .help("Alle Zonen durch eine Vorlage ersetzen (lässt sich widerrufen)")
        .accessibilityLabel("Vorlage")
    }

    // MARK: - Buttons

    @ViewBuilder private var editButtons: some View {
        let hasSelection = !session.selection.isEmpty
        ToolbarIconButton(symbol: "plus.rectangle", title: "Neue Zone (Mitte des Bildschirms)") {
            perform { _ = session.addNewZone() }
        }
        ToolbarIconButton(symbol: "rectangle.split.2x1", title: "Vertikal teilen") {
            perform { _ = session.split(vertically: true) }
        }
        .disabled(!hasSelection)
        ToolbarIconButton(symbol: "rectangle.split.1x2", title: "Horizontal teilen") {
            perform { _ = session.split(vertically: false) }
        }
        .disabled(!hasSelection)
        ToolbarIconButton(symbol: "arrow.triangle.merge", title: "Zusammenführen") {
            perform { session.mergeSelected() }
        }
        .disabled(session.selection.count < 2)
        ToolbarIconButton(symbol: "trash", title: "Löschen (⌫)") {
            perform { session.deleteSelected() }
        }
        .disabled(!hasSelection)
        ToolbarIconButton(symbol: "xmark.rectangle", title: "Alle entfernen") {
            perform { session.deleteAll() }
        }
        .disabled(session.zones.isEmpty)
    }

    @ViewBuilder private var historyButtons: some View {
        ToolbarIconButton(symbol: "arrow.uturn.backward", title: "Widerrufen (⌘Z)") {
            perform { session.undo() }
        }
        .disabled(!session.canUndo)
        ToolbarIconButton(symbol: "arrow.uturn.forward", title: "Wiederholen (⇧⌘Z)") {
            perform { session.redo() }
        }
        .disabled(!session.canRedo)
    }

    private var helpButton: some View {
        ToolbarIconButton(symbol: "questionmark.circle", title: "Gesten und Tastenkürzel") {
            showsHelp.toggle()
        }
        .popover(isPresented: $showsHelp, arrowEdge: .bottom) {
            EditorHelpView()
        }
        .onChange(of: showsHelp) { _, isShown in
            if !isShown { actions.focusCanvas() }
        }
    }

    @ViewBuilder private var closeButtons: some View {
        Button("Abbrechen") {
            actions.cancel()
        }
        .buttonStyle(ToolbarTextButtonStyle(prominent: false))
        .help("Schließen, ohne zu speichern (Esc)")
        if session.editingCustomID != nil {
            if compact {
                ToolbarIconButton(symbol: "plus.square.on.square", title: "Als neues Layout speichern") {
                    actions.save(true)
                }
            } else {
                Button("Als neues Layout speichern") {
                    actions.save(true)
                }
                .buttonStyle(ToolbarTextButtonStyle(prominent: false))
                .help("Als zusätzliches Layout speichern, „\(session.initialName)“ bleibt unverändert")
            }
        }
        Button("Speichern") {
            actions.save(false)
        }
        .buttonStyle(ToolbarTextButtonStyle(prominent: true))
        .help(saveHelp)
    }

    private var saveHelp: String {
        if session.editingCustomID != nil {
            return "„\(session.initialName)“ überschreiben und diesem Bildschirm zuweisen (↩)"
        }
        return "Als neues Layout speichern und diesem Bildschirm zuweisen (↩)"
    }

    /// Runs a session action and hands the keyboard back to the canvas.
    private func perform(_ action: () -> Void) {
        action()
        actions.focusCanvas()
    }
}

// MARK: - Building blocks

private struct ToolbarDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 22)
    }
}

private struct ToolbarIconButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Toolbar buttons draw their own chrome so they look the same whether or not the panel is key.
private struct ToolbarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToolbarButtonChrome(configuration: configuration, prominent: false, horizontalPadding: 0, restingOpacity: 0)
    }
}

private struct ToolbarTextButtonStyle: ButtonStyle {
    var prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        ToolbarButtonChrome(configuration: configuration, prominent: prominent, horizontalPadding: 12, restingOpacity: 0.08)
    }
}

private struct ToolbarButtonChrome: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let horizontalPadding: CGFloat
    /// Background opacity of a non-prominent button that is neither hovered nor pressed.
    let restingOpacity: Double

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .fontWeight(prominent ? .semibold : .regular)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: 26)
            .background(background)
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(fillColor)
    }

    private var fillColor: Color {
        let highlighted = isEnabled && isHovering
        if prominent {
            return Color.accentColor.opacity(configuration.isPressed ? 0.72 : highlighted ? 0.9 : 1)
        }
        if !isEnabled { return Color.white.opacity(restingOpacity) }
        if configuration.isPressed { return Color.white.opacity(0.22) }
        return Color.white.opacity(highlighted ? 0.14 : restingOpacity)
    }
}

/// Grip at the leading edge of the toolbar; dragging it moves the panel.
private struct EditorToolbarDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> EditorToolbarDragHandleView {
        EditorToolbarDragHandleView()
    }

    func updateNSView(_ nsView: EditorToolbarDragHandleView, context: Context) {}
}

final class EditorToolbarDragHandleView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 26) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.42).setFill()
        let dot: CGFloat = 2.6
        let step: CGFloat = 4.6
        let originX = bounds.midX - (step + dot) / 2
        let originY = bounds.midY - (2 * step + dot) / 2
        for column in 0..<2 {
            for row in 0..<3 {
                let rect = CGRect(x: originX + CGFloat(column) * step, y: originY + CGFloat(row) * step, width: dot, height: dot)
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }
}

// MARK: - Help

/// Popover listing the editor's gestures and shortcuts.
private struct EditorHelpView: View {
    private struct Row: Identifiable {
        let id: Int
        let keys: String
        let text: String
    }

    private static let mouseRows = rows([
        ("Ziehen auf freier Fläche", "Neue Zone aufziehen"),
        ("⌥-Ziehen", "Neue Zone aufziehen, auch über anderen Zonen"),
        ("Klick", "Zone auswählen"),
        ("⇧-Klick", "Zone zur Auswahl hinzufügen oder entfernen"),
        ("Zone ziehen", "Auswahl verschieben"),
        ("Griff oder Kante ziehen", "Größe ändern"),
        ("⌥-Klick", "Zone an dieser Stelle vertikal teilen"),
        ("⇧⌥-Klick", "Zone an dieser Stelle horizontal teilen"),
        ("Rechtsklick", "Kontextmenü"),
        ("⌘ beim Ziehen", "Einrasten an Kanten aus"),
    ])

    private static let keyboardRows = rows([
        ("⌫ / ⌦", "Auswahl löschen"),
        ("Pfeiltasten", "Um 1 pt verschieben, mit ⇧ um 10 pt"),
        ("⇥ / ⇧⇥", "Nächste oder vorherige Zone auswählen"),
        ("⌘A", "Alle auswählen"),
        ("⌘D", "Duplizieren"),
        ("⌘Z / ⇧⌘Z", "Widerrufen / Wiederholen"),
        ("↩", "Speichern"),
        ("Esc", "Auswahl aufheben, ohne Auswahl schließen"),
        ("⌘W", "Schließen, bei Änderungen mit Rückfrage"),
    ])

    private static func rows(_ entries: [(String, String)]) -> [Row] {
        entries.enumerated().map { Row(id: $0.offset, keys: $0.element.0, text: $0.element.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Zonen-Editor")
                .font(.headline)
            section("Maus", rows: Self.mouseRows)
            section("Tastatur", rows: Self.keyboardRows)
            Text("Die Nummer einer Zone legt ihre Reihenfolge fest, etwa für die Tastenkürzel „Fenster in Zone 1 bis 9“.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 440)
    }

    private func section(_ title: String, rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(rows) { row in
                    GridRow {
                        Text(row.keys)
                            .fontWeight(.medium)
                            .gridColumnAlignment(.trailing)
                        Text(row.text)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
