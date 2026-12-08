import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Subtotals and Consolidate")
struct SubtotalsTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }
    private func range(_ text: String) -> CellRange { CellRange(a1Range: text)! }

    private func workbook(_ entries: [String: String], second: [String: String] = [:]) -> Workbook {
        var sheets = [Worksheet(name: "Sheet1"), Worksheet(name: "Sheet2")]
        for (index, cells) in [entries, second].enumerated() {
            for (reference, input) in cells {
                sheets[index][address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
            }
        }
        var workbook = Workbook(sheets: sheets)
        workbook.recalculate()
        return workbook
    }

    private func column(_ letter: String, rows: ClosedRange<Int>, in sheet: Worksheet) -> [String] {
        rows.map { CellFormatter.displayText(for: sheet[address("\(letter)\($0)")]) }
    }

    private static let sales: [String: String] = [
        "A1": "City", "B1": "Amount",
        "A2": "Osaka", "B2": "10",
        "A3": "osaka", "B3": "20",
        "A4": "Tokyo", "B4": "5",
    ]

    @Test("A total goes under each run of a value, and a grand total under all")
    func subtotals() throws {
        var book = workbook(Self.sales)
        let added = try book.addSubtotals(
            in: range("A1:B4"), on: book.sheets[0].id, atEachChangeIn: 0, function: .sum, columns: [1],
            label: { "\($0) Total" }, grandTotalLabel: "Grand Total")
        book.recalculate()
        #expect(added == 3)
        #expect(column("A", rows: 1...7, in: book.sheets[0])
            == ["City", "Osaka", "osaka", "Osaka Total", "Tokyo", "Tokyo Total", "Grand Total"])
        #expect(column("B", rows: 1...7, in: book.sheets[0]) == ["Amount", "10", "20", "30", "5", "5", "35"])
        #expect(book.sheets[0][address("B4")].formula == "SUBTOTAL(9,B2:B3)")
        #expect(book.sheets[0][address("B7")].formula == "SUBTOTAL(9,B2:B6)")
        #expect(book.sheets[0].rowOutline.level(of: 1) == 1)
        #expect(book.sheets[0].rowOutline.level(of: 3) == 0)
    }

    @Test("What reads the rows below a total follows them down")
    func referencesFollow() throws {
        var book = workbook(Self.sales.merging(["D1": "=B4", "A6": "after"]) { $1 }, second: ["A1": "=Sheet1!B4+Sheet1!B2", "A2": "=SUM(Sheet1!B2:B4)"])
        book.tables = [TableDefinition(
            name: "After", sheetID: book.sheets[0].id, range: range("A6:B7"),
            headerRowCount: 1, totalsRowCount: 0, columns: ["A", "B"])]
        book.definedNames = [DefinedName(name: "Tokyo", formula: "Sheet1!$B$4", scope: nil)]
        try book.addSubtotals(
            in: range("A1:B4"), on: book.sheets[0].id, atEachChangeIn: 0, function: .sum, columns: [1],
            label: { "\($0) Total" }, grandTotalLabel: "Grand Total")
        book.recalculate()
        #expect(book.sheets[0][address("D1")].formula == "B5")
        #expect(book.sheets[1][address("A1")].formula == "Sheet1!B5+Sheet1!B2")
        #expect(book.sheets[1][address("A2")].formula == "SUM(Sheet1!B2:B5)")
        #expect(book.sheets[1][address("A1")].value == .number(15))
        #expect(book.sheets[0][address("A9")].value == .text("after"))
        #expect(book.tables[0].range == range("A9:B10"))
        #expect(book.definedNames[0].formula == "Sheet1!$B$5")
    }

    @Test("Many runs get their totals in one pass, each formatted like the row above")
    func manyRuns() throws {
        var entries = ["A1": "City", "B1": "Amount"]
        for row in 2...401 {
            entries["A\(row)"] = "City \(row)"
            entries["B\(row)"] = "\(row)"
        }
        var book = workbook(entries)
        book.sheets[0].rowCount = 401
        var italic = CellStyle.default
        italic.isItalic = true
        book.sheets[0][address("C401")] = Cell(style: italic)
        let added = try book.addSubtotals(
            in: range("A1:B401"), on: book.sheets[0].id, atEachChangeIn: 0, function: .sum, columns: [1],
            label: { "\($0) Total" }, grandTotalLabel: "Grand Total")
        book.recalculate()
        #expect(added == 401)
        #expect(book.sheets[0].rowCount == 802)
        #expect(book.sheets[0][address("A3")].value == .text("City 2 Total"))
        #expect(book.sheets[0][address("B801")].formula == "SUBTOTAL(9,B800:B800)")
        #expect(book.sheets[0][address("B802")].formula == "SUBTOTAL(9,B2:B801)")
        #expect(book.sheets[0][address("B802")].value == .number(Double((2...401).reduce(0, +))))
        #expect(book.sheets[0][address("C801")].style.isItalic)
        #expect(book.sheets[0][address("C802")].style.isItalic)
        #expect(book.sheets[0][address("A802")].style.isBold)
    }

    @Test("Other functions total the same rows")
    func average() throws {
        var book = workbook(Self.sales)
        try book.addSubtotals(
            in: range("A1:B4"), on: book.sheets[0].id, atEachChangeIn: 0, function: .average, columns: [1],
            label: { $0 }, grandTotalLabel: "All")
        book.recalculate()
        #expect(column("B", rows: 4...4, in: book.sheets[0]) == ["15"])
    }

    @Test("Ranges are consolidated by their labels, wherever each sits")
    func consolidatesByLabel() {
        var book = workbook(
            ["A1": "", "B1": "Q1", "C1": "Q2", "A2": "Osaka", "B2": "1", "C2": "2", "A3": "Tokyo", "B3": "3", "C3": "4"],
            second: ["A1": "", "B1": "Q2", "C1": "Q3", "A2": "Tokyo", "B2": "10", "C2": "20", "A3": "Kyoto", "B3": "30", "C3": "40"])
        let done = book.consolidate(
            [DefinedNameTarget(sheetID: book.sheets[0].id, range: range("A1:C3")),
             DefinedNameTarget(sheetID: book.sheets[1].id, range: range("A1:C3"))],
            function: .sum, into: address("E1"), on: book.sheets[0].id, usesTopRow: true, usesLeftColumn: true)
        #expect(done)
        let sheet = book.sheets[0]
        #expect(column("E", rows: 1...4, in: sheet) == ["", "Osaka", "Tokyo", "Kyoto"])
        #expect(column("F", rows: 1...4, in: sheet) == ["Q1", "1", "3", ""])
        #expect(column("G", rows: 1...4, in: sheet) == ["Q2", "2", "14", "30"])
        #expect(column("H", rows: 1...4, in: sheet) == ["Q3", "", "20", "40"])
    }

    @Test("Without labels, ranges are consolidated cell by cell")
    func consolidatesByPosition() {
        var book = workbook(["A1": "1", "B1": "2"], second: ["A1": "10", "B1": "20", "A2": "5"])
        let done = book.consolidate(
            [DefinedNameTarget(sheetID: book.sheets[0].id, range: range("A1:B1")),
             DefinedNameTarget(sheetID: book.sheets[1].id, range: range("A1:B2"))],
            function: .maximum, into: address("D5"), on: book.sheets[0].id, usesTopRow: false, usesLeftColumn: false)
        #expect(done)
        #expect(column("D", rows: 5...6, in: book.sheets[0]) == ["10", "5"])
        #expect(column("E", rows: 5...6, in: book.sheets[0]) == ["20", ""])
    }
}

