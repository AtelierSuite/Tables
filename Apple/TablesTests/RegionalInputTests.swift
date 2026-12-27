import Foundation
import Testing
@testable import TablesEngine

@Suite("Typed numbers and dates")
struct RegionalInputTests {
    private func value(_ text: String, _ conventions: InputConventions = .monthFirst) -> CellValue {
        CellInputParser.cell(from: text, inheriting: .default, conventions: conventions).value
    }

    @Test("Words and hex that Double() accepts stay text", arguments: ["inf", "Infinity", "-inf", "nan", "NaN", "0x10", "1e", "e5"])
    func notNumbers(text: String) {
        #expect(value(text) == .text(text))
    }

    @Test("Plain, signed, grouped, currency and percent numbers")
    func numbers() {
        #expect(value("42") == .number(42))
        #expect(value("-3.5") == .number(-3.5))
        #expect(value(".5") == .number(0.5))
        #expect(value("1e3") == .number(1000))
        #expect(value("1,234,567.5") == .number(1_234_567.5))
        #expect(value("-$1,200") == .number(-1200))
        #expect(value("12.5%") == .number(0.125))
    }

    @Test("A comma that doesn't group thousands is not dropped")
    func misplacedComma() {
        #expect(value("1,5") == .text("1,5"))
        #expect(value("12,34") == .text("12,34"))
        #expect(value("1,2,3") == .text("1,2,3"))
    }

    @Test("Where the comma is the decimal mark, text that only reads that way does")
    func commaFallback() {
        let comma = InputConventions(acceptsDecimalComma: true)
        #expect(value("1,5", comma) == .number(1.5))
        #expect(value("1.234,5", comma) == .number(1234.5))
        #expect(value("12,5%", comma) == .number(0.125))
        #expect(value("1.5", comma) == .number(1.5))
    }

    @Test("A semicolon-separated file reads decimal commas")
    func semicolonCSV() {
        for input in ["Item;Price\r\n3A;0.998\r\n12P;3.2\r\n", "Item;Price\r\nTea;1,5\r\n"] {
            let original = CSVCodec.workbook(from: Data(input.utf8), sheetName: "S").sheets[0]
            #expect(CSVCodec.text(of: CSVCodec.data(from: original)) == input)
        }
        let csv = "Item;Price\nTea;1,5\nCake;1.250,75\n"
        let sheet = CSVCodec.workbook(from: Data(csv.utf8), sheetName: "S").sheets[0]
        #expect(sheet[CellAddress(row: 1, column: 1)].value == .number(1.5))
        #expect(sheet[CellAddress(row: 2, column: 1)].value == .number(1250.75))
    }

    @Test("Numeric dates follow the region's day and month order")
    func dateOrder() {
        let dayFirst = InputConventions(dayFirst: true)
        let march4 = FormulaDates.serial(year: 2024, month: 3, day: 4)
        let april3 = FormulaDates.serial(year: 2024, month: 4, day: 3)
        #expect(value("03/04/2024") == .number(march4))
        #expect(value("03/04/2024", dayFirst) == .number(april3))
        #expect(value("15/01/2024", dayFirst) == .number(FormulaDates.serial(year: 2024, month: 1, day: 15)))
        #expect(value("15/01/2024") == .text("15/01/2024"))
        #expect(value("2024-03-04", dayFirst) == .number(march4))
    }
}
