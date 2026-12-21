import Foundation
import Testing
@testable import TablesEngine

@Suite("Legacy .xls workbooks")
struct LegacyWorkbookTests {
    private func at(_ name: String) -> CellAddress { CellAddress(a1: name)! }
    private func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
    private func u32(_ value: Int) -> [UInt8] { u16(value & 0xFFFF) + u16(value >> 16 & 0xFFFF) }
    private func f64(_ value: Double) -> [UInt8] { (0..<8).map { UInt8(value.bitPattern >> UInt64($0 * 8) & 0xFF) } }
    private func record(_ type: Int, _ data: [UInt8]) -> [UInt8] { u16(type) + u16(data.count) + data }
    private func short(_ text: String) -> [UInt8] { [UInt8(text.utf8.count), 0] + Array(text.utf8) }
    private func cell(_ row: Int, _ column: Int, _ xf: Int = 0) -> [UInt8] { u16(row) + u16(column) + u16(xf) }

    private func formula(_ row: Int, _ column: Int, result: [UInt8], _ tokens: [UInt8]) -> [UInt8] {
        record(0x06, cell(row, column) + result + u16(0) + u32(0) + u16(tokens.count) + tokens)
    }

    /// A two-sheet workbook written record by record, as Excel 97 would.
    func book(
        version: Int = 0x0600, locked: Bool = false, extra: [UInt8] = [], nameReserved: Int = 0, references: Int = 1,
        hiddenName: Bool = false
    ) throws -> Data {
        let bof = { (kind: Int) in self.record(0x0809, self.u16(version) + self.u16(kind) + [UInt8](repeating: 0, count: 12)) }
        let eof = record(0x0A, [])

        var first = bof(0x10)
        first += record(0x208, u16(0) + u16(0) + u16(8) + u16(600) + u16(0) + u16(0) + u32(0x140))
        first += record(0xFD, cell(0, 0) + u32(0))
        first += record(0x203, cell(0, 1, 1) + f64(2.5))
        first += record(0x27E, cell(0, 2) + u32(1234 << 2 | 3))
        first += record(0xBD, u16(0) + u16(3) + u16(0) + u32(7 << 2 | 2) + u16(0) + u32(-4 << 2 | 2) + u16(4))
        first += record(0x205, cell(0, 5) + [1, 0])
        first += record(0x205, cell(0, 8) + [0x07, 1])
        // G1: SUM(B1:C1), as a range and the token that sums one argument.
        first += formula(0, 6, result: f64(14.84), [0x25] + u16(0) + u16(0) + u16(0xC001) + u16(0xC002) + [0x19, 0x10, 0, 0])
        // H1: "a"&"b", its text following in a record of its own.
        first += formula(0, 7, result: [0, 0, 0, 0, 0, 0, 0xFF, 0xFF], [0x17, 1, 0, 0x61, 0x17, 1, 0, 0x62, 0x08])
        first += record(0x207, u16(2) + [0] + Array("ab".utf8))
        // A2: Second!$A$1*2
        first += formula(1, 0, result: f64(20), [0x3A] + u16(0) + u16(0) + u16(0) + [0x1E] + u16(2) + [0x05])
        // B2: Rate+0.5
        first += formula(1, 1, result: f64(10.5), [0x23] + u16(1) + u16(nameReserved) + [0x1F] + f64(0.5) + [0x03])
        // C2: MOD(7,2)
        first += formula(1, 2, result: f64(1), [0x1E] + u16(7) + [0x1E] + u16(2) + [0x21] + u16(39))
        // D2: IF(B1>2,"y",) with its jumps, and E2 something Tables doesn't write.
        first += formula(1, 3, result: [0, 0, 0, 0, 0, 0, 0xFF, 0xFF],
                         [0x44] + u16(0) + u16(0xC001) + [0x1E] + u16(2) + [0x0D, 0x19, 0x02, 0, 0, 0x17, 1, 0, 0x79,
                          0x19, 0x08, 0, 0, 0x16, 0x19, 0x08, 0, 0, 0x22, 3] + u16(1))
        first += record(0x207, u16(1) + [0] + Array("y".utf8))
        first += formula(1, 4, result: f64(9), [0x20, 0, 0, 0, 0, 0, 0, 0])
        // A3:A4 share one formula, each reading the cell two up and one right.
        first += formula(2, 0, result: f64(3.5), [0x01] + u16(2) + u16(0))
        first += record(0x4BC, u16(2) + u16(3) + [0, 0, 0, 2] + u16(9) + [0x2C] + u16(0xFFFE) + u16(0xC001) + [0x1E] + u16(1) + [0x03])
        first += formula(3, 0, result: f64(11.5), [0x01] + u16(2) + u16(0))
        first += record(0xE5, u16(1) + u16(5) + u16(6) + u16(0) + u16(1))
        first += record(0x7D, u16(0) + u16(0) + u16(20 * 256) + u16(0) + u16(0) + u16(0))
        first += record(0x7D, u16(2) + u16(2) + u16(8 * 256) + u16(0) + u16(1) + u16(0))
        first += record(0x23E, u16(0x08 | 0x02) + [UInt8](repeating: 0, count: 16))
        first += record(0x41, u16(1) + u16(2) + u16(2) + u16(1) + [0, 0])
        first += extra
        first += eof
        let second = bof(0x10) + record(0x203, cell(0, 0) + f64(10)) + eof

        func globals(_ offsets: [Int]) -> [UInt8] {
            var out = bof(0x05)
            if locked { out += record(0x2F, [UInt8](repeating: 0, count: 6)) }
            out += record(0x31, u16(240) + u16(0x02) + u16(10) + u16(700) + u16(0) + [0, 0, 0, 0] + short("Arial"))
            out += record(0x41E, u16(164) + u16(4) + [0] + Array("0.00".utf8))
            out += record(0xE0, u16(0) + u16(0) + u16(1) + [0x20, 0, 0, 0] + u32(0) + u32(0) + u16(0))
            out += record(0xE0, u16(0) + u16(164) + u16(1) + [0x22, 0, 0, 0] + u32(0) + u32(1 << 26) + u16(13))
            out += record(0x85, u32(offsets[0]) + [0, 0] + short("First"))
            out += record(0x85, u32(offsets[1]) + [1, 0] + short("Second"))
            out += record(0x1AE, u16(2) + u16(0x0401))
            out += record(0x17, u16(references) + u16(0) + u16(1) + u16(1))
            out += record(0x18, u16(hiddenName ? 1 : 0) + [0, 4] + u16(7) + u16(0) + u16(0) + [0, 0, 0, 0, 0] + Array("Rate".utf8)
                          + [0x3A] + u16(0) + u16(0) + u16(0))
            // The second string breaks off part way, and carries on a byte a character.
            out += record(0xFC, u32(2) + u32(2) + u16(5) + [0] + Array("Hello".utf8) + u16(6) + [1] + [0x57, 0, 0xF6, 0, 0x72, 0])
            out += record(0x3C, [0] + Array("ld!".utf8))
            return out + eof
        }
        let size = globals([0, 0]).count
        let stream = globals([size, size + first.count]) + first + second
        return try CompoundFile(root: CompoundFile.Storage(name: "Root Entry", streams: [
            CompoundFile.Stream(name: "Workbook", data: Data(stream)),
        ])).data()
    }

