import CoreGraphics
import Foundation

// MARK: - Input settings

/// A modifier key the user can choose for activating zones, spanning zones or hotkeys.
public enum ModifierKey: String, Codable, CaseIterable, Sendable {
    case shift, control, option, command

    /// Device independent flag mask, identical to the raw values of `NSEvent.ModifierFlags` and `CGEventFlags`.
    public var flagMask: UInt {
        switch self {
        case .shift: return 1 << 17
        case .control: return 1 << 18
        case .option: return 1 << 19
        case .command: return 1 << 20
        }
    }

    /// Key symbol, e.g. "⇧".
    public var symbol: String {
        switch self {
        case .shift: return "⇧"
        case .control: return "⌃"
        case .option: return "⌥"
        case .command: return "⌘"
        }
    }

    /// German UI name, e.g. "Umschalt (⇧)".
    public var displayName: String {
        switch self {
        case .shift: return "Umschalt (⇧)"
        case .control: return "Control (⌃)"
        case .option: return "Option (⌥)"
        case .command: return "Befehl (⌘)"
        }
    }

    /// Canonical macOS order for displaying modifier combinations (⌃⌥⇧⌘).
    public static let canonicalOrder: [ModifierKey] = [.control, .option, .shift, .command]
}

/// When zones appear during a window drag.
public enum ActivationMode: String, Codable, CaseIterable, Sendable {
    /// Zones appear only while the activation modifier is held (FancyZones default).
    case holdModifier
    /// Zones appear on every window drag; holding the activation modifier suppresses them.
    case always

    public var displayName: String {
        switch self {
        case .holdModifier: return "Taste halten zum Aktivieren"
        case .always: return "Immer aktiv (Taste unterdrückt)"
        }
    }
}

/// How to pick a zone when several captured zones overlap.
public enum OverlapAlgorithm: String, Codable, CaseIterable, Sendable {
    case smallest, largest, closestCenter

    public var displayName: String {
        switch self {
        case .smallest: return "Kleinste Zone"
        case .largest: return "Größte Zone"
        case .closestCenter: return "Nächster Mittelpunkt"
        }
    }
}

/// Modifier combinations offered for the global hotkeys.
public enum HotkeyModifierPreset: String, Codable, CaseIterable, Sendable {
    case controlOptionCommand, controlOptionShift, controlShiftCommand, optionShiftCommand, hyper, controlOption

    public var keys: [ModifierKey] {
        switch self {
        case .controlOptionCommand: return [.control, .option, .command]
        case .controlOptionShift: return [.control, .option, .shift]
        case .controlShiftCommand: return [.control, .shift, .command]
        case .optionShiftCommand: return [.option, .shift, .command]
        case .hyper: return [.control, .option, .shift, .command]
        case .controlOption: return [.control, .option]
        }
    }

    /// Symbols in canonical order, e.g. "⌃⌥⌘".
    public var symbols: String {
        ModifierKey.canonicalOrder.filter { keys.contains($0) }.map(\.symbol).joined()
    }
}

/// sRGB color with alpha, components in 0...1.
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let defaultZone = RGBAColor(red: 0.20, green: 0.24, blue: 0.30)
    public static let defaultHighlight = RGBAColor(red: 0.04, green: 0.52, blue: 1.0)
    public static let defaultBorder = RGBAColor(red: 1, green: 1, blue: 1)
}

// MARK: - Layouts

/// Layout used by a screen: a parametrised built-in template or a custom layout from the library.
public enum LayoutRef: Codable, Hashable, Sendable {
    case template(TemplateKind, count: Int)
    case custom(UUID)
}

