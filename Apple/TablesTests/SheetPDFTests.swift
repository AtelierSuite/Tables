#if canImport(UIKit)
import Foundation
import PDFKit
import Testing
@testable import Tables
@testable import TablesEngine

@Suite("Printing to PDF")
@MainActor
struct SheetPDFTests {
    private func workbook() -> Workbook {
        var sheet = Worksheet(name: "Sales")
        sheet.rowCount = 120
        for row in 0..<120 {
            sheet[CellAddress(row: row, column: 0)] = Cell(value: .text("Row \(row + 1)"))
            sheet[CellAddress(row: row, column: 1)] = Cell(value: .number(Double(row)))
        }
        var other = Worksheet(name: "Notes")
        other[CellAddress(row: 0, column: 0)] = Cell(value: .text("Remember"))
        return Workbook(sheets: [sheet, other])
    }

    @Test("A sheet longer than a page prints on several, with its cells and footer on them")
    func pages() throws {
        var book = workbook()
        var setup = book.printSetup(of: book.sheets[0].id)
        setup.page.footer = HeaderFooterText(center: "Page &P of &N")
        setup.titles = PrintTitles(rows: 0...0)
        book.setPrintSetup(setup, of: book.sheets[0].id)

        let data = SheetPDF.data(for: .sheet, of: book.sheets[0], in: book, fileName: "Sales.xlsx")
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount >= 2)
        let first = document.page(at: 0)?.string ?? ""
        let last = document.page(at: document.pageCount - 1)?.string ?? ""
        #expect(first.contains("Row 2"))
        #expect(first.contains("Page 1 of \(document.pageCount)"))
        #expect(last.contains("Row 120"))
        // The title row is on every page.
        #expect(last.contains("Row 1"))
        #expect(!first.contains("Row 120"))
    }

    @Test("The selection prints alone, and the workbook prints every sheet")
    func scopes() throws {
        let book = workbook()
        let selection = CellRange(start: CellAddress(row: 4, column: 0), end: CellAddress(row: 6, column: 1))
        let part = try #require(PDFDocument(data: SheetPDF.data(
            for: .selection(selection), of: book.sheets[0], in: book, fileName: "Sales")))
        #expect(part.pageCount == 1)
        let text = part.page(at: 0)?.string ?? ""
        #expect(text.contains("Row 5") && text.contains("Row 7"))
        #expect(!text.contains("Row 4") && !text.contains("Row 8"))

        let whole = try #require(PDFDocument(data: SheetPDF.data(for: .workbook, of: book.sheets[0], in: book, fileName: "Sales")))
        let sheet = try #require(PDFDocument(data: SheetPDF.data(for: .sheet, of: book.sheets[0], in: book, fileName: "Sales")))
        #expect(whole.pageCount == sheet.pageCount + 1)
        #expect(whole.page(at: whole.pageCount - 1)?.string?.contains("Remember") == true)
    }

    @Test("A landscape sheet prints on paper turned on its side")
    func landscape() throws {
        var book = workbook()
        var setup = book.printSetup(of: book.sheets[1].id)
        setup.page.orientation = .landscape
        setup.page.paperSize = 9
        book.setPrintSetup(setup, of: book.sheets[1].id)
        let document = try #require(PDFDocument(data: SheetPDF.data(for: .sheet, of: book.sheets[1], in: book, fileName: "Notes")))
        let box = try #require(document.page(at: 0)?.bounds(for: .mediaBox))
        #expect(box.width == 842 && box.height == 595)
    }

    @Test("A footer margin taller than the paper still prints the sheet")
    func tallFooterMargin() throws {
        var book = workbook()
        var setup = book.printSetup(of: book.sheets[1].id)
        setup.page.footer = HeaderFooterText(center: "Page &P")
        setup.page.margins.footer = 100
        book.setPrintSetup(setup, of: book.sheets[1].id)
        let document = try #require(PDFDocument(data: SheetPDF.data(for: .sheet, of: book.sheets[1], in: book, fileName: "Notes")))
        #expect(document.pageCount == 1)
        #expect(document.page(at: 0)?.string?.contains("Remember") == true)
    }
}
#endif
