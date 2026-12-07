import Foundation
import Testing
@testable import TablesEngine

/// Edits over whole rows and columns of the largest sheet there can be,
/// which must go only as far as the sheet is filled.
@Suite("Edits over whole rows and columns")
struct LargeRangeEditTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }

    private func sheet(_ entries: [String: String]) -> Worksheet {
        var sheet = Worksheet(name: "Sheet1")
        sheet.rowCount = Worksheet.maximumRowCount
        sheet.columnCount = Worksheet.maximumColumnCount
        for (reference, input) in entries {
            sheet[address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        return sheet
    }

    private func columns(_ first: Int, _ last: Int) -> CellRange {
        CellRange(
            start: CellAddress(row: 0, column: first),
            end: CellAddress(row: Worksheet.maximumRowCount - 1, column: last))
    }

    private var wholeSheet: CellRange { columns(0, Worksheet.maximumColumnCount - 1) }

    private func texts(_ references: [String], in sheet: Worksheet) -> [String] {
        references.map { CellFormatter.displayText(for: sheet[address($0)]) }
    }

    @Test("A range counts its cells without overflowing")
    func cellCount() {
        #expect(wholeSheet.cellCount >= Worksheet.maximumRowCount)
        #expect(columns(0, 1).cellCount == Worksheet.maximumRowCount * 2)
    }

    @Test("A range is cut back to the cells, notes and links it holds")
    func trimming() {
        var filled = sheet(["B2": "1", "C5": "2"])
        #expect(filled.trimmedToContent(wholeSheet) == CellRange(start: address("A1"), end: address("C5")))
        filled.comments[address("D9")] = CellComment(kind: .note, entries: [.init(author: "A", text: "note")])
        #expect(filled.trimmedToContent(wholeSheet) == CellRange(start: address("A1"), end: address("D9")))
        #expect(filled.trimmedToContent(columns(6, 7)) == CellRange(address("G1")))
        #expect(filled.trimmedToContent(CellRange(start: address("B2"), end: address("B4"))) == CellRange(address("B2")))
    }

    @Test("Brushing formatting over whole columns styles the columns, not a cell for each row")
    func paintsColumns() {
        var bold = CellStyle.default
        bold.isBold = true
        var filled = sheet(["A3": "x", "B3": "y", "C3": "z"])
        filled.paintFormats([[bold, .default]], over: columns(0, 1))
        #expect(filled.cells.count == 3)
        #expect(filled.columnStyles[0]?.isBold == true)
        #expect(filled[address("A3")].style.isBold)
        #expect(filled[address("A900000")].style.isBold)
        #expect(!filled[address("B3")].style.isBold)
        #expect(!filled[address("C3")].style.isBold)
    }

    @Test("Brushing formatting over the whole sheet replaces what its rows had")
    func paintsSheet() {
        var bold = CellStyle.default
        bold.isBold = true
        var italic = CellStyle.default
        italic.isItalic = true
        var filled = sheet(["A3": "x"])
        filled.rowStyles[4] = italic
        filled.paintFormats([[bold]], over: wholeSheet)
        #expect(filled.cells.count == 1)
        #expect(filled.rowStyles.isEmpty)
        #expect(filled[address("ZZ5")].style == bold)
        #expect(filled[address("A3")].style.isBold)
    }

    @Test("Brushing formatting over whole rows styles the rows")
    func paintsRows() {
        var bold = CellStyle.default
        bold.isBold = true
        var filled = sheet(["A2": "x"])
        let rows = CellRange(
            start: address("A2"), end: CellAddress(row: 10, column: Worksheet.maximumColumnCount - 1))
        filled.paintFormats([[bold], [.default]], over: rows)
        #expect(filled.cells.count == 1)
        #expect(filled.rowStyles[1]?.isBold == true)
        #expect(filled[address("A2")].style.isBold)
        #expect(filled[address("XFD2")].style.isBold)
        #expect(!filled[address("XFD3")].style.isBold)
        #expect(filled[address("XFD10")].style.isBold)
        #expect(!filled[address("XFD12")].style.isBold)
    }

    @Test("A pattern too irregular for rows or columns is brushed as far as the sheet is filled")
    func paintsFilledPart() {
        var bold = CellStyle.default
        bold.isBold = true
        var filled = sheet(["A1": "a", "A2": "b", "A3": "c"])
        filled.paintFormats([[bold], [.default]], over: columns(0, 0))
        #expect(filled.cells.count == 3)
        #expect(filled[address("A1")].style.isBold)
        #expect(!filled[address("A2")].style.isBold)
        #expect(filled[address("A3")].style.isBold)
    }

    @Test("Sorting whole columns sorts the rows that are filled")
    func sorts() throws {
        var filled = sheet(["A1": "Name", "A2": "c", "A3": "a", "A4": "b", "B2": "3", "B3": "1", "B4": "2"])
        try filled.sortRows(in: columns(0, 1), by: [SortKey(column: 0)], hasHeader: true)
        #expect(texts(["A2", "A3", "A4", "B2", "B3", "B4"], in: filled) == ["a", "b", "c", "1", "2", "3"])
        #expect(filled.cells.count == 7)
    }

    @Test("Removing duplicates from whole columns counts only filled rows")
    func removesDuplicates() throws {
        var filled = sheet(["A1": "x", "A2": "y", "A3": "x", "A4": "z"])
        let removed = try filled.removeDuplicates(in: columns(0, 0), comparing: [0], hasHeader: false)
        #expect(removed == 1)
        #expect(texts(["A1", "A2", "A3", "A4"], in: filled) == ["x", "y", "z", ""])
    }

    @Test("Splitting a whole column of text visits only its filled cells")
    func splitsText() throws {
        var filled = sheet(["A2": "a,b", "A5": "c,d,e", "A7": "plain"])
        let split = try filled.splitTextToColumns(in: columns(0, 0), by: .comma)
        #expect(split == 2)
        #expect(texts(["A2", "B2", "A5", "B5", "C5", "A7"], in: filled) == ["a", "b", "c", "d", "e", "plain"])
    }

    @Test("Flash Fill over whole columns fills the rows that have something to go by")
    func flashFills() {
        var filled = sheet(["A1": "Ann Lee", "B1": "Ann", "A2": "Bob Ray", "A3": "Cy Poe"])
        let count = filled.flashFill(column: 1, in: columns(0, 1), hasHeader: false)
        #expect(count == 2)
        #expect(texts(["B2", "B3"], in: filled) == ["Bob", "Cy"])
    }

    @Test("Subtotals over whole columns total the rows that are filled")
    func subtotals() throws {
        var book = Workbook(sheets: [sheet(["A1": "City", "B1": "Amount", "A2": "Osaka", "B2": "1", "A3": "Tokyo", "B3": "2"])])
        let added = try book.addSubtotals(
            in: columns(0, 1), on: book.sheets[0].id, atEachChangeIn: 0, function: .sum, columns: [1],
            label: { "\($0) Total" }, grandTotalLabel: "Grand Total")
        #expect(added == 0)
        book.sheets[0].rowCount = 1_000
        let fitted = try book.addSubtotals(
            in: columns(0, 1), on: book.sheets[0].id, atEachChangeIn: 0, function: .sum, columns: [1],
            label: { "\($0) Total" }, grandTotalLabel: "Grand Total")
        #expect(fitted == 3)
        #expect(texts(["A3", "A5", "A6"], in: book.sheets[0]) == ["Osaka Total", "Tokyo Total", "Grand Total"])
    }

    @Test("Consolidating whole columns reads the rows that are filled")
    func consolidates() {
        var book = Workbook(sheets: [sheet(["A1": "Osaka", "B1": "1", "A2": "Tokyo", "B2": "2", "A3": "Osaka", "B3": "5"])])
        let done = book.consolidate(
            [DefinedNameTarget(sheetID: book.sheets[0].id, range: columns(0, 1))],
            function: .sum, into: address("E1"), on: book.sheets[0].id, usesTopRow: false, usesLeftColumn: true)
        #expect(done)
        #expect(texts(["E1", "F1", "E2", "F2", "E3"], in: book.sheets[0]) == ["Osaka", "6", "Tokyo", "2", ""])
    }
}