/// A user-defined layout. Zones are normalized to the unit square of a screen's work area
/// (origin top-left, y grows downwards). Array order defines zone numbers (index + 1).
public struct ZoneLayout: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var zones: [CGRect]

    /// Name used when a stored layout has no usable name.
    public static let fallbackName = "Unbenanntes Layout"

    public init(id: UUID = UUID(), name: String, zones: [CGRect]) {
        self.id = id
        self.name = name
        self.zones = zones
    }

    enum CodingKeys: String, CodingKey {
        case id, name, zones
    }

    /// Lenient decoding: a missing or invalid id gets a fresh UUID, a missing name becomes `fallbackName`,
    /// malformed zones are skipped and the rest goes through `sanitizedZones(_:)`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.lenientValue(UUID.self, forKey: .id) ?? UUID()
        name = container.lenientValue(String.self, forKey: .name) ?? ZoneLayout.fallbackName
        let decodedZones = container.lenientArray(CGRect.self, forKey: .zones) ?? []
        zones = ZoneLayout.sanitizedZones(decodedZones)
    }

    /// Drops zones that are not finite or have a non-positive width or height and clamps the rest with
    /// `ZoneGeometry.clampNormalized` (valid zones pass unchanged).
    public static func sanitizedZones(_ zones: [CGRect]) -> [CGRect] {
        zones.compactMap { zone in
            guard ZoneGeometry.isFinite(zone), zone.size.width > 0, zone.size.height > 0 else { return nil }
            return ZoneGeometry.clampNormalized(zone)
        }
    }
}

/// Per-screen configuration, keyed by the screen's stable identifier in `AppConfig.screens`.
public struct ScreenConfig: Codable, Hashable, Sendable {
    /// nil means "no zones on this screen".
    public var layout: LayoutRef?
    /// Gap between zones and around the work area, in points.
    public var spacing: Double
    /// Last seen localized screen name, shown for disconnected screens.
    public var lastKnownName: String?
    /// Orientation of the screen when it was last seen, so a disconnected screen still falls back to the
    /// matching default layout (portrait or landscape). nil until the screen has been seen.
    public var lastKnownIsPortrait: Bool?

    public static let defaultSpacing: Double = 0

    public init(layout: LayoutRef? = nil, spacing: Double = ScreenConfig.defaultSpacing, lastKnownName: String? = nil) {
        self.layout = layout
        self.spacing = spacing
        self.lastKnownName = lastKnownName
    }

    /// Default for a newly seen screen: landscape gets a 3-zone priority grid, portrait 2 rows.
    public static func defaultConfig(isPortrait: Bool, name: String?) -> ScreenConfig {
        var config = ScreenConfig(
            layout: defaultLayout(isPortrait: isPortrait),
            spacing: defaultSpacing,
            lastKnownName: name
        )
        config.lastKnownIsPortrait = isPortrait
        return config
    }

    /// Layout of `defaultConfig(isPortrait:name:)`.
    public static func defaultLayout(isPortrait: Bool) -> LayoutRef {
        isPortrait ? .template(.rows, count: 2) : .template(.priorityGrid, count: 3)
    }

    enum CodingKeys: String, CodingKey {
        case layout, spacing, lastKnownName, lastKnownIsPortrait
    }

    /// Lenient decoding: every key is optional and invalid values fall back to the defaults. Template counts are
    /// clamped into the template's range, a negative spacing becomes 0.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var layout = container.lenientValue(LayoutRef.self, forKey: .layout)
        if case .template(let kind, let count)? = layout {
            layout = .template(kind, count: kind.clampedCount(count))
        }
        let spacing = container.lenientValue(Double.self, forKey: .spacing)
            .flatMap { $0.isFinite ? max(0, $0) : nil } ?? ScreenConfig.defaultSpacing
        let lastKnownName = container.lenientValue(String.self, forKey: .lastKnownName)
        self.init(layout: layout, spacing: spacing, lastKnownName: lastKnownName)
        lastKnownIsPortrait = container.lenientValue(Bool.self, forKey: .lastKnownIsPortrait)
    }
}

/// All user preferences. Defaults are the property initial values.
public struct AppSettings: Codable, Equatable, Sendable {
    // Dragging
    public var paused: Bool = false
    public var activationMode: ActivationMode = .holdModifier
    public var activationModifier: ModifierKey = .shift
    public var spanModifier: ModifierKey = .control
    public var secondaryButtonToggles: Bool = true
    public var showZonesOnAllScreens: Bool = false
    public var restoreSizeOnUnsnap: Bool = true
    public var sensitivityRadius: Double = 20
    public var overlapAlgorithm: OverlapAlgorithm = .smallest
    public var excludedBundleIDs: [String] = []

    // Appearance
    public var showZoneNumbers: Bool = true
    public var zoneColor: RGBAColor = .defaultZone
    public var highlightColor: RGBAColor = .defaultHighlight
    public var borderColor: RGBAColor = .defaultBorder
    public var zoneOpacity: Double = 0.30
    public var highlightOpacity: Double = 0.55

