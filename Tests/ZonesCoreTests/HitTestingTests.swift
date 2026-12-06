import CoreGraphics
import XCTest
@testable import ZonesCore

final class HitTestingTests: XCTestCase {
    private let screenCocoa = rect(0, 0, 1920, 1080)

    /// Two columns with 8 pt spacing: x 8...956 and 964...1912, y 8...1072.
    private var twoColumns: [CGRect] {
        ZoneGeometry.frames(forNormalized: TemplateKind.columns.zones(count: 2), in: screenCocoa, spacing: 8)
    }

    /// 2 x 2 grid with 8 pt spacing (reading order: top-left, top-right, bottom-left, bottom-right).
    private var grid2x2: [CGRect] {
        ZoneGeometry.frames(forNormalized: TemplateKind.grid.zones(count: 4), in: screenCocoa, spacing: 8)
    }

    private func hit(_ x: CGFloat, _ y: CGFloat, _ frames: [CGRect], radius: CGFloat = 20, _ algorithm: OverlapAlgorithm = .smallest) -> [Int] {
        ZoneHitTester.zones(at: CGPoint(x: x, y: y), in: frames, sensitivityRadius: radius, algorithm: algorithm)
    }

    func testFixtureFrames() {
        XCTAssertEqual(twoColumns, [rect(8, 8, 948, 1064), rect(964, 8, 948, 1064)])
        XCTAssertEqual(grid2x2, [rect(8, 544, 948, 528), rect(964, 544, 948, 528), rect(8, 8, 948, 528), rect(964, 8, 948, 528)])
    }

    // MARK: - Basic capture

    func testPointStrictlyInsideOneZone() {
        XCTAssertEqual(hit(400, 500, twoColumns), [0])
        XCTAssertEqual(hit(1500, 500, twoColumns), [1])
        for algorithm in OverlapAlgorithm.allCases {
            XCTAssertEqual(hit(400, 500, twoColumns, algorithm), [0])
        }
    }

    func testZoneEdgesAreInclusive() {
        XCTAssertEqual(hit(8, 8, twoColumns, radius: 0), [0])
        XCTAssertEqual(hit(956, 1072, twoColumns, radius: 0), [0])
    }

    func testNearSharedBorderReturnsBothNeighbours() {
        // Inside zone 0, 14 pt away from zone 1.
        XCTAssertEqual(hit(950, 500, twoColumns), [0, 1])
        // Inside zone 1, close to zone 0.
        XCTAssertEqual(hit(970, 500, twoColumns), [0, 1])
        // In the gap itself: both captured, none strictly, they do not overlap.
        XCTAssertEqual(hit(960, 500, twoColumns), [0, 1])
        for algorithm in OverlapAlgorithm.allCases {
            XCTAssertEqual(hit(950, 500, twoColumns, algorithm), [0, 1])
        }
    }

    func testOutsideTheRadiusOfTheNeighbourOnlyHitsOneZone() {
        // 22 pt from zone 1 with a 20 pt radius.
        XCTAssertEqual(hit(942, 500, twoColumns), [0])
    }

    func testRadiusZeroInsideSpacingGapReturnsNothing() {
        XCTAssertEqual(hit(960, 500, twoColumns, radius: 0), [])
    }

    func testSingleNonStrictCaptureReturnsNothing() {
        // In the outer spacing next to zone 0 (and far from zone 1).
        XCTAssertEqual(hit(4, 500, twoColumns), [])
        XCTAssertEqual(hit(1916, 500, twoColumns), [])
        XCTAssertEqual(hit(400, 1076, twoColumns), [])
    }

    func testFarOutsideReturnsNothing() {
        XCTAssertEqual(hit(-500, -500, twoColumns), [])
        XCTAssertEqual(hit(400, 500, []), [])
    }

    func testCornerOf2x2GridReturnsAllFour() {
        XCTAssertEqual(hit(960, 540, grid2x2), [0, 1, 2, 3])
        // Near the center of the shared vertical border of the top row only.
        XCTAssertEqual(hit(960, 800, grid2x2), [0, 1])
        // Near the shared horizontal border of the left column only.
        XCTAssertEqual(hit(400, 540, grid2x2), [0, 2])
    }

