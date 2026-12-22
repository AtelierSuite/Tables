import Foundation
import Testing
@testable import Tables
@testable import TablesEngine
@testable import TablesMacros

private func makeSheetWorkbook(_ entries: [String: String]) -> Workbook {
    var sheet = Worksheet(name: "Sheet1")
    for (reference, input) in entries {
        guard let address = CellAddress(a1: reference) else { continue }
        sheet[address] = CellInputParser.cell(from: input, inheriting: .default)
    }
    var workbook = Workbook(sheets: [sheet])
    workbook.recalculate()
    return workbook
}

private func cell(_ workbook: Workbook, _ reference: String) -> Cell {
    workbook.sheets[0][CellAddress(a1: reference)!]
}

@Suite("Spilling")
struct SpillTests {
    private let column = ["A1": "1", "A2": "2", "A3": "3"]

    @Test("An array result fills the cells below and beside its formula")
    func spills() {
        let workbook = makeSheetWorkbook(column.merging(["B1": "=A1:A3*2"]) { $1 })
        #expect(cell(workbook, "B1").value == .number(2))
        #expect(cell(workbook, "B2").value == .number(4))
        #expect(cell(workbook, "B3").value == .number(6))
        #expect(cell(workbook, "B2").isSpilled)
        #expect(cell(workbook, "B2").formula == nil)
        #expect(workbook.sheets[0].spills[CellAddress(a1: "B1")!] == CellRange(start: CellAddress(a1: "B1")!,
                                                                              end: CellAddress(a1: "B3")!))
    }

    @Test("Formulas reading spilled cells see them, and # names the whole spill")
    func readingSpills() {
        let workbook = makeSheetWorkbook(column.merging([
            "B1": "=A1:A3*2", "C1": "=B3+1", "D1": "=SUM(B1#)", "E1": "=COUNT(B1#)",
        ]) { $1 })
        #expect(cell(workbook, "C1").value == .number(7))
        #expect(cell(workbook, "D1").value == .number(12))
        #expect(cell(workbook, "E1").value == .number(3))
    }

    @Test("Something in the way gives #SPILL! and leaves the range alone")
    func blocked() {
        let workbook = makeSheetWorkbook(column.merging(["B1": "=A1:A3*2", "B2": "x"]) { $1 })
        #expect(cell(workbook, "B1").value == .error(.spill))
        #expect(cell(workbook, "B2").value == .text("x"))
        #expect(cell(workbook, "B3").value == .empty)
        #expect(workbook.sheets[0].spills.isEmpty)
    }

    @Test("A shrinking spill clears the cells it no longer reaches")
    func shrinking() {
        var workbook = makeSheetWorkbook(column.merging(["B1": "=A1:A3*2"]) { $1 })
        workbook.sheets[0][CellAddress(a1: "B1")!] = CellInputParser.cell(from: "={1;2}", inheriting: .default)
        workbook.recalculate()
        #expect(cell(workbook, "B2").value == .number(2))
        #expect(cell(workbook, "B3").value == .empty)
        #expect(!cell(workbook, "B3").isSpilled)
    }

    @Test("Typing into a spilled cell blocks the spill; clearing it lets the spill back")
    func typingOver() {
        var workbook = makeSheetWorkbook(column.merging(["B1": "=A1:A3*2"]) { $1 })
        workbook.sheets[0][CellAddress(a1: "B2")!] = CellInputParser.cell(from: "9", inheriting: .default)
        workbook.recalculate()
        #expect(cell(workbook, "B1").value == .error(.spill))
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell()
        workbook.recalculate()
        #expect(cell(workbook, "B2").value == .number(4))
    }

    @Test("@ picks the value in line with the formula")
    func implicitIntersection() {
        let workbook = makeSheetWorkbook(column.merging(["B2": "=@A1:A3*2", "B5": "=@A1:A3"]) { $1 })
        #expect(cell(workbook, "B2").value == .number(4))
        #expect(cell(workbook, "B5").value == .error(.valueError))
    }

    @Test("A legacy array formula fills its fixed block, padding with #N/A")
    func legacyArray() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(a1: "A1")!] = Cell(formula: "{1;2}", arrayExtent: ArrayExtent(rows: 3, columns: 1))
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        #expect(cell(workbook, "A1").value == .number(1))
        #expect(cell(workbook, "A2").value == .number(2))
        #expect(cell(workbook, "A3").value == .error(.notAvailable))
    }
}

