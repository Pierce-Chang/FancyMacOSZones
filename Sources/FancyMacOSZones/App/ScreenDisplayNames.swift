import Foundation

/// User facing screen names. Screens that share a localized name (two identical monitors) get a
/// running number in `NSScreen.screens` order, so menus and settings stay unambiguous.
struct ScreenDisplayNames {
    private var namesByID: [String: String] = [:]

    init(screens: [ScreenInfo]) {
        var occurrences: [String: Int] = [:]
        for screen in screens {
            occurrences[Self.baseName(of: screen), default: 0] += 1
        }
        var seen: [String: Int] = [:]
        for screen in screens {
            let base = Self.baseName(of: screen)
            if occurrences[base, default: 0] > 1 {
                let number = seen[base, default: 0] + 1
                seen[base] = number
                namesByID[screen.id] = "\(base) \(number)"
            } else {
                namesByID[screen.id] = base
            }
        }
    }

    func name(for screen: ScreenInfo) -> String {
        namesByID[screen.id] ?? Self.baseName(of: screen)
    }

    /// "<name> (<resolution>)", e.g. "DELL U2720Q (2560 × 1440)".
    func nameWithResolution(for screen: ScreenInfo) -> String {
        "\(name(for: screen)) (\(screen.resolutionDescription))"
    }

    private static func baseName(of screen: ScreenInfo) -> String {
        let trimmed = screen.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Bildschirm" : trimmed
    }
}
