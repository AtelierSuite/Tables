import Foundation
import Testing
@testable import TablesEngine

@Suite("Fitting rows to their contents")
struct RowFitTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }

    @Test("A row grows for line breaks, wrapped text and larger type, and no further")
    func grows() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[address("A1")] = Cell(value: .text("one\ntwo\nthree"))
        var wrapped = Cell(value: .text(String(repeating: "wide ", count: 40)))
        wrapped.style.wrapsText = true
        sheet[address("A2")] = wrapped
        var large = Cell(value: .text("Title"))
        large.style.fontSize = 40
        sheet[address("A3")] = large
        sheet[address("A4")] = Cell(value: .text("plain"))
        sheet.rowHeights[3] = 90

        sheet.fitRows(0...3)
        let standard = sheet.standardRowHeight
        #expect(sheet.height(ofRow: 0) > standard)
        #expect(sheet.height(ofRow: 1) > sheet.height(ofRow: 0))
        #expect(sheet.height(ofRow: 2) >= 40 * 1.3)
        #expect(sheet.rowHeights[3] == nil)
        #expect(sheet.fittedRows == [0, 1, 2])
    }

    @Test("Text that does not wrap stays on one line however long it is")
    func unwrapped() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[address("A1")] = Cell(value: .text(String(repeating: "wide ", count: 40)))
        sheet.fitRows(0...0)
        #expect(sheet.rowHeights[0] == nil)
    }
}
