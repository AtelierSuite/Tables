import AppIntents
#if canImport(UIKit)
import UIKit
#endif
import Foundation
import Testing
@testable import Tables
@testable import TablesEngine
@testable import TablesMacros

@Suite("Workbook automation")
struct WorkbookAutomationTests {
    private func sample() throws -> Workbook {
        var workbook = Workbook(sheets: [Worksheet(name: "Sales"), Worksheet(name: "Notes")])
        let rows = [["Item", "Qty", "Price"], ["Pen", "10", "2"], ["Ink", "3", "5"], ["Pad", "7", "4"]]
        for (row, line) in rows.enumerated() {
            for (column, text) in line.enumerated() {
                try WorkbookAutomation.setCell(text, at: CellAddress(row: row, column: column), sheet: 0, in: &workbook)
            }
        }
        return workbook
    }

    @Test("Addresses, ranges, columns and sheets are checked before anything changes")
    func validation() throws {
        let workbook = try sample()
        #expect(try WorkbookAutomation.sheetIndex("notes", in: workbook) == 1)
        #expect(try WorkbookAutomation.sheetIndex(nil, in: workbook) == 0)
        #expect(throws: WorkbookAutomation.Failure.sheetNotFound("Q3")) {
            try WorkbookAutomation.sheetIndex("Q3", in: workbook)
        }
        #expect(throws: WorkbookAutomation.Failure.invalidCell("B0")) { try WorkbookAutomation.address("B0") }
        #expect(throws: WorkbookAutomation.Failure.invalidRange("A1:")) {
            try WorkbookAutomation.range("A1:", in: workbook.sheets[0])
        }
        #expect(try WorkbookAutomation.column("C") == 2)
        #expect(try WorkbookAutomation.column("3") == 2)
        let whole = try WorkbookAutomation.range("B:B", in: workbook.sheets[0])
        #expect(whole.end.row == workbook.sheets[0].rowCount - 1)
        #expect(WorkbookAutomation.Failure.sheetNotFound("Q3").errorDescription?.contains("Q3") == true)
    }

    @Test("Cells are set as if typed, formulas included, and rows append below the data")
    func changing() throws {
        var workbook = try sample()
        try WorkbookAutomation.setCell("=B2*C2", at: CellAddress(a1: "D2")!, sheet: 0, in: &workbook)
        #expect(workbook.sheets[0][CellAddress(a1: "D2")!].value == .number(20))
        let row = try WorkbookAutomation.appendRow(["Cap", "1", "9"], sheet: 0, in: &workbook)
        #expect(row == 5)
        #expect(workbook.sheets[0][CellAddress(a1: "A5")!].value == .text("Cap"))
        #expect(workbook.sheets[0][CellAddress(a1: "B5")!].value == .number(1))
        try WorkbookAutomation.setCell("x", at: CellAddress(a1: "Z200")!, sheet: 1, in: &workbook)
        #expect(workbook.sheets[1].rowCount >= 200)
        WorkbookAutomation.clear(try WorkbookAutomation.range("A2:C2", in: workbook.sheets[0]), sheet: 0, in: &workbook)
        #expect(workbook.sheets[0][CellAddress(a1: "A2")!].value == .empty)
        #expect(workbook.sheets[0][CellAddress(a1: "D2")!].value == .number(0))
    }

    @Test("Sorting keeps the header and moves whole rows")
    func sorting() throws {
        var workbook = try sample()
        try WorkbookAutomation.sort(try WorkbookAutomation.range("A1:C4", in: workbook.sheets[0]), by: 1,
                                    ascending: false, hasHeader: true, sheet: 0, in: &workbook)
        let rows = WorkbookAutomation.rows(try WorkbookAutomation.range("A1:C4", in: workbook.sheets[0]),
                                           sheet: 0, in: workbook)
        #expect(rows.map(\.first) == ["Item", "Pen", "Pad", "Ink"])
        #expect(rows[3] == ["Ink", "3", "5"])
    }

    @Test("Sorting keeps formulas reading from their own row, and refuses merged cells")
    func sortingFormulas() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Sheet1")])
        let rows = [["Item", "Amount", "Double"], ["Taxi", "1200", "=B2*2"], ["Hotel", "5000", "=B3*2"], ["Bus", "250", "=$B$2+B4"]]
        try WorkbookAutomation.enter(rows.map { $0.map { .typed($0) } }, at: CellAddress(a1: "A1")!, sheet: 0, in: &workbook)
        let range = try WorkbookAutomation.range("A1:C4", in: workbook.sheets[0])
        try WorkbookAutomation.sort(range, by: 1, ascending: false, hasHeader: true, sheet: 0, in: &workbook)
        #expect(WorkbookAutomation.rows(range, sheet: 0, in: workbook) == [
            ["Item", "Amount", "Double"], ["Hotel", "5000", "10000"], ["Taxi", "1200", "2400"], ["Bus", "250", "5250"],
        ])
        #expect(workbook.sheets[0][CellAddress(a1: "C2")!].formula == "B2*2")

        workbook.sheets[0].mergedRanges = [try WorkbookAutomation.range("A3:B3", in: workbook.sheets[0])]
        let merged = workbook
        #expect(throws: WorkbookAutomation.Failure.unsortable(.mergedCells)) {
            try WorkbookAutomation.sort(range, by: 1, ascending: true, hasHeader: true, sheet: 0, in: &workbook)
        }
        #expect(workbook == merged)
    }

    @Test("Finding rows and evaluating formulas")
    func reading() throws {
        let workbook = try sample()
        #expect(WorkbookAutomation.findRows(where: 1, matches: ">5", sheet: 0, in: workbook).map(\.first)
                == ["Pen", "Pad"])
        #expect(WorkbookAutomation.findRows(where: 0, matches: "P*", sheet: 0, in: workbook).count == 2)
        #expect(WorkbookAutomation.evaluate("=SUMPRODUCT(B2:B4,C2:C4)", sheet: 0, in: workbook) == .number(63))
        #expect(WorkbookAutomation.evaluate("SUM(1,2)", sheet: 0, in: workbook) == .number(3))
    }

    @Test("Values said with their headings land under those columns")
    func headings() throws {
        var workbook = try sample()
        let headers = WorkbookAutomation.headers(of: workbook.sheets[0])
        #expect(headers == ["Item", "Qty", "Price"])
        #expect(WorkbookAutomation.headerRow(of: workbook.sheets[1]) == nil)
        #expect(WorkbookAutomation.rowValues(for: ["price: 9", "Item = Cap"], headers: headers) == ["Cap", "", "9"])
        #expect(WorkbookAutomation.rowValues(for: ["Price: 9", "Cap", "1"], headers: headers) == ["Cap", "1", "9"])
        // A colon in a value isn't a heading unless it names one.
        #expect(WorkbookAutomation.rowValues(for: ["12:30", "Qty: 2"], headers: headers) == ["12:30", "2"])
        #expect(WorkbookAutomation.rowValues(for: ["a", "b"], headers: []) == ["a", "b"])
        #expect(WorkbookAutomation.rowValues(for: ["金額：2400円", "品目＝タクシー"], headers: ["品目", "金額"])
                == ["タクシー", "2400円"])
        let noted = ["Date", "Amount (¥)", "金額（税込）", "Category", "Cost centre"]
        #expect(WorkbookAutomation.heading("amount", in: noted) == 1)
        #expect(WorkbookAutomation.heading("ＡＭＯＵＮＴ (¥)", in: noted) == 1)
        #expect(WorkbookAutomation.heading("金額", in: noted) == 2)
        #expect(WorkbookAutomation.heading("Cat", in: noted) == 3)
        #expect(WorkbookAutomation.heading("C", in: noted) == nil)
        #expect(WorkbookAutomation.heading("Co", in: noted) == 4)
        #expect(WorkbookAutomation.heading("Amount", in: noted, skipping: [1]) == nil)
        #expect(try WorkbookAutomation.column("amount (¥)", headers: noted) == 1)
        #expect(try WorkbookAutomation.column("Ca", headers: noted) == CellAddress.columnIndex("CA"))
        #expect(WorkbookAutomation.rowValues(for: ["Amount: 2400", "Date: 2026-12-10"], headers: noted)
                == ["2026-12-10", "2400"])
        #expect(try WorkbookAutomation.column("price", headers: headers) == 2)
        #expect(try WorkbookAutomation.column("B", headers: headers) == 1)

        try WorkbookAutomation.appendRow(
            WorkbookAutomation.rowValues(for: ["Price: 9", "Item: Cap"], headers: headers), sheet: 0, in: &workbook)
        let sales = workbook.sheets[0]
        let found = WorkbookAutomation.matchingRows(
            where: 0, matches: "<>Pen", in: sales, below: WorkbookAutomation.headerRow(of: sales))
        #expect(found == [2, 3, 4])
        #expect(WorkbookAutomation.labelled(found.map { row in (0..<3).map {
            WorkbookAutomation.displayText(of: sales[CellAddress(row: row, column: $0)]) } }, headers: headers)
                == ["Item: Ink, Qty: 3, Price: 5", "Item: Pad, Qty: 7, Price: 4", "Item: Cap, Price: 9"])
        #expect(WorkbookAutomation.described(row: 4, in: sales, headers: headers).hasSuffix("— Item (A): Cap, Price (C): 9"))

        let taxi = try WorkbookAutomation.appendRow(
            WorkbookAutomation.rowValues(for: ["Item: Taxi", "Price: ¥2,400"], headers: headers), sheet: 0, in: &workbook)
        #expect(CellFormatter.displayText(for: workbook.sheets[0][CellAddress(row: taxi - 1, column: 2)]) == "¥2,400")
    }

    @Test("A record goes above the totals and takes the formulas of the row above")
    func addRecord() throws {
        var sheet = Worksheet(name: "Expenses")
        let rows: [[String]] = [["Item", "Amount", "Double"], ["Taxi", "100"], ["Lunch", "200"], ["Total"]]
        for (row, line) in rows.enumerated() {
            for (column, text) in line.enumerated() {
                sheet[CellAddress(row: row, column: column)] = CellInputParser.cell(from: text, inheriting: .default)
            }
        }
        sheet[CellAddress(a1: "C2")!] = Cell(value: .empty, formula: "B2*2")
        sheet[CellAddress(a1: "C3")!] = Cell(value: .empty, formula: "B3*2")
        sheet[CellAddress(a1: "B4")!] = Cell(value: .empty, formula: "SUM(B2:B3)")
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()

        #expect(try WorkbookAutomation.addRecord(["Bus", "50"], sheet: 0, in: &workbook) == 4)
        let saved = workbook.sheets[0]
        #expect(saved[CellAddress(a1: "A4")!].value == .text("Bus"))
        #expect(saved[CellAddress(a1: "C4")!].formula == "B4*2")
        #expect(saved[CellAddress(a1: "C4")!].value == .number(100))
        #expect(saved[CellAddress(a1: "A5")!].value == .text("Total"))
        #expect(saved[CellAddress(a1: "B5")!].formula == "SUM(B2:B4)")
        #expect(saved[CellAddress(a1: "B5")!].value == .number(350))

        var plain = try sample()
        #expect(try WorkbookAutomation.addRecord(["Cap", "1", "9"], sheet: 0, in: &plain) == 5)
    }

    @Test("A title above the headings isn't taken for them")
    func titledSheet() throws {
        var sheet = Worksheet(name: "Expenses")
        for (reference, text) in [("A1", "Expenses 2026"), ("A3", "Item"), ("B3", "Amount"), ("A4", "Taxi"), ("A5", "Lunch")] {
            sheet[CellAddress(a1: reference)!] = Cell(value: .text(text))
        }
        sheet[CellAddress(a1: "B4")!] = Cell(value: .number(2400))
        sheet[CellAddress(a1: "B5")!] = Cell(value: .number(900))
        #expect(WorkbookAutomation.headerRow(of: sheet) == 2)
        #expect(WorkbookAutomation.headers(of: sheet) == ["Item", "Amount"])
        #expect(WorkbookAutomation.matchingRows(where: 1, matches: ">0", in: sheet, below: 2) == [3, 4])
        var single = Worksheet(name: "List")
        single[CellAddress(a1: "A1")!] = Cell(value: .text("Names"))
        single[CellAddress(a1: "A2")!] = Cell(value: .text("Kei"))
        #expect(WorkbookAutomation.headerRow(of: single) == 0)
    }

    @Test("A spreadsheet file is changed and saved in place")
    func spreadsheetFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Expenses.xlsx")
        try XLSXWriter.data(from: try sample()).write(to: url)

        let record = try #require(SpreadsheetLibrary.record(for: try sample(), at: url))
        #expect(record.name == "Expenses")
        #expect(record.sheets.first == SpreadsheetLibrary.Sheet(name: "Sales", headers: ["Item", "Qty", "Price"]))
        let entity = SpreadsheetEntity(record)
        #expect(entity.headers == ["Sales: Item, Qty, Price"])

        let row = try SpreadsheetLibrary.change(entity) { book in
            try WorkbookAutomation.appendRow(["Cap", "1", "9"], sheet: 0, in: &book)
        }
        #expect(row == 5)
        let saved = try SpreadsheetLibrary.open(entity).workbook
        #expect(saved.sheets[0][CellAddress(a1: "A5")!].value == .text("Cap"))
        #expect(saved.sheets.map(\.name) == ["Sales", "Notes"])
    }

    @Test("A renamed spreadsheet keeps one record, and an unchanged one isn't stored again")
    func renamedSpreadsheet() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Budget.xlsx")
        let workbook = try sample()
        try XLSXWriter.data(from: workbook).write(to: url)
        let record = try #require(SpreadsheetLibrary.record(for: workbook, at: url))
        #expect(SpreadsheetLibrary.store(record))
        #expect(!SpreadsheetLibrary.store(record))

        let renamed = folder.appendingPathComponent("Budget 2026.xlsx")
        try FileManager.default.moveItem(at: url, to: renamed)
        let found = try #require(SpreadsheetLibrary.location(of: SpreadsheetEntity(record)))
        let id = SpreadsheetLibrary.identifier(for: renamed)
        #expect(SpreadsheetLibrary.identifier(for: found) == id)
        let records = SpreadsheetLibrary.records
        #expect(records.contains { $0.id == id && $0.name == "Budget 2026" })
        #expect(!records.contains { $0.id == record.id })
    }

    @Test("With no spreadsheet on screen, an action asks which one to use")
    func noFallback() throws {
        struct Asked: Error {}
        let url = URL(fileURLWithPath: "/tmp/Siri-\(UUID().uuidString).xlsx")
        SpreadsheetLibrary.makeCurrent(url)
        SpreadsheetLibrary.resignCurrent(url)
        #expect(SpreadsheetLibrary.current == nil)
        #expect(throws: Asked.self) { try SpreadsheetLibrary.target(nil, else: Asked()) }
    }

    @Test("Here means the sheet showing in the spreadsheet on screen")
    func showingSheet() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Expenses.xlsx")
        let workbook = try sample()
        try XLSXWriter.data(from: workbook).write(to: url)
        let entity = SpreadsheetEntity(try #require(SpreadsheetLibrary.record(for: workbook, at: url)))
        defer { SpreadsheetLibrary.resignCurrent(url) }

        SpreadsheetLibrary.makeCurrent(url, showing: "Sales")
        SpreadsheetLibrary.show("Notes", in: url)
        #expect(SpreadsheetLibrary.sheet(nil, in: entity, of: workbook) == "Notes")
        #expect(SpreadsheetLibrary.sheet("Sales", in: entity, of: workbook) == "Sales")
        SpreadsheetLibrary.show("Gone", in: url)
        #expect(SpreadsheetLibrary.sheet(nil, in: entity, of: workbook) == nil)
        SpreadsheetLibrary.resignCurrent(url)
        SpreadsheetLibrary.show("Notes", in: url)
        #expect(SpreadsheetLibrary.sheet(nil, in: entity, of: workbook) == nil)
    }

    @Test("The last row counts values and formulas, not formatting, and is 0 when empty")
    func lastRow() throws {
        var workbook = try sample()
        let sales = workbook.sheets[0]
        #expect(WorkbookAutomation.lastRow(in: sales) == 4)
        #expect(WorkbookAutomation.lastRow(in: sales, column: 1) == 4)
        #expect(WorkbookAutomation.lastRow(in: sales, column: 3) == 0)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[1]) == 0)

        // A gap in the column doesn't stop the count, and a formula counts.
        try WorkbookAutomation.setCell("=1+1", at: CellAddress(a1: "A9")!, sheet: 0, in: &workbook)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[0], column: 0) == 9)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[0], column: 1) == 4)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[0]) == 9)

        // A blank cell that only carries formatting doesn't count.
        var styled = Cell()
        styled.style.isBold = true
        workbook.sheets[0][CellAddress(a1: "A20")!] = styled
        workbook.sheets[1][CellAddress(a1: "C5")!] = styled
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[0], column: 0) == 9)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[1]) == 0)

        // Clearing the last rows brings the count back up.
        WorkbookAutomation.clear(try WorkbookAutomation.range("A9", in: workbook.sheets[0]), sheet: 0, in: &workbook)
        #expect(WorkbookAutomation.lastRow(in: workbook.sheets[0]) == 4)
    }

    @Test("Sheets are added, renamed and deleted, but the last one stays")
    func sheets() throws {
        var workbook = try sample()
        #expect(WorkbookAutomation.addSheet(named: "Sales", in: &workbook) == "Sales 2")
        #expect(WorkbookAutomation.renameSheet(1, to: "Memo", in: &workbook) == "Memo")
        try WorkbookAutomation.deleteSheet(2, in: &workbook)
        try WorkbookAutomation.deleteSheet(1, in: &workbook)
        #expect(throws: WorkbookAutomation.Failure.lastSheet) { try WorkbookAutomation.deleteSheet(0, in: &workbook) }
    }

    @Test func protectedSharing() throws {
        let export = WorkbookExport(workbook: try sample(), name: "Sample", password: "sample")
        for macroEnabled in [true, false] {
            let bytes = try export.excelData(macroEnabled: macroEnabled)
            #expect(throws: WorkbookImport.Failure.passwordNeeded) { try WorkbookImport.open(bytes) }
            #expect(try WorkbookImport.open(bytes, password: "sample").workbook.sheets.first?.name == "Sales")
        }
    }

    @Test("Workbooks read from and write to Excel and delimited text")
    func files() throws {
        let workbook = try sample()
        let xlsx = try WorkbookAutomation.write(workbook, as: .xlsx)
        #expect(try WorkbookAutomation.read(xlsx, filename: "Book.xlsx").sheets.map(\.name) == ["Sales", "Notes"])
        let csv = try WorkbookAutomation.write(workbook, as: .csv, sheet: "sales")
        #expect(String(decoding: csv, as: UTF8.self).hasPrefix("Item,Qty,Price"))
        for name in ["Book.xls", "Book.csv"] {
            #expect(throws: WorkbookAutomation.Failure.unreadable) {
                try WorkbookAutomation.read(Data([0xD0, 0xCF, 0x11, 0xE0]), filename: name)
            }
        }
        let fromCSV = try WorkbookAutomation.read(csv, filename: "Orders.csv")
        #expect(fromCSV.sheets[0].name == "Orders")
        #expect(throws: WorkbookAutomation.Failure.unreadable) {
            try WorkbookAutomation.read(Data([0x50, 0x4B, 1, 2]), filename: "Broken.xlsx")
        }
    }
}

