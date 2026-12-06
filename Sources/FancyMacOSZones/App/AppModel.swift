import AppKit
import Combine
import ZonesCore

/// Central state: persisted configuration plus the list of connected screens.
@MainActor
final class AppModel: ObservableObject {
    /// Self tests and their helper process never write the user's configuration, not even when it is
    /// broken (decided before the file is loaded).
    static let shared = AppModel(
        storageURL: AppModel.defaultStorageURL,
        persistenceEnabled: SelfTest.mode(from: CommandLine.arguments) == nil
    )

    @Published var config: AppConfig {
        didSet {
            if config != oldValue { scheduleSave() }
        }
    }

    @Published private(set) var screens: [ScreenInfo] = []

    var settings: AppSettings {
        get { config.settings }
        set { config.settings = newValue }
    }

    let storageURL: URL

    /// When false nothing is written to `storageURL` and pending saves are dropped. Off in the self tests
    /// and their helper process (`shared` decides it before loading), so they never touch the user's
    /// configuration.
    var isPersistenceEnabled = true {
        didSet {
            if !isPersistenceEnabled { cancelPendingSave() }
        }
    }

    /// Debounce interval between a `config` change and the write to disk.
    static let saveDelay: TimeInterval = 0.3

    /// Why the configuration file could not be used at launch (unreadable or not decodable); nil when it
    /// loaded or did not exist. The app then runs with defaults.
    private(set) var configLoadProblem: String?

    private var pendingSave: DispatchWorkItem?
    /// Bytes last read from or written to `storageURL`; identical encodings are not written again.
    private var persistedData: Data?
    private var screenRefreshScheduled = false
    private var screenParametersObserver: NotificationObserver?

    convenience init(storageURL: URL = AppModel.defaultStorageURL) {
        self.init(storageURL: storageURL, persistenceEnabled: true)
    }

    /// Without persistence nothing is ever written, and a broken file stays where it is.
    init(storageURL: URL, persistenceEnabled: Bool) {
        self.storageURL = storageURL
        self.isPersistenceEnabled = persistenceEnabled
        let loaded = Self.loadConfig(from: storageURL, movingBrokenFileAside: persistenceEnabled)
        self.config = loaded.config
        self.persistedData = loaded.data
        self.configLoadProblem = loaded.problem
        refreshScreens()
        observeScreenParameters()
    }

