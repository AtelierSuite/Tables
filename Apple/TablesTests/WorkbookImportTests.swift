import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Tables
@testable import TablesEngine

@Suite("Opening workbooks of every kind")
struct WorkbookImportTests {
    private let a1 = CellAddress(a1: "A1")!

    private func plain() throws -> Data {
        var workbook = Workbook()
        workbook.sheets[0][a1].value = .text("kept")
        return try XLSXWriter.data(from: workbook)
    }

    private func wrapper(_ data: Data, named name: String) -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = name
        return wrapper
    }

    @Test("Binary workbooks import cached values without replacing the original file")
    func binaryWorkbook() throws {
        let book: [UInt8] = [0x9C, 1, 20, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 114, 0, 1, 0, 0, 0, 83, 0]
        let links = #"<Relationships><Relationship Id="r" Type="test/worksheet" Target="worksheets/sheet1.bin"/></Relationships>"#
        var sheet: [UInt8] = [0x91, 1, 0, 0, 4, 0, 0, 0, 0, 9, 16]
        sheet += Array(repeating: 0, count: 8)
        sheet += withUnsafeBytes(of: Double(-4.5).bitPattern.littleEndian, Array.init)
        sheet += [0x92, 1, 0]
        func package(_ cells: [UInt8], header: [UInt8]? = nil) throws -> Data {
            try ZipArchive.archive(entries: [
                ("xl/workbook.bin", Data(header ?? book)), ("xl/_rels/workbook.bin.rels", Data(links.utf8)),
                ("xl/worksheets/sheet1.bin", Data(cells)),
            ])
        }
        var early = book
        early.insert(contentsOf: [0, 0, 0, 0], at: 7)
        early[2] += 4
        let legacy = try WorkbookImport.open(package(sheet, header: early)).workbook
        #expect(legacy.sheets[0].name == "S")
        #expect(legacy.sheets[0][a1].value == .number(-4.5))
        early.removeLast()
        early[2] -= 1
        let broken = try package(sheet, header: early)
        #expect(throws: WorkbookImport.Failure.self) { try WorkbookImport.open(broken) }
        let original = try package(sheet)
        let file = try WorkbookFile(file: wrapper(original, named: "Test.xlsb"), contentType: .binaryWorkbook)
        #expect(file.isImported)
        #expect(file.workbook.sheets[0].name == "S")
        #expect(file.workbook.sheets[0][a1].value == .number(-4.5))
        #expect(file.workbook.unsupportedFeatures.lost.contains(.formulasAsValues))
        let same = try file.fileWrapper(contentType: .binaryWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(same.regularFileContents == original)
        var live = Array(sheet.dropLast(3))
        live += [9, 37, 1, 0, 0, 0, 0, 0, 0, 0]
        live += withUnsafeBytes(of: Double(-9).bitPattern.littleEndian, Array.init)
        live += [0, 0, 11, 0, 0, 0, 0x44, 0, 0, 0, 0, 0, 0xC0, 0x1E, 2, 0, 5, 0, 0, 0, 0, 0x92, 1, 0]
        live += [0xB0, 1, 16, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0]
        var converted = try WorkbookImport.open(package(live)).workbook
        let b1 = CellAddress(a1: "B1")!
        #expect(converted.sheets[0][b1].formula == "A1*2")
        converted.sheets[0][a1].value = .number(7)
        converted.recalculate()
        let reread = try XLSXReader.workbook(from: XLSXWriter.data(from: converted))
        #expect(reread.sheets[0][b1].value == .number(14))
        #expect(reread.sheets[0][b1].formula == "A1*2")
        #expect(reread.sheets[0].mergedRanges.map(\.a1) == ["A2:C2"])
        var array = Array(sheet.dropLast(3))
        let tokens: [UInt8] = [0x60] + Array(repeating: 0, count: 14) + [0x19, 0x10, 0, 0]
        var extra: [UInt8] = [1, 0, 0, 0, 3, 0, 0, 0, 0]
        extra += withUnsafeBytes(of: Double(42).bitPattern.littleEndian, Array.init)
        extra += [2, 1, 1, 1, 0, 0xE5, 0x65]
        array += [9, UInt8(26 + tokens.count + extra.count), 1, 0, 0, 0, 0, 0, 0, 0]
        array += withUnsafeBytes(of: Double(42).bitPattern.littleEndian, Array.init)
        array += [0, 0, UInt8(tokens.count), 0, 0, 0] + tokens
        array += [UInt8(extra.count), 0, 0, 0] + extra + [0x92, 1, 0]
        var imported = try WorkbookImport.open(package(array)).workbook
        #expect(imported.sheets[0][b1].formula == "SUM({42,TRUE,\"日\"})")
        imported.recalculate()
        #expect(imported.sheets[0][b1].value == .number(42))
        #expect(XLSReader.binaryFormula(tokens[...], at: b1, extra: extra.dropLast()) == nil)
        let truncated = try package(Array(sheet.dropLast()))
        #expect(throws: WorkbookImport.Failure.self) { try WorkbookImport.open(truncated) }
    }

    @Test("Binary formulas resolve only local workbook links and keep chart sheet positions")
    func binarySheetLinks() throws {
        let links = """
        <Relationships>
        <Relationship Id="r" Type="test/worksheet" Target="worksheets/result.bin"/>
        <Relationship Id="c" Type="test/chartsheet" Target="chartsheets/chart.bin"/>
        <Relationship Id="s" Type="test/worksheet" Target="worksheets/source.bin"/>
        </Relationships>
        """
        func sheet(_ id: UInt8, _ name: String) -> [UInt8] {
            let text = name.utf16.flatMap { [UInt8($0), UInt8(0)] }
            return [0x9C, 1, UInt8(18 + text.count), 0, 0, 0, 0, id, 0, 0, 0, 1, 0, 0, 0, id, 0,
                    UInt8(name.utf16.count), 0, 0, 0] + text
        }
        var book = sheet(114, "Result") + sheet(99, "Plot") + sheet(115, "Bill's Data")
        book += [0xE3, 2, 6, 1, 0, 0, 0, 120, 0, 0xE5, 2, 0, 0xEA, 2, 40, 3, 0, 0, 0]
        for (bookID, index): (UInt8, UInt8) in [(0, 2), (1, 1), (1, 2)] {
            book += [bookID, 0, 0, 0, index, 0, 0, 0, index, 0, 0, 0]
        }
        var cells: [UInt8] = [0x91, 1, 0, 0, 4, 0, 0, 0, 0]
        for column in UInt8(0)...3 {
            var tokens: [UInt8] = [0x5A, column, 0, 0, 0, 0, 0, 0, 0xC0]
            if column == 3 {
                tokens = [0x3B, 2, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0x19, 0x10, 0, 0]
            }
            cells += [9, UInt8(26 + tokens.count), column, 0, 0, 0, 0, 0, 0, 0]
            cells += withUnsafeBytes(of: Double(42).bitPattern.littleEndian, Array.init)
            cells += [0, 0, UInt8(tokens.count), 0, 0, 0] + tokens + [0, 0, 0, 0]
        }
        var workbook = try XLSBReader.workbook(from: [
            "xl/workbook.bin": Data(book), "xl/_rels/workbook.bin.rels": Data(links.utf8),
            "xl/worksheets/result.bin": Data(cells + [0x92, 1, 0]),
            "xl/worksheets/source.bin": Data([0x91, 1, 0, 0x92, 1, 0]),
        ])
        #expect(workbook.sheets[0][a1].formula == nil)
        #expect(workbook.sheets[0][a1].value == .number(42))
        #expect(workbook.sheets[0][CellAddress(a1: "B1")!].formula == nil)
        workbook.sheets[1][a1].value = .number(7)
        workbook.sheets[1][CellAddress(a1: "A2")!].value = .number(5)
        workbook.recalculate()
        let saved = try XLSXReader.workbook(from: XLSXWriter.data(from: workbook))
        #expect(saved.sheets[0][CellAddress(a1: "C1")!].formula == "'Bill''s Data'!A1")
        #expect(saved.sheets[0][CellAddress(a1: "C1")!].value == .number(7))
        #expect(saved.sheets[0][CellAddress(a1: "D1")!].value == .number(12))
    }

    @Test("Binary shared formulas follow the destination cell across the full Excel grid")
    func sharedReferences() {
        let tokens: [UInt8] = [0x4C, 0xFF, 0xFF, 0x0F, 0, 0xFF, 0xFF]
        #expect(XLSReader.binaryFormula(tokens[...], at: CellAddress(a1: "B2")!) == "A1")
        #expect(XLSReader.binaryFormula(tokens[...], at: CellAddress(a1: "XFD100000")!) == "XFC99999")
        let fixed: [UInt8] = [0x4C, 3, 0, 0, 0, 0xFF, 0x7F]
        #expect(XLSReader.binaryFormula(fixed[...], at: CellAddress(a1: "B2")!) == "A$4")
    }

    @Test("Each kind of file is told apart by what it holds")
    func kinds() throws {
        #expect(try WorkbookImport.open(try plain()).origin == .workbook)
        let ods = try OpenDocumentTests().package("<table:table table:name=\"One\"/>")
        #expect(try WorkbookImport.open(ods).origin == .openDocument)
        let legacy = try WorkbookImport.open(try LegacyWorkbookTests().book())
        #expect(legacy.origin == .legacyWorkbook)
        #expect(legacy.workbook.sheets.map(\.name) == ["First", "Second"])
        #expect(throws: WorkbookImport.Failure.tooOld) {
            try WorkbookImport.open(try LegacyWorkbookTests().book(version: 0x0500))
        }
        #expect(throws: WorkbookImport.Failure.unsupportedLock) {
            try WorkbookImport.open(try LegacyWorkbookTests().book(locked: true))
        }
    }

    @Test("A locked workbook opens with its password and is locked again on save")
    func locked() throws {
        let locked = try OfficeEncryption.locked(try plain(), password: "open sesame")
        #expect(WorkbookImport.isLocked(locked))
        #expect(!WorkbookImport.isLocked(try plain()))
        #expect(throws: WorkbookImport.Failure.passwordNeeded) { try WorkbookImport.open(locked) }
        #expect(throws: WorkbookImport.Failure.wrongPassword) { try WorkbookImport.open(locked, password: "no") }
        let opened = try WorkbookImport.open(locked, password: "open sesame")
        #expect(opened.password == "open sesame")
        #expect(opened.workbook.sheets[0][a1].value == .text("kept"))

        let saved = try WorkbookImport.data(from: opened.workbook, password: opened.password)
        #expect(WorkbookImport.isLocked(saved))
        #expect(try WorkbookImport.open(saved, password: "open sesame").workbook.sheets[0][a1].value == .text("kept"))
        #expect(!WorkbookImport.isLocked(try WorkbookImport.data(from: opened.workbook, password: nil)))
    }

    @Test("A locked file waits for its password, and is left alone until it has it")
    func lockedFile() throws {
        let locked = try OfficeEncryption.locked(try plain(), password: "pw")
        var file = try WorkbookFile(file: wrapper(locked, named: "Book.xlsx"), contentType: .openXMLWorkbook)
        #expect(file.isLocked)
        let untouched = try file.fileWrapper(contentType: .openXMLWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(untouched.regularFileContents == locked)

        #expect(throws: WorkbookImport.Failure.wrongPassword) { try file.unlock(with: "nope") }
        #expect(file.isLocked)
        try file.unlock(with: "pw")
        #expect(!file.isLocked)
        #expect(file.password == "pw")
        #expect(file.workbook.sheets[0][a1].value == .text("kept"))

        let saved = try file.fileWrapper(contentType: .openXMLWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(WorkbookImport.isLocked(saved.regularFileContents ?? Data()))
        file.password = nil
        let open = try file.fileWrapper(contentType: .openXMLWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(try XLSXReader.workbook(from: open.regularFileContents ?? Data()).sheets[0][a1].value == .text("kept"))
    }

    @Test("Asked for a password, a file opens once the right one is given")
    func asking() throws {
        let locked = try OfficeEncryption.locked(try plain(), password: "pw")
        var answers = ["wrong", "pw"]
        var wrongs: [Bool] = []
        let file = try WorkbookFile(file: wrapper(locked, named: "Book.xlsx"), contentType: .openXMLWorkbook) { wasWrong in
            wrongs.append(wasWrong)
            return answers.removeFirst()
        }
        #expect(wrongs == [false, true])
        #expect(!file.isLocked)
        #expect(file.password == "pw")
        #expect(throws: CocoaError.self) {
            try WorkbookFile(file: wrapper(locked, named: "Book.xlsx"), contentType: .openXMLWorkbook) { _ in nil }
        }
    }

    @Test("A template, .ods or .xls file is read, and never written over")
    func imported() throws {
        let legacy = try LegacyWorkbookTests().book()
        var file = try WorkbookFile(file: wrapper(legacy, named: "Old.xls"), contentType: .legacyWorkbook)
        #expect(file.isImported)
        file.workbook.sheets[0][a1].value = .text("changed")
        let same = try file.fileWrapper(contentType: .legacyWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(same.regularFileContents == legacy)
        let converted = try file.fileWrapper(contentType: .openXMLWorkbook, existing: nil, exportSheetIndex: 0)
        #expect(try XLSXReader.workbook(from: converted.regularFileContents ?? Data()).sheets[0][a1].value == .text("changed"))
        file.finishImport()
        #expect(!file.isImported)

        let template = try WorkbookFile(file: wrapper(try plain(), named: "Form.xltx"), contentType: .workbookTemplate)
        #expect(template.isImported)
        #expect(template.workbook.sheets[0][a1].value == .text("kept"))
        let ods = try OpenDocumentTests().package("<table:table table:name=\"One\"/>")
        #expect(try WorkbookFile(file: wrapper(ods, named: "Sheet.ods"), contentType: .openDocumentSpreadsheet).isImported)
    }
}