@Suite("Shortcuts actions")
struct ShortcutsActionTests {
    @Test("Actions chain: open, set, append, read back and export")
    func chaining() async throws {
        var open = GetWorkbookIntent()
        let csv = Data("Item,Qty\nPen,10\n".utf8)
        open.file = IntentFile(data: csv, filename: "Orders.csv", type: .commaSeparatedText)
        let opened = try await open.perform().value

        var set = SetCellIntent()
        set.workbook = try #require(opened)
        set.cell = "C2"
        set.value = "=B2*2"
        let changed = try await set.perform().value

        var append = AppendRowIntent()
        append.workbook = try #require(changed)
        append.values = ["Ink", "3"]
        let appended = try #require(try await append.perform().value)
        #expect(appended.name == "Orders")
        #expect(appended.sheetNames == ["Orders"])

        var get = GetCellIntent()
        get.workbook = appended
        get.cell = "C2"
        get.part = .value
        #expect(try await get.perform().value == "20")
        get.part = .formula
        #expect(try await get.perform().value == "=B2*2")

        var range = GetRangeIntent()
        range.workbook = appended
        range.range = "A1:B3"
        range.layout = .rows
        #expect(try await range.perform().value == ["Item\tQty", "Pen\t10", "Ink\t3"])

        var export = ExportWorkbookIntent()
        export.workbook = appended
        export.format = .csv
        let file = try #require(try await export.perform().value)
        #expect(file.filename == "Orders.csv")
        #expect(String(decoding: file.data, as: UTF8.self).contains("Ink,3"))
    }

