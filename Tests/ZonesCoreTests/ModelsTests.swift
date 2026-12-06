import CoreGraphics
import XCTest
@testable import ZonesCore

final class ModelsTests: XCTestCase {
    private let layoutID = UUID(uuidString: "6F1C2B4A-0D7E-4C35-9A8B-2E5F7D9C1A3B")!
    private let otherID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    // MARK: - Fixtures

    private func richConfig() -> AppConfig {
        var settings = AppSettings()
        settings.paused = true
        settings.activationMode = .always
        settings.activationModifier = .option
        settings.spanModifier = .command
        settings.secondaryButtonToggles = false
        settings.showZonesOnAllScreens = true
        settings.restoreSizeOnUnsnap = false
        settings.sensitivityRadius = 35
        settings.overlapAlgorithm = .closestCenter
        settings.excludedBundleIDs = ["com.apple.finder", "com.example.Editor"]
        settings.showZoneNumbers = false
        settings.zoneColor = RGBAColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.4)
        settings.highlightColor = RGBAColor(red: 0.9, green: 0.8, blue: 0.7)
        settings.borderColor = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.5)
        settings.zoneOpacity = 0.45
        settings.highlightOpacity = 0.75
        settings.hotkeysEnabled = false
        settings.hotkeyModifiers = .hyper

        let work = ZoneLayout(id: layoutID, name: "Arbeit", zones: [
            rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5),
        ])
        let thirds = ZoneLayout(
            id: otherID,
            name: "Drittel ÄÖÜ ß",
            zones: TemplateKind.columns.zones(count: 3) + TemplateKind.priorityGrid.zones(count: 11) + TemplateKind.focus.zones(count: 7)
        )
        let empty = ZoneLayout(name: "Leer", zones: [])
        return AppConfig(
            version: AppConfig.currentVersion,
            settings: settings,
            customLayouts: [work, thirds, empty],
            screens: [
                "37D8832A-2D66-02CA-B9F7-8F30A301B230": ScreenConfig(layout: .template(.columns, count: 3), spacing: 12, lastKnownName: "Integriertes Retina-Display"),
                "B": ScreenConfig(layout: .custom(layoutID), spacing: 0, lastKnownName: nil),
                "C": ScreenConfig(layout: nil, spacing: 8, lastKnownName: "LG UltraFine"),
                "D": ScreenConfig(layout: .template(.focus, count: 4), spacing: 40.5),
                "E": ScreenConfig.defaultConfig(isPortrait: true, name: "Hochformat"),
            ]
        )
    }

    // MARK: - Defaults

    func testSettingsDefaults() {
        let settings = AppSettings()
        XCTAssertFalse(settings.paused)
        XCTAssertEqual(settings.activationMode, .holdModifier)
        XCTAssertEqual(settings.activationModifier, .shift)
        XCTAssertEqual(settings.spanModifier, .control)
        XCTAssertTrue(settings.secondaryButtonToggles)
        XCTAssertFalse(settings.showZonesOnAllScreens)
        XCTAssertTrue(settings.restoreSizeOnUnsnap)
        XCTAssertEqual(settings.sensitivityRadius, 20)
        XCTAssertEqual(settings.overlapAlgorithm, .smallest)
        XCTAssertEqual(settings.excludedBundleIDs, [])
        XCTAssertTrue(settings.showZoneNumbers)
        XCTAssertEqual(settings.zoneColor, .defaultZone)
        XCTAssertEqual(settings.highlightColor, .defaultHighlight)
        XCTAssertEqual(settings.borderColor, .defaultBorder)
        XCTAssertEqual(settings.zoneOpacity, 0.30)
        XCTAssertEqual(settings.highlightOpacity, 0.55)
        XCTAssertTrue(settings.hotkeysEnabled)
        XCTAssertEqual(settings.hotkeyModifiers, .controlOptionCommand)
    }

    func testDefaultScreenConfig() {
        var expected = ScreenConfig(layout: .template(.priorityGrid, count: 3), spacing: 0, lastKnownName: "Studio Display")
        expected.lastKnownIsPortrait = false
        XCTAssertEqual(ScreenConfig.defaultConfig(isPortrait: false, name: "Studio Display"), expected)
        let portrait = ScreenConfig.defaultConfig(isPortrait: true, name: nil)
        XCTAssertEqual(portrait.layout, .template(.rows, count: 2))
        XCTAssertEqual(portrait.lastKnownIsPortrait, true)
        XCTAssertEqual(ScreenConfig.defaultLayout(isPortrait: true), .template(.rows, count: 2))
        XCTAssertEqual(ScreenConfig.defaultLayout(isPortrait: false), .template(.priorityGrid, count: 3))
        XCTAssertEqual(ScreenConfig().spacing, ScreenConfig.defaultSpacing)
        XCTAssertNil(ScreenConfig().layout)
        XCTAssertNil(ScreenConfig().lastKnownIsPortrait)
    }

    func testLastKnownOrientationIsDecodedLeniently() throws {
        let config = try decodeConfig("""
        {"screens": {
            "portrait": {"spacing": 4, "lastKnownIsPortrait": true},
            "landscape": {"lastKnownIsPortrait": false},
            "old": {"spacing": 4},
            "wrongType": {"lastKnownIsPortrait": "hochkant"}
        }}
        """)
        XCTAssertEqual(config.screens["portrait"]?.lastKnownIsPortrait, true)
        XCTAssertEqual(config.screens["portrait"]?.spacing, 4)
        XCTAssertEqual(config.screens["landscape"]?.lastKnownIsPortrait, false)
        // Files written before the key existed, and invalid values, mean "unknown".
        XCTAssertEqual(config.screens["old"], ScreenConfig(layout: nil, spacing: 4))
        XCTAssertNil(config.screens["wrongType"]?.lastKnownIsPortrait)
        XCTAssertEqual(config.screens.count, 4)
    }

    func testLastKnownOrientationRoundTrip() throws {
        var screen = ScreenConfig(layout: .template(.columns, count: 2), spacing: 6, lastKnownName: "Hochkant")
        screen.lastKnownIsPortrait = true
        let config = AppConfig(screens: ["P": screen, "U": ScreenConfig()])
        let decoded = try AppConfig.decode(from: try config.encoded())
        XCTAssertEqual(decoded, config)
        XCTAssertEqual(decoded.screens["P"]?.lastKnownIsPortrait, true)
        XCTAssertNil(decoded.screens["U"]?.lastKnownIsPortrait)
        // Unknown orientation is not written at all.
        let text = String(decoding: try AppConfig(screens: ["U": ScreenConfig()]).encoded(), as: UTF8.self)
        XCTAssertFalse(text.contains("lastKnownIsPortrait"))
    }

    // MARK: - Round trips

    func testFullConfigRoundTripIsLossless() throws {
        let config = richConfig()
        let data = try config.encoded()
        let decoded = try AppConfig.decode(from: data)
        XCTAssertEqual(decoded, config)
        XCTAssertEqual(try decoded.encoded(), data)
    }

    func testDefaultConfigRoundTrip() throws {
        let data = try AppConfig().encoded()
        XCTAssertEqual(try AppConfig.decode(from: data), AppConfig())
    }

    func testEncodedIsPrettyPrintedWithSortedKeys() throws {
        let text = String(decoding: try richConfig().encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\n"))
        XCTAssertTrue(text.contains("\"version\" : 1"))
        let keys = ["\"customLayouts\"", "\"screens\"", "\"settings\"", "\"version\""]
        let positions = keys.compactMap { text.range(of: $0)?.lowerBound }
        XCTAssertEqual(positions.count, keys.count)
        XCTAssertEqual(positions, positions.sorted())
    }

    func testLayoutRefKeepsSynthesizedFormat() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let template = String(decoding: try encoder.encode(ScreenConfig(layout: .template(.columns, count: 3), spacing: 8)), as: UTF8.self)
        XCTAssertEqual(template, #"{"layout":{"template":{"_0":"columns","count":3}},"spacing":8}"#)
        let custom = String(decoding: try encoder.encode(ScreenConfig(layout: .custom(otherID), spacing: 0, lastKnownName: "X")), as: UTF8.self)
        XCTAssertEqual(custom, #"{"lastKnownName":"X","layout":{"custom":{"_0":"11111111-2222-3333-4444-555555555555"}},"spacing":0}"#)
        let zone = String(decoding: try encoder.encode(ZoneLayout(id: otherID, name: "Z", zones: [rect(0, 0, 0.5, 1)])), as: UTF8.self)
        XCTAssertEqual(zone, #"{"id":"11111111-2222-3333-4444-555555555555","name":"Z","zones":[[[0,0],[0.5,1]]]}"#)
    }

    // MARK: - Lenient decoding

    func testDecodingEmptyObjectGivesDefaults() throws {
        XCTAssertEqual(try decodeConfig("{}"), AppConfig())
        XCTAssertEqual(try decodeConfig(#"{"settings": {}, "customLayouts": [], "screens": {}}"#), AppConfig())
        XCTAssertEqual(try decodeConfig(#"{"settings": null, "customLayouts": null, "screens": null, "version": null}"#), AppConfig())
        let screens = try decodeConfig(#"{"screens": {"X": {}}}"#).screens
        XCTAssertEqual(screens, ["X": ScreenConfig()])
    }

    func testMissingKeysKeepDefaults() throws {
        let config = try decodeConfig(#"{"settings": {"paused": true, "sensitivityRadius": 42, "hotkeyModifiers": "hyper"}}"#)
        var expected = AppSettings()
        expected.paused = true
        expected.sensitivityRadius = 42
        expected.hotkeyModifiers = .hyper
        XCTAssertEqual(config.settings, expected)
        XCTAssertEqual(config.version, AppConfig.currentVersion)
        XCTAssertEqual(config.customLayouts, [])
        XCTAssertEqual(config.screens, [:])
    }

    func testInvalidEnumRawValuesFallBack() throws {
        let config = try decodeConfig("""
        {"settings": {
            "activationMode": "sometimes",
            "activationModifier": "hyper",
            "spanModifier": "fn",
            "overlapAlgorithm": "random",
            "hotkeyModifiers": "none",
            "showZoneNumbers": false
        }}
        """)
        var expected = AppSettings()
        expected.showZoneNumbers = false
        XCTAssertEqual(config.settings, expected)
    }

    func testValuesOfWrongTypeFallBack() throws {
        let config = try decodeConfig("""
        {
            "version": "one",
            "settings": {
                "paused": "yes",
                "sensitivityRadius": "far",
                "zoneColor": {"red": 1},
                "highlightColor": [1, 0, 0],
                "excludedBundleIDs": "com.apple.finder",
                "zoneOpacity": true
            },
            "customLayouts": {"not": "an array"},
            "screens": ["not", "an", "object"]
        }
        """)
        XCTAssertEqual(config, AppConfig())
    }

    func testWholeSettingsOfWrongTypeFallBack() throws {
        XCTAssertEqual(try decodeConfig(#"{"settings": "dark mode", "version": 3}"#), AppConfig(version: 3))
    }

    func testUnknownKeysAreIgnored() throws {
        let config = try decodeConfig("""
        {"futureKey": [1, 2, 3], "settings": {"futureSetting": true, "paused": true},
         "screens": {"A": {"spacing": 4, "futureScreenSetting": "x"}}}
        """)
        XCTAssertTrue(config.settings.paused)
        XCTAssertEqual(config.screens["A"], ScreenConfig(layout: nil, spacing: 4))
    }

    func testNumbersAreClampedIntoTheirRange() throws {
        let config = try decodeConfig("""
        {"settings": {"zoneOpacity": 1.5, "highlightOpacity": -0.2, "sensitivityRadius": -5},
         "screens": {"A": {"spacing": -3}, "B": {"spacing": 24}}}
        """)
        XCTAssertEqual(config.settings.zoneOpacity, 1)
        XCTAssertEqual(config.settings.highlightOpacity, 0)
        XCTAssertEqual(config.settings.sensitivityRadius, 0)
        XCTAssertEqual(config.screens["A"]?.spacing, 0)
        XCTAssertEqual(config.screens["B"]?.spacing, 24)
    }

    func testEqualActivationAndSpanModifiersAreSeparated() throws {
        let control = try decodeConfig(#"{"settings": {"activationModifier": "control", "spanModifier": "control"}}"#).settings
        XCTAssertEqual(control.activationModifier, .control)
        XCTAssertEqual(control.spanModifier, .option)
        let option = try decodeConfig(#"{"settings": {"activationModifier": "option", "spanModifier": "option"}}"#).settings
        XCTAssertEqual(option.activationModifier, .option)
        XCTAssertEqual(option.spanModifier, .control)
        // Activation set to the default span key, span missing.
        let implicit = try decodeConfig(#"{"settings": {"activationModifier": "control"}}"#).settings
        XCTAssertEqual(implicit.activationModifier, .control)
        XCTAssertEqual(implicit.spanModifier, .option)
        // Different keys stay untouched.
        let distinct = try decodeConfig(#"{"settings": {"activationModifier": "command", "spanModifier": "shift"}}"#).settings
        XCTAssertEqual(distinct.activationModifier, .command)
        XCTAssertEqual(distinct.spanModifier, .shift)
    }

    func testExcludedBundleIDsSkipInvalidEntries() throws {
        let config = try decodeConfig(#"{"settings": {"excludedBundleIDs": ["com.a", 5, null, "com.b"]}}"#)
        XCTAssertEqual(config.settings.excludedBundleIDs, ["com.a", "com.b"])
    }

    func testBadZonesAreDroppedOrClamped() throws {
        let config = try decodeConfig("""
        {"customLayouts": [{"id": "\(layoutID.uuidString)", "name": "Kaputt", "zones": [
            [[0, 0], [0.5, 1]],
            [[0.5, 0], [-0.5, 1]],
            [[0.2, 0.2], [0, 0.3]],
            [[0.2, 0.2], [0.3, -0.1]],
            "garbage",
            [[0.1, 0.1]],
            null,
            [[0.9, 0], [0.3, 1]],
            [[-0.5, -0.5], [2, 0.25]],
            [[0.5, 0.5], [0.001, 0.5]],
            [[0.5, 0.5], [0.25, 0.25]]
        ]}]}
        """)
        XCTAssertEqual(config.customLayouts.count, 1)
        let layout = try XCTUnwrap(config.customLayouts.first)
        XCTAssertEqual(layout.id, layoutID)
        XCTAssertEqual(layout.name, "Kaputt")
        assertRects(layout.zones, [
            rect(0, 0, 0.5, 1),
            rect(0.7, 0, 0.3, 1),
            rect(0, 0, 1, 0.25),
            rect(0.5, 0.5, 0.01, 0.5),
            rect(0.5, 0.5, 0.25, 0.25),
        ], accuracy: 1e-12)
    }

    func testSanitizedZones() {
        let zones = [
            rect(0, 0, 1, 1),
            CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 0.5),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 0.5),
            CGRect(x: 0.6, y: 0, width: -0.2, height: 1),
            rect(0.5, 0.5, 0, 0.5),
            rect(0.8, 0.8, 0.5, 0.5),
        ]
        assertRects(ZoneLayout.sanitizedZones(zones), [rect(0, 0, 1, 1), rect(0.5, 0.5, 0.5, 0.5)], accuracy: 1e-12)
        XCTAssertEqual(ZoneLayout.sanitizedZones([]), [])
    }

    func testMalformedLayoutsAndScreensAreSkippedIndividually() throws {
        let config = try decodeConfig("""
        {
            "customLayouts": [
                {"id": "\(layoutID.uuidString)", "name": "Gut", "zones": [[[0, 0], [1, 1]]]},
                42,
                "text",
                {"name": "Ohne ID", "zones": [[[0, 0], [0.5, 0.5]]]},
                {"id": "kaputt", "zones": "nein"}
            ],
            "screens": {
                "good": {"spacing": 4},
                "bad": "nope",
                "worse": [1, 2],
                "alsoGood": {"layout": {"template": {"_0": "rows", "count": 2}}, "lastKnownName": "Zwei"}
            }
        }
        """)
        XCTAssertEqual(config.customLayouts.count, 3)
        XCTAssertEqual(config.customLayouts[0], ZoneLayout(id: layoutID, name: "Gut", zones: [rect(0, 0, 1, 1)]))
        XCTAssertEqual(config.customLayouts[1].name, "Ohne ID")
        XCTAssertEqual(config.customLayouts[1].zones, [rect(0, 0, 0.5, 0.5)])
        XCTAssertEqual(config.customLayouts[2].name, ZoneLayout.fallbackName)
        XCTAssertEqual(config.customLayouts[2].zones, [])
        XCTAssertEqual(Set(config.customLayouts.map(\.id)).count, 3)
        XCTAssertEqual(config.screens, [
            "good": ScreenConfig(layout: nil, spacing: 4),
            "alsoGood": ScreenConfig(layout: .template(.rows, count: 2), spacing: 8, lastKnownName: "Zwei"),
        ])
    }

    func testDuplicateLayoutIDsBecomeUnique() throws {
        let config = try decodeConfig("""
        {"customLayouts": [
            {"id": "\(layoutID.uuidString)", "name": "Erstes", "zones": []},
            {"id": "\(layoutID.uuidString)", "name": "Zweites", "zones": []}
        ]}
        """)
        XCTAssertEqual(config.customLayouts.map(\.name), ["Erstes", "Zweites"])
        XCTAssertEqual(config.customLayouts[0].id, layoutID)
        XCTAssertNotEqual(config.customLayouts[1].id, layoutID)
        XCTAssertEqual(config.customLayout(id: layoutID)?.name, "Erstes")
    }

    func testScreenLayoutFallbacks() throws {
        let config = try decodeConfig("""
        {"screens": {
            "unknownKind": {"layout": {"template": {"_0": "hexagons", "count": 3}}},
            "countTooHigh": {"layout": {"template": {"_0": "columns", "count": 99}}},
            "countTooLow": {"layout": {"template": {"_0": "grid", "count": 0}}},
            "badUUID": {"layout": {"custom": {"_0": "not-a-uuid"}}},
            "unknownCase": {"layout": {"hexagon": {}}},
            "explicitNull": {"layout": null, "spacing": 2},
            "badSpacing": {"spacing": "wide", "lastKnownName": 7}
        }}
        """)
        XCTAssertNil(config.screens["unknownKind"]?.layout)
        XCTAssertEqual(config.screens["countTooHigh"]?.layout, .template(.columns, count: 8))
        XCTAssertEqual(config.screens["countTooLow"]?.layout, .template(.grid, count: 2))
        XCTAssertNil(config.screens["badUUID"]?.layout)
        XCTAssertNil(config.screens["unknownCase"]?.layout)
        XCTAssertEqual(config.screens["explicitNull"], ScreenConfig(layout: nil, spacing: 2))
        XCTAssertEqual(config.screens["badSpacing"], ScreenConfig())
        XCTAssertEqual(config.screens.count, 7)
    }

    func testNonFiniteValuesDoNotBreakSaving() throws {
        var config = AppConfig()
        config.settings.sensitivityRadius = .nan
        config.settings.zoneOpacity = .infinity
        config.screens["X"] = ScreenConfig(layout: nil, spacing: -.infinity)
        config.customLayouts = [ZoneLayout(id: layoutID, name: "N", zones: [CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 1), rect(0, 0, 1, 1)])]
        let decoded = try AppConfig.decode(from: try config.encoded())
        XCTAssertEqual(decoded.settings.sensitivityRadius, 20)
        XCTAssertEqual(decoded.settings.zoneOpacity, 0.30)
        XCTAssertEqual(decoded.screens["X"]?.spacing, 8)
        XCTAssertEqual(decoded.customLayouts, [ZoneLayout(id: layoutID, name: "N", zones: [rect(0, 0, 1, 1)])])
    }

    func testDecodeRejectsDataThatIsNotAnObject() {
        for json in ["[]", "\"text\"", "null", "42", "{\"settings\": ", "garbage", ""] {
            XCTAssertThrowsError(try decodeConfig(json), json)
        }
    }

    func testZoneLayoutDecodingDefaults() throws {
        let layout = try JSONDecoder().decode(ZoneLayout.self, from: Data(#"{"id": "\#(otherID.uuidString)"}"#.utf8))
        XCTAssertEqual(layout, ZoneLayout(id: otherID, name: ZoneLayout.fallbackName, zones: []))
        XCTAssertThrowsError(try JSONDecoder().decode(ZoneLayout.self, from: Data("[]".utf8)))
    }

    // MARK: - Lookup and display

    func testCustomLayoutLookup() {
        let config = richConfig()
        XCTAssertEqual(config.customLayout(id: layoutID)?.name, "Arbeit")
        XCTAssertNil(config.customLayout(id: UUID()))
    }

    func testZonesForLayoutRef() {
        let config = richConfig()
        XCTAssertEqual(config.zones(for: nil), [])
        XCTAssertEqual(config.zones(for: .template(.columns, count: 3)), TemplateKind.columns.zones(count: 3))
        XCTAssertEqual(config.zones(for: .template(.grid, count: 99)), TemplateKind.grid.zones(count: 16))
        XCTAssertEqual(config.zones(for: .custom(layoutID)), [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5)])
        XCTAssertEqual(config.zones(for: .custom(UUID())), [])
        let emptyID = config.customLayouts[2].id
        XCTAssertEqual(config.zones(for: .custom(emptyID)), [])
    }

    func testDisplayNames() {
        var config = richConfig()
        XCTAssertEqual(config.displayName(for: nil), "Keine Zonen")
        XCTAssertEqual(config.displayName(for: .template(.columns, count: 3)), "Spalten (3)")
        XCTAssertEqual(config.displayName(for: .template(.rows, count: 2)), "Zeilen (2)")
        XCTAssertEqual(config.displayName(for: .template(.grid, count: 4)), "Raster (4)")
        XCTAssertEqual(config.displayName(for: .template(.priorityGrid, count: 5)), "Prioritätsraster (5)")
        XCTAssertEqual(config.displayName(for: .template(.focus, count: 3)), "Fokus (3)")
        XCTAssertEqual(config.displayName(for: .template(.rows, count: 99)), "Zeilen (8)")
        XCTAssertEqual(config.displayName(for: .custom(layoutID)), "Arbeit")
        XCTAssertEqual(config.displayName(for: .custom(otherID)), "Drittel ÄÖÜ ß")
        XCTAssertEqual(config.displayName(for: .custom(UUID())), "Unbekanntes Layout")
        config.customLayouts[0].name = "   "
        XCTAssertEqual(config.displayName(for: .custom(layoutID)), "Unbenanntes Layout")
    }

    // MARK: - Enums

    func testModifierKeys() {
        XCTAssertEqual(ModifierKey.shift.flagMask, 0x20000)
        XCTAssertEqual(ModifierKey.control.flagMask, 0x40000)
        XCTAssertEqual(ModifierKey.option.flagMask, 0x80000)
        XCTAssertEqual(ModifierKey.command.flagMask, 0x100000)
        XCTAssertEqual(ModifierKey.canonicalOrder.map(\.symbol).joined(), "⌃⌥⇧⌘")
    }

    func testHotkeyPresetSymbolsUseCanonicalOrder() {
        XCTAssertEqual(HotkeyModifierPreset.controlOptionCommand.symbols, "⌃⌥⌘")
        XCTAssertEqual(HotkeyModifierPreset.controlOptionShift.symbols, "⌃⌥⇧")
        XCTAssertEqual(HotkeyModifierPreset.controlShiftCommand.symbols, "⌃⇧⌘")
        XCTAssertEqual(HotkeyModifierPreset.optionShiftCommand.symbols, "⌥⇧⌘")
        XCTAssertEqual(HotkeyModifierPreset.hyper.symbols, "⌃⌥⇧⌘")
    }
}