    /// ~/Library/Application Support/FancyMacOSZones/config.json
    nonisolated static var defaultStorageURL: URL {
        let fileManager = FileManager.default
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return applicationSupport
            .appendingPathComponent("FancyMacOSZones", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    // MARK: - Screens

    /// Re-reads the connected screens, gives new screens their default config, remembers screen names
    /// and publishes `screens` only when something changed.
    func refreshScreens() {
        let current = Screens.all()

        var screenConfigs = config.screens
        for screen in current {
            if var existing = screenConfigs[screen.id] {
                if existing.lastKnownName != screen.name || existing.lastKnownIsPortrait != screen.isPortrait {
                    existing.lastKnownName = screen.name
                    existing.lastKnownIsPortrait = screen.isPortrait
                    screenConfigs[screen.id] = existing
                }
            } else {
                screenConfigs[screen.id] = ScreenConfig.defaultConfig(isPortrait: screen.isPortrait, name: screen.name)
                Log.model.info("New screen \(screen.name, privacy: .public) (\(screen.id, privacy: .public)) gets the default layout")
            }
        }
        if screenConfigs != config.screens {
            config.screens = screenConfigs
        }

        if current != screens {
            Log.model.info("Screens changed: \(current.count) connected")
            screens = current
        }
    }

    func screen(withID id: String) -> ScreenInfo? {
        screens.first { $0.id == id }
    }

    /// Stored config or the default for that screen.
    func screenConfig(for screenID: String) -> ScreenConfig {
        if let stored = config.screens[screenID] { return stored }
        let screen = screen(withID: screenID)
        var fallback = ScreenConfig.defaultConfig(isPortrait: screen?.isPortrait ?? false, name: screen?.name)
        // Never seen: the orientation is a guess, not a fact to remember.
        fallback.lastKnownIsPortrait = screen?.isPortrait
        return fallback
    }

    func updateScreenConfig(_ screenID: String, _ mutate: (inout ScreenConfig) -> Void) {
        var updated = screenConfig(for: screenID)
        mutate(&updated)
        if !updated.spacing.isFinite || updated.spacing < 0 {
            updated.spacing = 0
        }
        if config.screens[screenID] != updated {
            config.screens[screenID] = updated
        }
    }

    /// Forgets the configuration of a (usually disconnected) screen. A connected screen gets its
    /// default configuration again on the next `refreshScreens()`.
    func removeScreenConfig(for screenID: String) {
        guard config.screens[screenID] != nil else { return }
        config.screens.removeValue(forKey: screenID)
    }

    func normalizedZones(forScreenID screenID: String) -> [CGRect] {
        config.zones(for: screenConfig(for: screenID).layout)
    }

    /// Zone frames in Cocoa global coordinates with spacing applied.
    func zoneFrames(for screen: ScreenInfo) -> [CGRect] {
        let visibleFrameCocoa = screen.visibleFrame
        guard visibleFrameCocoa.width > 0, visibleFrameCocoa.height > 0 else { return [] }
        let screenConfig = screenConfig(for: screen.id)
        let zonesNormalized = config.zones(for: screenConfig.layout)
        guard !zonesNormalized.isEmpty else { return [] }
        return ZoneGeometry.frames(
            forNormalized: zonesNormalized,
            in: visibleFrameCocoa,
            spacing: CGFloat(screenConfig.spacing)
        )
    }

    func zoneFrames(forScreenID screenID: String) -> [CGRect] {
        if let screen = screen(withID: screenID) {
            return zoneFrames(for: screen)
        }
        // The cached list can lag behind a display change by one run loop turn.
        if let nsScreen = Screens.nsScreen(withID: screenID) {
            return zoneFrames(for: Screens.info(for: nsScreen))
        }
        return []
    }

    // MARK: - Custom layouts

    /// Updates the layout with `id` or appends a new one. Returns the layout id.
    @discardableResult
    func saveCustomLayout(id: UUID?, name: String, zones: [CGRect]) -> UUID {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanZones = Self.sanitizedNormalizedZones(zones)

        if let id, let index = config.customLayouts.firstIndex(where: { $0.id == id }) {
            var layout = config.customLayouts[index]
            if !trimmedName.isEmpty { layout.name = trimmedName }
            layout.zones = cleanZones
            if layout != config.customLayouts[index] {
                config.customLayouts[index] = layout
            }
            Log.model.info("Updated custom layout \(layout.name, privacy: .public) with \(cleanZones.count) zones")
            return id
        }

        let layout = ZoneLayout(
            id: id ?? UUID(),
            name: trimmedName.isEmpty ? nextCustomLayoutName() : trimmedName,
            zones: cleanZones
        )
        config.customLayouts.append(layout)
        Log.model.info("Created custom layout \(layout.name, privacy: .public) with \(cleanZones.count) zones")
        return layout.id
    }

    /// Removes a custom layout. Screens that used it fall back to their default layout (for disconnected
    /// screens chosen by the orientation they had when they were last connected).
    func deleteCustomLayout(id: UUID) {
        var updated = config
        updated.customLayouts.removeAll { $0.id == id }
        for (screenID, screenConfig) in updated.screens where screenConfig.layout == .custom(id) {
            var fallback = screenConfig
            let isPortrait = screen(withID: screenID)?.isPortrait ?? screenConfig.lastKnownIsPortrait ?? false
            fallback.layout = ScreenConfig.defaultLayout(isPortrait: isPortrait)
            updated.screens[screenID] = fallback
        }
        if updated != config {
            config = updated
            Log.model.info("Deleted custom layout \(id.uuidString, privacy: .public)")
        }
    }

    /// Renames a custom layout. Empty names (after trimming) are ignored.
    func renameCustomLayout(id: UUID, to name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              let index = config.customLayouts.firstIndex(where: { $0.id == id }),
              config.customLayouts[index].name != trimmedName
        else { return }
        config.customLayouts[index].name = trimmedName
    }

    /// "Benutzerdefiniert N" with the smallest unused N.
    func nextCustomLayoutName() -> String {
        let usedNames = Set(config.customLayouts.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) })
        var number = 1
        while usedNames.contains("Benutzerdefiniert \(number)") {
            number += 1
        }
        return "Benutzerdefiniert \(number)"
    }

    // MARK: - Persistence

