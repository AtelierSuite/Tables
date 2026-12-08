import Foundation
import Testing
@testable import TablesEngine

@Suite("Text to Columns")
struct TextToColumnsTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }
    private func range(_ text: String) -> CellRange { CellRange(a1Range: text)! }

    private func sheet(_ entries: [String: String]) -> Worksheet {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            sheet[address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        return sheet
    }

    private func shown(_ reference: String, in sheet: Worksheet) -> String {
        CellFormatter.displayText(for: sheet[address(reference)])
    }

    @Test("Text is cut at the delimiter, respecting quotes and repeats")
    func pieces() {
        #expect(Worksheet.pieces(of: "a,b,,c", splitBy: .comma, mergingRepeats: false) == ["a", "b", "", "c"])
        #expect(Worksheet.pieces(of: "a,b,,c", splitBy: .comma, mergingRepeats: true) == ["a", "b", "c"])
        #expect(Worksheet.pieces(of: "\"Mori, K\",Osaka", splitBy: .comma, mergingRepeats: false) == ["Mori, K", "Osaka"])
        #expect(Worksheet.pieces(of: "one  two", splitBy: .space, mergingRepeats: true) == ["one", "two"])
        #expect(Worksheet.pieces(of: "a::b", splitBy: .other("::"), mergingRepeats: false) == ["a", "b"])
        #expect(Worksheet.pieces(of: "plain", splitBy: .tab, mergingRepeats: false) == ["plain"])
        #expect(Worksheet.pieces(of: "5\" pipe, 6\" pipe", splitBy: .comma, mergingRepeats: false) == ["5\" pipe", " 6\" pipe"])
        #expect(Worksheet.pieces(of: "a\"b\"c", splitBy: .other("\""), mergingRepeats: false) == ["a", "b", "c"])
        #expect(Worksheet.pieces(of: "x,\"a \"\"b\"\", c\",y", splitBy: .comma, mergingRepeats: false) == ["x", "a \"b\", c", "y"])
    }

    @Test("The pieces go to the right, read as if typed, and other cells stay")
    func splits() throws {
        var book = sheet(["A1": "Mori,Osaka,12", "A2": "Abe,Tokyo", "A3": "=1+1", "A4": "42", "B4": "kept", "C1": "old"])
        let count = try book.splitTextToColumns(in: range("A1:A4"), by: .comma)
        #expect(count == 2)
        #expect(shown("A1", in: book) == "Mori" && shown("B1", in: book) == "Osaka")
        #expect(book[address("C1")].value == .number(12))
        #expect(shown("B2", in: book) == "Tokyo")
        #expect(book[address("A3")].formula == "1+1")
        #expect(shown("B4", in: book) == "kept")
    }

    @Test("The first piece keeps its cell's formatting")
    func keepsStyle() throws {
        var book = sheet(["A1": "a b"])
        book[address("A1")].style.isBold = true
        try book.splitTextToColumns(in: range("A1"), by: .space, mergingRepeats: true)
        #expect(book[address("A1")].style.isBold)
        #expect(shown("B1", in: book) == "b")
    }

    @Test("Merged cells where the pieces would land stop it")
    func merged() {
        var book = sheet(["A1": "a,b,c"])
        book.mergedRanges = [range("B1:C1")]
        #expect(throws: SortFailure.mergedCells) { try book.splitTextToColumns(in: range("A1"), by: .comma) }
        #expect(shown("A1", in: book) == "a,b,c")
    }
}
