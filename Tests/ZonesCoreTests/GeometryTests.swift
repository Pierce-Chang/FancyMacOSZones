import CoreGraphics
import XCTest
@testable import ZonesCore

final class GeometryTests: XCTestCase {
    /// 1920 x 1080 primary screen with a 25 pt menu bar (Cocoa coordinates).
    let primaryVisibleCocoa = rect(0, 25, 1920, 1055)
    /// Portrait secondary screen left of and below the primary screen (Cocoa coordinates).
    let secondaryVisibleCocoa = rect(-1080, -500, 1080, 1895)

    // MARK: - Coordinate conversion

    func testFlipRect() {
        let rectCocoa = rect(100, 200, 300, 400)
        let rectAX = CoordinateConverter.flip(rectCocoa, primaryScreenHeight: 1080)
        XCTAssertEqual(rectAX, rect(100, 480, 300, 400))
        XCTAssertEqual(CoordinateConverter.flip(rectAX, primaryScreenHeight: 1080), rectCocoa)
    }

    func testFlipMapsPrimaryScreenOntoItself() {
        let screenCocoa = rect(0, 0, 1920, 1080)
        XCTAssertEqual(CoordinateConverter.flip(screenCocoa, primaryScreenHeight: 1080), screenCocoa)
        // The menu bar strip at the top in Cocoa is at y = 0 in AX.
        XCTAssertEqual(CoordinateConverter.flip(rect(0, 1055, 1920, 25), primaryScreenHeight: 1080), rect(0, 0, 1920, 25))
    }

    func testFlipRoundTrips() {
        let rects = [
            rect(-1080, -500, 1080, 1920),
            rect(1920, 1080, 2560, 1440),
            rect(0.5, -0.25, 10.75, 3.5),
            rect(-3000, 2000, 1, 1),
            CGRect.zero,
        ]
        for primaryHeight: CGFloat in [1080, 982, 1117.5, 0] {
            for original in rects {
                let once = CoordinateConverter.flip(original, primaryScreenHeight: primaryHeight)
                XCTAssertEqual(CoordinateConverter.flip(once, primaryScreenHeight: primaryHeight), original, "\(original) h \(primaryHeight)")
                XCTAssertEqual(once.size, original.size)
                XCTAssertEqual(once.minX, original.minX)
            }
            for point in [CGPoint(x: 10, y: 20), CGPoint(x: -1080, y: -500), CGPoint(x: 2560.5, y: 1439.25)] {
                let once = CoordinateConverter.flip(point, primaryScreenHeight: primaryHeight)
                XCTAssertEqual(once.x, point.x)
                XCTAssertEqual(once.y, primaryHeight - point.y)
                XCTAssertEqual(CoordinateConverter.flip(once, primaryScreenHeight: primaryHeight), point)
            }
        }
    }

    func testFlipStandardizesNegativeSizes() {
        // Spans y 60...100 in Cocoa, so y 900...940 in AX for a 1000 pt high primary screen.
        let negative = CGRect(x: 30, y: 100, width: -20, height: -40)
        XCTAssertEqual(CoordinateConverter.flip(negative, primaryScreenHeight: 1000), rect(10, 900, 20, 40))
    }

    func testFlipKeepsNullAndInfiniteRects() {
        XCTAssertTrue(CoordinateConverter.flip(.null, primaryScreenHeight: 1080).isNull)
        XCTAssertTrue(CoordinateConverter.flip(.infinite, primaryScreenHeight: 1080).isInfinite)
    }

    // MARK: - Zone frames on the primary screen

