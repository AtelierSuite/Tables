import Foundation
import Testing
@testable import TablesEngine

@Suite("Making PivotTables")
struct PivotCreationTests {
    private func at(_ name: String) -> CellAddress { CellAddress(a1: name)! }

    private func data() -> Workbook {
        var workbook = Workbook()
        workbook.sheets[0].name = "Data"
        let rows: [[CellValue]] = [
            [.text("Region"), .text("Product"), .text("Amount")],
            [.text("East"), .text("Apples"), .number(10)], [.text("West"), .text("Apples"), .number(20)],
            [.text("East"), .text("Pears"), .number(5)], [.text("West"), .text("Pears"), .number(15)],
        ]
        for (row, values) in rows.enumerated() {
            for (column, value) in values.enumerated() {
                workbook.sheets[0][CellAddress(row: row, column: column)].value = value
            }
        }
        return workbook
    }

    private func pivoted() throws -> (Workbook, PivotTable.ID) {
        var workbook = data()
        let source = try #require(workbook.pivotSourceSuggestion(for: CellRange(at("B2")), on: workbook.sheets[0].id))
        #expect(source == .worksheet(sheet: "Data", reference: "A1:C5", name: nil))
        let id = try workbook.addPivotTable(from: source)
        return (workbook, id)
    }