    @Test("A bad argument stops the action with a message naming it")
    func errors() async throws {
        var create = CreateWorkbookIntent()
        create.name = "Plan"
        let workbook = try #require(try await create.perform().value)
        var set = SetCellIntent()
        set.workbook = workbook
        set.cell = "Nowhere"
        set.value = "1"
        await #expect(throws: WorkbookAutomation.Failure.invalidCell("Nowhere")) { _ = try await set.perform() }
        set.cell = "A1"
        set.sheet = "Missing"
        await #expect(throws: WorkbookAutomation.Failure.sheetNotFound("Missing")) { _ = try await set.perform() }
    }

    @Test("Formulas evaluate with or without a workbook")
    func evaluation() async throws {
        var evaluate = EvaluateFormulaIntent()
        evaluate.formula = "=TEXTJOIN(\"-\",,SEQUENCE(3))"
        #expect(try await evaluate.perform().value == "1-2-3")
    }
    @Test("Get Last Row reads the whole sheet or one column, and checks its column")
    func lastRow() async throws {
        var open = GetWorkbookIntent()
        let csv = Data("Item,Qty\nPen,10\nInk,\n,\nPad,\n".utf8)
        open.file = IntentFile(data: csv, filename: "Orders.csv", type: .commaSeparatedText)
        var last = GetLastRowIntent()
        last.workbook = try #require(try await open.perform().value)
        #expect(try await last.perform().value == 5)
        last.column = "B"
        #expect(try await last.perform().value == 2)
        last.column = " 1 "
        #expect(try await last.perform().value == 5)
        last.column = "C"
        #expect(try await last.perform().value == 0)
        last.column = ""
        #expect(try await last.perform().value == 5)
        last.column = "B2"
        await #expect(throws: WorkbookAutomation.Failure.invalidColumn("B2")) { _ = try await last.perform() }
        last.column = nil
        last.sheet = "Missing"
        await #expect(throws: WorkbookAutomation.Failure.sheetNotFound("Missing")) { _ = try await last.perform() }
    }
}

