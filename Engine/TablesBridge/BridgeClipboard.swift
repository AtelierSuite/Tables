import Foundation
import TablesEngine

/// The copied cells as a small workbook, so another window can paste them whole:
/// formulas and formatting included, where the text on the clipboard has only what shows.
extension WebSession {
    private static let cellLimit = 200_000

    func clipboardPackage() -> Data? {
        guard let clipboard, let origin = clipboardOrigin, let columns = clipboard.first?.count, columns > 0,
              clipboard.count * columns <= Self.cellLimit else { return nil }
        // The sheet's name says where the cells came from and how many there are.
        var sheet = Worksheet(name: "R\(origin.row)C\(origin.column)R\(clipboard.count)C\(columns)")
        sheet.rowCount = max(sheet.rowCount, origin.row + clipboard.count)
        sheet.columnCount = max(sheet.columnCount, origin.column + columns)
        let blank = Cell()
        for (rowOffset, row) in clipboard.enumerated() {
            for (columnOffset, original) in row.enumerated() {
                var cell = original
                cell.isSpilled = false
                cell.arrayExtent = nil
                guard cell != blank else { continue }
                sheet[CellAddress(row: origin.row + rowOffset, column: origin.column + columnOffset)] = cell
            }
        }
        return try? XLSXWriter.data(from: Workbook(sheets: [sheet]))
    }

    /// Pastes cells another window copied. False when `package` isn't such a copy.
    func paste(package: Data, options: PasteOptions = PasteOptions()) -> Bool {
        guard let copied = try? XLSXReader.workbook(from: package), let sheet = copied.sheets.first else { return false }
        let numbers = sheet.name.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0, numbers[2] * numbers[3] <= Self.cellLimit else { return false }
        let origin = CellAddress(row: numbers[0], column: numbers[1])
        let cells = (0..<numbers[2]).map { rowOffset in
            (0..<numbers[3]).map { columnOffset -> Cell in
                let address = CellAddress(row: origin.row + rowOffset, column: origin.column + columnOffset)
                return sheet.contains(address) ? sheet[address] : Cell()
            }
        }
        paste(cells: cells, from: origin, options: options)
        return true
    }

    func paste(text: String?, html: String?, package: Data?, options: PasteOptions) {
        let isOwn = clipboard?.isEmpty == false && (text == nil || text == clipboardText)
        if !isOwn, let package, paste(package: package, options: options) { return }
        paste(text: text, html: html, options: options)
    }
}