    @Test("Values, text, formats and layout are read from the records that hold them")
    func values() throws {
        let workbook = try XLSReader.workbook(from: try book())
        #expect(workbook.sheets.map(\.name) == ["First", "Second"])
        #expect(workbook.sheets[1].isHidden)
        let sheet = workbook.sheets[0]
        #expect(sheet[at("A1")].value == .text("Hello"))
        #expect(sheet[at("B1")].value == .number(2.5))
        #expect(sheet[at("C1")].value == .number(12.34))
        #expect(sheet[at("D1")].value == .number(7))
        #expect(sheet[at("E1")].value == .number(-4))
        #expect(sheet[at("F1")].value == .boolean(true))
        #expect(sheet[at("I1")].value == .error(.divideByZero))

        let styled = sheet[at("B1")].style
        #expect(styled.numberFormat == "0.00")
        #expect(styled.isBold && styled.isItalic)
        #expect(styled.fontSize == 12)
        #expect(styled.textColorHex == "FFFF0000")
        #expect(styled.fillColorHex == "FFFFFF00")
        #expect(styled.horizontalAlignment == .center)
        #expect(sheet[at("A1")].style.fillColorHex == nil)

        #expect(sheet.mergedRanges == [CellRange(start: at("A6"), end: at("B7"))])
        #expect(sheet.rowHeights[0] == 30)
        #expect(sheet.columnWidths[0] == Worksheet.columnWidthPoints(characters: 20))
        #expect(sheet.hiddenColumns == [2])
        #expect(sheet.frozenColumns == 1)
        #expect(sheet.frozenRows == 2)
        #expect(sheet.rowCount >= 7)
    }