@Suite("Saving and opening from Shortcuts")
struct SaveAndOpenTests {
    private func temporaryFile(_ name: String, _ contents: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test("Save Workbook writes changes back to the file the workbook came from")
    func savesInPlace() async throws {
        let url = try temporaryFile("Orders.csv", "Item,Qty\nPen,10\n")
        var get = GetWorkbookIntent()
        get.file = IntentFile(fileURL: url, filename: "Orders.csv", type: .commaSeparatedText)
        let opened = try #require(try await get.perform().value)
        #expect(opened.source != nil)

        var append = AppendRowIntent()
        append.workbook = opened
        append.values = ["Ink", "3"]
        let changed = try #require(try await append.perform().value)
        #expect(changed.source == opened.source)

        var save = SaveWorkbookIntent()
        save.workbook = changed
        _ = try await save.perform()
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Ink,3"))
    }

    @Test("A macro workbook keeps its macros through Shortcuts and saves back as an .xlsm")
    func savesMacroWorkbookInPlace() async throws {
        var original = Workbook(sheets: [Worksheet(name: "Data")])
        try original.createMacroProject()
        let url = try temporaryFile("Tools.xlsm", "")
        try XLSXWriter.data(from: original, macroEnabled: true).write(to: url)

        var get = GetWorkbookIntent()
        get.file = IntentFile(fileURL: url, filename: "Tools.xlsm", type: .macroEnabledWorkbook)
        let opened = try #require(try await get.perform().value)
        var append = AppendRowIntent()
        append.workbook = opened
        append.values = ["kept"]
        let changed = try #require(try await append.perform().value)
        #expect(changed.file.filename.hasSuffix(".xlsm"))

        var save = SaveWorkbookIntent()
        save.workbook = changed
        _ = try await save.perform()
        let entries = try ZipArchive.entries(in: Data(contentsOf: url))
        let types = String(decoding: try #require(entries["[Content_Types].xml"]), as: UTF8.self)
        #expect(types.contains("application/vnd.ms-excel.sheet.macroEnabled.main+xml"))
        let reopened = try XLSXReader.workbook(from: Data(contentsOf: url))
        #expect(reopened.hasMacros)
        #expect(reopened.sheets[0][CellAddress(a1: "A1")!].value == .text("kept"))
    }

    @Test("Save Workbook can write to a chosen file, and asks for one when there is none")
    func savesElsewhere() async throws {
        var create = CreateWorkbookIntent()
        create.name = "Plan"
        let workbook = try #require(try await create.perform().value)
        var save = SaveWorkbookIntent()
        save.workbook = workbook
        await #expect(throws: WorkbookAutomation.Failure.noSaveLocation) { _ = try await save.perform() }

        let target = try temporaryFile("Plan.xlsx", "")
        save.destination = IntentFile(fileURL: target, filename: "Plan.xlsx", type: .openXMLWorkbook)
        _ = try await save.perform()
        let written = try Data(contentsOf: target)
        #expect(try WorkbookAutomation.read(written, filename: "Plan.xlsx").sheets.count == 1)
    }

    #if canImport(UIKit)
    @Test("Open in Tables shows the workbook in the editor")
    @MainActor
    func opensInEditor() async throws {
        var create = CreateWorkbookIntent()
        create.name = "From Shortcuts"
        var open = OpenInTablesIntent()
        open.workbook = try #require(try await create.perform().value)
        _ = try await open.perform()
        try await Task.sleep(for: .seconds(2))
        func documents(in controller: UIViewController?) -> [UIDocumentViewController] {
            guard let controller else { return [] }
            return [controller as? UIDocumentViewController].compactMap { $0 }
                + (controller.children + [controller.presentedViewController].compactMap { $0 }).flatMap { documents(in: $0) }
        }
        let all = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).flatMap { documents(in: $0.rootViewController) }
        let opened = all.compactMap { $0.document?.fileURL }.first
        #expect(opened?.lastPathComponent.hasPrefix("From Shortcuts") == true)
        if let opened { try? FileManager.default.removeItem(at: opened) }
    }
    #endif
}

@Suite("Filling ranges from Shortcuts")
struct FillRangeTests {
    private func cell(_ a1: String, in workbook: Workbook) -> Cell {
        workbook.sheets[0][CellAddress(a1: a1)!]
    }

