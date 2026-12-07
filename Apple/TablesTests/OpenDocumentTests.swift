import Foundation
import Testing
@testable import TablesEngine

@Suite("OpenDocument spreadsheets")
struct OpenDocumentTests {
    private func at(_ name: String) -> CellAddress { CellAddress(a1: name)! }

    func package(_ tables: String, styles: String = "") throws -> Data {
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" \
        xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" \
        xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" \
        xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" \
        xmlns:number="urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0" office:version="1.3">\
        <office:automatic-styles>\(styles)</office:automatic-styles>\
        <office:body><office:spreadsheet>\(tables)</office:spreadsheet></office:body></office:document-content>
        """
        return try ZipArchive.archive(entries: [
            ("mimetype", Data("application/vnd.oasis.opendocument.spreadsheet".utf8)),
            ("content.xml", Data(content.utf8)),
        ])
    }

    @Test("Values of every kind are read, with the formats their kinds imply")
    func values() throws {
        let data = try package("""
        <table:table table:name="Data"><table:table-row>\
        <table:table-cell office:value-type="string"><text:p>Name</text:p></table:table-cell>\
        <table:table-cell office:value-type="float" office:value="12.5"><text:p>12.5</text:p></table:table-cell>\
        <table:table-cell office:value-type="percentage" office:value="0.25"><text:p>25%</text:p></table:table-cell>\
        <table:table-cell office:value-type="currency" office:value="9.99" office:currency="USD"><text:p>$9.99</text:p></table:table-cell>\
        <table:table-cell office:value-type="date" office:date-value="2024-01-15"><text:p>15/01/24</text:p></table:table-cell>\
        <table:table-cell office:value-type="date" office:date-value="2024-01-15T18:00:00"><text:p>x</text:p></table:table-cell>\
        <table:table-cell office:value-type="time" office:time-value="PT06H30M00S"><text:p>06:30</text:p></table:table-cell>\
        <table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>TRUE</text:p></table:table-cell>\
        <table:table-cell/>\
        <table:table-cell office:value-type="string"><text:p>two</text:p><text:p>lines</text:p></table:table-cell>\
        </table:table-row></table:table>
        """)
        let workbook = try ODSReader.workbook(from: data)
        let sheet = workbook.sheets[0]
        let day = FormulaDates.serial(year: 2024, month: 1, day: 15)
        #expect(sheet.name == "Data")
        #expect(sheet[at("A1")].value == .text("Name"))
        #expect(sheet[at("B1")].value == .number(12.5))
        #expect(sheet[at("C1")].value == .number(0.25))
        #expect(sheet[at("C1")].style.numberFormat == NumberFormatPreset.percent.code)
        #expect(sheet[at("D1")].style.numberFormat == NumberFormatPreset.currency.code)
        #expect(sheet[at("E1")].value == .number(day))
        #expect(sheet[at("E1")].style.numberFormat == NumberFormatPreset.date.code)
        #expect(sheet[at("F1")].value == .number(day + 0.75))
        #expect(sheet[at("F1")].style.numberFormat == NumberFormatPreset.dateTime.code)
        #expect(sheet[at("G1")].value == .number(6.5 / 24))
        #expect(sheet[at("H1")].value == .boolean(true))
        #expect(sheet.cells[at("I1")] == nil)
        #expect(sheet[at("J1")].value == .text("two\nlines"))
    }

    @Test("Formulas are rewritten from OpenFormula and worked out")
    func formulas() throws {
        #expect(ODSReader.translated("of:=SUM([.A1:.B2];[.C3])") == "SUM(A1:B2,C3)")
        #expect(ODSReader.translated("of:=[$Sheet2.$A$1]+[$'My Sheet'.B2:.C3]") == "Sheet2!$A$1+'My Sheet'!B2:C3")
        #expect(ODSReader.translated("of:=IF([.A1]>1;\"a;b\";\"[.x]\")") == "IF(A1>1,\"a;b\",\"[.x]\")")
        #expect(ODSReader.translated("of:=SUM({1;2|3;4})") == "SUM({1,2;3,4})")
        #expect(ODSReader.translated("of:=COM.MICROSOFT.IFS([.A1]>1;1)") == "IFS(A1>1,1)")
        #expect(ODSReader.translated("plain text") == nil)
        // A maker's prefix inside text is text, and a bracket inside a quoted sheet name is part of the name.
        #expect(ODSReader.translated("of:=IF([.A1]=\"COM.MICROSOFT.X\";1;2)") == "IF(A1=\"COM.MICROSOFT.X\",1,2)")
        #expect(ODSReader.translated("of:=ORG.OPENOFFICE.ERRORTYPE([.A1])+COM.MICROSOFT.XOR(1;0)") == "ERRORTYPE(A1)+XOR(1,0)")
        #expect(ODSReader.translated("of:=SUM([$'a]b'.A1:.B2])") == "SUM('a]b'!A1:B2)")

        let data = try package("""
        <table:table table:name="One"><table:table-row>\
        <table:table-cell office:value-type="float" office:value="2"/>\
        <table:table-cell office:value-type="float" office:value="3"/>\
        <table:table-cell table:formula="of:=SUM([.A1:.B1])*[$Two.A1]" office:value-type="float" office:value="0"/>\
        </table:table-row></table:table>\
        <table:table table:name="Two"><table:table-row>\
        <table:table-cell office:value-type="float" office:value="10"/></table:table-row></table:table>
        """)
        let workbook = try ODSReader.workbook(from: data)
        #expect(workbook.sheets.map(\.name) == ["One", "Two"])
        #expect(workbook.sheets[0][at("C1")].formula == "SUM(A1:B1)*Two!A1")
        #expect(workbook.sheets[0][at("C1")].value == .number(50))
    }

    @Test("Repeats, merged cells, sizes, hidden lines and formatting come through")
    func layout() throws {
        let styles = """
        <style:style style:name="co1" style:family="table-column"><style:table-column-properties style:column-width="2.54cm"/></style:style>\
        <style:style style:name="ro1" style:family="table-row"><style:table-row-properties style:row-height="0.5in"/></style:style>\
        <number:number-style style:name="N2"><number:number number:decimal-places="2" number:min-integer-digits="1" number:grouping="true"/></number:number-style>\
        <style:style style:name="ce1" style:family="table-cell" style:data-style-name="N2">\
        <style:table-cell-properties fo:background-color="#ffcc00"/>\
        <style:paragraph-properties fo:text-align="center"/>\
        <style:text-properties fo:font-weight="bold" fo:font-style="italic" fo:color="#112233" fo:font-size="14pt"/></style:style>
        """
        let data = try package("""
        <table:table table:name="Layout">\
        <table:table-column table:style-name="co1" table:number-columns-repeated="2"/>\
        <table:table-column table:visibility="collapse"/>\
        <table:table-column table:number-columns-repeated="16381"/>\
        <table:table-row table:style-name="ro1">\
        <table:table-cell table:style-name="ce1" office:value-type="float" office:value="1234.5" \
        table:number-columns-spanned="2" table:number-rows-spanned="2"/><table:covered-table-cell/>\
        <table:table-cell office:value-type="string" table:number-columns-repeated="3"><text:p>x</text:p></table:table-cell>\
        </table:table-row>\
        <table:table-row table:number-rows-repeated="3"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>\
        <table:table-row table:visibility="collapse" table:number-rows-repeated="2">\
        <table:table-cell office:value-type="float" office:value="7"/></table:table-row>\
        <table:table-row table:number-rows-repeated="1048570"><table:table-cell table:style-name="ce1" table:number-columns-repeated="16384"/></table:table-row>\
        </table:table>
        """, styles: styles)
        let sheet = try ODSReader.workbook(from: data).sheets[0]
        let first = sheet[at("A1")]
        #expect(first.value == .number(1234.5))
        #expect(first.style.isBold && first.style.isItalic)
        #expect(first.style.fontSize == 14)
        #expect(first.style.textColorHex == "FF112233")
        #expect(first.style.fillColorHex == "FFFFCC00")
        #expect(first.style.horizontalAlignment == .center)
        #expect(first.style.numberFormat == "#,##0.00")
        #expect(sheet.mergedRanges == [CellRange(start: at("A1"), end: at("B2"))])
        #expect(["C1", "D1", "E1"].allSatisfy { sheet[at($0)].value == .text("x") })
        #expect(sheet[at("A5")].value == .number(7))
        #expect(sheet[at("A6")].value == .number(7))
        #expect(sheet.hiddenRows == [4, 5])
        #expect(sheet.hiddenColumns == [2])
        #expect(sheet.columnWidths[0] == 72)
        #expect(sheet.columnWidths[1] == 72)
        #expect(sheet.rowHeights[0] == 36)
        // The formatting painted down to the last row is not a million rows of cells.
        #expect(sheet.rowCount == Worksheet.defaultRowCount)
        #expect(sheet.cells.count == 6)
    }

    @Test("Anything that is not a spreadsheet is refused")
    func refusals() throws {
        #expect(throws: (any Error).self) { try ODSReader.workbook(from: Data("nope".utf8)) }
        let empty = try ZipArchive.archive(entries: [("content.xml", Data("<a/>".utf8))])
        #expect(throws: ODSReader.Failure.self) { try ODSReader.workbook(from: empty) }
        #expect(ODSReader.isSpreadsheet(["mimetype": Data("application/vnd.oasis.opendocument.spreadsheet".utf8)]))
        #expect(!ODSReader.isSpreadsheet(["[Content_Types].xml": Data(), "content.xml": Data()]))
    }

    @Test("Text between spans keeps its place")
    func mixedText() throws {
        let data = try package("""
        <table:table table:name="T"><table:table-row>\
        <table:table-cell office:value-type="string"><text:p>a<text:span>b</text:span>c<text:s text:c="2"/>d\
        <text:span>e<text:line-break/>f</text:span></text:p></table:table-cell>\
        <table:table-cell office:value-type="string" office:date-value=""><text:p><text:span>x</text:span>y</text:p></table:table-cell>\
        <table:table-cell office:value-type="date" office:date-value=""/>\
        </table:table-row></table:table>
        """)
        let sheet = try ODSReader.workbook(from: data).sheets[0]
        #expect(sheet[at("A1")].value == .text("abc  de\nf"))
        #expect(sheet[at("B1")].value == .text("xy"))
        #expect(sheet.cells[at("C1")] == nil)
    }

    @Test("A time's decimal places are kept to what a format holds")
    func secondPlaces() throws {
        let styles = """
        <number:time-style style:name="T1"><number:minutes/><number:text>:</number:text>\
        <number:seconds number:style="long" number:decimal-places="2000000000"/></number:time-style>\
        <style:style style:name="ce1" style:family="table-cell" style:data-style-name="T1"/>
        """
        let data = try package("""
        <table:table table:name="T"><table:table-row>\
        <table:table-cell table:style-name="ce1" office:value-type="time" office:time-value="PT1M2.5S"/>\
        </table:table-row></table:table>
        """, styles: styles)
        let sheet = try ODSReader.workbook(from: data).sheets[0]
        #expect(sheet[at("A1")].style.numberFormat == "m:ss." + String(repeating: "0", count: 30))
    }

    @Test("Durations may be negative or run past a day")
    func durations() {
        #expect(ODSReader.fraction(ofDuration: "PT06H30M00S") == 6.5 / 24)
        #expect(ODSReader.fraction(ofDuration: "-PT1H30M0S") == -1.5 / 24)
        #expect(ODSReader.fraction(ofDuration: "P1DT2H") == 26.0 / 24)
        #expect(ODSReader.fraction(ofDuration: "PT0,5S") == 0.5 / 86_400)
        #expect(ODSReader.fraction(ofDuration: "P1M") == nil)
        #expect(ODSReader.fraction(ofDuration: "1:30") == nil)
    }

    @Test("Styles inherit from ones the file writes later, and a circle of them ends")
    func laterParents() throws {
        let styles = """
        <style:style style:name="ce2" style:family="table-cell" style:parent-style-name="ce9">\
        <style:text-properties fo:font-style="italic"/></style:style>\
        <style:style style:name="ce9" style:family="table-cell" style:parent-style-name="ce8">\
        <style:table-cell-properties fo:background-color="#ffcc00"/></style:style>\
        <style:style style:name="ce8" style:family="table-cell"><style:text-properties fo:font-weight="bold"/></style:style>\
        <style:style style:name="loop1" style:family="table-cell" style:parent-style-name="loop2">\
        <style:text-properties fo:font-weight="bold"/></style:style>\
        <style:style style:name="loop2" style:family="table-cell" style:parent-style-name="loop1"/>
        """
        let data = try package("""
        <table:table table:name="T"><table:table-row>\
        <table:table-cell table:style-name="ce2" office:value-type="float" office:value="1"/>\
        <table:table-cell table:style-name="loop1" office:value-type="float" office:value="3"/>\
        </table:table-row></table:table>
        """, styles: styles)
        let sheet = try ODSReader.workbook(from: data).sheets[0]
        let first = sheet[at("A1")].style
        #expect(first.isItalic && first.isBold && first.fillColorHex == "FFFFCC00")
        #expect(sheet[at("B1")].style.isBold)
    }

    @Test("Cells take their column's style where they have none of their own")
    func columnStyles() throws {
        let styles = """
        <style:style style:name="ce2" style:family="table-cell">\
        <style:table-cell-properties fo:background-color="#ffcc00"/>\
        <style:text-properties fo:font-style="italic"/></style:style>\
        <style:style style:name="ce8" style:family="table-cell"><style:text-properties fo:font-weight="bold"/></style:style>\
        <style:style style:name="plain" style:family="table-cell"/>
        """
        let data = try package("""
        <table:table table:name="T">\
        <table:table-column table:default-cell-style-name="ce2"/>\
        <table:table-column table:default-cell-style-name="ce8" table:number-columns-repeated="2"/>\
        <table:table-row>\
        <table:table-cell office:value-type="float" office:value="1"/>\
        <table:table-cell office:value-type="float" office:value="2" table:number-columns-repeated="3"/>\
        </table:table-row>\
        <table:table-row>\
        <table:table-cell table:style-name="plain"/><table:table-cell/>\
        </table:table-row></table:table>
        """, styles: styles)
        let sheet = try ODSReader.workbook(from: data).sheets[0]
        let first = sheet[at("A1")].style
        #expect(first.isItalic && first.fillColorHex == "FFFFCC00")
        #expect(sheet[at("B1")].style.isBold && !sheet[at("B1")].style.isItalic)
        #expect(sheet[at("C1")].style.isBold)
        #expect(!sheet[at("D1")].style.isBold)
        // An empty cell shows its column's style, unless it has one of its own that differs.
        #expect(sheet[at("A9")].style.fillColorHex == "FFFFCC00")
        #expect(sheet[at("A2")].style.fillColorHex == nil)
        #expect(sheet[at("B2")].style.isBold)
        #expect(sheet.cells[at("B2")] == nil)
    }

    @Test("A few bytes asking for billions of cells get only as many as the limit allows")
    func repeatLimit() throws {
        let data = try package("""
        <table:table table:name="Bomb">\
        <table:table-row table:number-rows-repeated="1048576">\
        <table:table-cell office:value-type="float" office:value="1" table:number-columns-repeated="16384"/>\
        </table:table-row></table:table>\
        <table:table table:name="After"><table:table-row>\
        <table:table-cell office:value-type="float" office:value="2" table:number-columns-repeated="3"/>\
        </table:table-row></table:table>
        """)
        let workbook = try ODSReader.workbook(from: try ZipArchive.entries(in: data), repeatedCellLimit: 1_000)
        #expect(workbook.sheets[0].cells.count == 1_001)
        #expect(workbook.sheets[0][at("A1")].value == .number(1))
        // The limit is the workbook's, so a later sheet keeps only what its file wrote out.
        #expect(workbook.sheets[1].cells.count == 1)
    }
}