    @Test("Formulas are written back out as text, shared ones for each cell that shares them")
    func formulas() throws {
        let workbook = try XLSReader.workbook(from: try book())
        let sheet = workbook.sheets[0]
        #expect(sheet[at("G1")].formula == "SUM(B1:C1)")
        #expect(sheet[at("G1")].value == .number(14.84))
        #expect(sheet[at("H1")].formula == "\"a\"&\"b\"")
        #expect(sheet[at("H1")].value == .text("ab"))
        #expect(sheet[at("A2")].formula == "Second!$A$1*2")
        #expect(sheet[at("A2")].value == .number(20))
        #expect(workbook.definedNames.map(\.name) == ["Rate"])
        #expect(workbook.definedNames.first?.formula == "Second!$A$1")
        #expect(sheet[at("B2")].formula == "Rate+0.5")
        #expect(sheet[at("B2")].value == .number(10.5))
        #expect(sheet[at("C2")].formula == "MOD(7,2)")
        #expect(sheet[at("D2")].formula == "IF(B1>2,\"y\",)")
        #expect(sheet[at("D2")].value == .text("y"))
        #expect(sheet[at("A3")].formula == "B1+1")
        #expect(sheet[at("A3")].value == .number(3.5))
        #expect(sheet[at("A4")].formula == "B2+1")
        #expect(sheet[at("A4")].value == .number(11.5))

        // A formula that can't be written out keeps the result it was saved with, and says so.
        #expect(sheet[at("E2")].formula == nil)
        #expect(sheet[at("E2")].value == .number(9))
        #expect(workbook.unsupportedFeatures.lost.contains(.formulasAsValues))
    }

    @Test("A locked, older or unrelated file is refused for what it is")
    func refusals() throws {
        #expect(throws: XLSReader.Failure.encrypted) { try XLSReader.workbook(from: try book(locked: true)) }
        #expect(throws: XLSReader.Failure.tooOld) { try XLSReader.workbook(from: try book(version: 0x0500)) }
        #expect(throws: XLSReader.Failure.notAWorkbook) { try XLSReader.workbook(from: Data("PK".utf8)) }
        let other = try CompoundFile(root: CompoundFile.Storage(name: "Root Entry", streams: [
            CompoundFile.Stream(name: "WordDocument", data: Data([1, 2, 3])),
        ])).data()
        #expect(throws: XLSReader.Failure.notAWorkbook) { try XLSReader.workbook(from: other) }
        #expect(XLSReader.isWorkbook(try CompoundFile(data: try book())))
    }

    @Test("A chart drawn on a sheet keeps its records to itself")
    func nestedSubstream() throws {
        let chart = record(0x0809, u16(0x0600) + u16(0x20) + [UInt8](repeating: 0, count: 12))
            + record(0x203, cell(5, 5) + f64(99)) + record(0xE5, u16(1) + u16(8) + u16(9) + u16(2) + u16(3))
            + record(0x3C, [1, 2, 3]) + record(0x0A, [])
        let sheet = try XLSReader.workbook(from: try book(extra: chart + record(0x203, cell(6, 0) + f64(5)))).sheets[0]
        #expect(sheet.cells[at("F6")] == nil)
        #expect(sheet[at("A7")].value == .number(5))
        #expect(sheet.mergedRanges == [CellRange(start: at("A6"), end: at("B7"))])
    }

