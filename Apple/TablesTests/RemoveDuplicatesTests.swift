import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

/// Removing the rows that repeat an earlier one.
@Suite("Remove Duplicates")
struct RemoveDuplicatesTests {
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

    private func column(_ letter: String, rows: ClosedRange<Int>, in sheet: Worksheet) -> [String] {
        rows.map { CellFormatter.displayText(for: sheet[address("\(letter)\($0)")]) }
    }

    private static let people: [String: String] = [
        "A1": "Name", "B1": "City", "C1": "Score",
        "A2": "Mori", "B2": "Osaka", "C2": "1",
        "A3": "Abe", "B3": "Tokyo", "C3": "2",
        "A4": "mori", "B4": "Osaka", "C4": "3",
        "A5": "Abe", "B5": "Kyoto", "C5": "=C3*10",
        "A6": "Mori", "B6": "OSAKA", "C6": "5",
    ]

    @Test("Rows repeating every compared column go, and the rest move up")
    func removesByChosenColumns() throws {
        var book = workbook(Self.people)
        let removed = try book.sheets[0].removeDuplicates(in: range("A1:C6"), comparing: [0, 1], hasHeader: true)
        book.recalculate()
        #expect(removed == 2)
        #expect(column("A", rows: 1...6, in: book.sheets[0]) == ["Name", "Mori", "Abe", "Abe", "", ""])
        #expect(column("B", rows: 2...4, in: book.sheets[0]) == ["Osaka", "Tokyo", "Kyoto"])
        // The formula moved up a row with its row, and reads a row higher.
        #expect(book.sheets[0][address("C4")].formula == "C2*10")
        #expect(book.sheets[0].cells[address("A6")] == nil)
    }

    @Test("A link moves with its row, and goes with a row that is removed")
    func hyperlinks() throws {
        var book = workbook(Self.people)
        book.sheets[0].hyperlinks[address("A5")] = CellHyperlink(address: "https://example.com/kept")
        book.sheets[0].hyperlinks[address("A6")] = CellHyperlink(address: "https://example.com/gone")
        try book.sheets[0].removeDuplicates(in: range("A1:C6"), comparing: [0, 1], hasHeader: true)
        #expect(book.sheets[0].hyperlinks == [address("A4"): CellHyperlink(address: "https://example.com/kept")])
    }

    @Test("An array formula's block reaching in from the header stops it")
    func arrayBlock() {
        var book = workbook(Self.people)
        book.sheets[0].cells[address("C1")]?.arrayExtent = ArrayExtent(rows: 3, columns: 1)
        #expect(throws: SortFailure.arrayFormula) {
            try book.sheets[0].removeDuplicates(in: range("A1:C6"), comparing: [0], hasHeader: true)
        }
    }

    @Test("Comparing one column keeps the first of each value")
    func oneColumn() throws {
        var book = workbook(Self.people)
        #expect(try book.sheets[0].removeDuplicates(in: range("A1:C6"), comparing: [0], hasHeader: true) == 3)
        #expect(column("C", rows: 2...3, in: book.sheets[0]) == ["1", "2"])
    }

    @Test("Without a header the first row is data, and cells outside stay put")
    func noHeaderAndOutside() throws {
        var book = workbook(["A1": "x", "A2": "x", "A3": "y", "B2": "beside", "A4": "below"])
        book.sheets[0].comments[address("A3")] = .note(author: "A", text: "note")
        #expect(try book.sheets[0].removeDuplicates(in: range("A1:A3"), comparing: [0], hasHeader: false) == 1)
        #expect(column("A", rows: 1...4, in: book.sheets[0]) == ["x", "y", "", "below"])
        #expect(column("B", rows: 2...2, in: book.sheets[0]) == ["beside"])
        #expect(book.sheets[0].comments[address("A2")]?.text == "note")
        #expect(book.sheets[0].comments[address("A3")] == nil)
    }

    @Test("Nothing repeated changes nothing")
    func nothingToRemove() throws {
        var book = workbook(["A1": "1", "A2": "2", "A3": "'1"])
        let before = book.sheets[0]
        #expect(try book.sheets[0].removeDuplicates(in: range("A1:A3"), comparing: [0], hasHeader: false) == 0)
        #expect(book.sheets[0] == before)
    }

    @Test("Merged cells stop it")
    func mergedCells() {
        var book = workbook(["A1": "x", "A2": "x", "A3": "y"])
        book.sheets[0].mergedRanges = [range("A2:B2")]
        #expect(throws: SortFailure.mergedCells) {
            try book.sheets[0].removeDuplicates(in: range("A1:B3"), comparing: [0], hasHeader: false)
        }
    }

    @MainActor
    @Test("The panel's action reports what went")
    func panelAction() {
        var book = workbook(Self.people)
        let state = EditorState()
        state.activeSheetID = book.sheets[0].id
        let message = state.removeDuplicates(in: range("A1:C6"), comparing: [0], hasHeader: true, in: &book)
        #expect(message.contains("3") && message.contains("2"))
        #expect(!message.hasPrefix("RemoveDuplicates."))
        let again = state.removeDuplicates(in: range("A1:C3"), comparing: [0], hasHeader: true, in: &book)
        #expect(again == String(localized: "RemoveDuplicates.None", bundle: Bundle(for: EditorState.self)))
    }
}
