import SwiftUI
import ZonesCore

/// "Bildschirme": one card per connected screen, the saved custom layouts and screens that are
/// remembered but not connected.
struct ScreensSettingsView: View {
    @ObservedObject var model: AppModel
    let actions: SettingsActions

    var body: some View {
        let names = ScreenDisplayNames(screens: model.screens)
        Form {
            if model.screens.isEmpty {
                Section {
                    Text("Keine Bildschirme gefunden.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(model.screens) { screen in
                ScreenLayoutSection(
                    model: model,
                    screen: screen,
                    displayName: names.name(for: screen),
                    actions: actions
                )
            }
            SavedLayoutsSection(model: model)
            DisconnectedScreensSection(model: model)
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshScreens()
        }
    }
}

// MARK: - Screen card

private struct ScreenLayoutSection: View {
    @ObservedObject var model: AppModel
    let screen: ScreenInfo
    let displayName: String
    let actions: SettingsActions

    /// Bumped when a picker choice is not applied, so the pop-up button shows the model value again.
    @State private var layoutPickerRevision = 0

    private enum LayoutKind: Hashable {
        case noZones
        case template(TemplateKind)
        case custom
    }

    var body: some View {
        let screenConfig = model.screenConfig(for: screen.id)
        Section {
            preview(screenConfig)
            layoutPicker
            if case .template(let kind, _) = screenConfig.layout {
                countRow(kind: kind)
            }
            if case .custom(let layoutID) = screenConfig.layout {
                customLayoutPicker(selectedID: layoutID)
            }
            SettingsSliderRow(
                title: "Abstand",
                help: "Lücke zwischen den Zonen und zum Rand des Arbeitsbereichs.",
                value: spacingBinding,
                range: 0...40,
                step: 1,
                format: SettingsFormat.points
            )
            LabeledContent {
                Button("Bearbeiten…") {
                    actions.openEditor(screen.id)
                }
            } label: {
                Text("Zonen-Editor")
                SettingsHelpText("Zonen direkt auf diesem Bildschirm zeichnen, teilen und anpassen.")
            }
        } header: {
            header
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "display")
                .accessibilityHidden(true)
            Text(displayName)
            Text(screen.resolutionDescription)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
            if screen.isPrimary {
                SettingsBadge(text: "Hauptbildschirm")
            }
            Spacer()
        }
    }

    private func preview(_ screenConfig: ScreenConfig) -> some View {
        let zonesNormalized = model.config.zones(for: screenConfig.layout)
        let visibleFrameCocoa = screen.visibleFrame
        let aspectRatio = visibleFrameCocoa.height > 0 ? visibleFrameCocoa.width / visibleFrameCocoa.height : 16.0 / 10.0
        let spacingFraction: CGFloat? = visibleFrameCocoa.width > 0
            ? CGFloat(screenConfig.spacing) / visibleFrameCocoa.width
            : nil
        let layoutName = model.config.displayName(for: screenConfig.layout)
        let caption = zonesNormalized.isEmpty
            ? layoutName
            : "\(layoutName) · \(SettingsFormat.zoneCount(zonesNormalized.count))"
        return VStack(spacing: 8) {
            // A fixed height lets the aspect ratio pick the width (portrait screens stay narrow).
            LayoutPreview(zones: zonesNormalized, aspectRatio: aspectRatio, spacingFraction: spacingFraction)
                .frame(height: 160)
            Text(caption)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    // MARK: Layout type

    private var layoutPicker: some View {
        Picker(selection: kindBinding) {
            Text("Keine").tag(LayoutKind.noZones)
            Divider()
            ForEach(TemplateKind.allCases, id: \.self) { kind in
                Label(kind.displayName, systemImage: kind.symbolName)
                    .tag(LayoutKind.template(kind))
            }
            Divider()
            Text("Benutzerdefiniert").tag(LayoutKind.custom)
        } label: {
            Text("Layout")
            if model.config.customLayouts.isEmpty {
                SettingsHelpText("„Benutzerdefiniert“ öffnet den Editor für ein eigenes Layout.")
            }
        }
        .id(layoutPickerRevision)
    }

    private var kindBinding: Binding<LayoutKind> {
        Binding(
            get: { Self.kind(of: model.screenConfig(for: screen.id).layout) },
            set: { selectKind($0) }
        )
    }

    private func selectKind(_ kind: LayoutKind) {
        let current = model.screenConfig(for: screen.id).layout
        guard kind != Self.kind(of: current) else { return }
        switch kind {
        case .noZones:
            model.updateScreenConfig(screen.id) { $0.layout = nil }
        case .template(let templateKind):
            // Keep the zone count when switching between templates (3 columns to 3 rows).
            var count = templateKind.defaultCount
            if case .template(_, let currentCount) = current {
                count = Self.clamp(currentCount, to: templateKind.countRange)
            }
            model.updateScreenConfig(screen.id) { $0.layout = .template(templateKind, count: count) }
        case .custom:
            if let firstLayout = model.config.customLayouts.first {
                model.updateScreenConfig(screen.id) { $0.layout = .custom(firstLayout.id) }
            } else {
                // Nothing to pick yet: draw one. Saving in the editor assigns it to this screen.
                layoutPickerRevision += 1
                actions.openEditor(screen.id)
            }
        }
    }

    // MARK: Template count

    private func countRow(kind: TemplateKind) -> some View {
        let range = kind.countRange
        let binding = countBinding(kind: kind)
        return LabeledContent {
            HStack(spacing: 8) {
                Text("\(binding.wrappedValue)")
                    .monospacedDigit()
                    .frame(minWidth: 22, alignment: .trailing)
                Stepper("Anzahl der Zonen", value: binding, in: range)
                    .labelsHidden()
            }
        } label: {
            Text("Anzahl der Zonen")
            SettingsHelpText("\(range.lowerBound) bis \(range.upperBound)")
        }
    }

    private func countBinding(kind: TemplateKind) -> Binding<Int> {
        Binding(
            get: {
                if case .template(_, let count) = model.screenConfig(for: screen.id).layout {
                    return Self.clamp(count, to: kind.countRange)
                }
                return kind.defaultCount
            },
            set: { newCount in
                let count = Self.clamp(newCount, to: kind.countRange)
                model.updateScreenConfig(screen.id) { $0.layout = .template(kind, count: count) }
            }
        )
    }

    // MARK: Custom layout

    private func customLayoutPicker(selectedID: UUID) -> some View {
        let layouts = model.config.customLayouts
        let isKnown = layouts.contains { $0.id == selectedID }
        return Picker(selection: customLayoutBinding(fallback: selectedID)) {
            if !isKnown {
                Text("Unbekanntes Layout").tag(selectedID)
            }
            ForEach(layouts) { layout in
                Text(Self.displayName(of: layout)).tag(layout.id)
            }
        } label: {
            Text("Eigenes Layout")
        }
    }

    private func customLayoutBinding(fallback: UUID) -> Binding<UUID> {
        Binding(
            get: {
                if case .custom(let layoutID) = model.screenConfig(for: screen.id).layout {
                    return layoutID
                }
                return fallback
            },
            set: { layoutID in
                model.updateScreenConfig(screen.id) { $0.layout = .custom(layoutID) }
            }
        )
    }

    // MARK: Spacing

    private var spacingBinding: Binding<Double> {
        Binding(
            get: { model.screenConfig(for: screen.id).spacing },
            set: { newValue in
                model.updateScreenConfig(screen.id) { $0.spacing = newValue.rounded() }
            }
        )
    }

    // MARK: Helpers

    private static func kind(of layout: LayoutRef?) -> LayoutKind {
        switch layout {
        case nil: return .noZones
        case .template(let kind, _)?: return .template(kind)
        case .custom?: return .custom
        }
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func displayName(of layout: ZoneLayout) -> String {
        let trimmed = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unbenanntes Layout" : trimmed
    }
}

// MARK: - Saved layouts

private struct SavedLayoutsSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let layouts = model.config.customLayouts
        let aspectRatio = referenceAspectRatio
        Section {
            if layouts.isEmpty {
                Text("Noch keine eigenen Layouts. Erstelle eines mit „Bearbeiten…“ bei einem Bildschirm.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(layouts) { layout in
                    SavedLayoutRow(
                        model: model,
                        layout: layout,
                        aspectRatio: aspectRatio,
                        details: details(for: layout)
                    )
                }
            }
        } header: {
            Text("Gespeicherte Layouts")
        }
    }

    /// Work area aspect ratio of the primary screen, used for all thumbnails.
    private var referenceAspectRatio: CGFloat {
        let screen = model.screens.first(where: \.isPrimary) ?? model.screens.first
        guard let visibleFrameCocoa = screen?.visibleFrame, visibleFrameCocoa.height > 0 else { return 16.0 / 10.0 }
        return visibleFrameCocoa.width / visibleFrameCocoa.height
    }

    private func details(for layout: ZoneLayout) -> String {
        let names = ScreenDisplayNames(screens: model.screens)
        let usedOn = model.screens
            .filter { model.screenConfig(for: $0.id).layout == .custom(layout.id) }
            .map { names.name(for: $0) }
        var text = SettingsFormat.zoneCount(layout.zones.count)
        if !usedOn.isEmpty {
            text += " · verwendet auf \(usedOn.joined(separator: ", "))"
        }
        return text
    }
}

private struct SavedLayoutRow: View {
    @ObservedObject var model: AppModel
    let layout: ZoneLayout
    let aspectRatio: CGFloat
    let details: String

    @State private var draftName: String
    @State private var isConfirmingDelete = false
    @FocusState private var isNameFocused: Bool

    init(model: AppModel, layout: ZoneLayout, aspectRatio: CGFloat, details: String) {
        self.model = model
        self.layout = layout
        self.aspectRatio = aspectRatio
        self.details = details
        _draftName = State(initialValue: layout.name)
    }

    var body: some View {
        HStack(spacing: 12) {
            LayoutPreview(zones: layout.zones, aspectRatio: aspectRatio)
                .frame(width: 80, height: 50)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($isNameFocused)
                    .onSubmit(commitName)
                    .frame(maxWidth: 260)
                    .accessibilityLabel("Name des Layouts")
                SettingsHelpText(details)
            }
            Spacer(minLength: 8)
            Button(role: .destructive) {
                isConfirmingDelete = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Layout löschen")
            .accessibilityLabel("Layout löschen")
        }
        .padding(.vertical, 2)
        .onChange(of: draftName) { _, newName in
            // Applied while typing (saved after the usual short delay), so quitting without Return or
            // leaving the field keeps the new name. An empty field is restored by `commitName`.
            guard isNameFocused else { return }
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                model.renameCustomLayout(id: layout.id, to: trimmed)
            }
        }
        .onChange(of: layout.name) { _, newName in
            if !isNameFocused {
                draftName = newName
            }
        }
        .onChange(of: isNameFocused) { _, focused in
            if !focused {
                commitName()
            }
        }
        .onDisappear(perform: commitName)
        .confirmationDialog(
            "„\(layout.name)“ löschen?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Löschen", role: .destructive) {
                model.deleteCustomLayout(id: layout.id)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Bildschirme mit diesem Layout erhalten wieder ihr Standardlayout. Das lässt sich nicht widerrufen.")
        }
    }

    /// Applies the edited name; an empty name restores the stored one.
    private func commitName() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftName = layout.name
            return
        }
        if trimmed != layout.name {
            model.renameCustomLayout(id: layout.id, to: trimmed)
        }
    }
}

