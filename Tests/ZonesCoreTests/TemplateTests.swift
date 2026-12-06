import CoreGraphics
import XCTest
@testable import ZonesCore

final class TemplateTests: XCTestCase {
    // MARK: - Invariants for every kind and count

    func testEveryKindAndCountProducesValidZones() {
        for kind in TemplateKind.allCases {
            for count in kind.countRange {
                let zones = kind.zones(count: count)
                let label = "\(kind) \(count)"
                XCTAssertEqual(zones.count, count, label)
                for (index, zone) in zones.enumerated() {
                    XCTAssertGreaterThan(zone.size.width, 0, "\(label) [\(index)]")
                    XCTAssertGreaterThan(zone.size.height, 0, "\(label) [\(index)]")
                    XCTAssertGreaterThanOrEqual(zone.minX, 0, "\(label) [\(index)]")
                    XCTAssertGreaterThanOrEqual(zone.minY, 0, "\(label) [\(index)]")
                    XCTAssertLessThanOrEqual(zone.maxX, 1, "\(label) [\(index)]")
                    XCTAssertLessThanOrEqual(zone.maxY, 1, "\(label) [\(index)]")
                }
            }
        }
    }

    func testNonFocusTemplatesTileTheUnitSquare() {
        for kind in TemplateKind.allCases where kind != .focus {
            for count in kind.countRange {
                let zones = kind.zones(count: count)
                let label = "\(kind) \(count)"
                var area: CGFloat = 0
                for (index, zone) in zones.enumerated() {
                    area += zone.width * zone.height
                    for other in zones[(index + 1)...] {
                        let overlap = zone.intersection(other)
                        let overlapArea = overlap.isNull ? 0 : overlap.width * overlap.height
                        XCTAssertLessThan(overlapArea, 1e-9, "\(label) overlap at [\(index)]")
                    }
                }
                XCTAssertEqual(area, 1, accuracy: 1e-9, label)
            }
        }
    }

    func testTemplateZonesSurviveClamping() {
        // Templates are valid normalized zones, so sanitizing must not touch them (lossless storage).
        for kind in TemplateKind.allCases {
            for count in kind.countRange {
                let zones = kind.zones(count: count)
                XCTAssertEqual(zones.map { ZoneGeometry.clampNormalized($0) }, zones, "\(kind) \(count)")
            }
        }
    }

    func testDefaultCountsAreInRange() {
        for kind in TemplateKind.allCases {
            XCTAssertTrue(kind.countRange.contains(kind.defaultCount), "\(kind)")
        }
    }

    // MARK: - Count clamping

    func testCountIsClampedIntoRange() {
        for kind in TemplateKind.allCases {
            let range = kind.countRange
            XCTAssertEqual(kind.zones(count: range.lowerBound - 1), kind.zones(count: range.lowerBound), "\(kind)")
            XCTAssertEqual(kind.zones(count: -50), kind.zones(count: range.lowerBound), "\(kind)")
            XCTAssertEqual(kind.zones(count: Int.min), kind.zones(count: range.lowerBound), "\(kind)")
            XCTAssertEqual(kind.zones(count: range.upperBound + 1), kind.zones(count: range.upperBound), "\(kind)")
            XCTAssertEqual(kind.zones(count: Int.max), kind.zones(count: range.upperBound), "\(kind)")
        }
        XCTAssertEqual(TemplateKind.grid.zones(count: 1).count, 2)
        XCTAssertEqual(TemplateKind.columns.zones(count: 0).count, 1)
        XCTAssertEqual(TemplateKind.priorityGrid.zones(count: 40).count, 11)
        XCTAssertEqual(TemplateKind.focus.zones(count: 1).count, 2)
    }

    func testClampedCount() {
        XCTAssertEqual(TemplateKind.columns.clampedCount(0), 1)
        XCTAssertEqual(TemplateKind.columns.clampedCount(5), 5)
        XCTAssertEqual(TemplateKind.columns.clampedCount(99), 8)
        XCTAssertEqual(TemplateKind.grid.clampedCount(1), 2)
        XCTAssertEqual(TemplateKind.grid.clampedCount(17), 16)
        XCTAssertEqual(TemplateKind.priorityGrid.clampedCount(12), 11)
        XCTAssertEqual(TemplateKind.focus.clampedCount(9), 8)
    }