@Suite("Data tools from the editor")
@MainActor
struct DataToolActionTests {
    @Test("Consolidate reads its ranges and destination as typed, and says what is wrong")
    func consolidate() {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in ["A1": "x", "B1": "Q1", "A2": "Osaka", "B2": "4"] {
            sheet[CellAddress(a1: reference)!] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var book = Workbook(sheets: [sheet])
        let state = EditorState()
        state.selection = CellRange(a1Range: "A1:B2")!
        #expect(state.selectionReference(in: book) == "'Sheet1'!A1:B2")
        let bad = state.consolidate(
            "Nowhere!A1", function: .sum, into: "D1", usesTopRow: true, usesLeftColumn: true, in: &book)
        #expect(bad.contains("Nowhere!A1"))
        _ = state.consolidate(
            "Sheet1!A1:B2\nA1:B2", function: .sum, into: "D1", usesTopRow: true, usesLeftColumn: true, in: &book)
        #expect(book.sheets[0][CellAddress(a1: "E2")!].value == .number(8))
    }

    @Test("Text to Columns splits the selection's first column")
    func textToColumns() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(a1: "A1")!] = CellInputParser.cell(from: "a;b", inheriting: .default)
        var book = Workbook(sheets: [sheet])
        let state = EditorState()
        _ = state.splitTextToColumns(by: .semicolon, mergingRepeats: false, in: &book)
        #expect(book.sheets[0][CellAddress(a1: "B1")!].value == .text("b"))
    }
}
