import Testing

@testable import Tinycast

extension PaletteSelectionTests {
    struct Grid: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let counts: [Int]
        var columns = 8

        var geometry: EmojiGridGeometry { EmojiGridGeometry(counts: counts, columns: columns) }
        var index: PaletteRowIndex { PaletteRowIndex(sectionCounts: counts) }
        // Fork: lay out the visual rows independently of the production navigation arithmetic.
        var rows: [Range<Int>] {
            var start = 0
            var rows: [Range<Int>] = []
            for count in counts {
                let end = start + count
                while start < end {
                    let next = min(start + columns, end)
                    rows.append(start..<next)
                    start = next
                }
            }
            return rows
        }
    }

    /// `EmojiGrid.sections` skips an empty category, so no shape here carries an empty section.
    static let grids =
        [
            Grid(testDescription: "the emoji grid", counts: [8, 20, 5]),
            Grid(testDescription: "emoji search results", counts: [33]),
            Grid(testDescription: "a single emoji result", counts: [1])
        ]
        + (1...9).flatMap { a in
            (1...9).flatMap { b in
                (1...9).map { c in Grid(testDescription: "[\(a), \(b), \(c)]", counts: [a, b, c]) }
            }
        }

    @Test func verticalMovesCrossSectionsByColumn() {
        let grid = EmojiGridGeometry(counts: [8, 20, 5], columns: 8)
        #expect(grid.down(from: 3) == 8 + 3, "from a section's last row into the same column of the next")
        #expect(grid.up(from: 8 + 3) == 3, "from a section's first row into the same column of the previous")
        #expect(grid.down(from: 8 + 16 + 3) == 28 + 3, "the third section is entered by column")
        #expect(grid.up(from: 28 + 3) == 8 + 16 + 3, "and left again by the same column")
    }

    @Test(arguments: grids)
    func verticalMovesReachTheSameColumnOrTheLastCellOfAShorterRow(_ grid: Grid) {
        let geometry = grid.geometry
        let index = grid.index
        let rows = grid.rows
        #expect(index.count == grid.counts.reduce(0, +))
        for (row, cells) in rows.enumerated() {
            for (column, flat) in cells.enumerated() {
                func destination(_ adjacent: Int) -> Int {
                    guard rows.indices.contains(adjacent) else { return flat }
                    let target = rows[adjacent]
                    return min(target.lowerBound + column, target.upperBound - 1)
                }
                let down = geometry.down(from: flat)
                let up = geometry.up(from: flat)
                #expect(down == destination(row + 1), "down from \(flat)")
                #expect(up == destination(row - 1), "up from \(flat)")
                #expect(index.row(at: down) != nil, "down from \(flat)")
                #expect(index.row(at: up) != nil, "up from \(flat)")
            }
        }
    }

    /// ←/→ are a plain step through the same flat order, clamped at both ends.
    @Test(arguments: grids)
    func aHorizontalMoveStepsOneCell(_ grid: Grid) {
        let index = grid.index
        for flat in 0..<index.count {
            #expect(index.clamped(flat + 1) == min(flat + 1, index.count - 1), "→ from \(flat)")
            #expect(index.clamped(flat - 1) == max(flat - 1, 0), "← from \(flat)")
        }
    }
}