    // MARK: - Overlapping zones

    func testNestedZonesUseTheAlgorithm() {
        let frames = [rect(0, 0, 1000, 1000), rect(400, 400, 150, 150)]
        XCTAssertEqual(hit(540, 540, frames, .smallest), [1])
        XCTAssertEqual(hit(540, 540, frames, .largest), [0])
        // Big center (500, 500) is 56.6 pt away, the small center (475, 475) 91.9 pt.
        XCTAssertEqual(hit(540, 540, frames, .closestCenter), [0])
        // Closer to the small zone's center.
        XCTAssertEqual(hit(450, 450, frames, .closestCenter), [1])
    }

    func testTiesGoToTheHigherIndex() {
        let frames = [rect(0, 0, 600, 600), rect(200, 0, 600, 600)]
        // Equal areas and equal center distances (both 100 pt).
        for algorithm in OverlapAlgorithm.allCases {
            XCTAssertEqual(hit(400, 300, frames, algorithm), [1], "\(algorithm)")
            XCTAssertEqual(hit(400, 300, frames.reversed(), algorithm), [1], "\(algorithm) reversed")
        }
    }

    func testFocusZonesResolvedByEachAlgorithm() {
        let frames = ZoneGeometry.frames(forNormalized: TemplateKind.focus.zones(count: 3), in: rect(0, 0, 1000, 1000), spacing: 0)
        XCTAssertEqual(frames, [rect(0, 400, 600, 600), rect(200, 200, 600, 600), rect(400, 0, 600, 600)])
        // All three contain (500, 500) and have the same area: the tie goes to the top-most zone.
        XCTAssertEqual(hit(500, 500, frames, .smallest), [2])
        XCTAssertEqual(hit(500, 500, frames, .largest), [2])
        XCTAssertEqual(hit(500, 500, frames, .closestCenter), [1])
        // Zones 0 and 1 contain (250, 750); zone 0's center (300, 700) is closer than zone 1's (500, 500).
        XCTAssertEqual(hit(250, 750, frames, .smallest), [1])
        XCTAssertEqual(hit(250, 750, frames, .closestCenter), [0])
        // Only zone 0 near its top-left corner.
        XCTAssertEqual(hit(100, 900, frames, .smallest), [0])
    }

    func testStrictlyCapturedZonesWinOverRadiusCaptures() {
        let frames = [rect(0, 0, 500, 500), rect(100, 100, 300, 300), rect(405, 190, 20, 20)]
        // Zone 2 is only within the radius of the point but is the smallest and has the closest center.
        // The pool is restricted to the strictly captured zones 0 and 1.
        XCTAssertEqual(hit(395, 200, frames, .smallest), [1])
        XCTAssertEqual(hit(395, 200, frames, .largest), [0])
        // Zones 0 and 1 share the center (250, 250): tie, higher index.
        XCTAssertEqual(hit(395, 200, frames, .closestCenter), [1])
    }

    func testCapturedPoolIsUsedWhenNothingIsStrict() {
        let frames = [rect(0, 0, 100, 100), rect(50, 0, 100, 100)]
        // 10 pt above both zones.
        XCTAssertEqual(hit(50, 110, frames, .smallest), [1])
        XCTAssertEqual(hit(50, 110, frames, .largest), [1])
        XCTAssertEqual(hit(50, 110, frames, .closestCenter), [0])
    }

    func testOverlapNotLargerThanRadiusCountsAsNeighbours() {
        // The zones overlap by 10 pt, which is less than the 20 pt radius.
        let frames = [rect(0, 0, 510, 100), rect(500, 0, 500, 100)]
        XCTAssertEqual(hit(505, 50, frames), [0, 1])
        // With a radius of 5 pt the 10 pt overlap counts and one zone wins (zone 1 is 10 pt narrower).
        XCTAssertEqual(hit(505, 50, frames, radius: 5, .smallest), [1])
        XCTAssertEqual(hit(505, 50, frames, radius: 5, .largest), [0])
    }

