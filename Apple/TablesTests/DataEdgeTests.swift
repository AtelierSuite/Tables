import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Jumping to the edge of the data")
struct DataEdgeTests {
    private func sheet(filling rows: [Int]) -> Worksheet {
        var sheet = Worksheet(name: "S")
        sheet.rowCount = 20
        for row in rows { sheet[CellAddress(row: row, column: 0)] = Cell(value: .number(Double(row))) }
        return sheet
    }

    @Test("Runs to the end of a filled block, then to the next one, then to the sheet's edge")
    func steps() {
        let sheet = sheet(filling: [0, 1, 2, 6, 7])
        let down = { (row: Int) in sheet.dataEdge(from: CellAddress(row: row, column: 0), rowStep: 1, columnStep: 0).row }
        #expect(down(0) == 2)
        #expect(down(2) == 6)
        #expect(down(6) == 7)
        #expect(down(7) == 19)
        #expect(down(19) == 19)
        #expect(sheet.dataEdge(from: CellAddress(row: 7, column: 0), rowStep: -1, columnStep: 0).row == 6)
    }

    @Test("The editor's jump selects there, and Shift extends to it")
    @MainActor
    func editorJump() {
        let sheet = sheet(filling: [0, 1, 2])
        let state = EditorState()
        state.moveToEdge(.down, in: sheet)
        #expect(state.selectedAddress == CellAddress(row: 2, column: 0))
        state.moveToEdge(.up, extending: true, in: sheet)
        #expect(state.selection.normalized == CellRange(start: CellAddress(row: 0, column: 0), end: CellAddress(row: 2, column: 0)))
    }
}
