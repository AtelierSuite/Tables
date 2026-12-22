import Foundation
import TablesEngine

/// What a screen reader says for a cell and for the selection.
enum CellSpeech {
    private static let emptyFormat = String(localized: "Grid.Cell.Accessibility.Empty")
    private static let valueFormat = String(localized: "Grid.Cell.Accessibility.Value")
    private static let formulaFormat = String(localized: "Grid.Cell.Accessibility.Formula")
    private static let rangeFormat = String(localized: "Grid.Selection.Accessibility.Range")

    /// "B4, 2180.5": the reference, then what the cell shows.
    static func description(of cell: Cell, at address: CellAddress) -> String {
        let text = CellFormatter.displayText(for: cell)
        return text.isEmpty ? String(format: emptyFormat, address.a1) : String(format: valueFormat, address.a1, text)
    }

    /// "Formula =A1+B1", for a cell that works its value out.
    static func formulaHint(for cell: Cell) -> String? {
        cell.formula.map { String(format: formulaFormat, "=" + $0) }
    }

    /// The active cell, its formula, and the range around it when more than one cell is selected.
    static func selection(_ selection: CellRange, anchor: CellAddress, in sheet: Worksheet) -> String {
        let cell = sheet.displayedCell(at: anchor)
        var spoken = description(of: cell, at: anchor)
        if !sheet.hidesFormula(at: anchor), let hint = formulaHint(for: sheet[anchor]) { spoken += ", " + hint }
        let box = selection.normalized
        if box.start != box.end, sheet.mergedRange(containing: anchor)?.normalized != box {
            spoken = String(format: rangeFormat, box.a1, spoken)
        }
        return spoken
    }
}
