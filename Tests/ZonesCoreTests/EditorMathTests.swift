import CoreGraphics
import XCTest
@testable import ZonesCore

/// Editor geometry in flipped view coordinates (origin top-left, y down).
final class EditorMathTests: XCTestCase {
    /// x 100...300, y 100 (top) ... 200 (bottom).
    private let zoneView = rect(100, 100, 200, 100)
    private let boundsView = rect(0, 0, 1000, 800)
    private let minSize: CGFloat = 40

    // MARK: - Handles

    func testHandleRectsAreCenteredOnCornersAndEdgeMidpoints() {
        let handles = EditorMath.handleRects(for: zoneView, handleSize: 10)
        XCTAssertEqual(handles.map(\.handle), ResizeHandle.allCases)
        let expectedCenters: [ResizeHandle: CGPoint] = [
            .topLeft: CGPoint(x: 100, y: 100), .top: CGPoint(x: 200, y: 100), .topRight: CGPoint(x: 300, y: 100),
            .right: CGPoint(x: 300, y: 150), .bottomRight: CGPoint(x: 300, y: 200), .bottom: CGPoint(x: 200, y: 200),
            .bottomLeft: CGPoint(x: 100, y: 200), .left: CGPoint(x: 100, y: 150),
        ]
        for (handle, handleRect) in handles {
            XCTAssertEqual(handleRect.size, CGSize(width: 10, height: 10), "\(handle)")
            XCTAssertEqual(CGPoint(x: handleRect.midX, y: handleRect.midY), expectedCenters[handle], "\(handle)")
            XCTAssertEqual(EditorMath.anchor(of: handle, in: zoneView), expectedCenters[handle], "\(handle)")
        }
    }

    func testHandleMovesFlagsAreConsistent() {
        for handle in ResizeHandle.allCases {
            XCTAssertFalse(handle.movesMinX && handle.movesMaxX, "\(handle)")
            XCTAssertFalse(handle.movesMinY && handle.movesMaxY, "\(handle)")
            XCTAssertTrue(handle.movesMinX || handle.movesMaxX || handle.movesMinY || handle.movesMaxY, "\(handle)")
        }
    }

    func testHandleAtCorners() {
        func handle(_ x: CGFloat, _ y: CGFloat) -> ResizeHandle? {
            EditorMath.handle(at: CGPoint(x: x, y: y), for: zoneView, handleSize: 10)
        }
        XCTAssertEqual(handle(100, 100), .topLeft)
        XCTAssertEqual(handle(105, 92), .topLeft)
        XCTAssertEqual(handle(90, 110), .topLeft)
        XCTAssertEqual(handle(300, 100), .topRight)
        XCTAssertEqual(handle(309, 91), .topRight)
        XCTAssertEqual(handle(300, 200), .bottomRight)
        XCTAssertEqual(handle(100, 200), .bottomLeft)
        XCTAssertEqual(handle(91, 209), .bottomLeft)
    }

    func testHandleAtEdges() {
        func handle(_ x: CGFloat, _ y: CGFloat) -> ResizeHandle? {
            EditorMath.handle(at: CGPoint(x: x, y: y), for: zoneView, handleSize: 10)
        }
        XCTAssertEqual(handle(200, 100), .top)
        XCTAssertEqual(handle(200, 104), .top)
        XCTAssertEqual(handle(200, 95), .top)
        XCTAssertEqual(handle(303, 150), .right)
        XCTAssertEqual(handle(200, 198), .bottom)
        XCTAssertEqual(handle(97, 150), .left)
        XCTAssertEqual(handle(120, 105), .top)
    }

