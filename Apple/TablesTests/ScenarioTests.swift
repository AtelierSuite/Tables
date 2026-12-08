import Foundation
import Testing
@testable import TablesEngine

@Suite("Scenarios")
struct ScenarioTests {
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

    @Test("Scenarios keep sets of inputs and put them back")
    func scenarios() throws {
        var book = workbook(["A1": "1", "A2": "2", "A3": "=A1+A2"])
        let id = book.sheets[0].id
        let done4 = book.sheets[0].saveScenario(named: "Low", from: range("A1:A3"))
        #expect(done4)
        book.sheets[0][address("A1")] = CellInputParser.cell(from: "100", inheriting: .default)
        let done5 = book.sheets[0].saveScenario(named: "High", from: range("A1:A2"))
        #expect(done5)
        #expect(book.sheets[0].scenarios.map(\.name) == ["Low", "High"])
        // The formula is not an input.
        #expect(book.sheets[0].scenarios[0].values.map(\.address) == [address("A1"), address("A2")])

        let done6 = book.showScenario(named: "Low", on: id)
        #expect(done6)
        #expect(numbers(["A1", "A3"], in: book) == [1, 3])
        let read = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(read.sheets[0].scenarios == book.sheets[0].scenarios)

        book.sheets[0].removeScenario(named: "Low")
        #expect(book.sheets[0].scenarios.map(\.name) == ["High"])
        let done7 = book.showScenario(named: "Low", on: id)
        #expect(!done7)
        let done8 = book.sheets[0].saveScenario(named: " ", from: range("A1"))
        #expect(!done8)
    }

    @Test("A scenario of the whole sheet is turned away rather than counted past what a number holds")
    func wholeSheet() {
        var book = workbook(["A1": "1"])
        book.sheets[0].rowCount = Worksheet.maximumRowCount
        book.sheets[0].columnCount = Worksheet.maximumColumnCount
        let whole = CellRange(
            start: address("A1"),
            end: CellAddress(row: Worksheet.maximumRowCount - 1, column: Worksheet.maximumColumnCount - 1))
        let saved = book.sheets[0].saveScenario(named: "All", from: whole)
        #expect(!saved)
        #expect(book.sheets[0].scenarios.isEmpty)
    }
}
