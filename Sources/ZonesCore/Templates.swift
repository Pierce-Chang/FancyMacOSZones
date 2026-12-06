import CoreGraphics
import Foundation

/// Built-in, parametrised layouts (FancyZones templates).
public enum TemplateKind: String, Codable, CaseIterable, Sendable {
    case columns, rows, grid, priorityGrid, focus

    public var displayName: String {
        switch self {
        case .columns: return "Spalten"
        case .rows: return "Zeilen"
        case .grid: return "Raster"
        case .priorityGrid: return "Prioritätsraster"
        case .focus: return "Fokus"
        }
    }

    /// SF Symbol for UI.
    public var symbolName: String {
        switch self {
        case .columns: return "rectangle.split.3x1"
        case .rows: return "rectangle.split.1x2"
        case .grid: return "rectangle.split.2x2"
        case .priorityGrid: return "rectangle.3.offgrid"
        case .focus: return "rectangle.stack"
        }
    }

    public var countRange: ClosedRange<Int> {
        switch self {
        case .columns: return 1...8
        case .rows: return 1...8
        case .grid: return 2...16
        case .priorityGrid: return 1...11
        case .focus: return 2...8
        }
    }

    public var defaultCount: Int {
        switch self {
        case .columns: return 3
        case .rows: return 3
        case .grid: return 4
        case .priorityGrid: return 3
        case .focus: return 3
        }
    }

    /// `count` clamped into `countRange`.
    public func clampedCount(_ count: Int) -> Int {
        min(max(count, countRange.lowerBound), countRange.upperBound)
    }

    /// Normalized zone rects (unit square, origin top-left, y down) in zone-number order.
    /// `count` is clamped into `countRange`.
    public func zones(count: Int) -> [CGRect] {
        let n = clampedCount(count)
        switch self {
        case .columns: return TemplateGeometry.columns(n)
        case .rows: return TemplateGeometry.rows(n)
        case .grid: return TemplateGeometry.grid(n)
        case .priorityGrid: return TemplateGeometry.priorityGrid(n)
        case .focus: return TemplateGeometry.focus(n)
        }
    }
}

/// Template generators. Every function works on normalized coordinates (unit square, origin top-left,
/// y down) and builds rects from exact edge fractions so shared edges are bit-identical between neighbours
/// and the last edge is exactly 1.
enum TemplateGeometry {
    /// Edges `0, 1/n, 2/n, ..., 1` computed as `Double(i) / Double(n)`.
    static func uniformEdges(_ n: Int) -> [CGFloat] {
        guard n >= 1 else { return [0, 1] }
        return (0...n).map { CGFloat(Double($0) / Double(n)) }
    }

    /// Cumulative edges for sizes given in 1/10000 (FancyZones percent units).
    static func cumulativeEdges(_ sizes: [Int]) -> [CGFloat] {
        let total = sizes.reduce(0, +)
        guard total > 0 else { return [0, 1] }
        var edges: [CGFloat] = [0]
        var sum = 0
        for size in sizes {
            sum += size
            edges.append(CGFloat(Double(sum) / Double(total)))
        }
        return edges
    }

