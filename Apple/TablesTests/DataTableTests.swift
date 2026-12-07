import Foundation
import Testing
@testable import TablesEngine

@Suite("Data tables")
struct DataTableTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }
    private func range(_ text: String) -> CellRange { CellRange(a1Range: text)! }

    private func workbook(_ entries: [String: String]) -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            sheet[address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        return workbook
    }

    private func numbers(_ references: [String], in workbook: Workbook) -> [Double?] {
        references.map { reference -> Double? in
            if case .number(let number) = workbook.sheets[0][address(reference)].value { return number }
            return nil
        }
    }

    @Test("A one-input table works its formula out for each value down the side")
    func oneInput() {
        var book = workbook(["D1": "1", "B2": "=D1*10", "C2": "=D1+1", "A3": "1", "A4": "2", "A5": "3", "E1": "=SUM(B3:B5)"])
        let made = book.addDataTable(over: range("A2:C5"), rowInput: nil, columnInput: address("D1"), on: book.sheets[0].id)
        #expect(made)
        #expect(numbers(["B3", "B4", "B5", "C5"], in: book) == [10, 20, 30, 4])
        // The input keeps its own value, and what reads the results follows them.
        #expect(numbers(["D1", "E1"], in: book) == [1, 60])

        book.sheets[0][address("A4")] = CellInputParser.cell(from: "7", inheriting: .default)
        book.recalculate()
        #expect(numbers(["B4", "E1"], in: book) == [70, 110])
    }

    @Test("Values across the top go into a row input")
    func rowInput() {
        var book = workbook(["D1": "1", "A3": "=D1*2", "B2": "5", "C2": "6"])
        let made = book.addDataTable(over: range("A2:C3"), rowInput: address("D1"), columnInput: nil, on: book.sheets[0].id)
        #expect(made)
        #expect(numbers(["B3", "C3"], in: book) == [10, 12])
    }

    @Test("A two-input table works the corner formula out for each pair")
    func twoInputs() {
        var book = workbook(["D1": "0", "D2": "0", "A7": "=D1+D2", "B7": "1", "C7": "2", "A8": "10", "A9": "20"])
        let made = book.addDataTable(
            over: range("A7:C9"), rowInput: address("D1"), columnInput: address("D2"), on: book.sheets[0].id)
        #expect(made)
        #expect(numbers(["B8", "C8", "B9", "C9"], in: book) == [11, 12, 21, 22])
    }

    @Test("A data table survives a save and is worked out again when read")
    func roundTrip() throws {
        var book = workbook(["D1": "1", "B2": "=D1*10", "A3": "1", "A4": "2"])
        book.addDataTable(over: range("A2:B4"), rowInput: nil, columnInput: address("D1"), on: book.sheets[0].id)
        var read = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(read.sheets[0].whatIfTables == book.sheets[0].whatIfTables)
        read.sheets[0][address("A4")] = CellInputParser.cell(from: "5", inheriting: .default)
        read.recalculate()
        #expect(numbers(["B3", "B4"], in: read) == [10, 50])
    }

    @Test("A block too small, or an input inside the results, is refused")
    func refused() {
        var book = workbook(["A1": "1"])
        let id = book.sheets[0].id
        let done1 = book.addDataTable(over: range("A1:B1"), rowInput: nil, columnInput: address("D1"), on: id)
        #expect(!done1)
        let done2 = book.addDataTable(over: range("A1:C3"), rowInput: nil, columnInput: address("B2"), on: id)
        #expect(!done2)
        let done3 = book.addDataTable(over: range("A1:C3"), rowInput: nil, columnInput: nil, on: id)
        #expect(!done3)
    }

    @Test("Sorting and removing duplicates elsewhere leave a data table alone")
    func survivesEditsElsewhere() throws {
        var book = workbook([
            "D1": "1", "B2": "=D1*10", "A3": "1", "A4": "2",
            "F1": "c", "F2": "a", "F3": "a", "F4": "b",
        ])
        let step1 = book.addDataTable(over: range("A2:B4"), rowInput: nil, columnInput: address("D1"), on: book.sheets[0].id)
        #expect(step1)
        try book.sheets[0].sortRows(in: range("F1:F4"), by: [SortKey(column: 5)], hasHeader: false)
        #expect(book.sheets[0].whatIfTables.count == 1)
        try book.sheets[0].removeDuplicates(in: range("F1:F4"), comparing: [5], hasHeader: false)
        #expect(book.sheets[0].whatIfTables.count == 1)
        try book.sheets[0].sortRows(in: range("A3:B4"), by: [SortKey(column: 0, isAscending: false)], hasHeader: false)
        #expect(book.sheets[0].whatIfTables.isEmpty)
    }

    @Test("Cells can't be pushed through a data table, and one elsewhere keeps its input")
    func cellShifts() {
        var book = workbook(["D1": "1", "B2": "=D1*10", "A3": "1", "A4": "2", "D5": "x"])
        book.sheets[0].rowCount = 12
        book.sheets[0].columnCount = 8
        let id = book.sheets[0].id
        let step2 = book.addDataTable(over: range("A2:B4"), rowInput: nil, columnInput: address("D1"), on: id)
        #expect(step2)
        let step3 = book.insertCells(at: range("A1"), on: id, shifting: .vertical)
        #expect(!step3)
        let step4 = book.deleteCells(in: range("B3"), on: id, shifting: .horizontal)
        #expect(!step4)
        let step5 = book.insertCells(at: range("F1"), on: id, shifting: .vertical)
        #expect(step5)
        #expect(book.sheets[0].whatIfTables.first?.columnInput == address("D1"))
        let step6 = book.insertCells(at: range("D1"), on: id, shifting: .vertical)
        #expect(step6)
        #expect(book.sheets[0].whatIfTables.first?.columnInput == address("D2"))
        #expect(numbers(["B3", "B4"], in: book) == [10, 20])
        let step7 = book.deleteCells(in: range("D2"), on: id, shifting: .vertical)
        #expect(step7)
        #expect(book.sheets[0].whatIfTables.isEmpty)
    }

    @Test("A two-input table with no formula in its corner keeps the results it has")
    func blankCorner() {
        var book = workbook(["D1": "1", "D2": "2", "B2": "5", "C2": "6", "A3": "1", "A4": "2", "B3": "9"])
        var table = WhatIfTable(attributes: ["ref": "B3:C4", "r1": "D1", "r2": "D2", "dt2D": "1"])!
        table.rowInput = address("D1")
        book.sheets[0].dataTables[address("B3")] = table.attributes
        let step8 = book.recalculateDataTables()
        #expect(!step8)
        #expect(numbers(["B3", "C4"], in: book) == [9, nil])
    }
}
