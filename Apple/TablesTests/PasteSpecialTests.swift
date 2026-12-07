import Foundation
import Testing
@testable import TablesEngine

@Suite("Paste Special and clipboard HTML")
struct PasteSpecialTests {
    private func at(_ reference: String) -> CellAddress { CellAddress(a1: reference)! }

    private func source() -> (cells: [[Cell]], origin: CellAddress) {
        var bold = CellStyle.default
        bold.isBold = true
        bold.fillColorHex = "FFFFCC00"
        let cells = [
            [Cell(value: .number(1), style: bold), Cell(value: .number(2))],
            [Cell(), Cell(value: .number(3), formula: "A1+B1")],
        ]
        return (cells, at("A1"))
    }

    private func target() -> Worksheet {
        var sheet = Worksheet(name: "Sheet1")
        var italic = CellStyle.default
        italic.isItalic = true
        for reference in ["D1", "E1", "D2", "E2", "D3"] {
            sheet[at(reference)] = Cell(value: .text("old"), style: italic)
        }
        return sheet
    }

    @Test("Values alone keep the formatting they land on and leave formulas behind")
    func values() {
        var sheet = target()
        let (cells, origin) = source()
        let pasted = sheet.paste(cells, from: origin, at: at("D1"), options: PasteOptions(part: .values))
        #expect(pasted == CellRange(start: at("D1"), end: at("E2")))
        #expect(sheet[at("D1")].value == .number(1))
        #expect(sheet[at("D1")].style.isItalic)
        #expect(!sheet[at("D1")].style.isBold)
        #expect(sheet[at("E2")].value == .number(3))
        #expect(sheet[at("E2")].formula == nil)
        #expect(sheet[at("D2")].value == .empty)
    }

    @Test("Formatting alone leaves what the cells hold")
    func formats() {
        var sheet = target()
        let (cells, origin) = source()
        sheet.paste(cells, from: origin, at: at("D1"), options: PasteOptions(part: .formats))
        #expect(sheet[at("D1")].value == .text("old"))
        #expect(sheet[at("D1")].style.isBold)
        #expect(sheet[at("D1")].style.fillColorHex == "FFFFCC00")
        #expect(!sheet[at("E1")].style.isItalic)
    }

    @Test("Formulas come with their references moved, into the formatting already there")
    func formulas() {
        var sheet = target()
        let (cells, origin) = source()
        sheet.paste(cells, from: origin, at: at("D1"), options: PasteOptions(part: .formulas))
        #expect(sheet[at("E2")].formula == "D1+E1")
        #expect(sheet[at("E2")].style.isItalic)
        #expect(!sheet[at("D1")].style.isBold)
    }

    @Test("Transposing turns rows into columns and moves each formula by its own distance")
    func transposed() {
        var sheet = target()
        let (cells, origin) = source()
        let pasted = sheet.paste(cells, from: origin, at: at("D1"), options: PasteOptions(transposes: true))
        #expect(pasted == CellRange(start: at("D1"), end: at("E2")))
        #expect(sheet[at("D2")].value == .number(2))
        #expect(sheet[at("E1")].value == .empty)
        #expect(sheet[at("E2")].formula == "D1+E1")
        #expect(sheet[at("D1")].style.isBold)
    }

    @Test("Skipping blanks leaves what was under an empty copied cell")
    func skippingBlanks() {
        var sheet = target()
        let (cells, origin) = source()
        sheet.paste(cells, from: origin, at: at("D1"), options: PasteOptions(skipsBlanks: true))
        #expect(sheet[at("D2")].value == .text("old"))
        #expect(sheet[at("D1")].value == .number(1))
    }

    @Test("Everything is pasted with comments when nothing is asked for")
    func everything() {
        var sheet = target()
        let (cells, origin) = source()
        let comment = CellComment(kind: .note, entries: [.init(author: "A", text: "note")])
        sheet.paste(cells, comments: [[comment, nil], [nil, nil]], from: origin, at: at("D1"))
        #expect(sheet[at("D1")].style.isBold)
        #expect(sheet[at("E2")].formula == "D1+E1")
        #expect(sheet.comments[at("D1")] == comment)
    }

    @Test("Brushed formatting repeats over a larger range and covers its own size from one cell")
    func paintFormats() {
        var bold = CellStyle.default
        bold.isBold = true
        var sheet = target()
        sheet.paintFormats([[bold, .default]], over: CellRange(start: at("C1"), end: at("E2")))
        #expect(sheet[at("C1")].style.isBold)
        #expect(!sheet[at("D1")].style.isBold)
        #expect(sheet[at("E2")].style.isBold)
        #expect(sheet[at("D1")].value == .text("old"))

        var other = target()
        other.paintFormats([[bold, bold]], over: CellRange(at("C3")))
        #expect(other[at("C3")].style.isBold)
        #expect(other[at("D3")].style.isBold)
        #expect(!other[at("E3")].style.isBold)
    }