    @Test("A record that counts more entries than it holds is read as far as it goes")
    func overstatedCounts() throws {
        let merges = record(0xE5, u16(0xFFFF) + u16(8) + u16(9) + u16(2) + u16(3))
        let workbook = try XLSReader.workbook(from: try book(extra: merges, references: 0xFFFF))
        #expect(workbook.sheets[0].mergedRanges == [
            CellRange(start: at("A6"), end: at("B7")), CellRange(start: at("C9"), end: at("D10")),
        ])
        #expect(workbook.sheets[0][at("A2")].formula == "Second!$A$1*2")
    }

    @Test("Merged cells past the last column a sheet can have don't widen it")
    func mergePastTheEdge() throws {
        let merges = record(0xE5, u16(1) + u16(0) + u16(1) + u16(10) + u16(60_000))
        let sheet = try XLSReader.workbook(from: try book(extra: merges)).sheets[0]
        #expect(sheet.columnCount <= Worksheet.maximumColumnCount)
        #expect(sheet.mergedRanges == [CellRange(start: at("A6"), end: at("B7"))])
    }

    @Test("Hidden legacy names continue to calculate without becoming visible on conversion")
    func hiddenName() throws {
        var workbook = try XLSReader.workbook(from: book(hiddenName: true))
        workbook.sheets[1][at("A1")].value = .number(20)
        workbook.recalculate()
        let converted = try XLSXReader.workbook(from: XLSXWriter.data(from: workbook))
        #expect(converted.definedNames.first?.isHidden == true)
        #expect(converted.sheets[0][at("B2")].value == .number(20.5))
    }

    @Test("A name is found by the two bytes of its index, whatever follows them")
    func nameIndex() throws {
        let sheet = try XLSReader.workbook(from: try book(nameReserved: 0xABCD)).sheets[0]
        #expect(sheet[at("B2")].formula == "Rate+0.5")
    }

    @Test("Binary function identifiers keep engineering, financial and conditional formulas live")
    func extendedFunctions() throws {
        let b1 = [UInt8(0x44)] + u16(0) + u16(0xC001)
        let zero = [UInt8(0x1E)] + u16(0)
        let even = b1 + [0x41] + u16(420)
        let recover = b1 + zero + [0x06] + b1 + [0x41] + u16(480)
        let sum = b1 + b1 + [0x17] + short(">3") + [0x42, 3] + u16(482)
        let date = zero + [0x1E, 1, 0, 0x41] + u16(450)
        let tokens = [even, recover, sum, date, b1 + [0x42, 1] + u16(0x8004)]
        var extra: [UInt8] = []
        for (i, expression) in tokens.enumerated() {
            extra += formula(7, i, result: f64(99), expression)
        }
        var book = try XLSReader.workbook(from: book(extra: extra))
        #expect(book.sheets[0][at("A8")].formula == "ISEVEN(B1)")
        #expect(book.sheets[0][at("B8")].formula == "IFERROR(B1/0,B1)")
        #expect(book.sheets[0][at("C8")].formula == #"SUMIFS(B1,B1,">3")"#)
        #expect(book.sheets[0][at("D8")].formula == "EOMONTH(0,1)")
        #expect(book.sheets[0][at("E8")].formula == nil)
        #expect(book.sheets[0][at("E8")].value == .number(99))
        book.sheets[0][at("B1")].value = .number(7)
        book.recalculate()
        let sheet = try XLSXReader.workbook(from: XLSXWriter.data(from: book)).sheets[0]
        #expect(sheet[at("A8")].value == .boolean(false))
        #expect(sheet[at("B8")].value == .number(7))
        #expect(sheet[at("C8")].value == .number(7))
    }

    @Test("Legacy array constants survive formula conversion and recalculation")
    func arrayConstants() throws {
        let array: [UInt8] = [0x60, 0, 0, 0, 0, 0, 0, 0]
        let tokens = array + array + [0x24, 0, 0, 1, 0xC0, 0x42, 3, 4, 0]
        let header = cell(6, 0) + f64(12.5) + u16(0) + u32(0) + u16(tokens.count)
        var extra: [UInt8] = [1, 1, 0]
        for value in 1...4 { extra += [1] + f64(Double(value)) }
        extra += [0, 0, 0, 2, 2, 0, 1, 0xE5, 0x65, 34, 0]
        let data = try book(extra: record(6, header + tokens + extra))
        var workbook = try XLSReader.workbook(from: data)
        #expect(workbook.sheets[0][at("A7")].formula == "SUM({1,2;3,4},{\"日\"\"\"},B1)")
        workbook.sheets[0][at("B1")] = Cell(value: .number(8))
        #expect(CalculationEngine.recalculated(workbook).sheets[0][at("A7")].value == .number(18))

        let truncated = try book(extra: record(6, header + tokens + extra.dropLast()))
        let fallback = try XLSReader.workbook(from: truncated).sheets[0][at("A7")]
        #expect(fallback.formula == nil)
        #expect(fallback.value == .number(12.5))
    }
}