    func testTwoColumnsOnPrimaryScreen() {
        let zones = TemplateKind.columns.zones(count: 2)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 0), [
            rect(0, 25, 960, 1055),
            rect(960, 25, 960, 1055),
        ])
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 8), [
            rect(8, 33, 948, 1039),
            rect(964, 33, 948, 1039),
        ])
    }

    func testThreeColumnsOnPrimaryScreen() {
        let zones = TemplateKind.columns.zones(count: 3)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 0), [
            rect(0, 25, 640, 1055),
            rect(640, 25, 640, 1055),
            rect(1280, 25, 640, 1055),
        ])
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 8), [
            rect(8, 33, 629, 1039),
            rect(645, 33, 630, 1039),
            rect(1283, 33, 629, 1039),
        ])
    }

    func testRowsMapTopToBottomInCocoa() {
        // Normalized y grows downwards, Cocoa y upwards: zone 0 (top) gets the larger Cocoa y.
        let frames = ZoneGeometry.frames(forNormalized: TemplateKind.rows.zones(count: 2), in: rect(0, 0, 1000, 800), spacing: 0)
        XCTAssertEqual(frames, [rect(0, 400, 1000, 400), rect(0, 0, 1000, 400)])
    }

    // MARK: - Zone frames on a secondary screen with negative coordinates

    func testTwoColumnsOnSecondaryScreen() {
        let zones = TemplateKind.columns.zones(count: 2)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: secondaryVisibleCocoa, spacing: 0), [
            rect(-1080, -500, 540, 1895),
            rect(-540, -500, 540, 1895),
        ])
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: secondaryVisibleCocoa, spacing: 8), [
            rect(-1072, -492, 528, 1879),
            rect(-536, -492, 528, 1879),
        ])
    }

    func testThreeColumnsOnSecondaryScreen() {
        let zones = TemplateKind.columns.zones(count: 3)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: secondaryVisibleCocoa, spacing: 0), [
            rect(-1080, -500, 360, 1895),
            rect(-720, -500, 360, 1895),
            rect(-360, -500, 360, 1895),
        ])
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: secondaryVisibleCocoa, spacing: 8), [
            rect(-1072, -492, 349, 1879),
            rect(-715, -492, 350, 1879),
            rect(-357, -492, 349, 1879),
        ])
    }

    // MARK: - Spacing invariants

    func testSpacingInvariantsForAllTemplates() {
        let screens = [primaryVisibleCocoa, secondaryVisibleCocoa, rect(1920, -337, 2560, 1415), rect(-2560, 1080, 1512, 945)]
        for visible in screens {
            for spacing: CGFloat in [0, 1, 5, 8, 13, 40] {
                for kind in TemplateKind.allCases where kind != .focus {
                    for count in kind.countRange {
                        assertSpacingInvariants(kind.zones(count: count), visible: visible, spacing: spacing, label: "\(kind) \(count) \(visible) s\(spacing)")
                    }
                }
            }
        }
    }

    private func assertSpacingInvariants(_ zones: [CGRect], visible: CGRect, spacing: CGFloat, label: String) {
        let frames = ZoneGeometry.frames(forNormalized: zones, in: visible, spacing: spacing)
        let epsilon: CGFloat = 1e-12
        for (index, frame) in frames.enumerated() {
            for edge in [frame.minX, frame.maxX, frame.minY, frame.maxY] {
                XCTAssertTrue(isWholeNumber(edge), "\(label) [\(index)] edge \(edge)")
            }
            let zone = zones[index]
            if abs(zone.minX) < epsilon { XCTAssertEqual(frame.minX - visible.minX, spacing, "\(label) [\(index)] left") }
            if abs(zone.maxX - 1) < epsilon { XCTAssertEqual(visible.maxX - frame.maxX, spacing, "\(label) [\(index)] right") }
            if abs(zone.minY) < epsilon { XCTAssertEqual(visible.maxY - frame.maxY, spacing, "\(label) [\(index)] top") }
            if abs(zone.maxY - 1) < epsilon { XCTAssertEqual(frame.minY - visible.minY, spacing, "\(label) [\(index)] bottom") }
        }
        for first in zones.indices {
            for second in zones.indices where first != second {
                let a = zones[first]
                let b = zones[second]
                // b directly right of a.
                if abs(a.maxX - b.minX) < epsilon && max(a.minY, b.minY) < min(a.maxY, b.maxY) - epsilon {
                    XCTAssertEqual(frames[second].minX - frames[first].maxX, spacing, "\(label) gap x \(first)-\(second)")
                }
                // b directly below a (normalized), so below in Cocoa too.
                if abs(a.maxY - b.minY) < epsilon && max(a.minX, b.minX) < min(a.maxX, b.maxX) - epsilon {
                    XCTAssertEqual(frames[first].minY - frames[second].maxY, spacing, "\(label) gap y \(first)-\(second)")
                }
            }
        }
    }

    // MARK: - Rounding

    func testRoundingIsConsistentAcrossZero() {
        // The shared boundary sits at x = 0, so the inner edges land on -0.5 and 0.5. Rounding ties upwards
        // keeps the gap at exactly 1 pt (rounding half away from zero would make it 2 pt).
        let frames = ZoneGeometry.frames(forNormalized: TemplateKind.columns.zones(count: 2), in: rect(-100, 0, 200, 100), spacing: 1)
        XCTAssertEqual(frames, [rect(-99, 1, 99, 98), rect(1, 1, 98, 98)])
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 1)
    }

    func testFractionalWorkAreaIsRoundedToWholePoints() {
        let frame = ZoneGeometry.frame(forNormalized: rect(0, 0, 1, 1), in: rect(0.25, 0.75, 100.5, 50.25), spacing: 0)
        XCTAssertEqual(frame, rect(0, 1, 101, 50))
    }

    func testRoundToWholePoint() {
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(637.333), 637)
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(1274.667), 1275)
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(0.5), 1)
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(-0.5), 0)
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(-722.667), -723)
        XCTAssertEqual(ZoneGeometry.roundToWholePoint(-2.5), -2)
    }

    // MARK: - Degenerate input

    func testTinyZoneFallsBackToOnePointRectAtItsCenter() {
        let visible = rect(0, 0, 1000, 1000)
        let zone = rect(0.5, 0.5, 0.001, 0.001)
        let frame = ZoneGeometry.frame(forNormalized: zone, in: visible, spacing: 8)
        XCTAssertEqual(frame.size, CGSize(width: 1, height: 1))
        // Raw rect: x 500...500.992, y 499.008...500 (work area inset by 4 pt, size 992 pt).
        XCTAssertEqual(frame.midX, 500.496, accuracy: 1e-9)
        XCTAssertEqual(frame.midY, 499.504, accuracy: 1e-9)
    }

    func testZoneExactlyOnePointWideIsNotDegenerate() {
        // 0.001 of a 1000 pt work area without spacing: exactly 1 pt.
        let frame = ZoneGeometry.frame(forNormalized: rect(0.5, 0, 0.001, 1), in: rect(0, 0, 1000, 1000), spacing: 0)
        XCTAssertEqual(frame, rect(500, 0, 1, 1000))
    }

    func testSpacingLargerThanWorkAreaGivesOnePointRectInside() {
        let visible = rect(0, 0, 100, 100)
        for zone in TemplateKind.columns.zones(count: 2) + [rect(0, 0, 1, 1)] {
            let frame = ZoneGeometry.frame(forNormalized: zone, in: visible, spacing: 500)
            XCTAssertEqual(frame.size, CGSize(width: 1, height: 1))
            XCTAssertTrue(visible.contains(CGPoint(x: frame.midX, y: frame.midY)), "\(frame)")
        }
    }

    func testDegenerateWorkAreas() {
        let empty = ZoneGeometry.frame(forNormalized: rect(0, 0, 1, 1), in: rect(100, 200, 0, 0), spacing: 8)
        XCTAssertEqual(empty, rect(99.5, 199.5, 1, 1))
        let null = ZoneGeometry.frame(forNormalized: rect(0, 0, 1, 1), in: .null, spacing: 8)
        XCTAssertEqual(null.size, CGSize(width: 1, height: 1))
        XCTAssertTrue(ZoneGeometry.isFinite(null))
        let nanZone = ZoneGeometry.frame(forNormalized: CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 1), in: rect(0, 0, 100, 100), spacing: 0)
        XCTAssertEqual(nanZone.size, CGSize(width: 1, height: 1))
        XCTAssertTrue(ZoneGeometry.isFinite(nanZone))
    }

    func testInvalidSpacingCountsAsZero() {
        let zones = TemplateKind.grid.zones(count: 4)
        let reference = ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 0)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: -8), reference)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: .nan), reference)
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: .infinity), reference)
    }

    func testFramesKeepOrderAndCount() {
        XCTAssertEqual(ZoneGeometry.frames(forNormalized: [], in: primaryVisibleCocoa, spacing: 8), [])
        let zones = TemplateKind.priorityGrid.zones(count: 7)
        let frames = ZoneGeometry.frames(forNormalized: zones, in: primaryVisibleCocoa, spacing: 8)
        XCTAssertEqual(frames.count, zones.count)
        for (zone, frame) in zip(zones, frames) {
            XCTAssertEqual(frame, ZoneGeometry.frame(forNormalized: zone, in: primaryVisibleCocoa, spacing: 8))
        }
    }

    // MARK: - Normalize / denormalize

    func testDenormalizeAndNormalize() {
        let size = CGSize(width: 800, height: 600)
        let zone = rect(0.25, 0.5, 0.5, 0.25)
        let view = ZoneGeometry.denormalize(zone, in: size)
        XCTAssertEqual(view, rect(200, 300, 400, 150))
        XCTAssertEqual(ZoneGeometry.normalize(view, in: size), zone)
    }

    func testNormalizeRoundTripsTemplates() {
        let size = CGSize(width: 1512, height: 945)
        for kind in TemplateKind.allCases {
            for zone in kind.zones(count: kind.defaultCount) {
                assertRect(ZoneGeometry.normalize(ZoneGeometry.denormalize(zone, in: size), in: size), zone, accuracy: 1e-12)
            }
        }
    }

    func testNormalizeStandardizes() {
        let view = CGRect(x: 400, y: 300, width: -200, height: -150)
        XCTAssertEqual(ZoneGeometry.normalize(view, in: CGSize(width: 800, height: 600)), rect(0.25, 0.25, 0.25, 0.25))
    }

    func testZeroSizesReturnZero() {
        let zone = rect(0.1, 0.1, 0.5, 0.5)
        XCTAssertEqual(ZoneGeometry.denormalize(zone, in: .zero), .zero)
        XCTAssertEqual(ZoneGeometry.normalize(zone, in: .zero), .zero)
        XCTAssertEqual(ZoneGeometry.normalize(zone, in: CGSize(width: 100, height: 0)), .zero)
        XCTAssertEqual(ZoneGeometry.denormalize(zone, in: CGSize(width: 0, height: 100)), .zero)
        XCTAssertEqual(ZoneGeometry.normalize(zone, in: CGSize(width: -100, height: 100)), .zero)
        XCTAssertEqual(ZoneGeometry.normalize(zone, in: CGSize(width: CGFloat.nan, height: 100)), .zero)
    }

    // MARK: - Union

    func testUnion() {
        XCTAssertTrue(ZoneGeometry.union([]).isNull)
        XCTAssertEqual(ZoneGeometry.union([rect(10, 20, 30, 40)]), rect(10, 20, 30, 40))
        XCTAssertEqual(ZoneGeometry.union([rect(0, 0, 10, 10), rect(20, 5, 5, 30)]), rect(0, 0, 25, 35))
        XCTAssertEqual(ZoneGeometry.union([rect(-1080, -500, 540, 100), .null, rect(100, 100, 10, 10)]), rect(-1080, -500, 1190, 610))
        XCTAssertTrue(ZoneGeometry.union([.null, .null]).isNull)
    }

    // MARK: - Clamping normalized rects

    func testClampKeepsValidRectsUnchanged() {
        let valid = [rect(0.1, 0.2, 0.3, 0.4), rect(0, 0, 1, 1), rect(0.99, 0.99, 0.01, 0.01), rect(2.0 / 3, 0, 1.0 / 3, 1)]
        for zone in valid {
            XCTAssertEqual(ZoneGeometry.clampNormalized(zone), zone)
        }
    }

    func testClampMovesRectsInsideKeepingTheirSize() {
        assertRect(ZoneGeometry.clampNormalized(rect(0.9, 0, 0.3, 1)), rect(0.7, 0, 0.3, 1), accuracy: 1e-12)
        assertRect(ZoneGeometry.clampNormalized(rect(-0.2, -0.1, 0.5, 0.5)), rect(0, 0, 0.5, 0.5), accuracy: 0)
        assertRect(ZoneGeometry.clampNormalized(rect(1.5, 1.5, 0.2, 0.2)), rect(0.8, 0.8, 0.2, 0.2), accuracy: 1e-12)
    }

    func testClampLimitsSize() {
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.5, 0.5, 2, 3)), rect(0, 0, 1, 1))
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.5, 0.5, 0.001, 0.002)), rect(0.5, 0.5, 0.01, 0.01))
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.2, 0.3, 0, 0)), rect(0.2, 0.3, 0.01, 0.01))
        assertRect(ZoneGeometry.clampNormalized(rect(0.98, 0.5, 0.01, 0.01), minSize: 0.05), rect(0.95, 0.5, 0.05, 0.05), accuracy: 1e-12)
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.3, 0.3, 0.1, 0.1), minSize: 5), rect(0, 0, 1, 1))
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.3, 0.3, 0.001, 0.1), minSize: -1), rect(0.3, 0.3, 0.001, 0.1))
    }

    func testClampStandardizesNegativeSizes() {
        let negative = CGRect(x: 0.6, y: 0.6, width: -0.2, height: -0.4)
        assertRect(ZoneGeometry.clampNormalized(negative), rect(0.4, 0.2, 0.2, 0.4), accuracy: 1e-12)
    }

    func testClampNeverProducesNaN() {
        let inputs = [
            CGRect(x: CGFloat.nan, y: 0.2, width: 0.5, height: CGFloat.nan),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 0.5),
            CGRect(x: -CGFloat.infinity, y: CGFloat.infinity, width: 0.3, height: 0.3),
            CGRect.null,
            CGRect.infinite,
        ]
        for input in inputs {
            let clamped = ZoneGeometry.clampNormalized(input)
            XCTAssertTrue(ZoneGeometry.isFinite(clamped), "\(input) -> \(clamped)")
            XCTAssertGreaterThanOrEqual(clamped.minX, 0)
            XCTAssertGreaterThanOrEqual(clamped.minY, 0)
            XCTAssertLessThanOrEqual(clamped.maxX, 1)
            XCTAssertLessThanOrEqual(clamped.maxY, 1)
            XCTAssertGreaterThanOrEqual(clamped.width, 0.01)
            XCTAssertGreaterThanOrEqual(clamped.height, 0.01)
        }
        XCTAssertEqual(ZoneGeometry.clampNormalized(CGRect(x: CGFloat.nan, y: 0.2, width: 0.5, height: CGFloat.nan)), rect(0, 0.2, 0.5, 0.01))
        XCTAssertEqual(ZoneGeometry.clampNormalized(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 0.5)), rect(0, 0, 1, 0.5))
        XCTAssertEqual(ZoneGeometry.clampNormalized(.null), rect(0, 0, 0.01, 0.01))
        XCTAssertEqual(ZoneGeometry.clampNormalized(rect(0.2, 0.2, 0.2, 0.2), minSize: .nan), rect(0.2, 0.2, 0.2, 0.2))
    }
}
