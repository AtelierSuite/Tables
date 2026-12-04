import Foundation
import Testing
@testable import TablesEngine

@Suite("Number precision on save")
struct NumberPrecisionTests {
    @Test("Saved numbers read back as the exact same double", arguments: [
        0.1 + 0.2, 1.0 / 3.0, 123_456.789_012_345_6, 1e-7, 6.02214076e23, -2.5e-310, 9_007_199_254_740_993.0,
    ])
    func roundTrip(value: Double) throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(row: 0, column: 0)] = Cell(value: .number(value))
        let data = try XLSXWriter.data(from: Workbook(sheets: [sheet]))
        let reloaded = try XLSXReader.workbook(from: data).sheets[0]
        #expect(reloaded[CellAddress(row: 0, column: 0)].value == .number(value))
    }

    @Test("A number that isn't finite is saved as #NUM! rather than unreadable text")
    func nonFinite() throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet[CellAddress(row: 0, column: 0)] = Cell(value: .number(.infinity))
        let data = try XLSXWriter.data(from: Workbook(sheets: [sheet]))
        let reloaded = try XLSXReader.workbook(from: data).sheets[0]
        #expect(reloaded[CellAddress(row: 0, column: 0)].value == .error(.numberError))
    }
}