    @Test("Copied cells are written as an HTML table with their formatting")
    func writesHTML() {
        var sheet = Worksheet(name: "Sheet1")
        var style = CellStyle.default
        style.isBold = true
        style.textColorHex = "FFFF0000"
        style.fillColorHex = "FFFFCC00"
        sheet[at("A1")] = Cell(value: .text("a<b"), style: style)
        sheet[at("B1")] = Cell(value: .number(2))
        let html = ClipboardHTML.html(for: CellRange(start: at("A1"), end: at("B1")), in: sheet)
        #expect(html == "<table><tr><td style=\"font-weight:bold;color:#FF0000;background-color:#FFCC00\">a&lt;b</td>"
            + "<td>2</td></tr></table>")
    }

    @Test("An HTML table is read back with bold, colours, alignment, entities and spans")
    func readsHTML() throws {
        let html = """
        <html><head><style><!-- td {padding:0} .xl65 {font-weight:700; background:#FFCC00;} --></style></head>
        <body><p>Before</p><table>
        <tr><th>Name</th><td class=xl65 align=right>1,200</td><td colspan="2">wide</td></tr>
        <tr><td style="color: rgb(255, 0, 0); font-style: italic">A &amp; B<br>next</td>
        <td><b>bold</b> <span style="text-decoration:underline">u</span></td><td>&#165;5</td></tr>
        </table><table><tr><td>second</td></tr></table></body></html>
        """
        let cells = try #require(ClipboardHTML.cells(from: html) { _, _ in .default })
        #expect(cells.count == 2)
        #expect(cells.map(\.count) == [4, 4])
        #expect(cells[0][0].value == .text("Name"))
        #expect(cells[0][0].style.isBold)
        #expect(cells[0][1].value == .number(1200))
        #expect(cells[0][1].style.isBold)
        #expect(cells[0][1].style.fillColorHex == "FFFFCC00")
        #expect(cells[0][1].style.horizontalAlignment == .trailing)
        #expect(cells[0][2].value == .text("wide"))
        #expect(cells[0][3].value == .empty)
        #expect(cells[1][0].value == .text("A & B\nnext"))
        #expect(cells[1][0].style.textColorHex == "FFFF0000")
        #expect(cells[1][0].style.isItalic)
        #expect(cells[1][1].value == .text("bold u"))
        #expect(cells[1][1].style.isBold)
        #expect(cells[1][1].style.isUnderlined)
        #expect(cells[1][2].value == .text("¥5") || cells[1][2].value == .number(5))
        #expect(ClipboardHTML.cells(from: "<p>no table</p>") { _, _ in .default } == nil)
    }

    @Test("What is written as HTML is read back the same")
    func roundTrip() throws {
        var sheet = Worksheet(name: "Sheet1")
        var style = CellStyle.default
        style.isItalic = true
        style.isStruckThrough = true
        style.horizontalAlignment = .center
        sheet[at("A1")] = Cell(value: .text("x"), style: style)
        sheet[at("A2")] = Cell(value: .text("two\nlines"))
        let html = try #require(ClipboardHTML.html(for: CellRange(start: at("A1"), end: at("A2")), in: sheet))
        let cells = try #require(ClipboardHTML.cells(from: html) { _, _ in .default })
        #expect(cells[0][0].style.isItalic)
        #expect(cells[0][0].style.isStruckThrough)
        #expect(cells[0][0].style.horizontalAlignment == .center)
        #expect(cells[1][0].value == .text("two\nlines"))
    }

    @Test("Values and formulas pasted onto spilled cells stay after a recalculation")
    func pastesOntoSpill() {
        for part in [PasteOptions.Part.values, .formulas] {
            var sheet = Worksheet(name: "Sheet1")
            sheet[at("A1")] = CellInputParser.cell(from: "=SEQUENCE(3)", inheriting: .default)
            var book = Workbook(sheets: [sheet])
            book.recalculate()
            #expect(book.sheets[0][at("A3")].isSpilled)
            var stale = book.sheets[0][at("A3")]
            stale.savedResultInputs = 7
            book.sheets[0].cells[at("A3")] = stale
            book.sheets[0].paste([[Cell(value: .number(9))]], at: at("A3"), options: PasteOptions(part: part))
            #expect(!book.sheets[0][at("A3")].isSpilled)
            #expect(book.sheets[0][at("A3")].savedResultInputs == nil)
            book.recalculate()
            #expect(book.sheets[0][at("A3")].value == .number(9))
            #expect(book.sheets[0][at("A1")].value == .error(.spill))
        }
    }

    @Test("Colours that show nothing or make no sense are read as none rather than trapping")
    func colours() {
        #expect(ClipboardHTML.color("rgb)foo(") == nil)
        #expect(ClipboardHTML.color("rgb(nan, 0, 0)") == nil)
        #expect(ClipboardHTML.color("rgb(1e400, -5, 12.4)") == "FFFF000C")
        #expect(ClipboardHTML.color("rgba(1, 2, 3, 0)") == nil)
        #expect(ClipboardHTML.color("#11223300") == nil)
        #expect(ClipboardHTML.color("#112233FF") == "FF112233")
        #expect(ClipboardHTML.color("#abc") == "FFAABBCC")
        let cells = ClipboardHTML.cells(from: "<table><tr><td style=\"color:rgb)foo(\">x</td></tr></table>") { _, _ in .default }
        #expect(cells?.first?.first?.value == .text("x"))
    }
}