@Suite("Formulas from before dynamic arrays")
struct LegacyFormulaTests {
    @Test("@ goes where Excel's old rules intersected a range")
    func insertion() {
        #expect(FormulaDialect.legacyToDynamic("A1:A3*2") == "@A1:A3*2")
        #expect(FormulaDialect.legacyToDynamic("SUM(A1:A3)") == "SUM(A1:A3)")
        #expect(FormulaDialect.legacyToDynamic("SUM(A1:A3*2)") == "SUM(@A1:A3*2)")
        #expect(FormulaDialect.legacyToDynamic("SUMPRODUCT(A1:A3*B1:B3)") == "SUMPRODUCT(A1:A3*B1:B3)")
        #expect(FormulaDialect.legacyToDynamic("IF(A1:A3>1,1,0)") == "IF(@A1:A3>1,1,0)")
        #expect(FormulaDialect.legacyToDynamic("VLOOKUP(A1,B:C,2,0)") == "VLOOKUP(A1,B:C,2,0)")
        #expect(FormulaDialect.legacyToDynamic("LEN(A:A)") == "LEN(@A:A)")
        #expect(FormulaDialect.legacyToDynamic("Sales", isRangeName: { $0 == "Sales" }) == "@Sales")
        #expect(FormulaDialect.legacyToDynamic("INDIRECT(\"A1\")") == "@INDIRECT(\"A1\")")
        #expect(FormulaDialect.legacyToDynamic("A1+1") == "A1+1")
    }

    @Test("A formula whose @ only restates the old rules is stored the old way")
    func legacyForm() {
        #expect(FormulaDialect.legacyForm("@A1:A3*2") == "A1:A3*2")
        #expect(FormulaDialect.legacyForm("SUM(A1:A3)") == "SUM(A1:A3)")
        #expect(FormulaDialect.legacyForm("A1:A3*2") == nil)
        #expect(FormulaDialect.legacyForm("SUM(A1:A3*2)") == nil)
    }
}

@Suite("Dynamic arrays in files")
struct DynamicArrayFileTests {
    @Test("A spilling formula is stored as a dynamic array and read back as one")
    func roundTrip() throws {
        let workbook = makeSheetWorkbook(["A1": "1", "A2": "2", "A3": "3", "B1": "=A1:A3*2", "C1": "=SUM(A1:A3)"])
        let data = try XLSXWriter.data(from: workbook)
        let entries = try ZipArchive.entries(in: data)
        let sheetXML = String(decoding: entries["xl/worksheets/sheet1.xml"] ?? Data(), as: UTF8.self)
        #expect(sheetXML.contains("<c r=\"B1\" cm=\"1\"><f t=\"array\" ref=\"B1:B3\">A1:A3*2</f>"))
        #expect(sheetXML.contains("<f>SUM(A1:A3)</f>"))
        #expect(entries["xl/metadata.xml"] != nil)
        let types = String(decoding: entries["[Content_Types].xml"] ?? Data(), as: UTF8.self)
        #expect(types.contains("/xl/metadata.xml"))
        let relationships = String(decoding: entries["xl/_rels/workbook.xml.rels"] ?? Data(), as: UTF8.self)
        #expect(relationships.contains("sheetMetadata"))

        let reloaded = try XLSXReader.workbook(from: data)
        #expect(cell(reloaded, "B1").formula == "A1:A3*2")
        #expect(cell(reloaded, "B3").value == .number(6))
        #expect(cell(reloaded, "B3").isSpilled)
        #expect(cell(reloaded, "C1").formula == "SUM(A1:A3)")
    }

    @Test("A workbook without arrays carries no array metadata")
    func noMetadata() throws {
        let workbook = makeSheetWorkbook(["A1": "1", "B1": "=A1*2"])
        let entries = try ZipArchive.entries(in: XLSXWriter.data(from: workbook))
        #expect(entries["xl/metadata.xml"] == nil)
        let sheetXML = String(decoding: entries["xl/worksheets/sheet1.xml"] ?? Data(), as: UTF8.self)
        #expect(sheetXML.contains("<f>A1*2</f>"))
    }

