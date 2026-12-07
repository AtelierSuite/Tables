import Foundation
import TablesEngine

/// The selection changes the keyboard asks for beyond a step in a direction.
extension EditorState {
    /// Shift-Space: the whole of the rows the selection is in.
    func selectRowsOfSelection(in sheet: Worksheet) {
        selectEntireRows(selection.normalized.rowRange, in: sheet)
    }

    /// Control-Space: the whole of the columns the selection is in.
    func selectColumnsOfSelection(in sheet: Worksheet) {
        selectEntireColumns(selection.normalized.columnRange, in: sheet)
    }

    /// Home and End: the start of the row, or the last cell in it that holds
    /// something; with `wholeSheet`, the first cell or the last one used.
    func jumpToEnd(ofRow isEnd: Bool, wholeSheet: Bool, extending: Bool, in sheet: Worksheet) {
        let origin = extending ? selection.end : selectedAddress
        var target = origin
        if isEnd {
            let stored = sheet.storedAddresses(in: wholeSheet
                ? CellRange(start: CellAddress(row: 0, column: 0),
                            end: CellAddress(row: max(0, sheet.rowCount - 1), column: max(0, sheet.columnCount - 1)))
                : CellRange(start: CellAddress(row: origin.row, column: 0),
                            end: CellAddress(row: origin.row, column: max(0, sheet.columnCount - 1))))
                .filter { !sheet[$0].isBlank }
            if wholeSheet { target.row = stored.map(\.row).max() ?? 0 }
            target.column = stored.map(\.column).max() ?? 0
        } else {
            target.column = 0
            if wholeSheet { target.row = 0 }
        }
        select(target, extending: extending, in: sheet)
        scrollTarget = target
    }

    /// Page Up and Page Down: a screenful of rows.
    func page(by direction: Int, extending: Bool, in sheet: Worksheet) {
        let origin = extending ? selection.end : selectedAddress
        let top = metrics.y(ofRow: origin.row)
        let visible = metrics.rows(in: top...(top + max(Double(viewportSize.height), 200)), overscan: 0).count
        let row = min(max(0, origin.row + direction * max(1, visible - 2)), max(0, sheet.rowCount - 1))
        let target = CellAddress(row: row, column: origin.column)
        select(target, extending: extending, in: sheet)
        scrollTarget = target
    }

    /// A step of the View menu's zoom, kept with the sheet.
    func stepZoom(by factor: Double?, in workbook: inout Workbook) {
        let wanted = factor.map { zoom * $0 } ?? 1
        zoom = min(max(wanted, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        keepZoom(in: &workbook)
        refreshMetrics(in: workbook)
    }
}
