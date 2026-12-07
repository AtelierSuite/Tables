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
}