    static func rect(minX: CGFloat, minY: CGFloat, maxX: CGFloat, maxY: CGFloat) -> CGRect {
        CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// n equal vertical strips, left to right.
    static func columns(_ n: Int) -> [CGRect] {
        guard n >= 1 else { return [] }
        let xs = uniformEdges(n)
        return (0..<n).map { rect(minX: xs[$0], minY: 0, maxX: xs[$0 + 1], maxY: 1) }
    }

    /// n equal horizontal strips, top to bottom.
    static func rows(_ n: Int) -> [CGRect] {
        guard n >= 1 else { return [] }
        let ys = uniformEdges(n)
        return (0..<n).map { rect(minX: 0, minY: ys[$0], maxX: 1, maxY: ys[$0 + 1]) }
    }

    /// Row and column count of the FancyZones grid for `n` zones (`n >= 1`).
    static func gridDimensions(_ n: Int) -> (rows: Int, columns: Int) {
        guard n >= 1 else { return (1, 1) }
        var rows = 1
        while n / rows >= rows {
            rows += 1
        }
        rows -= 1
        let columns = (n + rows - 1) / rows
        return (rows, columns)
    }

    /// FancyZones grid: `rows x columns` cells where the top `extra + 1` cells of column 0 merge into one
    /// tall zone (`extra = rows * columns - n`). Zones in reading order.
    static func grid(_ n: Int) -> [CGRect] {
        guard n >= 1 else { return [] }
        let (rowCount, columnCount) = gridDimensions(n)
        let extra = rowCount * columnCount - n
        let xs = uniformEdges(columnCount)
        let ys = uniformEdges(rowCount)
        var zones: [CGRect] = []
        zones.reserveCapacity(n)
        for row in 0..<rowCount {
            for column in 0..<columnCount {
                if column == 0 && row <= extra {
                    // Merged cells of column 0: emitted once, at their top-left cell.
                    if row == 0 {
                        zones.append(rect(minX: xs[0], minY: ys[0], maxX: xs[1], maxY: ys[extra + 1]))
                    }
                    continue
                }
                zones.append(rect(minX: xs[column], minY: ys[row], maxX: xs[column + 1], maxY: ys[row + 1]))
            }
        }
        return zones
    }

    /// One entry of the FancyZones priority grid table.
    struct PriorityGridSpec: Sendable {
        /// Row heights in 1/10000.
        let rows: [Int]
        /// Column widths in 1/10000.
        let columns: [Int]
        /// Zone index of every cell, row by row.
        let cells: [[Int]]
    }

    /// FancyZones `predefinedPriorityGridLayouts`, entry `i` is the layout for `i + 1` zones.
    static let priorityGridTable: [PriorityGridSpec] = [
        PriorityGridSpec(rows: [10000], columns: [10000], cells: [[0]]),
        PriorityGridSpec(rows: [10000], columns: [6667, 3333], cells: [[0, 1]]),
        PriorityGridSpec(rows: [10000], columns: [2500, 5000, 2500], cells: [[0, 1, 2]]),
        PriorityGridSpec(rows: [5000, 5000], columns: [2500, 5000, 2500], cells: [[0, 1, 2], [0, 1, 3]]),
        PriorityGridSpec(rows: [5000, 5000], columns: [2500, 5000, 2500], cells: [[0, 1, 2], [3, 1, 4]]),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 5000, 2500],
            cells: [[0, 1, 2], [0, 1, 3], [4, 1, 5]]
        ),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 5000, 2500],
            cells: [[0, 1, 2], [3, 1, 4], [5, 1, 6]]
        ),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 2500, 2500, 2500],
            cells: [[0, 1, 2, 3], [4, 1, 2, 5], [6, 1, 2, 7]]
        ),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 2500, 2500, 2500],
            cells: [[0, 1, 2, 3], [4, 1, 2, 5], [6, 1, 7, 8]]
        ),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 2500, 2500, 2500],
            cells: [[0, 1, 2, 3], [4, 1, 5, 6], [7, 1, 8, 9]]
        ),
        PriorityGridSpec(
            rows: [3333, 3334, 3333], columns: [2500, 2500, 2500, 2500],
            cells: [[0, 1, 2, 3], [4, 1, 5, 6], [7, 8, 9, 10]]
        ),
    ]

    /// Priority grid from the FancyZones table (each zone is the bounding box of its cells, index order).
    /// Counts without a table entry fall back to `grid(n)`.
    static func priorityGrid(_ n: Int) -> [CGRect] {
        guard n >= 1, n <= priorityGridTable.count,
              let zones = zones(from: priorityGridTable[n - 1], count: n)
        else { return grid(n) }
        return zones
    }

    /// Builds the zones of a table entry; nil if the entry is inconsistent.
    static func zones(from spec: PriorityGridSpec, count: Int) -> [CGRect]? {
        let xs = cumulativeEdges(spec.columns)
        let ys = cumulativeEdges(spec.rows)
        guard spec.cells.count == spec.rows.count else { return nil }
        // Cell index ranges per zone: (minRow, maxRow, minColumn, maxColumn).
        var ranges = [(Int, Int, Int, Int)?](repeating: nil, count: count)
        for (row, cells) in spec.cells.enumerated() {
            guard cells.count == spec.columns.count else { return nil }
            for (column, index) in cells.enumerated() {
                guard index >= 0, index < count else { return nil }
                if let (r0, r1, c0, c1) = ranges[index] {
                    ranges[index] = (min(r0, row), max(r1, row), min(c0, column), max(c1, column))
                } else {
                    ranges[index] = (row, row, column, column)
                }
            }
        }
        var zones: [CGRect] = []
        zones.reserveCapacity(count)
        for range in ranges {
            guard let (r0, r1, c0, c1) = range else { return nil }
            zones.append(rect(minX: xs[c0], minY: ys[r0], maxX: xs[c1 + 1], maxY: ys[r1 + 1]))
        }
        return zones
    }

    /// Edge length of every focus zone.
    static let focusZoneSize: CGFloat = 0.6

    /// n cascaded 0.6 x 0.6 zones; zone k has origin `(k * s, k * s)` with `s = 0.4 / (n - 1)`, so the last zone
    /// touches the bottom-right corner exactly.
    static func focus(_ n: Int) -> [CGRect] {
        guard n >= 1 else { return [] }
        let size = focusZoneSize
        let travel = 1 - size
        guard n >= 2 else { return [CGRect(x: 0, y: 0, width: size, height: size)] }
        return (0..<n).map { k in
            // Fraction first, so k == n - 1 yields exactly `travel` and the zone ends exactly at 1.
            let offset = travel * CGFloat(Double(k) / Double(n - 1))
            return CGRect(x: offset, y: offset, width: size, height: size)
        }
    }
}