    // MARK: - Columns and rows

    func testColumns3() {
        assertRects(TemplateKind.columns.zones(count: 3), [
            rect(0, 0, 1.0 / 3, 1),
            rect(1.0 / 3, 0, 1.0 / 3, 1),
            rect(2.0 / 3, 0, 1.0 / 3, 1),
        ], accuracy: 1e-12)
    }

    func testColumnsLastEdgeIsExactlyOne() {
        for count in TemplateKind.columns.countRange {
            XCTAssertEqual(TemplateKind.columns.zones(count: count).last?.maxX, 1, "\(count)")
            XCTAssertEqual(TemplateKind.rows.zones(count: count).last?.maxY, 1, "\(count)")
        }
    }

    func testColumnsShareBitIdenticalEdges() {
        for count in TemplateKind.columns.countRange {
            let zones = TemplateKind.columns.zones(count: count)
            for index in 1..<zones.count {
                XCTAssertEqual(zones[index - 1].maxX, zones[index].minX, "\(count) [\(index)]")
            }
        }
    }

    func testRows2() {
        assertRects(TemplateKind.rows.zones(count: 2), [
            rect(0, 0, 1, 0.5),
            rect(0, 0.5, 1, 0.5),
        ], accuracy: 0)
    }

    func testSingleColumnAndRowCoverEverything() {
        XCTAssertEqual(TemplateKind.columns.zones(count: 1), [rect(0, 0, 1, 1)])
        XCTAssertEqual(TemplateKind.rows.zones(count: 1), [rect(0, 0, 1, 1)])
    }

    // MARK: - Grid

    func testGridDimensions() {
        let expected: [Int: (Int, Int)] = [
            1: (1, 1), 2: (1, 2), 3: (1, 3), 4: (2, 2), 5: (2, 3), 6: (2, 3), 7: (2, 4), 8: (2, 4),
            9: (3, 3), 10: (3, 4), 11: (3, 4), 12: (3, 4), 13: (3, 5), 14: (3, 5), 15: (3, 5), 16: (4, 4),
        ]
        for (count, dimensions) in expected {
            let actual = TemplateGeometry.gridDimensions(count)
            XCTAssertEqual(actual.rows, dimensions.0, "rows for \(count)")
            XCTAssertEqual(actual.columns, dimensions.1, "columns for \(count)")
        }
    }

    func testGrid4IsTwoByTwo() {
        assertRects(TemplateKind.grid.zones(count: 4), [
            rect(0, 0, 0.5, 0.5),
            rect(0.5, 0, 0.5, 0.5),
            rect(0, 0.5, 0.5, 0.5),
            rect(0.5, 0.5, 0.5, 0.5),
        ], accuracy: 0)
    }

    func testGrid5HasTallLeftZonePlusTwoByTwo() {
        assertRects(TemplateKind.grid.zones(count: 5), [
            rect(0, 0, 1.0 / 3, 1),
            rect(1.0 / 3, 0, 1.0 / 3, 0.5),
            rect(2.0 / 3, 0, 1.0 / 3, 0.5),
            rect(1.0 / 3, 0.5, 1.0 / 3, 0.5),
            rect(2.0 / 3, 0.5, 1.0 / 3, 0.5),
        ], accuracy: 1e-12)
    }

    func testGrid6IsTwoByThree() {
        let zones = TemplateKind.grid.zones(count: 6)
        XCTAssertEqual(zones.count, 6)
        for zone in zones {
            XCTAssertEqual(zone.width, 1.0 / 3, accuracy: 1e-12)
            XCTAssertEqual(zone.height, 0.5, accuracy: 1e-12)
        }
    }

    func testGrid9IsThreeByThree() {
        let zones = TemplateKind.grid.zones(count: 9)
        XCTAssertEqual(zones.count, 9)
        for (index, zone) in zones.enumerated() {
            assertRect(zone, rect(CGFloat(index % 3) / 3, CGFloat(index / 3) / 3, 1.0 / 3, 1.0 / 3), accuracy: 1e-12, "[\(index)]")
        }
    }