    private func range(_ text: String, in workbook: Workbook) throws -> CellRange {
        try WorkbookAutomation.range(text, in: workbook.sheets[0])
    }

    @Test("A value is entered into every cell as if typed, each keeping its formatting")
    func fillsValue() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Data")])
        var bold = CellStyle()
        bold.isBold = true
        workbook.sheets[0][CellAddress(a1: "B3")!] = Cell(value: .text("old"), style: bold)
        try WorkbookAutomation.fill(try range("B2:C4", in: workbook), with: "42", sheet: 0, in: &workbook)
        for a1 in ["B2", "C2", "B3", "C4"] { #expect(cell(a1, in: workbook).value == .number(42)) }
        #expect(cell("B3", in: workbook).style.isBold)
        #expect(!cell("B2", in: workbook).style.isBold)
        #expect(cell("A2", in: workbook).value == .empty)

        try WorkbookAutomation.fill(try range("A1:A2", in: workbook), with: "hello", sheet: 0, in: &workbook)
        #expect(cell("A2", in: workbook).value == .text("hello"))
        try WorkbookAutomation.fill(try range("D1:D2", in: workbook), with: "15%", sheet: 0, in: &workbook)
        #expect(cell("D2", in: workbook).value == .number(0.15))
        #expect(cell("D2", in: workbook).style.numberFormat == NumberFormatPreset.percent.code)
    }

