import Foundation

extension Worksheet {
    /// Removes the rows of `range` that repeat an earlier row in every one
    /// of `columns`, as Excel's Remove Duplicates does: the first of each
    /// stays, and the rows below move up to close the gaps. Text is compared
    /// without regard to case. Returns how many rows went.
    @discardableResult
    public mutating func removeDuplicates(
        in range: CellRange, comparing columns: [Int], hasHeader: Bool
    ) throws(SortFailure) -> Int {
        let box = range.normalized
        let firstRow = box.start.row + (hasHeader ? 1 : 0)
        let columns = columns.filter { box.columnRange.contains($0) }
        guard firstRow < box.end.row, !columns.isEmpty else { return 0 }
        let body = CellRange(start: CellAddress(row: firstRow, column: box.start.column), end: box.end)
        guard !mergedRanges.contains(where: { $0.intersects(body) }) else { throw .mergedCells }
        guard !storedAddresses(in: body).contains(where: { cells[$0]?.arrayExtent != nil }) else { throw .arrayFormula }

        var seen = Set<[CellValue]>()
        var destination: [Int: Int] = [:]
        var next = firstRow
        for row in firstRow...box.end.row {
            let key = columns.map { column -> CellValue in
                let value = self[CellAddress(row: row, column: column)].value
                if case .text(let text) = value { return .text(text.lowercased()) }
                return value
            }
            guard seen.insert(key).inserted else { continue }
            destination[row] = next
            next += 1
        }
        let removed = box.end.row + 1 - next
        guard removed > 0 else { return 0 }
        moveLines(of: body, to: destination, isLeftToRight: false)
        spills = [:]
        dataTables = [:]
        if autoFilter != nil { applyAutoFilter() }
        return removed
    }
}
