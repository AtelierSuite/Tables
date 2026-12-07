import Foundation
import Testing
@testable import TablesEngine

/// Inserting and deleting cells, with their neighbours pushed along.
@Suite("Inserting and deleting cells")
struct CellShiftTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }
    private func range(_ text: String) -> CellRange { CellRange(a1Range: text)! }

    private func workbook(_ entries: [String: String], rows: Int = 6, columns: Int = 5) -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        sheet.rowCount = rows
        sheet.columnCount = columns
        for (reference, input) in entries {
            sheet[address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var workbook = Workbook(sheets: [sheet, Worksheet(name: "Other")])
        workbook.recalculate()
        return workbook
    }

    private func shown(_ reference: String, in workbook: Workbook, sheet: Int = 0) -> String {
        CellFormatter.displayText(for: workbook.sheets[sheet][address(reference)])
    }

    private func formula(_ reference: String, in workbook: Workbook, sheet: Int = 0) -> String? {
        workbook.sheets[sheet][address(reference)].formula
    }

    private static let grid: [String: String] = [
        "A1": "1", "B1": "10", "C1": "=A1+B1",
        "A2": "2", "B2": "20", "C2": "=SUM(A1:A3)",
        "A3": "3", "B3": "30", "C3": "=SUM(A1:B3)",
        "A4": "=A3*2", "B4": "=B2", "C4": "=A2",
    ]

    @Test("Inserting cells pushes the column down and formulas follow")
    func insertShiftingDown() {
        var book = workbook(Self.grid)
        book.sheets[1][address("A1")] = Cell(formula: "Sheet1!A3+Sheet1!B3")
        let id = book.sheets[0].id
        let done1 = book.insertCells(at: range("A2"), on: id, shifting: .vertical)
        #expect(done1)

        #expect((1...5).map { shown("A\($0)", in: book) } == ["1", "", "2", "3", "6"])
        #expect((1...4).map { shown("B\($0)", in: book) } == ["10", "20", "30", "20"])
        // Formulas in the pushed cells, and those reading them, moved with them.
        #expect(formula("A5", in: book) == "A4*2")
        #expect(formula("C4", in: book) == "A3")
        #expect(formula("C1", in: book) == "A1+B1")
        // A range inside the column grows; one reaching outside it stays.
        #expect(formula("C2", in: book) == "SUM(A1:A4)")
        #expect(formula("C3", in: book) == "SUM(A1:B3)")
        #expect(formula("A1", in: book, sheet: 1) == "Sheet1!A4+Sheet1!B3")
        #expect(book.sheets[0].cells[address("A2")] == nil)
    }

    @Test("Inserting cells to the right widens the sheet when it must")
    func insertShiftingRight() {
        var book = workbook(["A1": "a", "B1": "b", "C1": "=A1&B1", "A2": "=B1"], rows: 3, columns: 3)
        let id = book.sheets[0].id
        let done2 = book.insertCells(at: range("B1:C1"), on: id, shifting: .horizontal)
        #expect(done2)
        #expect(book.sheets[0].columnCount == 5)
        #expect(["A1", "B1", "C1", "D1", "E1"].map { shown($0, in: book) } == ["a", "", "", "b", "ab"])
        #expect(formula("E1", in: book) == "A1&D1")
        #expect(formula("A2", in: book) == "D1")
    }

    @Test("Deleting cells pulls the column up and what read them reads #REF!")
    func deleteShiftingUp() {
        var book = workbook(Self.grid)
        book.sheets[0].comments[address("A3")] = .note(author: "A", text: "note")
        let id = book.sheets[0].id
        let done3 = book.deleteCells(in: range("A2"), on: id, shifting: .vertical)
        #expect(done3)

        #expect((1...4).map { shown("A\($0)", in: book) } == ["1", "3", "6", ""])
        #expect(formula("A3", in: book) == "A2*2")
        #expect(formula("C4", in: book) == "#REF!")
        #expect(formula("C2", in: book) == "SUM(A1:A2)")
        #expect(formula("C3", in: book) == "SUM(A1:B3)")
        #expect(book.sheets[0].comments[address("A2")]?.text == "note")
        #expect(book.sheets[0].comments[address("A3")] == nil)
        #expect((1...4).map { shown("B\($0)", in: book) } == ["10", "20", "30", "20"])
    }

    @Test("Deleting cells pulls the row left")
    func deleteShiftingLeft() {
        var book = workbook(["A1": "1", "B1": "2", "C1": "3", "D1": "=C1*2", "A2": "=SUM(A1:D1)", "B2": "=C1"])
        let id = book.sheets[0].id
        let done4 = book.deleteCells(in: range("A1:B1"), on: id, shifting: .horizontal)
        #expect(done4)
        #expect(["A1", "B1", "C1"].map { shown($0, in: book) } == ["3", "6", ""])
        #expect(formula("B1", in: book) == "A1*2")
        #expect(formula("A2", in: book) == "SUM(A1:B1)")
        #expect(formula("B2", in: book) == "A1")
    }

    @Test("Merged cells, tables and filters in the way stop it")
    func obstacles() {
        var merged = workbook(Self.grid)
        merged.sheets[0].mergedRanges = [range("A3:B3")]
        let done5 = merged.insertCells(at: range("A2"), on: merged.sheets[0].id, shifting: .vertical)
        #expect(!done5)
        #expect(merged.sheets[0].cells == workbook(Self.grid).sheets[0].cells)

        var inside = workbook(Self.grid)
        inside.sheets[0].mergedRanges = [range("A5:A6")]
        let done6 = inside.insertCells(at: range("A2"), on: inside.sheets[0].id, shifting: .vertical)
        #expect(done6)
        #expect(inside.sheets[0].mergedRanges == [range("A6:A7")])

        // The merge moves past the last row, so the sheet grows to hold it.
        #expect(inside.sheets[0].rowCount == 7)

        var straddling = workbook(Self.grid)
        straddling.sheets[0].mergedRanges = [range("A2:A4")]
        let done9 = straddling.deleteCells(in: range("A2:A3"), on: straddling.sheets[0].id, shifting: .vertical)
        #expect(!done9)
        #expect(straddling.sheets[0].mergedRanges == [range("A2:A4")])

        var array = workbook(Self.grid)
        array.sheets[0].cells[address("A1")]?.arrayExtent = ArrayExtent(rows: 3, columns: 1)
        let done10 = array.insertCells(at: range("A2"), on: array.sheets[0].id, shifting: .vertical)
        #expect(!done10)

        var filtered = workbook(Self.grid)
        filtered.sheets[0].setAutoFilter(on: range("A1:C4"))
        let done7 = filtered.deleteCells(in: range("A2"), on: filtered.sheets[0].id, shifting: .vertical)
        #expect(!done7)
        // Beside the filter is fine.
        let done8 = filtered.insertCells(at: range("D1"), on: filtered.sheets[0].id, shifting: .vertical)
        #expect(done8)
    }
}