    @Test("A formula value is written in the first cell and moves along the range")
    func fillsFormulaValue() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Data")])
        for row in 1...4 { try WorkbookAutomation.setCell("\(row)", at: CellAddress(row: row, column: 0), sheet: 0, in: &workbook) }
        try WorkbookAutomation.fill(try range("B2:B5", in: workbook), with: "=A2*$A$2", sheet: 0, in: &workbook)
        #expect(cell("B2", in: workbook).formula == "A2*$A$2")
        #expect(cell("B5", in: workbook).formula == "A5*$A$2")
        #expect(cell("B5", in: workbook).value == .number(4))
    }

    @Test("A source cell is copied with relative, absolute and mixed references moving as a fill moves them")
    func fillsFromCell() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Data")])
        for (a1, text) in [("A1", "1"), ("A2", "2"), ("A3", "3"), ("B1", "10"), ("B2", "20"), ("B3", "30")] {
            try WorkbookAutomation.setCell(text, at: CellAddress(a1: a1)!, sheet: 0, in: &workbook)
        }
        var style = CellStyle()
        style.isItalic = true
        style.fillColorHex = "#FFCC00"
        style.numberFormat = "0.00"
        workbook.sheets[0][CellAddress(a1: "C1")!] = Cell(value: .empty, formula: "A1+$A$1+A$1+$A1", style: style)
        workbook.recalculate()
        try WorkbookAutomation.fill(try range("C2:D3", in: workbook), from: CellAddress(a1: "C1")!, sheet: 0, in: &workbook)

