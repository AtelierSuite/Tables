import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("The selection's sum, average and count")
@MainActor
struct SelectionSummaryTests {
    private func workbook() -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in ["A1": "10", "A2": "20", "A3": "label", "B1": "30"] {
            sheet[CellAddress(a1: reference)!] = CellInputParser.cell(from: input, inheriting: .default)
        }
        return Workbook(sheets: [sheet])
    }

    @Test("Several cells are counted, and the numbers among them summed")
    func summary() {
        let book = workbook()
        let state = EditorState()
        state.selection = CellRange(a1Range: "A1:B3")!
        let summary = state.selectionSummary(in: book)
        #expect(summary == SelectionSummary(count: 4, numbers: 3, sum: 60))
        #expect(summary?.kinds == [.sum, .average, .count])
        #expect(summary?.text(.average).contains("20") == true)
    }

    @Test("One cell, or one filled cell, has nothing to sum up")
    func nothing() {
        let book = workbook()
        let state = EditorState()
        #expect(state.selectionSummary(in: book) == nil)
        state.selection = CellRange(a1Range: "B1:C5")!
        #expect(state.selectionSummary(in: book) == nil)
    }

    @Test("Text alone is only counted")
    func textOnly() {
        var book = workbook()
        book.sheets[0][CellAddress(a1: "A4")!] = CellInputParser.cell(from: "more", inheriting: .default)
        let state = EditorState()
        state.selection = CellRange(a1Range: "A3:A4")!
        #expect(state.selectionSummary(in: book)?.kinds == [.count])
    }
}
