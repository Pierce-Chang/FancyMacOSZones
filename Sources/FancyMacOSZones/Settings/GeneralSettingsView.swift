import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import ZonesCore

/// "Allgemein": permission and status, conflicts, drag behaviour and excluded apps.
struct GeneralSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var permission: AccessibilityPermission

    @State private var conflicts: [SystemConflict] = []
    @State private var launchAtLogin = false
    @State private var launchAtLoginNeedsApproval = false
    @State private var launchAtLoginError: String?
    @State private var excludedSelection = Set<String>()
    @State private var runningApps: [SettingsAppEntry] = []

    var body: some View {
        Form {
            statusSection
            if !conflicts.isEmpty {
                conflictsSection
            }
            dragSection
            excludedAppsSection
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLoginError = nil
            refreshEnvironment()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshEnvironment()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningApps()
        }
        .onChange(of: model.config.settings.activationModifier) {
            refreshConflicts()
        }
        .onChange(of: model.config.settings.spanModifier) {
            refreshConflicts()
        }
        .onChange(of: model.config.settings.hotkeyModifiers) {
            refreshConflicts()
        }
        .onChange(of: model.config.settings.hotkeysEnabled) {
            refreshConflicts()
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            accessibilityRow
            Toggle(isOn: $model.config.settings.paused) {
                Text("Pausiert")
                SettingsHelpText("Zonen beim Ziehen und die Fenster-Tastenkürzel sind deaktiviert. Der Editor bleibt erreichbar.")
            }
            Toggle(isOn: launchAtLoginBinding) {
                Text("Beim Anmelden starten")
                if launchAtLoginNeedsApproval {
                    SettingsHelpText("Wartet auf deine Freigabe unter Systemeinstellungen > Allgemein > Anmeldeobjekte.")
                }
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }
            if launchAtLoginNeedsApproval {
                HStack {
                    Spacer()
                    Button("Anmeldeobjekte öffnen") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }
        } header: {
            Text("Status")
        }
    }

    private var accessibilityRow: some View {
        let trusted = permission.isTrusted
        return LabeledContent {
            if trusted {
                Label("Erteilt", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Zugriff erteilen…") {
                    permission.request()
                }
            }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(trusted ? Color.green : Color.orange)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bedienungshilfen-Zugriff")
                    SettingsHelpText(
                        trusted
                            ? "FancyMacOSZones darf Fenster anderer Apps verschieben und ihre Größe ändern."
                            : "Ohne diesen Zugriff können keine Fenster in Zonen einrasten."
                    )
                }
            }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { setLaunchAtLogin($0) }
        )
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
            launchAtLoginError = nil
        } catch {
            Log.app.error("Launch at login could not be changed: \(error.localizedDescription, privacy: .public)")
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        let needsApproval = LoginItem.requiresApproval
        launchAtLoginNeedsApproval = needsApproval
        launchAtLogin = LoginItem.isEnabled || needsApproval
    }

    // MARK: - Conflicts

    private var conflictsSection: some View {
        Section {
            ForEach(conflicts) { conflict in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.yellow)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(conflict.title)
                            .fontWeight(.medium)
                        SettingsHelpText(conflict.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if let url = conflict.settingsURL {
                        Button("Einstellungen öffnen") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Mögliche Konflikte")
        } footer: {
            SettingsFooterText("Diese Funktionen können beim Ziehen von Fenstern oder bei den Tastenkürzeln mit FancyMacOSZones in die Quere kommen.")
        }
    }

    private func refreshConflicts() {
        conflicts = ConflictDetector.detect()
    }

    // MARK: - Dragging

    private var dragSection: some View {
        let settings = model.config.settings
        return Section {
            Picker(selection: $model.config.settings.activationMode) {
                ForEach(ActivationMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            } label: {
                Text("Aktivierung")
                SettingsHelpText(
                    settings.activationMode == .holdModifier
                        ? "Zonen erscheinen nur, solange die Aktivierungstaste gedrückt ist."
                        : "Zonen erscheinen bei jedem Ziehen, die Aktivierungstaste blendet sie aus."
                )
            }
            Picker(selection: activationModifierBinding) {
                modifierOptions
            } label: {
                Text("Aktivierungstaste")
                SettingsHelpText(
                    settings.activationMode == .holdModifier
                        ? "Beim Ziehen halten, um die Zonen anzuzeigen."
                        : "Beim Ziehen halten, um die Zonen auszublenden."
                )
            }
            Picker(selection: spanModifierBinding) {
                modifierOptions
            } label: {
                Text("Taste für Zonenbereich")
                SettingsHelpText("Zusätzlich halten, um mehrere benachbarte Zonen zu einem Bereich zu verbinden.")
            }
            Toggle(isOn: $model.config.settings.secondaryButtonToggles) {
                Text("Sekundäre Maustaste (Rechtsklick) schaltet Zonen um")
                SettingsHelpText("Jeder Rechtsklick während des Ziehens blendet die Zonen ein oder aus.")
            }
            Toggle(isOn: $model.config.settings.showZonesOnAllScreens) {
                Text("Zonen auf allen Bildschirmen anzeigen")
                SettingsHelpText("Sonst erscheinen sie nur auf dem Bildschirm unter dem Mauszeiger.")
            }
            Toggle(isOn: $model.config.settings.restoreSizeOnUnsnap) {
                Text("Ursprüngliche Größe beim Herausziehen wiederherstellen")
                SettingsHelpText("Ein eingerastetes Fenster erhält beim Wegziehen seine vorherige Größe zurück.")
            }
            SettingsSliderRow(
                title: "Empfindlichkeitsradius",
                help: "Abstand zur Zonengrenze, in dem beide Nachbarzonen hervorgehoben werden.",
                value: $model.config.settings.sensitivityRadius,
                range: 0...50,
                step: 1,
                format: SettingsFormat.points
            )
            Picker(selection: $model.config.settings.overlapAlgorithm) {
                ForEach(OverlapAlgorithm.allCases, id: \.self) { algorithm in
                    Text(algorithm.displayName).tag(algorithm)
                }
            } label: {
                Text("Bei überlappenden Zonen")
                SettingsHelpText("Welche Zone gewählt wird, wenn sich mehrere Zonen unter dem Mauszeiger überlappen.")
            }
        } header: {
            Text("Ziehen")
        } footer: {
            SettingsFooterText(Self.usageSummary(for: settings))
        }
    }

    private var modifierOptions: some View {
        ForEach(ModifierKey.allCases, id: \.self) { key in
            Text(key.displayName).tag(key)
        }
    }

    /// Picking the key that is already the span modifier swaps the two.
    private var activationModifierBinding: Binding<ModifierKey> {
        Binding(
            get: { model.config.settings.activationModifier },
            set: { newValue in
                var settings = model.config.settings
                guard settings.activationModifier != newValue else { return }
                if settings.spanModifier == newValue {
                    settings.spanModifier = settings.activationModifier
                }
                settings.activationModifier = newValue
                model.config.settings = settings
            }
        )
    }

    /// Picking the key that is already the activation modifier swaps the two.
    private var spanModifierBinding: Binding<ModifierKey> {
        Binding(
            get: { model.config.settings.spanModifier },
            set: { newValue in
                var settings = model.config.settings
                guard settings.spanModifier != newValue else { return }
                if settings.activationModifier == newValue {
                    settings.activationModifier = settings.spanModifier
                }
                settings.spanModifier = newValue
                model.config.settings = settings
            }
        )
    }

    private static func usageSummary(for settings: AppSettings) -> String {
        let activation = settings.activationModifier.symbol
        let span = settings.spanModifier.symbol
        switch settings.activationMode {
        case .holdModifier:
            return "Fenster ziehen, \(activation) halten und über einer Zone loslassen. Mit zusätzlich gehaltenem \(span) verbindest du mehrere Zonen, Esc bricht das Einrasten ab."
        case .always:
            return "Fenster ziehen und über einer Zone loslassen. \(activation) blendet die Zonen aus, \(span) verbindet mehrere Zonen, Esc bricht das Einrasten ab."
        }
    }

    // MARK: - Excluded apps

    private var excludedAppsSection: some View {
        // A hand edited config may list an id twice; the list needs unique ids.
        var seenBundleIDs = Set<String>()
        let entries = model.config.settings.excludedBundleIDs
            .filter { seenBundleIDs.insert($0).inserted }
            .map { SettingsAppDirectory.entry(for: $0) }
        return Section {
            List(selection: $excludedSelection) {
                ForEach(entries) { entry in
                    SettingsAppRow(entry: entry)
                        .tag(entry.bundleID)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(height: 132)
            .overlay {
                if entries.isEmpty {
                    Text("Keine Apps ausgeschlossen")
                        .foregroundStyle(.secondary)
                }
            }
            .onDeleteCommand(perform: excludedSelection.isEmpty ? nil : removeSelectedApps)

            HStack(spacing: 4) {
                addAppMenu
                Button(action: removeSelectedApps) {
                    Image(systemName: "minus")
                        .frame(width: 20, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(excludedSelection.isEmpty)
                .help("Ausgewählte Apps entfernen")
                .accessibilityLabel("Ausgewählte Apps entfernen")
                Spacer()
            }
        } header: {
            Text("Ausgeschlossene Apps")
        } footer: {
            SettingsFooterText("Fenster dieser Apps rasten nie in Zonen ein, weder beim Ziehen noch per Tastenkürzel.")
        }
    }

    private var addAppMenu: some View {
        let excluded = Set(model.config.settings.excludedBundleIDs)
        let candidates = runningApps.filter { !excluded.contains($0.bundleID) }
        return Menu {
            if candidates.isEmpty {
                Text("Keine weiteren laufenden Apps")
            } else {
                ForEach(candidates) { app in
                    Button {
                        addExcludedApps([app.bundleID])
                    } label: {
                        if let icon = app.menuIcon {
                            Label {
                                Text(app.name)
                            } icon: {
                                Image(nsImage: icon)
                            }
                        } else {
                            Text(app.name)
                        }
                    }
                }
            }
            Divider()
            Button("Andere App auswählen…", action: chooseAppsFromDisk)
        } label: {
            Image(systemName: "plus")
                .frame(width: 20, height: 18)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("App ausschließen")
        .accessibilityLabel("App ausschließen")
    }

    private func addExcludedApps(_ bundleIDs: [String]) {
        let ownBundleID = Bundle.main.bundleIdentifier
        var list = model.config.settings.excludedBundleIDs
        for bundleID in bundleIDs {
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != ownBundleID, !list.contains(trimmed) else { continue }
            list.append(trimmed)
        }
        if list != model.config.settings.excludedBundleIDs {
            model.config.settings.excludedBundleIDs = list
        }
    }

    private func removeSelectedApps() {
        guard !excludedSelection.isEmpty else { return }
        let selection = excludedSelection
        model.config.settings.excludedBundleIDs.removeAll { selection.contains($0) }
        excludedSelection.removeAll()
    }

    private func chooseAppsFromDisk() {
        let panel = NSOpenPanel()
        panel.title = "Apps ausschließen"
        panel.message = "Wähle Apps, deren Fenster nie in Zonen einrasten sollen."
        panel.prompt = "Ausschließen"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            let bundleIDs = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            if bundleIDs.isEmpty {
                NSSound.beep()
            }
            addExcludedApps(bundleIDs)
        }
        if let window = NSApplication.shared.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func refreshRunningApps() {
        runningApps = SettingsAppDirectory.runningRegularApps()
    }

    private func refreshEnvironment() {
        permission.refresh()
        SettingsAppDirectory.invalidateCache()
        refreshConflicts()
        refreshLaunchAtLogin()
        refreshRunningApps()
    }
}

// MARK: - App lookup

/// An app identified by its bundle id, with name and icon resolved through NSWorkspace when possible.
struct SettingsAppEntry: Identifiable {
    let bundleID: String
    let name: String
    let icon: NSImage?

    var id: String { bundleID }

    /// 16 × 16 copy of the icon for menus.
    var menuIcon: NSImage? {
        guard let icon, let copy = icon.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

@MainActor
enum SettingsAppDirectory {
    private static var cache: [String: SettingsAppEntry] = [:]

    /// Name and icon for a bundle id; falls back to the bundle id when the app is not installed.
    static func entry(for bundleID: String) -> SettingsAppEntry {
        if let cached = cache[bundleID] { return cached }
        let entry = resolve(bundleID)
        cache[bundleID] = entry
        return entry
    }

    static func invalidateCache() {
        cache.removeAll()
    }

    /// Running apps with a Dock presence (activation policy regular), except this app, sorted by name.
    static func runningRegularApps() -> [SettingsAppEntry] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var entries: [SettingsAppEntry] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, bundleID != ownBundleID, seen.insert(bundleID).inserted else {
                continue
            }
            entries.append(SettingsAppEntry(bundleID: bundleID, name: app.localizedName ?? bundleID, icon: app.icon))
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func resolve(_ bundleID: String) -> SettingsAppEntry {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName {
            return SettingsAppEntry(bundleID: bundleID, name: name, icon: running.icon)
        }
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            return SettingsAppEntry(bundleID: bundleID, name: bundleID, icon: nil)
        }
        let bundle = Bundle(url: url)
        let bundleName = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle?.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle?.infoDictionary?["CFBundleName"] as? String)
        var name = bundleName ?? FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") {
            name = String(name.dropLast(4))
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = bundleID
        }
        return SettingsAppEntry(bundleID: bundleID, name: name, icon: workspace.icon(forFile: url.path))
    }
}

private struct SettingsAppRow: View {
    let entry: SettingsAppEntry

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = entry.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "app.dashed")
                        .resizable()
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(contentMode: .fit)
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)

            Text(entry.name)
            if entry.name != entry.bundleID {
                Text(entry.bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }
}