    func testGrid10MergesTheWholeFirstColumn() {
        let third = 1.0 / 3.0
        assertRects(TemplateKind.grid.zones(count: 10), [
            rect(0, 0, 0.25, 1),
            rect(0.25, 0, 0.25, third),
            rect(0.5, 0, 0.25, third),
            rect(0.75, 0, 0.25, third),
            rect(0.25, third, 0.25, third),
            rect(0.5, third, 0.25, third),
            rect(0.75, third, 0.25, third),
            rect(0.25, 2 * third, 0.25, third),
            rect(0.5, 2 * third, 0.25, third),
            rect(0.75, 2 * third, 0.25, third),
        ], accuracy: 1e-12)
    }

    func testGrid14MergesTopTwoCellsOfFirstColumn() {
        let zones = TemplateKind.grid.zones(count: 14)
        XCTAssertEqual(zones.count, 14)
        assertRect(zones[0], rect(0, 0, 0.2, 2.0 / 3), accuracy: 1e-12)
        let firstColumn = zones.filter { $0.minX == 0 }
        XCTAssertEqual(firstColumn.count, 2)
        assertRect(firstColumn[1], rect(0, 2.0 / 3, 0.2, 1.0 / 3), accuracy: 1e-12)
    }

    func testGridIsInReadingOrder() {
        for count in TemplateKind.grid.countRange {
            let zones = TemplateKind.grid.zones(count: count)
            let sorted = zones.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
            XCTAssertEqual(zones, sorted, "\(count)")
        }
    }

    // MARK: - Priority grid

    func testPriorityGrid2() {
        assertRects(TemplateKind.priorityGrid.zones(count: 2), [
            rect(0, 0, 0.6667, 1),
            rect(0.6667, 0, 0.3333, 1),
        ], accuracy: 1e-12)
    }

    func testPriorityGrid3() {
        assertRects(TemplateKind.priorityGrid.zones(count: 3), [
            rect(0, 0, 0.25, 1),
            rect(0.25, 0, 0.5, 1),
            rect(0.75, 0, 0.25, 1),
        ], accuracy: 0)
    }

    func testPriorityGrid4() {
        assertRects(TemplateKind.priorityGrid.zones(count: 4), [
            rect(0, 0, 0.25, 1),
            rect(0.25, 0, 0.5, 1),
            rect(0.75, 0, 0.25, 0.5),
            rect(0.75, 0.5, 0.25, 0.5),
        ], accuracy: 0)
    }

    func testPriorityGrid5And6() {
        assertRects(TemplateKind.priorityGrid.zones(count: 5), [
            rect(0, 0, 0.25, 0.5),
            rect(0.25, 0, 0.5, 1),
            rect(0.75, 0, 0.25, 0.5),
            rect(0, 0.5, 0.25, 0.5),
            rect(0.75, 0.5, 0.25, 0.5),
        ], accuracy: 0)
        assertRects(TemplateKind.priorityGrid.zones(count: 6), [
            rect(0, 0, 0.25, 0.6667),
            rect(0.25, 0, 0.5, 1),
            rect(0.75, 0, 0.25, 0.3333),
            rect(0.75, 0.3333, 0.25, 0.3334),
            rect(0, 0.6667, 0.25, 0.3333),
            rect(0.75, 0.6667, 0.25, 0.3333),
        ], accuracy: 1e-12)
    }

    func testPriorityGrid8() {
        assertRects(TemplateKind.priorityGrid.zones(count: 8), [
            rect(0, 0, 0.25, 0.3333),
            rect(0.25, 0, 0.25, 1),
            rect(0.5, 0, 0.25, 1),
            rect(0.75, 0, 0.25, 0.3333),
            rect(0, 0.3333, 0.25, 0.3334),
            rect(0.75, 0.3333, 0.25, 0.3334),
            rect(0, 0.6667, 0.25, 0.3333),
            rect(0.75, 0.6667, 0.25, 0.3333),
        ], accuracy: 1e-12)
    }

    func testPriorityGrid11() {
        assertRects(TemplateKind.priorityGrid.zones(count: 11), [
            rect(0, 0, 0.25, 0.3333),
            rect(0.25, 0, 0.25, 0.6667),
            rect(0.5, 0, 0.25, 0.3333),
            rect(0.75, 0, 0.25, 0.3333),
            rect(0, 0.3333, 0.25, 0.3334),
            rect(0.5, 0.3333, 0.25, 0.3334),
            rect(0.75, 0.3333, 0.25, 0.3334),
            rect(0, 0.6667, 0.25, 0.3333),
            rect(0.25, 0.6667, 0.25, 0.3333),
            rect(0.5, 0.6667, 0.25, 0.3333),
            rect(0.75, 0.6667, 0.25, 0.3333),
        ], accuracy: 1e-12)
    }