    @Test("A legacy array formula keeps its fixed block through a save")
    func legacyArrayRoundTrip() throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(a1: "A1")!] = Cell(formula: "{1;2}", arrayExtent: ArrayExtent(rows: 2, columns: 1))
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        let data = try XLSXWriter.data(from: workbook)
        let sheetXML = String(decoding: try ZipArchive.entries(in: data)["xl/worksheets/sheet1.xml"] ?? Data(),
                              as: UTF8.self)
        #expect(sheetXML.contains("<c r=\"A1\"><f t=\"array\" ref=\"A1:A2\">{1;2}</f>"))
        let reloaded = try XLSXReader.workbook(from: data)
        #expect(cell(reloaded, "A1").arrayExtent == ArrayExtent(rows: 2, columns: 1))
        #expect(cell(reloaded, "A2").value == .number(2))
    }
}

@Suite("Functions Tables cannot calculate")
struct SavedResultTests {
    @Test("A formula calling an unknown function keeps the value it was saved with")
    func keepsSavedValue() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(a1: "A1")!] = Cell(value: .number(42), formula: "WEBSERVICE(\"https://example.com\")")
        sheet[CellAddress(a1: "A2")!] = Cell(formula: "A1+1")
        sheet[CellAddress(a1: "A3")!] = Cell(formula: "NOSUCHTHING(1)")
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        #expect(workbook.unsupportedFeatures.preserved.contains(.unreadFormulas))
        #expect(cell(workbook, "A1").value == .number(42))
        #expect(cell(workbook, "A2").value == .number(43))
        #expect(cell(workbook, "A3").value == .error(.nameError))
    }

    @Test("An unsupported formula retains its saved result only until an input changes")
    func staleSavedResult() throws {
        var data = Worksheet(name: "Input")
        let a = CellAddress(a1: "A1")!
        let b = CellAddress(a1: "B1")!
        let c = CellAddress(a1: "C1")!
        data[a] = Cell(value: .number(5))
        var output = Worksheet(name: "Output")
        output[a] = Cell(value: .number(25), formula: "ADDIN(Input!A1:A9)")
        output[b] = Cell(value: .number(26), formula: "A1+1")
        output[c] = Cell(value: .number(8), formula: "IF(Input!A1>0,ADDIN(Input!A1),42)")
        let initial = Workbook(sheets: [data, output])
        var book = try XLSXReader.workbook(from: XLSXWriter.data(from: initial))
        book.renameSheet(book.sheets[0].id, to: "Source")
        book.sheets[0][b] = Cell(value: .number(99))
        book.recalculate()
        #expect(book.sheets[1][b].value == .number(26))
        book.sheets[0][CellAddress(a1: "A6")!] = Cell(value: .number(7))
        book.recalculate()
        #expect(book.sheets[1][a].value == .error(.nameError))
        #expect(book.sheets[1][b].value == .error(.nameError))
        #expect(book.sheets[1][c].value == .number(8))
        book.sheets[0][a].value = .number(-1)
        book.recalculate()
        #expect(book.sheets[1][c].value == .number(42))
        book.sheets[0][a].value = .number(1)
        book.recalculate()
        #expect(book.sheets[1][c].value == .error(.nameError))
        let saved = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        #expect(saved.sheets[1][a].value == .error(.nameError))
        #expect(saved.sheets[1][a].formula == "ADDIN(Source!A1:A9)")
    }

    @Test("Unparsed cached formulas track quoted ranges and ignore addresses inside strings")
    func scannedInputs() throws {
        var source = Worksheet(name: "Q 1")
        let a = CellAddress(a1: "A1")!
        let b = CellAddress(a1: "B1")!
        let formula = #"ADDIN('Q 1'!$A$1:$A$3,"B1""#
        source[a] = Cell(value: .number(7))
        var output = Worksheet(name: "Output")
        output[a] = Cell(value: .number(14), formula: formula)
        let initial = Workbook(sheets: [source, output])
        var book = try XLSXReader.workbook(from: XLSXWriter.data(from: initial))
        book.sheets[1][b] = Cell(value: .number(9))
        book.sheets[1][CellAddress(a1: "A2")!] = Cell(value: .number(3))
        book.recalculate()
        #expect(book.sheets[1][a].value == .number(14))
        book.sheets[0][CellAddress(a1: "A2")!] = Cell(value: .number(3))
        book.recalculate()
        #expect(book.sheets[1][a].value == .error(.nameError))
        let again = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        #expect(again.sheets[1][a].formula == formula)
        #expect(again.sheets[1][a].value == .error(.nameError))
    }

    @Test("A dynamic range in an unsupported call tracks the cells between its endpoints")
    func dynamicRangeInputs() {
        var sheet = Worksheet(name: "Data")
        let result = CellAddress(a1: "B1")!
        sheet[result] = Cell(value: .number(15), formula: "ADDIN(A1:OFFSET(A1,2,0))")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        book.sheets[0][CellAddress(a1: "A4")!] = Cell(value: .number(4))
        book.recalculate()
        #expect(book.sheets[0][result].value == .number(15))
        book.sheets[0][CellAddress(a1: "A2")!] = Cell(value: .number(5))
        book.recalculate()
        #expect(book.sheets[0][result].value == .error(.nameError))
    }

    @Test("Unsupported calls track nested named ranges, indirect inputs and named constants")
    func namedSavedInputs() throws {
        var sheet = Worksheet(name: "Data")
        let results = (0..<3).map { CellAddress(row: $0, column: 1) }
        for (address, formula) in zip(results, ["ADDIN(SeriesData)", "ADDIN(Rate)", "ADDIN(SelectedValue)"]) {
            sheet[address] = Cell(value: .number(15), formula: formula)
        }
        var book = Workbook(sheets: [sheet])
        book.definedNames = [
            DefinedName(name: "SeriesData", formula: "WindowData", scope: nil),
            DefinedName(name: "WindowData", formula: "A1:OFFSET(A1,2,0)", scope: nil),
            DefinedName(name: "Rate", formula: "2", scope: nil),
            DefinedName(name: "SelectedValue", formula: #"INDIRECT("A2")"#, scope: sheet.id),
        ]
        book = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        book.sheets[0][CellAddress(a1: "A4")!] = Cell(value: .number(4))
        book.recalculate()
        #expect(results.map { book.sheets[0][$0].value } == [.number(15), .number(15), .number(15)])
        book.sheets[0][CellAddress(a1: "A2")!] = Cell(value: .number(5))
        book.recalculate()
        #expect(results.map { book.sheets[0][$0].value } == [.error(.nameError), .number(15), .error(.nameError)])
        let rate = try #require(book.definedNames.firstIndex { $0.name == "Rate" })
        book.definedNames[rate].formula = "3"
        book.recalculate()
        #expect(book.sheets[0][results[1]].value == .error(.nameError))
        let saved = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        #expect(results.allSatisfy { saved.sheets[0][$0].value == .error(.nameError) })
    }

    @Test("Dynamic inputs and cycles in unknown calls are bounded")
    func dynamicSavedResults() {
        var sheet = Worksheet(name: "Data")
        let a = CellAddress(a1: "A1")!
        let b = CellAddress(a1: "B1")!
        let c = CellAddress(a1: "C1")!
        sheet[a] = Cell(value: .number(5))
        sheet[b] = Cell(value: .number(10), formula: #"ADDIN(INDIRECT("A1"))"#)
        sheet[c] = Cell(value: .number(11), formula: "ADDIN(C1)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0][b].value == .number(10))
        book.sheets[0][a].value = .number(6)
        book.recalculate()
        #expect(book.sheets[0][b].value == .error(.nameError))
    }

    @Test("A saved spill stays where it was")
    func keepsSavedSpill() {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(a1: "A1")!] = Cell(value: .text("Date"), formula: "STOCKHISTORY(\"MSFT\",1)")
        sheet[CellAddress(a1: "A2")!] = Cell(value: .number(45000), isSpilled: true)
        sheet.spills[CellAddress(a1: "A1")!] = CellRange(start: CellAddress(a1: "A1")!, end: CellAddress(a1: "A2")!)
        sheet[CellAddress(a1: "B1")!] = Cell(formula: "COUNT(A1#)")
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        #expect(cell(workbook, "A2").value == .number(45000))
        #expect(cell(workbook, "B1").value == .number(1))
    }
}