        #expect(cell("C1", in: workbook).formula == "A1+$A$1+A$1+$A1")
        #expect(cell("C3", in: workbook).formula == "A3+$A$1+A$1+$A3")
        #expect(cell("D2", in: workbook).formula == "B2+$A$1+B$1+$A2")
        #expect(cell("C3", in: workbook).value == .number(3 + 1 + 1 + 3))
        #expect(cell("D3", in: workbook).value == .number(30 + 1 + 10 + 3))
        #expect(cell("D3", in: workbook).style == style)

        try WorkbookAutomation.fill(try range("E1:E3", in: workbook), from: CellAddress(a1: "A1")!, sheet: 0, in: &workbook)
        #expect((1...3).allSatisfy { cell("E\($0)", in: workbook).value == .number(1) })
    }

    @Test("Bad ranges and cells are refused before anything changes, and the sheet grows to fit")
    func validation() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Data")])
        #expect(throws: WorkbookAutomation.Failure.invalidRange("B2:")) { try range("B2:", in: workbook) }
        #expect(throws: WorkbookAutomation.Failure.invalidRange("SUM(A1)")) { try range("SUM(A1)", in: workbook) }
        let tooFar = try range("A1048575:A1048577", in: workbook)
        #expect(throws: WorkbookAutomation.Failure.outsideSheet("A1048577")) {
            try WorkbookAutomation.fill(tooFar, with: "1", sheet: 0, in: &workbook)
        }
        #expect(workbook.sheets[0].cells.isEmpty)
        try WorkbookAutomation.fill(try range("Z500:Z501", in: workbook), with: "x", sheet: 0, in: &workbook)
        #expect(workbook.sheets[0].rowCount >= 501)
        #expect(workbook.sheets[0].columnCount >= 26)
    }

    @Test("Filling 2,000 rows from a formula stays quick")
    func largeRange() throws {
        var workbook = Workbook(sheets: [Worksheet(name: "Data")])
        workbook.sheets[0].rowCount = max(workbook.sheets[0].rowCount, 2_000)
        for row in 0..<2_000 { workbook.sheets[0][CellAddress(row: row, column: 0)] = Cell(value: .number(Double(row + 1))) }
        try WorkbookAutomation.setCell("=A1*2", at: CellAddress(a1: "B1")!, sheet: 0, in: &workbook)
        let started = ContinuousClock.now
        try WorkbookAutomation.fill(try range("B2:B2000", in: workbook), from: CellAddress(a1: "B1")!, sheet: 0, in: &workbook)
        try WorkbookAutomation.fill(try range("C1:C2000", in: workbook), with: "=B1+1", sheet: 0, in: &workbook)
        let elapsed = ContinuousClock.now - started
        #expect(cell("B2000", in: workbook).formula == "A2000*2")
        #expect(cell("B2000", in: workbook).value == .number(4_000))
        #expect(cell("C2000", in: workbook).value == .number(4_001))
        #expect(elapsed < .seconds(2), "Filling 2,000 rows took \(elapsed)")
    }

    @Test("The action fills from a value or a cell and hands on the changed workbook")
    func action() async throws {
        var open = GetWorkbookIntent()
        open.file = IntentFile(data: Data("Item,Qty\nPen,10\nInk,3\nPad,7\n".utf8), filename: "Orders.csv",
                               type: .commaSeparatedText)
        var set = SetCellIntent()
        set.workbook = try #require(try await open.perform().value)
        set.cell = "C2"
        set.value = "=B2*2"

        var fill = FillRangeIntent()
        fill.workbook = try #require(try await set.perform().value)
        fill.range = "C3:C4"
        fill.content = .cell
        fill.sourceCell = "C2"
        let copied = try #require(try await fill.perform().value)
        let book = try copied.load()
        #expect(book.sheets[0][CellAddress(a1: "C4")!].formula == "B4*2")
        #expect(book.sheets[0][CellAddress(a1: "C4")!].value == .number(14))

        fill.workbook = copied
        fill.range = "D2:D4"
        fill.content = .value
        fill.value = "done"
        let filled = try #require(try await fill.perform().value)
        #expect(try filled.load().sheets[0][CellAddress(a1: "D4")!].value == .text("done"))

        fill.range = "D2:"
        await #expect(throws: WorkbookAutomation.Failure.invalidRange("D2:")) { _ = try await fill.perform() }
        fill.range = "D2:D4"
        fill.content = .cell
        fill.sourceCell = "Here"
        await #expect(throws: WorkbookAutomation.Failure.invalidCell("Here")) { _ = try await fill.perform() }
    }
}