    func testPriorityGrid1IsFullScreen() {
        XCTAssertEqual(TemplateKind.priorityGrid.zones(count: 1), [rect(0, 0, 1, 1)])
    }

    func testPriorityGridTableIsConsistent() {
        XCTAssertEqual(TemplateGeometry.priorityGridTable.count, 11)
        for (offset, spec) in TemplateGeometry.priorityGridTable.enumerated() {
            let count = offset + 1
            XCTAssertEqual(spec.rows.reduce(0, +), 10000, "rows of \(count)")
            XCTAssertEqual(spec.columns.reduce(0, +), 10000, "columns of \(count)")
            XCTAssertEqual(Set(spec.cells.joined()), Set(0..<count), "cells of \(count)")
            XCTAssertNotNil(TemplateGeometry.zones(from: spec, count: count), "\(count)")
        }
    }

    func testPriorityGridFallsBackToGridBeyondTable() {
        XCTAssertEqual(TemplateGeometry.priorityGrid(12), TemplateGeometry.grid(12))
        XCTAssertEqual(TemplateGeometry.priorityGrid(16), TemplateGeometry.grid(16))
        XCTAssertEqual(TemplateGeometry.priorityGrid(0), [])
    }

    func testInconsistentPriorityGridSpecIsRejected() {
        let missingZone = TemplateGeometry.PriorityGridSpec(rows: [10000], columns: [5000, 5000], cells: [[0, 0]])
        XCTAssertNil(TemplateGeometry.zones(from: missingZone, count: 2))
        let outOfRange = TemplateGeometry.PriorityGridSpec(rows: [10000], columns: [5000, 5000], cells: [[0, 2]])
        XCTAssertNil(TemplateGeometry.zones(from: outOfRange, count: 2))
        let ragged = TemplateGeometry.PriorityGridSpec(rows: [5000, 5000], columns: [5000, 5000], cells: [[0, 1], [0]])
        XCTAssertNil(TemplateGeometry.zones(from: ragged, count: 2))
    }

    // MARK: - Focus

    func testFocus3() {
        assertRects(TemplateKind.focus.zones(count: 3), [
            rect(0, 0, 0.6, 0.6),
            rect(0.2, 0.2, 0.6, 0.6),
            rect(0.4, 0.4, 0.6, 0.6),
        ], accuracy: 1e-12)
    }

    func testFocusCascadesToBottomRightCorner() {
        for count in TemplateKind.focus.countRange {
            let zones = TemplateKind.focus.zones(count: count)
            XCTAssertEqual(zones.first, rect(0, 0, 0.6, 0.6), "\(count)")
            XCTAssertEqual(zones.last?.maxX, 1, "\(count)")
            XCTAssertEqual(zones.last?.maxY, 1, "\(count)")
            let step = 0.4 / CGFloat(count - 1)
            for (index, zone) in zones.enumerated() {
                XCTAssertEqual(zone.minX, CGFloat(index) * step, accuracy: 1e-12, "\(count) [\(index)]")
                XCTAssertEqual(zone.minY, zone.minX, "\(count) [\(index)]")
                XCTAssertEqual(zone.width, 0.6, "\(count) [\(index)]")
                XCTAssertEqual(zone.height, 0.6, "\(count) [\(index)]")
            }
        }
    }

    // MARK: - Metadata

    func testDisplayNamesAndSymbols() {
        XCTAssertEqual(TemplateKind.columns.displayName, "Spalten")
        XCTAssertEqual(TemplateKind.rows.displayName, "Zeilen")
        XCTAssertEqual(TemplateKind.grid.displayName, "Raster")
        XCTAssertEqual(TemplateKind.priorityGrid.displayName, "Prioritätsraster")
        XCTAssertEqual(TemplateKind.focus.displayName, "Fokus")
        for kind in TemplateKind.allCases {
            XCTAssertFalse(kind.symbolName.isEmpty)
        }
    }
}
