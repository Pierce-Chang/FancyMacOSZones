import CoreGraphics
import XCTest
@testable import ZonesCore

final class SmokeTests: XCTestCase {
    func testModifierMasks() {
        XCTAssertEqual(ModifierKey.shift.flagMask, 0x20000)
    }

    /// The drag pipeline as the app runs it: stored config, zones of a screen, Cocoa frames, hit test,
    /// combined range, target union and the conversion to AX coordinates.
    func testDragPipeline() throws {
        var config = AppConfig()
        config.screens["main"] = ScreenConfig.defaultConfig(isPortrait: false, name: "Main")
        let decoded = try AppConfig.decode(from: config.encoded())
        let screen = try XCTUnwrap(decoded.screens["main"])
        let zones = decoded.zones(for: screen.layout)
        XCTAssertEqual(zones.count, 3)

        let visibleCocoa = rect(0, 25, 1920, 1055)
        let framesCocoa = ZoneGeometry.frames(forNormalized: zones, in: visibleCocoa, spacing: CGFloat(screen.spacing))
        XCTAssertEqual(framesCocoa, [rect(8, 33, 470, 1039), rect(486, 33, 948, 1039), rect(1442, 33, 470, 1039)])

        let cursorCocoa = CGPoint(x: 960, y: 500)
        let highlighted = ZoneHitTester.zones(
            at: cursorCocoa,
            in: framesCocoa,
            sensitivityRadius: CGFloat(decoded.settings.sensitivityRadius),
            algorithm: decoded.settings.overlapAlgorithm
        )
        XCTAssertEqual(highlighted, [1])

        let spanned = ZoneHitTester.combinedRange(initial: [0], current: highlighted, in: framesCocoa)
        XCTAssertEqual(spanned, [0, 1])
        let targetCocoa = ZoneGeometry.union(spanned.map { framesCocoa[$0] })
        XCTAssertEqual(targetCocoa, rect(8, 33, 1426, 1039))
        XCTAssertEqual(CoordinateConverter.flip(targetCocoa, primaryScreenHeight: 1080), rect(8, 8, 1426, 1039))
    }
}
