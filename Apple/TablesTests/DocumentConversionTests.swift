import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Saving a copy of a file Tables only reads")
struct DocumentConversionTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("A macro-enabled template's copy is an .xlsm that keeps its macros")
    func keepsMacros() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var workbook = Workbook()
        try workbook.createMacroProject()
        let template = folder.appendingPathComponent("Budget.xltm")
        try Data("template".utf8).write(to: template)

        #expect(DocumentConversion.copyTarget(for: workbook) == .macroEnabledWorkbook)
        let copy = try await DocumentConversion.saveCopy(of: workbook, besideFileAt: template)
        #expect(copy.lastPathComponent == "Budget.xlsm")
        #expect(try XLSXReader.workbook(from: Data(contentsOf: copy)).hasMacros)
        #expect(try Data(contentsOf: template) == Data("template".utf8))
    }

    @Test("A legacy workbook's copy is an .xlsx beside it, and the file stays as it was")
    func leavesTheFile() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var workbook = Workbook()
        workbook.sheets[0][CellAddress(row: 0, column: 0)].value = .number(7)
        let legacy = folder.appendingPathComponent("Ledger.xls")
        try Data("legacy".utf8).write(to: legacy)
        try Data().write(to: folder.appendingPathComponent("Ledger.xlsx"))

        #expect(DocumentConversion.copyTarget(for: workbook) == .workbook)
        let copy = try await DocumentConversion.saveCopy(of: workbook, besideFileAt: legacy)
        #expect(copy.lastPathComponent == "Ledger 2.xlsx")
        #expect(try XLSXReader.workbook(from: Data(contentsOf: copy)).sheets[0][CellAddress(row: 0, column: 0)].value == .number(7))
        #expect(try Data(contentsOf: legacy) == Data("legacy".utf8))
    }
}
