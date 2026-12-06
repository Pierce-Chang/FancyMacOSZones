import CoreGraphics
import XCTest
@testable import ZonesCore

final class NavigationTests: XCTestCase {
    /// Three columns on a 1920 x 1080 screen without spacing.
    private let columns = [rect(0, 0, 640, 1080), rect(640, 0, 640, 1080), rect(1280, 0, 640, 1080)]

    // MARK: - matchingZoneIndex

    func testExactMatch() {
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(640, 0, 640, 1080), zoneFrames: columns), 1)
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(1280, 0, 640, 1080), zoneFrames: columns), 2)
    }

    func testMatchWithinTolerance() {
        // Every edge 5 pt off (e.g. a window with a minimum size or rounding by the app).
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(645, 5, 630, 1070), zoneFrames: columns), 1)
        // Exactly at the default tolerance of 12 pt.
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(12, 0, 628, 1080), zoneFrames: columns), 0)
    }

    func testNoMatchBeyondTolerance() {
        let shifted = rect(660, 0, 640, 1080)
        XCTAssertNil(ZoneNavigator.matchingZoneIndex(windowFrame: shifted, zoneFrames: columns))
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: shifted, zoneFrames: columns, tolerance: 25), 1)
        // Same origin but half the height: the bottom edge is 540 pt off.
        XCTAssertNil(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0, 0, 640, 540), zoneFrames: columns))
    }

    func testBestMatchWins() {
        let zones = [rect(0, 0, 100, 100), rect(2, 2, 100, 100)]
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(1.5, 1.5, 100, 100), zoneFrames: zones), 1)
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0.5, 0.5, 100, 100), zoneFrames: zones), 0)
        // Identical zones: the first one.
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0, 0, 100, 100), zoneFrames: [zones[0], zones[0]]), 0)
    }

    func testMatchWithoutZonesOrWithInvalidZones() {
        XCTAssertNil(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0, 0, 100, 100), zoneFrames: []))
        XCTAssertEqual(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0, 0, 100, 100), zoneFrames: [.null, rect(0, 0, 100, 100)]), 1)
        XCTAssertNil(ZoneNavigator.matchingZoneIndex(windowFrame: rect(0, 0, 100, 100), zoneFrames: columns, tolerance: .nan))
    }

    // MARK: - nearestZoneIndex

    func testNearestZone() {
        XCTAssertEqual(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 100, y: 100), zoneFrames: columns), 0)
        XCTAssertEqual(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 1000, y: 540), zoneFrames: columns), 1)
        XCTAssertEqual(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 5000, y: -300), zoneFrames: columns), 2)
        XCTAssertNil(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 100, y: 100), zoneFrames: []))
    }

    func testNearestZoneUsesCenters() {
        // A huge zone that contains the point loses against a small zone whose center is closer.
        let zones = [rect(0, 0, 1000, 1000), rect(80, 80, 40, 40)]
        XCTAssertEqual(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 120, y: 120), zoneFrames: zones), 1)
        // Equal distance: the first zone.
        XCTAssertEqual(ZoneNavigator.nearestZoneIndex(to: CGPoint(x: 640, y: 540), zoneFrames: columns), 0)
    }

    // MARK: - adjacentIndex

    func testAdjacentIndexWrapsAround() {
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 0, count: 3, forward: true), 1)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 1, count: 3, forward: true), 2)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 2, count: 3, forward: true), 0)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 2, count: 3, forward: false), 1)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 0, count: 3, forward: false), 2)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 0, count: 1, forward: true), 0)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 0, count: 1, forward: false), 0)
    }

    func testAdjacentIndexWithoutCurrentZone() {
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: nil, count: 3, forward: true), 0)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: nil, count: 3, forward: false), 2)
    }

    func testAdjacentIndexWithoutZones() {
        XCTAssertNil(ZoneNavigator.adjacentIndex(from: nil, count: 0, forward: true))
        XCTAssertNil(ZoneNavigator.adjacentIndex(from: 2, count: 0, forward: false))
        XCTAssertNil(ZoneNavigator.adjacentIndex(from: 0, count: -1, forward: true))
    }

    func testAdjacentIndexTreatsOutOfRangeCurrentLikeNil() {
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 5, count: 3, forward: true), 0)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: 5, count: 3, forward: false), 2)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: -1, count: 3, forward: true), 0)
        XCTAssertEqual(ZoneNavigator.adjacentIndex(from: -1, count: 3, forward: false), 2)
    }
}
