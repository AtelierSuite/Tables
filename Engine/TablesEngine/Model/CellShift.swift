import Foundation

/// Which way the cells beside inserted or deleted ones move: along their
/// rows, or along their columns.
public enum CellShiftDirection: Hashable, Sendable {
    /// Down to make room, or up to close a gap.
    case vertical
    /// Right to make room, or left to close a gap.
    case horizontal
}

extension Workbook {
    /// Inserts blank cells at `range`, pushing what was there, and everything
    /// past it in the same columns or rows, down or to the right. Formulas
    /// follow the cells they read.
    ///
    /// Gives up — returning false — where the cells pushed along are part of
    /// a table, a filter, a merged region or an array formula that the push
    /// would break, or would fall off the largest sheet there can be.
    @discardableResult
    public mutating func insertCells(
        at range: CellRange, on sheetID: Worksheet.ID, shifting direction: CellShiftDirection
    ) -> Bool {
        shiftCells(range, on: sheetID, direction: direction, isInserting: true)
    }

    /// Deletes the cells of `range` and pulls everything past them in the
    /// same columns or rows up or to the left. A formula that read a deleted
    /// cell reads `#REF!`.
    @discardableResult
    public mutating func deleteCells(
        in range: CellRange, on sheetID: Worksheet.ID, shifting direction: CellShiftDirection
    ) -> Bool {
        shiftCells(range, on: sheetID, direction: direction, isInserting: false)
    }

    private mutating func shiftCells(
        _ range: CellRange, on sheetID: Worksheet.ID, direction: CellShiftDirection, isInserting: Bool
    ) -> Bool {
        guard let index = index(of: sheetID), !sheets[index].isChartSheet else { return false }
        let box = range.normalized
        let isVertical = direction == .vertical
        let sheet = sheets[index]
        guard sheet.contains(box.start), sheet.contains(box.end) else { return false }
        // Along the way the cells move, and across it.
        func along(_ address: CellAddress) -> Int { isVertical ? address.row : address.column }
        func across(_ address: CellAddress) -> Int { isVertical ? address.column : address.row }
        let band = across(box.start)...across(box.end)
        let first = along(box.start)
        let count = along(box.end) - first + 1
        let delta = isInserting ? count : -count
        func isMoved(_ address: CellAddress) -> Bool {
            band.contains(across(address)) && along(address) >= (isInserting ? first : first + count)
        }
        func isAffected(_ address: CellAddress) -> Bool { band.contains(across(address)) && along(address) >= first }
        func shifted(_ address: CellAddress) -> CellAddress {
            isVertical ? CellAddress(row: address.row + delta, column: address.column)
                : CellAddress(row: address.row, column: address.column + delta)
        }
        /// The part of the sheet the shift touches: the band, from the range on.
        let reach = CellRange(
            start: box.start,
            end: isVertical ? CellAddress(row: sheet.rowCount - 1, column: box.end.column)
                : CellAddress(row: box.end.row, column: sheet.columnCount - 1))

        // Things that only move whole.
        guard !sheet.mergedRanges.contains(where: { $0.intersects(reach) && !reach.contains($0) }),
              isInserting || !sheet.mergedRanges.contains(where: { $0.intersects(box) && !box.contains($0) }),
              !sheet.hasArrayFormula(reaching: reach),
              !tables.contains(where: { $0.sheetID == sheetID && $0.range.intersects(reach) }),
              !(sheet.autoFilter.map { $0.range.intersects(reach) } ?? false),
              !sheet.whatIfTables.contains(where: { $0.block.intersects(reach) }) else { return false }
        let stored = sheet.storedAddresses(in: reach)

        // Room for what is pushed past the edge.
        if isInserting {
            let filled = stored.filter { !(sheet.cells[$0]?.isEmptyEntirely ?? true) }
                + sheet.comments.keys.filter(isAffected) + sheet.hyperlinks.keys.filter(isAffected)
                + sheet.mergedRanges.filter { reach.contains($0) }.map(\.normalized.end)
            let last = (filled.map(along).max() ?? first - 1) + count
            if isVertical {
                guard last < Worksheet.maximumRowCount else { return false }
                if last >= sheet.rowCount { sheets[index].addRows(last + 1 - sheet.rowCount) }
            } else {
                guard last < Worksheet.maximumColumnCount else { return false }
                if last >= sheet.columnCount { sheets[index].addColumns(last + 1 - sheet.columnCount) }
            }
        }

        let operation: FormulaReferenceShifter.Operation = isInserting
            ? .insert(index: first, count: count) : .remove(range: first...(first + count - 1))
        let snapshot = self
        sourcesFollow(operation, axis: isVertical ? .row : .column, on: sheetID, before: snapshot, band: band)
        for sheetIndex in sheets.indices {
            let scope = FormulaReferenceShifter.Scope(sheet: sheet.name, host: sheets[sheetIndex].name)
            FormulaReferenceShifter.apply(
                operation, axis: isVertical ? .row : .column, to: &sheets[sheetIndex].cells, scope: scope, band: band)
        }

        func remapped<Value>(_ entries: [CellAddress: Value]) -> [CellAddress: Value] {
            var result: [CellAddress: Value] = [:]
            for (address, value) in entries {
                if isMoved(address) {
                    result[shifted(address)] = value
                } else if isInserting || !box.contains(address) {
                    result[address] = value
                }
            }
            return result
        }
        sheets[index].cells = remapped(sheets[index].cells)
        sheets[index].comments = remapped(sheets[index].comments)
        sheets[index].hyperlinks = remapped(sheets[index].hyperlinks)
        sheets[index].mergedRanges = sheets[index].mergedRanges.compactMap { merged in
            if !isInserting, box.contains(merged) { return nil }
            guard isMoved(merged.start) else { return merged }
            return CellRange(start: shifted(merged.start), end: shifted(merged.end))
        }
        sheets[index].spills = [:]
        for var table in sheets[index].whatIfTables {
            let inputs = [table.rowInput, table.columnInput].compactMap { $0 }
            guard inputs.contains(where: isAffected) else { continue }
            if !isInserting, inputs.contains(where: box.contains) {
                sheets[index].dataTables.removeValue(forKey: table.results.start)
                continue
            }
            table.rowInput = table.rowInput.map { isMoved($0) ? shifted($0) : $0 }
            table.columnInput = table.columnInput.map { isMoved($0) ? shifted($0) : $0 }
            sheets[index].dataTables[table.results.start]?.merge(table.attributes) { _, moved in moved }
        }
        recalculate()
        return true
    }
}
