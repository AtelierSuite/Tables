import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Tables
@testable import TablesEngine

@Suite("Pasting", .serialized)
@MainActor
struct PasteTests {
    @Test("A spreadsheet's trailing line break is not pasted as an empty row")
    func trailingLineBreak() {
        #expect(EditorState.pastedRows(from: "a\tb\r\n1\t2\r\n") == [["a", "b"], ["1", "2"]])
        #expect(EditorState.pastedRows(from: "a\n\nb") == [["a"], [""], ["b"]])
        #expect(EditorState.pastedRows(from: "\n") == [[""]])
    }

    #if canImport(UIKit)
    @Test("Text copied in another app after copying cells here is what gets pasted")
    func newerPasteboardWins() {
        var workbook = Workbook()
        workbook.sheets[0][CellAddress(row: 0, column: 0)] = Cell(value: .text("ours"))
        let state = EditorState()
        state.activeSheetID = workbook.sheets[0].id
        state.copySelection(in: workbook)
        #expect(state.hasCurrentClipboard)

        UIPasteboard.general.string = "theirs"
        #expect(!state.hasCurrentClipboard)
        state.selection = CellRange(CellAddress(row: 2, column: 0))
        state.paste(in: &workbook)
        #expect(workbook.sheets[0][CellAddress(row: 2, column: 0)].value == .text("theirs"))
    }
    #endif
}