    func testCornersWinOverEdges() {
        // Within 2 pt of the top edge line but also within the corner square.
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 108, y: 102), for: zoneView, handleSize: 10), .topLeft)
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 298, y: 160), for: zoneView, handleSize: 10), .right)
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 298, y: 191), for: zoneView, handleSize: 10), .bottomRight)
    }

    func testNoHandleAwayFromEdges() {
        func handle(_ x: CGFloat, _ y: CGFloat) -> ResizeHandle? {
            EditorMath.handle(at: CGPoint(x: x, y: y), for: zoneView, handleSize: 10)
        }
        XCTAssertNil(handle(200, 150))
        XCTAssertNil(handle(200, 106))
        XCTAssertNil(handle(500, 500))
        // On the top edge line but beyond the corner squares.
        XCTAssertNil(handle(315, 100))
        XCTAssertNil(handle(85, 100))
        // Next to the right edge line but outside the band.
        XCTAssertNil(handle(306, 150))
    }

    func testHandleOnTinyRectPicksClosestCorner() {
        let tiny = rect(0, 0, 8, 8)
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 1, y: 1), for: tiny, handleSize: 10), .topLeft)
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 7, y: 7), for: tiny, handleSize: 10), .bottomRight)
        XCTAssertEqual(EditorMath.handle(at: CGPoint(x: 7, y: 1), for: tiny, handleSize: 10), .topRight)
    }

    func testHandleWithInvalidInput() {
        XCTAssertNil(EditorMath.handle(at: CGPoint(x: CGFloat.nan, y: 100), for: zoneView, handleSize: 10))
        XCTAssertNil(EditorMath.handle(at: CGPoint(x: 100, y: 100), for: .null, handleSize: 10))
        XCTAssertNil(EditorMath.handle(at: CGPoint(x: 100, y: 100), for: zoneView, handleSize: -1))
    }

    // MARK: - Resize

    func testResizeEachHandle() {
        func resize(_ handle: ResizeHandle, _ x: CGFloat, _ y: CGFloat) -> CGRect {
            EditorMath.resize(zoneView, handle: handle, to: CGPoint(x: x, y: y), bounds: boundsView, minSize: minSize)
        }
        XCTAssertEqual(resize(.topLeft, 50, 60), rect(50, 60, 250, 140))
        XCTAssertEqual(resize(.top, 150, 50), rect(100, 50, 200, 150))
        XCTAssertEqual(resize(.topRight, 400, 80), rect(100, 80, 300, 120))
        XCTAssertEqual(resize(.right, 350, 999), rect(100, 100, 250, 100))
        XCTAssertEqual(resize(.bottomRight, 500, 300), rect(100, 100, 400, 200))
        XCTAssertEqual(resize(.bottom, 0, 250), rect(100, 100, 200, 150))
        XCTAssertEqual(resize(.bottomLeft, 20, 260), rect(20, 100, 280, 160))
        XCTAssertEqual(resize(.left, 80, 0), rect(80, 100, 220, 100))
    }

    func testResizeRespectsMinimumSize() {
        func resize(_ handle: ResizeHandle, _ x: CGFloat, _ y: CGFloat) -> CGRect {
            EditorMath.resize(zoneView, handle: handle, to: CGPoint(x: x, y: y), bounds: boundsView, minSize: minSize)
        }
        XCTAssertEqual(resize(.right, 110, 150), rect(100, 100, 40, 100))
        XCTAssertEqual(resize(.left, 290, 150), rect(260, 100, 40, 100))
        XCTAssertEqual(resize(.top, 0, 190), rect(100, 160, 200, 40))
        XCTAssertEqual(resize(.bottom, 0, 0), rect(100, 100, 200, 40))
        // Dragging past the opposite edge never flips the rect.
        XCTAssertEqual(resize(.left, 900, 150), rect(260, 100, 40, 100))
        XCTAssertEqual(resize(.bottomRight, 0, 0), rect(100, 100, 40, 40))
    }

    func testResizeClampsToBounds() {
        XCTAssertEqual(EditorMath.resize(zoneView, handle: .topLeft, to: CGPoint(x: -50, y: -50), bounds: boundsView, minSize: minSize), rect(0, 0, 300, 200))
        XCTAssertEqual(EditorMath.resize(zoneView, handle: .bottomRight, to: CGPoint(x: 2000, y: 2000), bounds: boundsView, minSize: minSize), rect(100, 100, 900, 700))
    }

    func testResizeBoundsWinOverMinimumSize() {
        let small = rect(0, 0, 30, 30)
        XCTAssertEqual(EditorMath.resize(small, handle: .left, to: CGPoint(x: -10, y: 10), bounds: boundsView, minSize: minSize), rect(0, 0, 30, 30))
    }

    func testResizeIgnoresInvalidPoints() {
        XCTAssertEqual(EditorMath.resize(zoneView, handle: .right, to: CGPoint(x: CGFloat.nan, y: 0), bounds: boundsView, minSize: minSize), zoneView)
        // Null bounds: no clamping, the minimum size still holds.
        XCTAssertEqual(EditorMath.resize(zoneView, handle: .left, to: CGPoint(x: -50, y: 0), bounds: .null, minSize: minSize), rect(-50, 100, 350, 100))
    }

    // MARK: - Move

    func testMoveTranslatesAndKeepsSize() {
        XCTAssertEqual(EditorMath.move(zoneView, by: CGSize(width: 50, height: -20), within: boundsView), rect(150, 80, 200, 100))
    }

    func testMoveClampsInsideBounds() {
        XCTAssertEqual(EditorMath.move(zoneView, by: CGSize(width: -500, height: 0), within: boundsView), rect(0, 100, 200, 100))
        XCTAssertEqual(EditorMath.move(zoneView, by: CGSize(width: 900, height: 900), within: boundsView), rect(800, 700, 200, 100))
        XCTAssertEqual(EditorMath.move(zoneView, by: CGSize(width: 0, height: -150), within: boundsView), rect(100, 0, 200, 100))
    }

    func testMoveRectLargerThanBounds() {
        XCTAssertEqual(EditorMath.move(rect(0, 0, 1200, 100), by: CGSize(width: 50, height: 10), within: boundsView), rect(0, 10, 1200, 100))
    }

    func testMoveIgnoresInvalidDelta() {
        XCTAssertEqual(EditorMath.move(zoneView, by: CGSize(width: CGFloat.nan, height: 10), within: boundsView), rect(100, 110, 200, 100))
    }

    // MARK: - Group offset (duplicating)

    private let unitSquare = rect(0, 0, 1, 1)
    private let duplicateOffset = CGSize(width: 0.02, height: 0.02)

    private func assertOffset(_ actual: CGSize, _ width: CGFloat, _ height: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.width, width, accuracy: 1e-12, "width \(actual)", file: file, line: line)
        XCTAssertEqual(actual.height, height, accuracy: 1e-12, "height \(actual)", file: file, line: line)
    }

    func testGroupOffsetUsesThePreferredDirectionWhenThereIsRoom() {
        assertOffset(EditorMath.groupOffset(rect(0.1, 0.1, 0.5, 0.5), preferred: duplicateOffset, within: unitSquare), 0.02, 0.02)
        // Only part of the offset fits: as much as fits.
        assertOffset(EditorMath.groupOffset(rect(0.1, 0.1, 0.89, 0.5), preferred: duplicateOffset, within: unitSquare), 0.01, 0.02)
    }

    func testGroupOffsetFallsBackPerAxis() {
        // Two zones side by side up to the right edge: one shared displacement, left and down.
        let group = ZoneGeometry.union([rect(0.6, 0.1, 0.4, 0.3), rect(0.2, 0.1, 0.4, 0.3)])
        let offset = EditorMath.groupOffset(group, preferred: duplicateOffset, within: unitSquare)
        assertOffset(offset, -0.02, 0.02)
        // The copies keep their arrangement (still side by side, no overlap among each other).
        let copies = [rect(0.6, 0.1, 0.4, 0.3), rect(0.2, 0.1, 0.4, 0.3)].map { $0.offsetBy(dx: offset.width, dy: offset.height) }
        assertRects(copies, [rect(0.58, 0.12, 0.4, 0.3), rect(0.18, 0.12, 0.4, 0.3)], accuracy: 1e-12)
        XCTAssertEqual(copies[0].minX, copies[1].maxX, accuracy: 1e-12)
        // Bottom right corner: up and left.
        assertOffset(EditorMath.groupOffset(rect(0.5, 0.5, 0.5, 0.5), preferred: duplicateOffset, within: unitSquare), -0.02, -0.02)
    }

    func testGroupOffsetIsZeroOnAnAxisTheGroupSpans() {
        // Full width: no horizontal room either way, vertical offset still possible.
        assertOffset(EditorMath.groupOffset(rect(0, 0.2, 1, 0.5), preferred: duplicateOffset, within: unitSquare), 0, 0.02)
        // The whole work area: the group cannot move at all.
        assertOffset(EditorMath.groupOffset(unitSquare, preferred: duplicateOffset, within: unitSquare), 0, 0)
    }

    func testGroupOffsetWithInvalidInput() {
        assertOffset(EditorMath.groupOffset(.null, preferred: duplicateOffset, within: unitSquare), 0, 0)
        assertOffset(EditorMath.groupOffset(rect(0.1, 0.1, 0.2, 0.2), preferred: CGSize(width: CGFloat.nan, height: 0.02), within: unitSquare), 0, 0)
        assertOffset(EditorMath.groupOffset(rect(CGFloat.infinity, 0.1, 0.2, 0.2), preferred: duplicateOffset, within: unitSquare), 0, 0)
    }

    // MARK: - Rubber band

    func testRectFromTwoPoints() {
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 70), within: boundsView), rect(10, 20, 100, 50))
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: 110, y: 70), to: CGPoint(x: 10, y: 20), within: boundsView), rect(10, 20, 100, 50))
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: 110, y: 20), to: CGPoint(x: 10, y: 70), within: boundsView), rect(10, 20, 100, 50))
    }

    func testRectIsIntersectedWithBounds() {
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: -50, y: -50), to: CGPoint(x: 100, y: 100), within: boundsView), rect(0, 0, 100, 100))
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: 900, y: 700), to: CGPoint(x: 1200, y: 900), within: boundsView), rect(900, 700, 100, 100))
    }

    func testRectOutsideBoundsIsEmptyButNotNull() {
        let outside = EditorMath.rect(from: CGPoint(x: 1100, y: 100), to: CGPoint(x: 1200, y: 200), within: boundsView)
        XCTAssertFalse(outside.isNull)
        XCTAssertEqual(outside, rect(1000, 100, 0, 100))
        XCTAssertEqual(EditorMath.rect(from: CGPoint(x: CGFloat.nan, y: 0), to: .zero, within: boundsView), .zero)
    }

    // MARK: - Split

    func testSplitVertically() {
        let pieces = EditorMath.split(zoneView, vertically: true, at: 150, minSize: minSize)
        XCTAssertEqual(pieces?.0, rect(100, 100, 50, 100))
        XCTAssertEqual(pieces?.1, rect(150, 100, 150, 100))
    }

    func testSplitHorizontally() {
        let pieces = EditorMath.split(zoneView, vertically: false, at: 150, minSize: minSize)
        XCTAssertEqual(pieces?.0, rect(100, 100, 200, 50))
        XCTAssertEqual(pieces?.1, rect(100, 150, 200, 50))
    }

    func testSplitRejectsTooSmallPieces() {
        XCTAssertNil(EditorMath.split(zoneView, vertically: true, at: 130, minSize: minSize))
        XCTAssertNil(EditorMath.split(zoneView, vertically: true, at: 270, minSize: minSize))
        XCTAssertNil(EditorMath.split(zoneView, vertically: false, at: 120, minSize: minSize))
        XCTAssertNil(EditorMath.split(zoneView, vertically: false, at: 180, minSize: minSize))
        // Exactly the minimum on both sides is fine.
        XCTAssertNotNil(EditorMath.split(rect(0, 0, 80, 80), vertically: true, at: 40, minSize: minSize))
    }

    func testSplitRejectsCutsOnOrOutsideEdges() {
        XCTAssertNil(EditorMath.split(zoneView, vertically: true, at: 50, minSize: 0))
        XCTAssertNil(EditorMath.split(zoneView, vertically: true, at: 100, minSize: 0))
        XCTAssertNil(EditorMath.split(zoneView, vertically: false, at: 200, minSize: 0))
        XCTAssertNil(EditorMath.split(zoneView, vertically: true, at: .nan, minSize: 0))
    }

    // MARK: - Snapping

    private let candidatesX: [CGFloat] = [0, 100, 300, 400, 1000]
    private let candidatesY: [CGFloat] = [0, 100, 150, 200, 800]

    func testSnapCandidatesAreDeduplicatedAndSorted() {
        let others = [rect(300, 100, 100, 50), rect(100, 100, 200, 100), rect(0, 0, 1000, 800), .null]
        let candidates = EditorMath.snapCandidates(bounds: boundsView, others: others)
        XCTAssertEqual(candidates.xs, candidatesX)
        XCTAssertEqual(candidates.ys, candidatesY)
        let boundsOnly = EditorMath.snapCandidates(bounds: boundsView, others: [])
        XCTAssertEqual(boundsOnly.xs, [0, 1000])
        XCTAssertEqual(boundsOnly.ys, [0, 800])
    }

    func testSnapMovedAlignsMinEdge() {
        let result = EditorMath.snapMoved(rect(105, 300, 50, 50), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(result, SnapResult(rect: rect(100, 300, 50, 50), guidesX: [100], guidesY: []))
    }

    func testSnapMovedAlignsMaxEdge() {
        let result = EditorMath.snapMoved(rect(245, 500, 50, 50), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(result, SnapResult(rect: rect(250, 500, 50, 50), guidesX: [300], guidesY: []))
    }

    func testSnapMovedPrefersTheSmallestDelta() {
        // minX is 4 pt from 100, maxX 3 pt from 300.
        let result = EditorMath.snapMoved(rect(104, 500, 193, 50), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(result, SnapResult(rect: rect(107, 500, 193, 50), guidesX: [300], guidesY: []))
    }

    func testSnapMovedReportsEveryAlignedLine() {
        let result = EditorMath.snapMoved(rect(102, 500, 200, 50), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(result, SnapResult(rect: rect(100, 500, 200, 50), guidesX: [100, 300], guidesY: []))
    }

    func testSnapMovedOnBothAxes() {
        let result = EditorMath.snapMoved(rect(397, 95, 50, 30), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(result, SnapResult(rect: rect(400, 100, 50, 30), guidesX: [400], guidesY: [100]))
    }

    func testSnapMovedThreshold() {
        let atThreshold = EditorMath.snapMoved(rect(108, 500, 10, 10), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(atThreshold.rect, rect(100, 500, 10, 10))
        let beyond = EditorMath.snapMoved(rect(108.5, 500, 10, 10), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(beyond, SnapResult(rect: rect(108.5, 500, 10, 10)))
        let none = EditorMath.snapMoved(rect(500, 500, 50, 50), candidatesX: [], candidatesY: [], threshold: 8)
        XCTAssertEqual(none, SnapResult(rect: rect(500, 500, 50, 50)))
        let negativeThreshold = EditorMath.snapMoved(rect(101, 500, 50, 50), candidatesX: candidatesX, candidatesY: candidatesY, threshold: -1)
        XCTAssertEqual(negativeThreshold, SnapResult(rect: rect(101, 500, 50, 50)))
    }

    func testSnapMovedNeverPushesPastTheBounds() {
        // With the bounds among the candidates, aligning the far edge with the bounds is always the closer snap.
        let candidates = EditorMath.snapCandidates(bounds: boundsView, others: [rect(100, 100, 795, 100), rect(300, 395, 200, 100)])
        let snapped = EditorMath.snapMoved(rect(890, 300, 107, 50), candidatesX: candidates.xs, candidatesY: candidates.ys, threshold: 8)
        XCTAssertEqual(snapped.rect, rect(893, 300, 107, 50))
        XCTAssertEqual(snapped.guidesX, [1000])
        for step in 0...400 {
            let offset = CGFloat(step) * 2.5
            for size: CGFloat in [40, 103, 397, 790] {
                let moved = EditorMath.move(rect(offset, offset, size, size), by: .zero, within: boundsView)
                let result = EditorMath.snapMoved(moved, candidatesX: candidates.xs, candidatesY: candidates.ys, threshold: EditorMath.snapThreshold)
                XCTAssertTrue(boundsView.contains(result.rect), "\(moved) -> \(result.rect)")
                XCTAssertEqual(result.rect.size, moved.size)
            }
        }
    }

    func testSnapResizedMovesOnlyHandleEdges() {
        let right = EditorMath.snapResized(rect(103, 100, 192, 100), handle: .right, candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8, minSize: minSize)
        // minX (103) stays although 100 is within the threshold.
        XCTAssertEqual(right, SnapResult(rect: rect(103, 100, 197, 100), guidesX: [300], guidesY: []))

        let left = EditorMath.snapResized(rect(103, 100, 197, 100), handle: .left, candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8, minSize: minSize)
        XCTAssertEqual(left, SnapResult(rect: rect(100, 100, 200, 100), guidesX: [100], guidesY: []))

        let corner = EditorMath.snapResized(rect(100, 100, 196, 97), handle: .bottomRight, candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8, minSize: minSize)
        XCTAssertEqual(corner, SnapResult(rect: rect(100, 100, 200, 100), guidesX: [300], guidesY: [200]))

        let top = EditorMath.snapResized(rect(500, 104, 100, 300), handle: .top, candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8, minSize: minSize)
        XCTAssertEqual(top, SnapResult(rect: rect(500, 100, 100, 304), guidesX: [], guidesY: [100]))

        let topLeft = EditorMath.snapResized(rect(397, 146, 103, 100), handle: .topLeft, candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8, minSize: minSize)
        XCTAssertEqual(topLeft, SnapResult(rect: rect(400, 150, 100, 96), guidesX: [400], guidesY: [150]))
    }

    func testSnapResizedSkipsSnapsViolatingMinimumSize() {
        // maxX 141: 136 is closer but would leave 36 pt, so 148 (48 pt) is used.
        let skipped = EditorMath.snapResized(rect(100, 100, 41, 100), handle: .right, candidatesX: [136, 148], candidatesY: [], threshold: 8, minSize: minSize)
        XCTAssertEqual(skipped, SnapResult(rect: rect(100, 100, 48, 100), guidesX: [148], guidesY: []))
        // Only a violating candidate: no snap at all.
        let none = EditorMath.snapResized(rect(100, 100, 41, 100), handle: .right, candidatesX: [136], candidatesY: [], threshold: 8, minSize: minSize)
        XCTAssertEqual(none, SnapResult(rect: rect(100, 100, 41, 100)))
        let left = EditorMath.snapResized(rect(100, 100, 42, 100), handle: .left, candidatesX: [104], candidatesY: [], threshold: 8, minSize: minSize)
        XCTAssertEqual(left, SnapResult(rect: rect(100, 100, 42, 100)))
        // Exactly the minimum size is allowed.
        let exact = EditorMath.snapResized(rect(100, 100, 45, 100), handle: .right, candidatesX: [140], candidatesY: [], threshold: 8, minSize: minSize)
        XCTAssertEqual(exact, SnapResult(rect: rect(100, 100, 40, 100), guidesX: [140], guidesY: []))
    }

    func testSnapPoint() {
        let snapped = EditorMath.snapPoint(CGPoint(x: 103, y: 196), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(snapped.point, CGPoint(x: 100, y: 200))
        XCTAssertEqual(snapped.guidesX, [100])
        XCTAssertEqual(snapped.guidesY, [200])

        let free = EditorMath.snapPoint(CGPoint(x: 550, y: 500), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(free.point, CGPoint(x: 550, y: 500))
        XCTAssertEqual(free.guidesX, [])
        XCTAssertEqual(free.guidesY, [])

        let onlyX = EditorMath.snapPoint(CGPoint(x: 995, y: 500), candidatesX: candidatesX, candidatesY: candidatesY, threshold: 8)
        XCTAssertEqual(onlyX.point, CGPoint(x: 1000, y: 500))
        XCTAssertEqual(onlyX.guidesX, [1000])
        XCTAssertEqual(onlyX.guidesY, [])

        // Equidistant candidates: the first one wins.
        let tie = EditorMath.snapPoint(CGPoint(x: 104, y: 0), candidatesX: [100, 108], candidatesY: [], threshold: 8)
        XCTAssertEqual(tie.point.x, 100)
    }

    func testConstants() {
        XCTAssertEqual(EditorMath.minimumZoneSize, 40)
        XCTAssertEqual(EditorMath.snapThreshold, 8)
        XCTAssertEqual(EditorMath.handleSize, 10)
    }
}
