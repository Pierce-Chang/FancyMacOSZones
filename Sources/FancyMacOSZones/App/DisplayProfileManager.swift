import AppKit
import Combine
import ZonesCore

/// Display profiles: which external displays are connected and which one has the menu bar.
/// Keeps `AppConfig.knownDisplays` up to date, so disconnected displays stay selectable.
@MainActor
final class DisplayProfileManager: ObservableObject {
    static let shared = DisplayProfileManager(model: .shared)

    /// External displays the window server currently knows (connected or disconnected).
    @Published private(set) var displays: [PhysicalDisplay] = []
    @Published private(set) var isSwitching = false
    /// German message of the last failed switch, nil after a successful one.
    @Published private(set) var lastError: String?

    private let model: AppModel
    private var screenObserver: NSObjectProtocol?

    /// Retries per display, like the old scripts: macOS reconnects asynchronously.
    private static let attempts = 8
    private static let retryDelay: Duration = .milliseconds(400)
    private static let settleDelay: Duration = .milliseconds(800)

    init(model: AppModel) {
        self.model = model
        refresh()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    var isAvailable: Bool {
        DisplaySwitcher.isAvailable
    }

    /// Re-reads the displays and remembers new ones (names, zone layout keys).
    func refresh() {
        let current = DisplaySwitcher.externalDisplays()
        if current != displays {
            displays = current
        }
        var known = model.config.knownDisplays
        for display in current {
            if let index = known.firstIndex(where: { $0.id == display.id }) {
                if let screenID = display.screenID, known[index].screenID != screenID {
                    known[index].screenID = screenID
                }
            } else {
                known.append(KnownDisplay(id: display.id, name: defaultName(for: display), screenID: display.screenID))
            }
        }
        if known != model.config.knownDisplays {
            model.config.knownDisplays = known
        }
    }

    /// Known displays (also unplugged ones) with their current state, connected ones first.
    var knownDisplays: [(display: KnownDisplay, current: PhysicalDisplay?)] {
        model.config.knownDisplays
            .map { known in (known, displays.first { $0.id == known.id }) }
            .sorted { ($0.1?.isOnline == true ? 0 : 1, $0.0.name) < ($1.1?.isOnline == true ? 0 : 1, $1.0.name) }
    }

    func name(of displayKey: String) -> String {
        model.config.knownDisplays.first { $0.id == displayKey }?.name ?? "Unbekannter Monitor"
    }

    /// Keys of the connected external displays.
    var connectedKeys: Set<String> {
        Set(displays.filter(\.isOnline).map(\.id))
    }

    var mainKey: String? {
        displays.first(where: \.isMain)?.id
    }

    /// The profile matching the current state, if any.
    var activeProfile: DisplayProfile? {
        let connected = connectedKeys
        let main = mainKey
        return model.config.displayProfiles.first { $0.matches(connected: connected, main: main) }
    }

    /// New profile with the current state (connected displays, main display), not yet saved.
    func profileFromCurrentState(name: String) -> DisplayProfile {
        let used = Set(model.config.displayProfiles.compactMap(\.hotkeyNumber))
        return DisplayProfile(
            name: name,
            enabledDisplays: displays.filter(\.isOnline).map(\.id),
            mainDisplay: mainKey,
            hotkeyNumber: DisplayProfile.hotkeyNumbers.first { !used.contains($0) }
        )
    }

    func profile(forHotkeyNumber number: Int) -> DisplayProfile? {
        model.config.displayProfiles.first { $0.hotkeyNumber == number }
    }

    func apply(_ profile: DisplayProfile) {
        Task { await applyNow(profile) }
    }

    /// Connects the profile's displays first, then disconnects the others, then moves the menu bar.
    /// The last connected display is never disconnected.
    func applyNow(_ profile: DisplayProfile) async {
        guard isAvailable else {
            fail("Monitore lassen sich auf diesem System nicht umschalten.")
            return
        }
        guard !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        refresh()

        let wanted = Set(profile.enabledDisplays)
        guard displays.contains(where: { wanted.contains($0.id) }) else {
            fail("Keiner der Monitore von \"\(profile.name)\" ist angeschlossen.")
            return
        }
        Log.app.info("Switching to display profile \(profile.name, privacy: .public)")
        var failed: [String] = []

        let toConnect = displays.filter { wanted.contains($0.id) && !$0.isOnline }
        for display in toConnect where !(await ensure(display.displayID, connected: true)) {
            failed.append(name(of: display.id))
        }
        if !toConnect.isEmpty {
            try? await Task.sleep(for: Self.settleDelay)
        }

        refresh()
        for display in displays where !wanted.contains(display.id) && display.isOnline {
            // Never leave the Mac without a connected display.
            let othersOnline = displays.contains { $0.id != display.id && $0.isOnline && DisplaySwitcher.isOnline($0.displayID) }
            guard othersOnline else { continue }
            if !(await ensure(display.displayID, connected: false)) {
                failed.append(name(of: display.id))
            }
        }

        if let mainKey = profile.mainDisplay {
            try? await Task.sleep(for: .milliseconds(300))
            refresh()
            if let main = displays.first(where: { $0.id == mainKey && $0.isOnline }), !main.isMain,
               !DisplaySwitcher.makeMain(main.displayID) {
                failed.append("Hauptmonitor \(name(of: mainKey))")
            }
            try? await Task.sleep(for: .milliseconds(300))
            if DisplaySwitcher.moveDockToMainDisplay() {
                Log.app.info("Restarted the Dock to move it to the main display")
            }
        }

        refresh()
        if failed.isEmpty {
            lastError = nil
        } else {
            fail("Nicht umgeschaltet: \(failed.joined(separator: ", ")).")
        }
    }

    // MARK: - Private

    private func ensure(_ displayID: CGDirectDisplayID, connected: Bool) async -> Bool {
        for _ in 0..<Self.attempts {
            if DisplaySwitcher.isOnline(displayID) == connected { return true }
            DisplaySwitcher.setEnabled(displayID, connected)
            try? await Task.sleep(for: Self.retryDelay)
        }
        return DisplaySwitcher.isOnline(displayID) == connected
    }

    private func fail(_ message: String) {
        lastError = message
        Log.app.error("Display profile: \(message, privacy: .public)")
        NSSound.beep()
    }

    private func defaultName(for display: PhysicalDisplay) -> String {
        if let productName = display.productName, !productName.isEmpty { return productName }
        if let screen = NSScreen.screens.first(where: { Screens.identifier(for: $0) == display.screenID }) {
            return screen.localizedName
        }
        return "Monitor \(display.displayID)"
    }
}