// MARK: - Disconnected screens

private struct DisconnectedScreensSection: View {
    @ObservedObject var model: AppModel

    private struct Entry: Identifiable {
        let id: String
        let name: String
        let layoutName: String
    }

    var body: some View {
        let entries = disconnectedEntries
        if !entries.isEmpty {
            Section {
                ForEach(entries) { entry in
                    LabeledContent {
                        Button("Entfernen") {
                            model.removeScreenConfig(for: entry.id)
                        }
                    } label: {
                        Text(entry.name)
                        SettingsHelpText(entry.layoutName)
                    }
                }
            } header: {
                Text("Nicht verbundene Bildschirme")
            } footer: {
                SettingsFooterText("Die Einstellungen gelten wieder, sobald der Bildschirm verbunden wird. „Entfernen“ vergisst sie.")
            }
        }
    }

    private var disconnectedEntries: [Entry] {
        let connectedIDs = Set(model.screens.map(\.id))
        return model.config.screens
            .filter { !connectedIDs.contains($0.key) }
            .map { screenID, screenConfig in
                let storedName = screenConfig.lastKnownName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return Entry(
                    id: screenID,
                    name: storedName.isEmpty ? "Unbekannter Bildschirm" : storedName,
                    layoutName: model.config.displayName(for: screenConfig.layout)
                )
            }
            .sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }
}