    // Keyboard
    public var hotkeysEnabled: Bool = true
    public var hotkeyModifiers: HotkeyModifierPreset = .controlOptionCommand

    // Display profiles
    public var profileHotkeysEnabled: Bool = true
    public var profileHotkeyModifiers: HotkeyModifierPreset = .controlOption

    public init() {}

    enum CodingKeys: String, CodingKey {
        case paused, activationMode, activationModifier, spanModifier, secondaryButtonToggles
        case showZonesOnAllScreens, restoreSizeOnUnsnap, sensitivityRadius, overlapAlgorithm, excludedBundleIDs
        case showZoneNumbers, zoneColor, highlightColor, borderColor, zoneOpacity, highlightOpacity
        case hotkeysEnabled, hotkeyModifiers
        case profileHotkeysEnabled, profileHotkeyModifiers
    }

    /// Lenient decoding: every key is optional, values of the wrong type or with unknown raw values fall back to
    /// the defaults. Out-of-range numbers are clamped (opacities to 0...1, the radius to >= 0), non-string
    /// bundle ids are skipped and a span modifier equal to the activation modifier is replaced.
    public init(from decoder: any Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = container.lenientValue(Bool.self, forKey: .paused) ?? paused
        activationMode = container.lenientValue(ActivationMode.self, forKey: .activationMode) ?? activationMode
        activationModifier = container.lenientValue(ModifierKey.self, forKey: .activationModifier) ?? activationModifier
        spanModifier = container.lenientValue(ModifierKey.self, forKey: .spanModifier) ?? spanModifier
        secondaryButtonToggles = container.lenientValue(Bool.self, forKey: .secondaryButtonToggles) ?? secondaryButtonToggles
        showZonesOnAllScreens = container.lenientValue(Bool.self, forKey: .showZonesOnAllScreens) ?? showZonesOnAllScreens
        restoreSizeOnUnsnap = container.lenientValue(Bool.self, forKey: .restoreSizeOnUnsnap) ?? restoreSizeOnUnsnap
        sensitivityRadius = container.lenientValue(Double.self, forKey: .sensitivityRadius)
            .flatMap { $0.isFinite ? max(0, $0) : nil } ?? sensitivityRadius
        overlapAlgorithm = container.lenientValue(OverlapAlgorithm.self, forKey: .overlapAlgorithm) ?? overlapAlgorithm
        excludedBundleIDs = container.lenientArray(String.self, forKey: .excludedBundleIDs) ?? excludedBundleIDs

        showZoneNumbers = container.lenientValue(Bool.self, forKey: .showZoneNumbers) ?? showZoneNumbers
        zoneColor = container.lenientValue(RGBAColor.self, forKey: .zoneColor) ?? zoneColor
        highlightColor = container.lenientValue(RGBAColor.self, forKey: .highlightColor) ?? highlightColor
        borderColor = container.lenientValue(RGBAColor.self, forKey: .borderColor) ?? borderColor
        zoneOpacity = container.lenientValue(Double.self, forKey: .zoneOpacity)
            .flatMap(AppSettings.unitValue) ?? zoneOpacity
        highlightOpacity = container.lenientValue(Double.self, forKey: .highlightOpacity)
            .flatMap(AppSettings.unitValue) ?? highlightOpacity

        hotkeysEnabled = container.lenientValue(Bool.self, forKey: .hotkeysEnabled) ?? hotkeysEnabled
        hotkeyModifiers = container.lenientValue(HotkeyModifierPreset.self, forKey: .hotkeyModifiers) ?? hotkeyModifiers
        profileHotkeysEnabled = container.lenientValue(Bool.self, forKey: .profileHotkeysEnabled) ?? profileHotkeysEnabled
        profileHotkeyModifiers = container.lenientValue(HotkeyModifierPreset.self, forKey: .profileHotkeyModifiers) ?? profileHotkeyModifiers

        if spanModifier == activationModifier {
            spanModifier = AppSettings.fallbackSpanModifier(avoiding: activationModifier)
        }
    }

    /// The default span modifier, or the first other key (canonical order) if it collides with `activation`.
    static func fallbackSpanModifier(avoiding activation: ModifierKey) -> ModifierKey {
        let preferred = AppSettings().spanModifier
        if preferred != activation { return preferred }
        return ModifierKey.canonicalOrder.first { $0 != activation } ?? preferred
    }