    @Test("GETPIVOTDATA follows visible measures, field items and totals across layout changes and saves")
    func pivotResults() throws {
        var (book, id) = try pivoted()
        try book.updatePivotTable(id) {
            $0.rowFields = [0]
            $0.columnFields = [1]
            $0.dataFields = [PivotDataField(name: "Sales", field: 2, aggregation: .sum),
                             PivotDataField(name: "Count", field: 2, aggregation: .count)]
        }
        let formulas = [
            #"GETPIVOTDATA("Sales",PivotTable1!A3)"#,
            #"GETPIVOTDATA("Sales",PivotTable1!$A$3,"Region",A2)"#,
            #"GETPIVOTDATA("Count",PivotTable1!A3,"Product","Apples")"#,
            #"GETPIVOTDATA("sales",PivotTable1!A3:C6,"product","apples","region","east")"#,
            #"GETPIVOTDATA("Sales",PivotTable1!A3,"Product","Missing")"#,
            #"GETPIVOTDATA("Sales",PivotTable1!A1)"#,
        ]
        for (i, formula) in formulas.enumerated() {
            book.sheets[0][CellAddress(row: i, column: 4)] = Cell(value: .number(999), formula: formula)
        }
        func results(_ workbook: Workbook) -> [CellValue] {
            formulas.indices.map { workbook.sheets[0][CellAddress(row: $0, column: 4)].value }
        }
        book.recalculate()
        let original: [CellValue] = [.number(50), .number(15), .number(2), .number(10),
                                     .error(.referenceError), .error(.referenceError)]
        #expect(results(book) == original)
        try book.updatePivotTable(id) { $0.valuesOnRows = true }
        #expect(results(book) == original)
        var again = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        let old = again
        again.sheets[0][at("C2")].value = .number(40)
        try again.refreshChangedPivotSources(from: old)
        #expect(results(again) == [.number(80), .number(45), .number(2), .number(40),
                                   .error(.referenceError), .error(.referenceError)])
        again.pivotCaches[0].source = .other("external")
        again.sheets[0][at("E1")].value = .number(123)
        again.recalculate()
        #expect(again.sheets[0][at("E1")].value == .number(123))
    }

    @Test("Identical local pivot references can use different caches on different sheets")
    func mixedResults() throws {
        var (book, id) = try pivoted()
        let other = try book.addPivotTable(from: .worksheet(sheet: "Data", reference: "A1:C5", name: nil))
        for table in [id, other] {
            try book.updatePivotTable(table) {
                $0.rowFields = [0]
                $0.dataFields = [PivotDataField(name: "Sales", field: 2, aggregation: .sum)]
            }
        }
        book.pivotCaches[1].source = .other("external")
        for index in [1, 2] {
            book.sheets[index][at("E1")] = Cell(value: .number(123), formula: #"GETPIVOTDATA("Sales",A3)"#)
        }
        book.recalculate()
        for pivot in book.pivotTables {
            #expect(book[pivot.sheetID]?[at("E1")].value == .number(pivot.id == id ? 50 : 123))
        }
    }

    @Test("GETPIVOTDATA respects the active report filter and hidden grand totals")
    func filteredResults() throws {
        var (book, id) = try pivoted()
        try book.updatePivotTable(id) {
            $0.rowFields = [0]
            $0.filters = [PivotFilter(field: 1)]
            $0.dataFields = [PivotDataField(name: "Sales", field: 2, aggregation: .sum)]
        }
        try book.updatePivotTable(id) { $0.filters[0].selectedItem = 0 }
        for (i, name) in ["Apples", "Pears"].enumerated() {
            book.sheets[0][CellAddress(row: i, column: 4)] = Cell(value: .empty,
                formula: #"GETPIVOTDATA("Amount",PivotTable1!A3,"Product","\#(name)")"#)
        }
        book.recalculate()
        #expect(book.sheets[0][at("E1")].value == .number(30))
        #expect(book.sheets[0][at("E2")].value == .error(.referenceError))
        try book.updatePivotTable(id) { $0.showsColumnGrandTotals = false }
        #expect(book.sheets[0][at("E1")].value == .error(.referenceError))
    }

    @Test("Matching custom subtotals refresh at row and column intersections")
    func matchingSubtotals() throws {
        var book = data()
        for (row, label) in ["Year", "2025", "2025", "2025", "2026"].enumerated() {
            book.sheets[0][CellAddress(row: row, column: 3)].value = .text(label)
            book.sheets[0][CellAddress(row: row, column: 4)].value = .text(row == 0 ? "Quarter" : "Q" + String(row))
        }
        let id = try book.addPivotTable(from: .worksheet(sheet: "Data", reference: "A1:E5", name: nil))
        try book.updatePivotTable(id) {
            $0.rowFields = [0, 1]
            $0.columnFields = [3, 4]
            $0.dataFields = [PivotDataField(name: "Sales", field: 2, aggregation: .sum)]
            $0.fields[0].customSubtotals = [.average]
            $0.fields[3].customSubtotals = [.average]
        }
        var again = try XLSXReader.workbook(from: XLSXWriter.data(from: book))
        try again.refreshPivotTable(again.pivotTables[0].id)
        var pivot = again.pivotTables[0]
        let cache = try #require(again.pivotCaches.first)
        let layout = pivot.layout(from: cache)
        let row = try #require(layout.rowItems.firstIndex { $0.kind == "avg" })
        let column = try #require(layout.columnItems.firstIndex { $0.kind == "avg" })
        #expect(layout.cells[layout.firstDataRow + row][layout.firstDataColumn + column] == .number(7.5))
        #expect(layout.cells.last?.last == .number(50))
        pivot.fields[3].customSubtotals = [.max]
        #expect(pivot.blocker(in: cache) == .unsupported(.customSubtotals))
    }

    @Test("Source edits and clears refresh a pivot without a manual refresh")
    func sourceChanges() throws {
        var (book, id) = try pivoted()
        let cache = try #require(book.pivotCaches.first)
        try book.updatePivotTable(id) {
            $0.place(field: 0, in: .rows)
            $0.place(field: 2, in: .values, cache: cache)
        }
        var old = book
        book.sheets[0][at("C2")].value = .number(40)
        try book.refreshChangedPivotSources(from: old)
        #expect(book.sheets[1][at("B6")].value == .number(80))
        old = book
        book.sheets[0][at("C2")] = Cell()
        try book.refreshChangedPivotSources(from: old)
        #expect(book.sheets[1][at("B6")].value == .number(40))
    }

    @Test("A new PivotTable sits on a sheet of its own and fills as fields are placed")
    func create() throws {
        var (workbook, id) = try pivoted()
        #expect(workbook.sheets.map(\.name) == ["Data", "PivotTable1"])
        let pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.fields.map(\.name) == ["Region", "Product", "Amount"])
        #expect(pivot.location.start == at("A3"))
        let cache = try #require(workbook.pivotCache(pivot.cacheID))
        #expect(cache.records.count == 4)

        try workbook.updatePivotTable(id) { pivot in
            pivot.place(field: 0, in: .rows)
            pivot.place(field: 2, in: .values, cache: cache)
        }
        let sheet = workbook.sheets[1]
        #expect(sheet[at("A3")].value == .text("Row Labels"))
        #expect(sheet[at("B3")].value == .text("Sum of Amount"))
        #expect(sheet[at("A4")].value == .text("East"))
        #expect(sheet[at("B4")].value == .number(15))
        #expect(sheet[at("B5")].value == .number(35))
        #expect(sheet[at("A6")].value == .text("Grand Total"))
        #expect(sheet[at("B6")].value == .number(50))
    }

    @Test("A PivotTable made here is still one after a save, and still refreshes")
    func roundTrip() throws {
        var (workbook, id) = try pivoted()
        let made = try #require(workbook.pivotTable(id))
        let cache = try #require(workbook.pivotCache(made.cacheID))
        try workbook.updatePivotTable(id) { pivot in
            pivot.place(field: 1, in: .rows)
            pivot.place(field: 0, in: .columns)
            pivot.place(field: 2, in: .values, cache: cache)
        }
        var reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: workbook))
        let pivot = try #require(reopened.pivotTables.first)
        #expect(reopened.pivotTables.count == 1)
        #expect(pivot.name == "PivotTable1")
        #expect(pivot.rowFields == [1])
        #expect(pivot.columnFields == [0])
        #expect(pivot.dataFields.map(\.name) == ["Sum of Amount"])
        #expect(reopened.pivotCaches.first?.records.count == 4)
        #expect(reopened.unsupportedFeatures.lost.isEmpty)
        #expect(reopened.pivotRefreshBlocker(for: pivot) == nil)

        reopened.sheets[0][at("C2")].value = .number(110)
        try reopened.refreshAllPivotTables()
        let sheet = try #require(reopened[pivot.sheetID])
        #expect(sheet[at("A5")].value == .text("Apples"))
        #expect(sheet[at("B5")].value == .number(110))
        #expect(sheet[at("D7")].value == .number(150))

        // A second one shares nothing with the first.
        let second = try reopened.addPivotTable(from: .worksheet(sheet: "Data", reference: "A1:C5", name: nil))
        #expect(reopened.pivotTable(second)?.name == "PivotTable2")
        let again = try XLSXReader.workbook(from: try XLSXWriter.data(from: reopened))
        #expect(again.pivotTables.map(\.name).sorted() == ["PivotTable1", "PivotTable2"])
        #expect(Set(again.pivotCaches.map(\.cacheID)).count == 2)
    }

    @Test("A source with no rows under its headings, or none at all, makes nothing")
    func refusals() throws {
        var workbook = data()
        #expect(workbook.pivotSourceSuggestion(for: CellRange(at("H9")), on: workbook.sheets[0].id) == nil)
        #expect(throws: PivotRefreshError.sourceNotFound) {
            try workbook.addPivotTable(from: .worksheet(sheet: "Nowhere", reference: "A1:B2", name: nil))
        }
        workbook.sheets[0][at("B1")].value = .empty
        #expect(throws: PivotRefreshError.headingMissing) {
            try workbook.addPivotTable(from: .worksheet(sheet: "Data", reference: "A1:C5", name: nil))
        }
        #expect(workbook.sheets.count == 1)
        #expect(workbook.pivotTables.isEmpty)
    }

    @Test("Values are shown as their share of the grand, row or column total")
    func shares() throws {
        var (workbook, id) = try pivoted()
        let made = try #require(workbook.pivotTable(id))
        let cache = try #require(workbook.pivotCache(made.cacheID))
        try workbook.updatePivotTable(id) { pivot in
            pivot.place(field: 0, in: .rows)
            pivot.place(field: 1, in: .columns)
            pivot.place(field: 2, in: .values, cache: cache)
            pivot.dataFields[0].share = .ofTotal
        }
        // Row Labels | Apples | Pears | Grand Total, from A4.
        var sheet = workbook.sheets[1]
        #expect(sheet[at("B5")].value == .number(0.2))
        #expect(sheet[at("D5")].value == .number(0.3))
        #expect(sheet[at("D7")].value == .number(1))
        #expect(sheet[at("B5")].style.numberFormat == "0.00%")

        try workbook.updatePivotTable(id) { $0.dataFields[0].share = .ofRow }
        sheet = workbook.sheets[1]
        #expect(sheet[at("B5")].value == .number(10.0 / 15))
        #expect(sheet[at("D5")].value == .number(1))

        try workbook.updatePivotTable(id) { $0.dataFields[0].share = .ofColumn }
        sheet = workbook.sheets[1]
        #expect(sheet[at("B5")].value == .number(10.0 / 30))
        #expect(sheet[at("B7")].value == .number(1))

        try workbook.updatePivotTable(id) { $0.dataFields[0].share = nil }
        sheet = workbook.sheets[1]
        #expect(sheet[at("B5")].value == .number(10))
        #expect(sheet[at("B5")].style.numberFormat != "0.00%")

        let reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: {
            var shared = workbook
            try shared.updatePivotTable(id) { $0.dataFields[0].share = .ofTotal }
            return shared
        }()))
        #expect(reopened.pivotTables.first?.dataFields.first?.share == .ofTotal)
        #expect(reopened.pivotTables.first.flatMap { reopened.pivotRefreshBlocker(for: $0) } == nil)
    }

    @Test("A PivotTable made here can be given a slicer, which is still its slicer after a save")
    func slicerOnNewPivotTable() throws {
        var (workbook, id) = try pivoted()
        let made = try #require(workbook.pivotTable(id))
        let cache = try #require(workbook.pivotCache(made.cacheID))
        try workbook.updatePivotTable(id) { pivot in
            pivot.place(field: 0, in: .rows)
            pivot.place(field: 2, in: .values, cache: cache)
        }
        let slicer = try workbook.addSlicer(to: id, field: 1)
        try workbook.setSlicerSelection(slicer, selected: [1])
        #expect(workbook.sheets[1][at("B6")].value == .number(20))

        var again = try XLSXReader.workbook(from: try XLSXWriter.data(from: workbook))
        let pivot = try #require(again.pivotTables.first)
        let read = try #require(again.slicerCaches(for: pivot).first)
        #expect(read.pivotCacheID == 1_000_000_001)
        #expect(again.slicerItemLabels(of: read) == [0: "Apples", 1: "Pears"])
        #expect(read.items.filter(\.isSelected).map(\.sharedIndex) == [1])
        try again.refreshPivotTable(pivot.id)
        try again.setSlicerSelection(read.id, selected: [0, 1])
        #expect(again.sheets[1][at("B6")].value == .number(50))
        let entries = try ZipArchive.entries(in: try XLSXWriter.data(from: again))
        let part = try #require(entries["xl/pivotCache/pivotCacheDefinition1.xml"])
        let definition = String(decoding: part, as: UTF8.self)
        #expect(definition.contains("pivotCacheId=\"1000000001\"/></ext></extLst></pivotCacheDefinition>"), "\(definition)")
        #expect(!definition.contains("xmlns=\"\""), "\(definition)")
    }
}
