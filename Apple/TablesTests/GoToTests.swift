import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Go To")
@MainActor
struct GoToTests {
    private func workbook() -> Workbook {
        var book = Workbook(sheets: [Worksheet(name: "Sheet1"), Worksheet(name: "Q1 Sales")])
        book.definedNames.append(DefinedName(name: "Totals", formula: "'Q1 Sales'!$B$2:$C$4", scope: nil))
        return book
    }

    @Test("A cell or a range on the sheet being looked at")
    func cells() {
        let book = workbook()
        let state = EditorState()
        #expect(state.go(toPlace: " b20 ", in: book))
        #expect(state.selection.a1 == "B20")
        #expect(state.go(toPlace: "C3:D5", in: book))
        #expect(state.selection.normalized.a1 == "C3:D5")
    }

    @Test("A place on another sheet brings that sheet up")
    func otherSheet() {
        let book = workbook()
        let state = EditorState()
        #expect(state.go(toPlace: "'Q1 Sales'!C7", in: book))
        #expect(state.activeSheetID == book.sheets[1].id)
        #expect(state.selection.a1 == "C7")
    }

    @Test("A defined name goes to its range")
    func name() {
        let book = workbook()
        let state = EditorState()
        #expect(state.go(toPlace: "totals", in: book))
        #expect(state.activeSheetID == book.sheets[1].id)
        #expect(state.selection.normalized.a1 == "B2:C4")
    }

    @Test("Nothing moves for a place that names nothing")
    func nothing() {
        let book = workbook()
        let state = EditorState()
        #expect(!state.go(toPlace: "nowhere", in: book))
        #expect(!state.go(toPlace: "Missing!A1", in: book))
        #expect(state.selection.a1 == "A1")
    }
}
