import Foundation

/// An external display the app has seen, kept while it is disconnected so profiles can turn it back on.
public struct KnownDisplay: Codable, Equatable, Identifiable, Sendable {
    /// Stable key from the EDID ("vendor-model-serial"). Disconnected displays have no display UUID,
    /// so this is what profiles refer to.
    public var id: String
    /// Product name from the display (or the user's rename).
    public var name: String
    /// Display UUID (the zone layout key) from the last time it was connected.
    public var screenID: String?

    public init(id: String, name: String, screenID: String? = nil) {
        self.id = id
        self.name = name
        self.screenID = screenID
    }

    /// Key for a display from its EDID numbers.
    public static func key(vendor: UInt32, model: UInt32, serial: UInt32) -> String {
        "\(vendor)-\(model)-\(serial)"
    }

    enum CodingKeys: String, CodingKey {
        case id, name, screenID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = container.lenientValue(String.self, forKey: .id), !id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Missing display id")
        }
        self.init(
            id: id,
            name: container.lenientValue(String.self, forKey: .name) ?? "Monitor",
            screenID: container.lenientValue(String.self, forKey: .screenID)
        )
    }
}

/// A set of connected displays plus the display with the menu bar, switched as a whole.
public struct DisplayProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// `KnownDisplay.id`s connected in this profile; every other external display is disconnected.
    public var enabledDisplays: [String]
    /// `KnownDisplay.id` that gets the menu bar; nil keeps the current main display.
    public var mainDisplay: String?
    /// 1...9: number key of the shortcut (modifiers from `AppSettings.profileHotkeyModifiers`).
    public var hotkeyNumber: Int?

    public init(id: UUID = UUID(), name: String, enabledDisplays: [String], mainDisplay: String? = nil, hotkeyNumber: Int? = nil) {
        self.id = id
        self.name = name
        self.enabledDisplays = enabledDisplays
        self.mainDisplay = mainDisplay
        self.hotkeyNumber = hotkeyNumber
    }

    public static let hotkeyNumbers = 1...9

    enum CodingKeys: String, CodingKey {
        case id, name, enabledDisplays, mainDisplay, hotkeyNumber
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let number = container.lenientValue(Int.self, forKey: .hotkeyNumber)
        self.init(
            id: container.lenientValue(UUID.self, forKey: .id) ?? UUID(),
            name: container.lenientValue(String.self, forKey: .name) ?? "Profil",
            enabledDisplays: container.lenientArray(String.self, forKey: .enabledDisplays) ?? [],
            mainDisplay: container.lenientValue(String.self, forKey: .mainDisplay),
            hotkeyNumber: number.flatMap { DisplayProfile.hotkeyNumbers.contains($0) ? $0 : nil }
        )
    }

    /// True when exactly the profile's displays are connected (and its main display has the menu bar).
    public func matches(connected: Set<String>, main: String?) -> Bool {
        guard Set(enabledDisplays) == connected else { return false }
        guard let mainDisplay else { return true }
        return mainDisplay == main
    }
}
