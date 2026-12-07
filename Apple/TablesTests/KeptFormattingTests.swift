import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Tables
@testable import TablesEngine
@testable import TablesMacros

/// Covers formatting that has to outlive a cell's content: a font carried by
/// runs, and the style of a cell that text is pasted over.
@MainActor
@Suite("Kept formatting", .serialized)
struct KeptFormattingTests {
    private func address(_ text: String) -> CellAddress {
        CellAddress(a1: text)!
    }

    /// Text set whole in one bold red run, as Excel writes a cell whose
    /// font was changed while editing it.
    private func allBold(_ text: String) -> Cell {
        var font = RunFont()
        font.isBold = true
        font.colorHex = "FFFF0000"
        font.fontSize = 14
        return Cell(value: .text(text), richText: RichText(runs: [TextRun(text: text, font: font)]))
    }

    private func boldEnding(_ start: String, _ end: String) -> Cell {
        var bold = RunFont()
        bold.isBold = true
        return Cell(
            value: .text(start + end),
            richText: RichText(runs: [TextRun(text: start), TextRun(text: end, font: bold)])
        )
    }

    private func isBoldRed(_ style: CellStyle) -> Bool {
        style.isBold && style.textColorHex == "FFFF0000" && style.fontSize == 14
    }

    @Test("A font every run shares becomes the cell's when the text goes")
    func uniformRunsLeaveTheirFont() {
        var number = allBold("Total")
        number.value = .number(12)
        #expect(number.richText == nil)
        #expect(isBoldRed(number.style))

        var cleared = allBold("Total")
        cleared.value = .empty
        cleared.formula = nil
        #expect(isBoldRed(cleared.style))

        var computed = allBold("Total")
        computed.formula = "A2"
        #expect(isBoldRed(computed.style))

        var mixed = boldEnding("very ", "bold")
        mixed.value = .number(12)
        #expect(mixed.style == .default)

        // Until then the cell's own style is as the file had it.
        #expect(allBold("Total").style == .default)
    }

    @Test("Typing over text in one font keeps that font")
    func typingKeepsUniformFont() {
        let rich = allBold("Total")
        #expect(isBoldRed(CellInputParser.cell(from: "12", replacing: rich).style))
        #expect(isBoldRed(CellInputParser.cell(from: "=A2", replacing: rich).style))
        #expect(isBoldRed(CellInputParser.cell(from: "", replacing: rich).style))

        let retyped = CellInputParser.cell(from: "Sum", replacing: rich)
        #expect(retyped.richText?.uniformFont?.isBold == true)
        #expect(retyped.style == .default)
    }

    @Test("Clearing contents keeps the font of text in one run")
    func clearingKeepsUniformFont() {
        var workbook = Workbook()
        workbook.sheets[0][address("A1")] = allBold("Total")
        let state = EditorState()
        state.activeSheetID = workbook.sheets[0].id
        state.clearContents(in: &workbook)
        #expect(workbook.sheets[0][address("A1")].isBlank)
        #expect(isBoldRed(workbook.sheets[0][address("A1")].style))
    }

    @Test("Replacing text keeps the runs around the change")
    func replaceKeepsRuns() {
        var workbook = Workbook()
        workbook.sheets[0][address("A1")] = boldEnding("very ", "bold")
        workbook.sheets[0][address("A2")] = allBold("Total 1")
        workbook.replaceAll("very", with: "so")
        workbook.replaceAll("Total 1", with: "5", options: FindOptions(matchesWholeCell: true))

        let bold = boldEnding("", "x").richText!.runs[1].font
        #expect(workbook.sheets[0][address("A1")].richText?.runs
            == [TextRun(text: "so "), TextRun(text: "bold", font: bold)])
        #expect(workbook.sheets[0][address("A2")].value == .number(5))
        #expect(isBoldRed(workbook.sheets[0][address("A2")].style))
    }

    @Test("A macro writing text keeps the runs around the change")
    func macroWriteKeepsRuns() throws {
        var sheet = Worksheet(name: "S")
        sheet[address("A1")] = boldEnding("very ", "bold")
        sheet[address("A2")] = allBold("Total")
        let host = VBAExcelHost(workbook: Workbook(sheets: [sheet]), name: "Book.xlsm")
        let interpreter = try VBAInterpreter(modules: [], host: host)
        try host.write(.string("very bald"), to: address("A1"), in: &sheet, interpreter: interpreter)
        try host.write(.double(3), to: address("A2"), in: &sheet, interpreter: interpreter)

        #expect(sheet[address("A1")].richText?.runs.map(\.text) == ["very ", "bald"])
        #expect(isBoldRed(sheet[address("A2")].style))
    }

    @Test("Shortcuts setting text keeps the runs around the change")
    func automationKeepsRuns() throws {
        var workbook = Workbook()
        workbook.sheets[0][address("A1")] = boldEnding("very ", "bold")
        workbook.sheets[0][address("A2")] = allBold("Total")
        try WorkbookAutomation.setCell("very bald", at: address("A1"), sheet: 0, in: &workbook)
        try WorkbookAutomation.setCell("3", at: address("A2"), sheet: 0, in: &workbook)
        try WorkbookAutomation.fill(CellRange(address("B1")), with: "x", sheet: 0, in: &workbook)

        #expect(workbook.sheets[0][address("A1")].richText?.runs.map(\.text) == ["very ", "bald"])
        #expect(isBoldRed(workbook.sheets[0][address("A2")].style))
        #expect(workbook.sheets[0][address("B1")].value == .text("x"))
    }

    #if canImport(UIKit)
    @Test("Text pasted from another app takes the formatting of the cells it lands in")
    func plainTextPasteKeepsFormatting() {
        var workbook = Workbook()
        var styled = Cell(value: .number(1))
        styled.style.fillColorHex = "FFFFFF00"
        styled.style.isItalic = true
        styled.style.numberFormat = "0.00"
        workbook.sheets[0][address("A1")] = styled
        workbook.sheets[0][address("B1")] = allBold("Total")
        let state = EditorState()
        state.activeSheetID = workbook.sheets[0].id

        UIPasteboard.general.string = "2.5\tSum\tplain"
        state.selection = CellRange(address("A1"))
        state.paste(in: &workbook)

        let pasted = workbook.sheets[0]
        #expect(pasted[address("A1")].value == .number(2.5))
        #expect(pasted[address("A1")].style == styled.style)
        #expect(pasted[address("B1")].value == .text("Sum"))
        #expect(pasted[address("B1")].richText == nil)
        #expect(isBoldRed(pasted[address("B1")].style))
        #expect(pasted[address("C1")].style == .default)
    }
    #endif
}