    /// Finite values clamped into 0...1, nil otherwise.
    private static func unitValue(_ value: Double) -> Double? {
        value.isFinite ? min(max(value, 0), 1) : nil
    }
}

/// Root of the persisted configuration file.
public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var settings: AppSettings
    public var customLayouts: [ZoneLayout]
    /// Keyed by `Screens.identifier(for:)`.
    public var screens: [String: ScreenConfig]
    /// External displays seen so far, also while disconnected (for display profiles).
    public var knownDisplays: [KnownDisplay]
    public var displayProfiles: [DisplayProfile]

    public init(
        version: Int = AppConfig.currentVersion,
        settings: AppSettings = AppSettings(),
        customLayouts: [ZoneLayout] = [],
        screens: [String: ScreenConfig] = [:],
        knownDisplays: [KnownDisplay] = [],
        displayProfiles: [DisplayProfile] = []
    ) {
        self.version = version
        self.settings = settings
        self.customLayouts = customLayouts
        self.screens = screens
        self.knownDisplays = knownDisplays
        self.displayProfiles = displayProfiles
    }

    enum CodingKeys: String, CodingKey {
        case version, settings, customLayouts, screens, knownDisplays, displayProfiles
    }

    /// Lenient decoding: every key is optional and invalid values fall back to the defaults. A malformed custom
    /// layout or screen entry is dropped without affecting the others, and duplicate layout ids are replaced
    /// by fresh ones (the first occurrence keeps its id).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = container.lenientValue(Int.self, forKey: .version) ?? AppConfig.currentVersion
        let settings = container.lenientValue(AppSettings.self, forKey: .settings) ?? AppSettings()
        let layouts = container.lenientArray(ZoneLayout.self, forKey: .customLayouts) ?? []
        let screens = container.lenientDictionary(ScreenConfig.self, forKey: .screens) ?? [:]
        let knownDisplays = container.lenientArray(KnownDisplay.self, forKey: .knownDisplays) ?? []
        let profiles = container.lenientArray(DisplayProfile.self, forKey: .displayProfiles) ?? []
        self.init(
            version: version,
            settings: settings,
            customLayouts: AppConfig.withUniqueIDs(layouts),
            screens: screens,
            knownDisplays: knownDisplays,
            displayProfiles: profiles
        )
    }

    public func customLayout(id: UUID) -> ZoneLayout? {
        customLayouts.first { $0.id == id }
    }

    /// Normalized zones for a layout reference. [] for nil or unknown custom ids.
    public func zones(for ref: LayoutRef?) -> [CGRect] {
        switch ref {
        case nil:
            return []
        case .template(let kind, let count)?:
            return kind.zones(count: count)
        case .custom(let id)?:
            return customLayout(id: id)?.zones ?? []
        }
    }

    /// German display name, e.g. "Spalten (3)", a custom name, "Keine Zonen" or "Unbekanntes Layout".
    /// Template counts are shown clamped into the template's range (the count that is actually used);
    /// a custom layout with a blank name shows `ZoneLayout.fallbackName`.
    public func displayName(for ref: LayoutRef?) -> String {
        switch ref {
        case nil:
            return "Keine Zonen"
        case .template(let kind, let count)?:
            return "\(kind.displayName) (\(kind.clampedCount(count)))"
        case .custom(let id)?:
            guard let layout = customLayout(id: id) else { return "Unbekanntes Layout" }
            let isBlank = layout.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return isBlank ? ZoneLayout.fallbackName : layout.name
        }
    }

    /// Decodes a configuration file leniently (see `init(from:)`). Throws only if the data is not a JSON object.
    public static func decode(from data: Data) throws -> AppConfig {
        try JSONDecoder().decode(AppConfig.self, from: data)
    }

    /// Pretty printed JSON with sorted keys.
    ///
    /// Non-finite numbers (which plain JSON cannot represent) are written as strings instead of failing the
    /// whole save; decoding treats them as invalid values and falls back to the defaults.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return try encoder.encode(self)
    }

    /// Keeps the first occurrence of every id and gives later duplicates a fresh id.
    static func withUniqueIDs(_ layouts: [ZoneLayout]) -> [ZoneLayout] {
        var seen = Set<UUID>()
        return layouts.map { layout in
            var unique = layout
            while !seen.insert(unique.id).inserted {
                unique.id = UUID()
            }
            return unique
        }
    }
}