    func testVerticalOverlapNotLargerThanRadiusCountsAsNeighbours() {
        let frames = [rect(0, 0, 100, 510), rect(0, 500, 100, 500)]
        XCTAssertEqual(hit(50, 505, frames), [0, 1])
        XCTAssertEqual(hit(50, 505, frames, radius: 5, .smallest), [1])
    }

    // MARK: - Robustness

    func testDegenerateFramesAreIgnored() {
        let frames = [rect(0, 0, 0, 100), .null, CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100), rect(0, 0, 100, 100)]
        XCTAssertEqual(hit(0, 50, frames), [3])
        XCTAssertEqual(hit(50, 50, frames), [3])
    }

    func testInvalidRadiusCountsAsZero() {
        XCTAssertEqual(hit(960, 500, twoColumns, radius: -10), [])
        XCTAssertEqual(hit(960, 500, twoColumns, radius: .nan), [])
        XCTAssertEqual(hit(400, 500, twoColumns, radius: -10), [0])
    }

    func testNonFinitePointReturnsNothing() {
        XCTAssertEqual(hit(.nan, 500, twoColumns), [])
        XCTAssertEqual(hit(400, .infinity, twoColumns), [])
    }

    // MARK: - Combined range

    func testCombinedRangeOfDiagonalCornersCoversTheGrid() {
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [3], in: grid2x2), [0, 1, 2, 3])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [1], current: [2], in: grid2x2), [0, 1, 2, 3])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [3], current: [0], in: grid2x2), [0, 1, 2, 3])
    }

    func testCombinedRangeInOneRowOrColumn() {
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [1], in: grid2x2), [0, 1])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [2], current: [3], in: grid2x2), [2, 3])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [2], in: grid2x2), [0, 2])
        let columns = ZoneGeometry.frames(forNormalized: TemplateKind.columns.zones(count: 3), in: screenCocoa, spacing: 8)
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [2], in: columns), [0, 1, 2])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [1], current: [2], in: columns), [1, 2])
    }

    func testCombinedRangeWithMergedZone() {
        // grid(5): tall left zone 0, top row 1 and 2, bottom row 3 and 4.
        let frames = ZoneGeometry.frames(forNormalized: TemplateKind.grid.zones(count: 5), in: screenCocoa, spacing: 8)
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [1], current: [4], in: frames), [1, 2, 3, 4])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [1], in: frames), [0, 1, 3])
    }

    func testCombinedRangeEmptyAndSingleInput() {
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [], current: [], in: grid2x2), [])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [3], in: []), [])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [2], current: [], in: grid2x2), [2])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [], current: [1], in: grid2x2), [1])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [1, 1], current: [1], in: grid2x2), [1])
    }

    func testCombinedRangeIgnoresInvalidIndices() {
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0, 7, -1], current: [5], in: grid2x2), [0])
        XCTAssertEqual(ZoneHitTester.combinedRange(initial: [9], current: [-3], in: grid2x2), [])
    }

    func testCombinedRangeTolerance() {
        // The box of zones 0 and 1 is x 0...200, y 0...100. Probes stick out by 0.4 pt (inside the tolerance)
        // or 0.6 pt (outside) on each side.
        let base = [rect(0, 0, 100, 100), rect(100, 0, 100, 100)]
        let within = [rect(50, 0, 150.4, 100), rect(-0.4, 0, 50, 100), rect(50, -0.4, 50, 50), rect(50, 50, 50, 50.4)]
        let beyond = [rect(50, 0, 150.6, 100), rect(-0.6, 0, 50, 100), rect(50, -0.6, 50, 50), rect(50, 50, 50, 50.6)]
        for probe in within {
            XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [1], in: base + [probe]), [0, 1, 2], "\(probe)")
        }
        for probe in beyond {
            XCTAssertEqual(ZoneHitTester.combinedRange(initial: [0], current: [1], in: base + [probe]), [0, 1], "\(probe)")
        }
    }
}