    func scheduleSave() {
        guard isPersistenceEnabled else { return }
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.performScheduledSave()
        }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: item)
    }

    /// Writes the configuration immediately (atomic write, creates the directory).
    func saveNow() {
        cancelPendingSave()
        guard isPersistenceEnabled else { return }

        let data: Data
        do {
            data = try config.encoded()
        } catch {
            Log.model.error("Could not encode config: \(error.localizedDescription, privacy: .public)")
            return
        }

        let fileManager = FileManager.default
        if data == persistedData, fileManager.fileExists(atPath: storageURL.path) {
            return
        }

        do {
            try fileManager.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: storageURL, options: .atomic)
            persistedData = data
            Log.model.debug("Saved config (\(data.count) bytes)")
        } catch {
            Log.model.error("Could not save config to \(self.storageURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func performScheduledSave() {
        pendingSave = nil
        saveNow()
    }

    private func cancelPendingSave() {
        pendingSave?.cancel()
        pendingSave = nil
    }

    // MARK: - Loading

    /// Reads and decodes the config file. A missing file yields defaults; an unreadable or undecodable
    /// file yields defaults plus a problem description and, with `movingBrokenFileAside`, is moved aside as
    /// `<name>.broken-<unix time>.json` (otherwise it stays untouched).
    private static func loadConfig(from url: URL, movingBrokenFileAside: Bool) -> (config: AppConfig, data: Data?, problem: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            Log.model.info("No config at \(url.path, privacy: .public), starting with defaults")
            return (AppConfig(), nil, nil)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            Log.model.error("Could not read config: \(error.localizedDescription, privacy: .public)")
            if movingBrokenFileAside {
                moveAsideBrokenFile(at: url)
            }
            return (AppConfig(), nil, "nicht lesbar (\(error.localizedDescription))")
        }

        do {
            let config = try AppConfig.decode(from: data)
            Log.model.info("Loaded config with \(config.customLayouts.count) custom layouts and \(config.screens.count) screens")
            return (config, data, nil)
        } catch {
            if movingBrokenFileAside {
                Log.model.error("Config is not decodable (\(error.localizedDescription, privacy: .public)), moving it aside")
                moveAsideBrokenFile(at: url)
            } else {
                Log.model.error("Config is not decodable (\(error.localizedDescription, privacy: .public)), leaving it untouched")
            }
            return (AppConfig(), nil, "kein gültiges JSON-Objekt")
        }
    }

    private static func moveAsideBrokenFile(at url: URL) {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let stamp = Int(Date().timeIntervalSince1970)

        var target = directory.appendingPathComponent("\(baseName).broken-\(stamp).\(fileExtension)")
        var suffix = 1
        while fileManager.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(baseName).broken-\(stamp)-\(suffix).\(fileExtension)")
            suffix += 1
        }

        do {
            try fileManager.moveItem(at: url, to: target)
            Log.model.notice("Moved broken config to \(target.path, privacy: .public)")
        } catch {
            Log.model.error("Could not move broken config aside: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Drops non-finite or empty rects and keeps the rest inside the unit square, like decoding does.
    private static func sanitizedNormalizedZones(_ zones: [CGRect]) -> [CGRect] {
        zones.compactMap { zone in
            guard zone.origin.x.isFinite, zone.origin.y.isFinite,
                  zone.size.width.isFinite, zone.size.height.isFinite,
                  zone.width > 0, zone.height > 0
            else { return nil }
            return ZoneGeometry.clampNormalized(zone)
        }
    }

    // MARK: - Screen change observation

    private func observeScreenParameters() {
        let center = NotificationCenter.default
        let token = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screenParametersDidChange()
            }
        }
        screenParametersObserver = NotificationObserver(center: center, token: token)
    }

    /// Coalesces bursts of screen parameter notifications into one refresh on the next run loop turn.
    private func screenParametersDidChange() {
        guard !screenRefreshScheduled else { return }
        screenRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.screenRefreshScheduled = false
                self.refreshScreens()
            }
        }
    }

    /// Removes a block based NotificationCenter observer when released.
    private final class NotificationObserver {
        private let center: NotificationCenter
        private let token: NSObjectProtocol

        init(center: NotificationCenter, token: NSObjectProtocol) {
            self.center = center
            self.token = token
        }

        deinit {
            center.removeObserver(token)
        }
    }
}
