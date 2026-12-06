import SwiftUI
import ZonesCore

/// "Monitore": known external displays and display profiles (which displays are connected, which one has
/// the menu bar), switched from the menu or with ⌃⌥1 … 9.
struct DisplayProfilesSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var profiles: DisplayProfileManager
    @State private var profilePendingDeletion: DisplayProfile?

    var body: some View {
        let settings = model.config.settings
        let displays = profiles.knownDisplays
        let activeID = profiles.activeProfile?.id
        Form {
            if !profiles.isAvailable {
                Section {
                    Label("Monitore lassen sich auf diesem System nicht umschalten (interne macOS-Funktion fehlt).", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                if displays.isEmpty {
                    Text("Noch kein externer Monitor erkannt.")
                        .foregroundStyle(.secondary)
                }
                ForEach(displays, id: \.display.id) { entry in
                    displayRow(entry.display, current: entry.current)
                }
            } header: {
                Text("Monitore")
            } footer: {
                SettingsFooterText("Namen kommen vom Monitor selbst und lassen sich hier ändern. Getrennte Monitore bleiben bekannt, damit Profile sie wieder einschalten können. Das integrierte Display des Macs wird nie geschaltet.")
            }

            Section {
                Toggle(isOn: $model.config.settings.profileHotkeysEnabled) {
                    Text("Tastenkürzel für Profile")
                    SettingsHelpText("Zahl 1 bis 9 mit diesen Tasten schaltet das Profil um, auch während FancyMacOSZones pausiert ist.")
                }
                Picker(selection: $model.config.settings.profileHotkeyModifiers) {
                    ForEach(HotkeyModifierPreset.allCases, id: \.self) { preset in
                        Text(KeyboardSettingsView.presetTitle(preset)).tag(preset)
                    }
                } label: {
                    Text("Modifikatortasten")
                }
                .disabled(!settings.profileHotkeysEnabled)
                if settings.profileHotkeysEnabled, settings.hotkeysEnabled, settings.profileHotkeyModifiers == settings.hotkeyModifiers {
                    Label("Gleiche Tasten wie „Fenster in Zone 1 bis 9“ (Tab Tastatur). Bitte eine andere Kombination wählen.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Tastenkürzel")
            }

            ForEach($model.config.displayProfiles) { $profile in
                profileSection($profile, displays: displays, isActive: profile.id == activeID)
            }

            Section {
                HStack {
                    Button {
                        addProfile()
                    } label: {
                        Label("Neues Profil aus aktuellem Zustand", systemImage: "plus")
                    }
                    Spacer()
                    if profiles.isSwitching {
                        ProgressView().controlSize(.small)
                        Text("Schalte um…").foregroundStyle(.secondary)
                    }
                }
                if let error = profiles.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } footer: {
                SettingsFooterText("Ein Profil legt fest, welche Monitore verbunden sind und welcher die Menüleiste bekommt. Nicht gewählte Monitore werden softwareseitig getrennt (wie bei BetterDisplay) und bleiben am Kabel.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            profiles.refresh()
        }
        .confirmationDialog(
            "Profil „\(profilePendingDeletion?.name ?? "")“ löschen?",
            isPresented: Binding(get: { profilePendingDeletion != nil }, set: { if !$0 { profilePendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("Löschen", role: .destructive) {
                if let profile = profilePendingDeletion {
                    model.config.displayProfiles.removeAll { $0.id == profile.id }
                }
                profilePendingDeletion = nil
            }
            Button("Abbrechen", role: .cancel) {
                profilePendingDeletion = nil
            }
        }
    }

    // MARK: - Rows

    private func displayRow(_ display: KnownDisplay, current: PhysicalDisplay?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "display")
                .foregroundStyle(current?.isOnline == true ? Color.accentColor : .secondary)
            TextField("Name", text: nameBinding(for: display.id))
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.leading)
            Spacer()
            if current?.isMain == true {
                SettingsBadge(text: "Menüleiste")
            }
            Text(statusText(current))
                .foregroundStyle(.secondary)
            if current == nil {
                Button("Vergessen") {
                    model.config.knownDisplays.removeAll { $0.id == display.id }
                }
            }
        }
    }

    private func profileSection(_ profile: Binding<DisplayProfile>, displays: [(display: KnownDisplay, current: PhysicalDisplay?)], isActive: Bool) -> some View {
        let value = profile.wrappedValue
        let symbols = model.config.settings.profileHotkeyModifiers.symbols
        return Section {
            TextField("Name", text: profile.name)
            Picker("Tastenkürzel", selection: hotkeyBinding(for: value.id)) {
                Text("Keins").tag(Int?.none)
                ForEach(Array(DisplayProfile.hotkeyNumbers), id: \.self) { number in
                    Text("\(symbols)\(number)").tag(Int?.some(number))
                }
            }
            ForEach(displays, id: \.display.id) { entry in
                Toggle(entry.display.name, isOn: membershipBinding(profile, displayID: entry.display.id))
            }
            Picker("Menüleiste und Dock auf", selection: profile.mainDisplay) {
                Text("Nicht ändern").tag(String?.none)
                ForEach(value.enabledDisplays, id: \.self) { key in
                    Text(profiles.name(of: key)).tag(String?.some(key))
                }
            }
            HStack {
                Button("Jetzt aktivieren") {
                    profiles.apply(value)
                }
                .disabled(profiles.isSwitching || value.enabledDisplays.isEmpty)
                Button("Aktuellen Zustand übernehmen") {
                    let current = profiles.profileFromCurrentState(name: value.name)
                    profile.wrappedValue.enabledDisplays = current.enabledDisplays
                    profile.wrappedValue.mainDisplay = current.mainDisplay
                }
                Spacer()
                Button("Löschen", role: .destructive) {
                    profilePendingDeletion = value
                }
            }
            if value.enabledDisplays.isEmpty {
                Text("Mindestens einen Monitor auswählen.")
                    .foregroundStyle(.orange)
            }
        } header: {
            HStack {
                Text(value.name.isEmpty ? "Profil" : value.name)
                if isActive {
                    SettingsBadge(text: "Aktiv")
                }
            }
        }
    }

    // MARK: - Bindings and actions

    private func statusText(_ current: PhysicalDisplay?) -> String {
        guard let current else { return "Nicht angeschlossen" }
        return current.isOnline ? "Verbunden" : "Getrennt"
    }

    private func nameBinding(for displayID: String) -> Binding<String> {
        Binding(
            get: { model.config.knownDisplays.first { $0.id == displayID }?.name ?? "" },
            set: { name in
                guard let index = model.config.knownDisplays.firstIndex(where: { $0.id == displayID }) else { return }
                model.config.knownDisplays[index].name = name
            }
        )
    }

    /// A number belongs to at most one profile: picking it here takes it away from the other one.
    private func hotkeyBinding(for profileID: UUID) -> Binding<Int?> {
        Binding(
            get: { model.config.displayProfiles.first { $0.id == profileID }?.hotkeyNumber },
            set: { number in
                var profilesCopy = model.config.displayProfiles
                for index in profilesCopy.indices {
                    if profilesCopy[index].id == profileID {
                        profilesCopy[index].hotkeyNumber = number
                    } else if number != nil, profilesCopy[index].hotkeyNumber == number {
                        profilesCopy[index].hotkeyNumber = nil
                    }
                }
                model.config.displayProfiles = profilesCopy
            }
        )
    }

    private func membershipBinding(_ profile: Binding<DisplayProfile>, displayID: String) -> Binding<Bool> {
        Binding(
            get: { profile.wrappedValue.enabledDisplays.contains(displayID) },
            set: { enabled in
                if enabled {
                    if !profile.wrappedValue.enabledDisplays.contains(displayID) {
                        profile.wrappedValue.enabledDisplays.append(displayID)
                    }
                } else {
                    profile.wrappedValue.enabledDisplays.removeAll { $0 == displayID }
                    if profile.wrappedValue.mainDisplay == displayID {
                        profile.wrappedValue.mainDisplay = nil
                    }
                }
            }
        )
    }

    private func addProfile() {
        let number = model.config.displayProfiles.count + 1
        model.config.displayProfiles.append(profiles.profileFromCurrentState(name: "Profil \(number)"))
    }
}
