import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

/// Sorting rows by one or more columns, and a sheet's filter: read from a
/// file, applied, changed and written back.
@Suite("Sorting and filtering")
struct SortFilterTests {
    @Test func draggedFilter() {
        var book = workbook()
        let id = book.sheets[0].id
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Tokyo"], includesBlanks: false), forColumn: 1)
        let movedRow = book.moveRows(4...4, on: id, to: 1)
        #expect(movedRow)
        #expect(book.sheets[0].autoFilter?.filteredRows == Set([2, 4, 5]))
        let movedColumn = book.moveColumns(1...1, on: id, to: 3)
        #expect(movedColumn)
        #expect(book.sheets[0].autoFilter?.columns[2] != nil)
        book.sheets[0].clearWorksheetFilter()
        #expect(book.sheets[0].hiddenRows.isEmpty)
    }


    // MARK: - Fixtures

    /// Name, city and amount under a header row, with a total under them.
    private static let entries: [String: String] = [
        "A1": "Name", "B1": "City", "C1": "Amount",
        "A2": "Mori", "B2": "Osaka", "C2": "30",
        "A3": "abe", "B3": "Tokyo", "C3": "10",
        "A4": "Sato", "B4": "Osaka", "C4": "20",
        "A5": "Endo", "B5": "Tokyo", "C5": "40",
        "A6": "Kato", "B6": "Kyoto",
    ]

    private func workbook(_ entries: [String: String] = SortFilterTests.entries) -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            guard let address = CellAddress(a1: reference) else { continue }
            sheet[address] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        return workbook
    }

    private func column(_ letter: String, rows: ClosedRange<Int>, in sheet: Worksheet) -> [String] {
        rows.map { CellFormatter.displayText(for: sheet[CellAddress(a1: "\(letter)\($0)")!]) }
    }

    private func range(_ reference: String) -> CellRange { CellRange(a1Range: reference)! }

    private func package(sheetData: String, sheetBody: String) throws -> Data {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/xl/worksheets/sheet1.xml" \
        ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" \
        Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
        Target="xl/workbook.xml"/></Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
        <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" \
        Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" \
        Target="worksheets/sheet1.xml"/></Relationships>
        """
        let sheet = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <sheetData>\(sheetData)</sheetData>\(sheetBody)</worksheet>
        """
        return try ZipArchive.archive(entries: [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8)),
        ])
    }

    /// City in A and amount in B under a header, rows 2 to 6; `hidden` names
    /// the rows the file itself marks hidden.
    private func cityPackage(_ body: String, hidden: Set<Int> = []) throws -> Data {
        let cities = ["Osaka", "Tokyo", "Osaka", "Kyoto", "Tokyo"]
        var rows = "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>City</t></is></c>"
            + "<c r=\"B1\" t=\"inlineStr\"><is><t>Amount</t></is></c></row>"
        for (offset, city) in cities.enumerated() {
            let row = offset + 2
            rows += "<row r=\"\(row)\"\(hidden.contains(row) ? " hidden=\"1\"" : "")>"
                + "<c r=\"A\(row)\" t=\"inlineStr\"><is><t>\(city)</t></is></c>"
                + "<c r=\"B\(row)\"><v>\(row * 10)</v></c></row>"
        }
        return try package(sheetData: rows, sheetBody: body)
    }

    private func savedSheet(_ workbook: Workbook) throws -> String {
        let entries = try ZipArchive.entries(in: try XLSXWriter.data(from: workbook))
        return String(decoding: try #require(entries["xl/worksheets/sheet1.xml"]), as: UTF8.self)
    }

    // MARK: - Sorting

    @Test("A sort level asked for after it was removed is a plain one, and changing it changes nothing")
    func removedLevel() {
        var levels = [SortKey(column: 2, isAscending: false), SortKey(column: 4)]
        #expect(levels[level: 1].column == 4)
        levels.remove(at: 1)
        #expect(levels[level: 1] == SortKey(column: 0))
        #expect(levels[level: -1] == SortKey(column: 0))
        levels[level: 1].column = 9
        levels[level: 0].column = 3
        #expect(levels == [SortKey(column: 3, isAscending: false)])
    }

    @Test("Only the data panels that move cells need a table that lets them be moved")
    func panelsThatMoveCells() {
        for panel in [EditorPanel.errorChecking, .evaluateFormula, .dataTable, .scenarios, .goalSeek] {
            #expect(!panel.movesCells)
        }
        for panel in [EditorPanel.textToColumns, .subtotals, .consolidate, .removeDuplicates] {
            #expect(panel.movesCells)
        }
    }

    @Test("Rows sort by one column, text without regard to case, and the header stays")
    func sortsByOneColumn() throws {
        var book = workbook()
        try book.sheets[0].sortRows(in: range("A1:C6"), by: [SortKey(column: 0)], hasHeader: true)
        let sheet = book.sheets[0]
        #expect(column("A", rows: 1...6, in: sheet) == ["Name", "abe", "Endo", "Kato", "Mori", "Sato"])
        // Whole rows move together.
        #expect(column("C", rows: 2...6, in: sheet) == ["10", "40", "", "30", "20"])
    }

    @Test("Descending puts the largest first, and blanks still last")
    func sortsDescendingWithBlanksLast() throws {
        var book = workbook()
        try book.sheets[0].sortRows(in: range("A1:C6"), by: [SortKey(column: 2, isAscending: false)], hasHeader: true)
        #expect(column("C", rows: 2...6, in: book.sheets[0]) == ["40", "30", "20", "10", ""])
        #expect(column("A", rows: 2...6, in: book.sheets[0]) == ["Endo", "Mori", "Sato", "abe", "Kato"])
    }

    @Test("A second column breaks ties in the first")
    func sortsByTwoColumns() throws {
        var book = workbook()
        try book.sheets[0].sortRows(
            in: range("A1:C6"), by: [SortKey(column: 1), SortKey(column: 2, isAscending: false)], hasHeader: true)
        let sheet = book.sheets[0]
        #expect(column("B", rows: 2...6, in: sheet) == ["Kyoto", "Osaka", "Osaka", "Tokyo", "Tokyo"])
        #expect(column("A", rows: 2...6, in: sheet) == ["Kato", "Mori", "Sato", "Endo", "abe"])
    }

    @Test("Without a header the first row is sorted with the rest, and ties keep their order")
    func sortsWithoutHeader() throws {
        var book = workbook(["A1": "b", "B1": "1", "A2": "a", "B2": "2", "A3": "b", "B3": "3", "A4": "a", "B4": "4"])
        try book.sheets[0].sortRows(in: range("A1:B4"), by: [SortKey(column: 0)], hasHeader: false)
        #expect(column("A", rows: 1...4, in: book.sheets[0]) == ["a", "a", "b", "b"])
        #expect(column("B", rows: 1...4, in: book.sheets[0]) == ["2", "4", "1", "3"])
    }

    @Test("Numbers sort before text, text before booleans")
    func sortsMixedTypes() throws {
        var book = workbook(["A1": "pear", "A2": "TRUE", "A3": "7", "A4": "apple", "A5": "-2"])
        try book.sheets[0].sortRows(in: range("A1:A5"), by: [SortKey(column: 0)], hasHeader: false)
        #expect(column("A", rows: 1...5, in: book.sheets[0]) == ["-2", "7", "apple", "pear", "TRUE"])
    }

    @Test("Styles move with their cells and a formula follows its row")
    func sortMovesStylesAndFormulas() throws {
        var book = workbook(["A1": "3", "B1": "=A1*2", "A2": "1", "B2": "=A2*2", "A3": "2", "B3": "=A3*2"])
        book.sheets[0][CellAddress(a1: "A1")!].style.isBold = true
        try book.sheets[0].sortRows(in: range("A1:B3"), by: [SortKey(column: 0)], hasHeader: false)
        book.recalculate()
        let sheet = book.sheets[0]
        #expect(column("A", rows: 1...3, in: sheet) == ["1", "2", "3"])
        #expect(column("B", rows: 1...3, in: sheet) == ["2", "4", "6"])
        #expect(sheet[CellAddress(a1: "B3")!].formula == "A3*2")
        #expect(sheet[CellAddress(a1: "A3")!].style.isBold)
        #expect(!sheet[CellAddress(a1: "A1")!].style.isBold)
    }

    @Test("Cells outside the sorted range stay where they are")
    func sortLeavesOtherCells() throws {
        var entries = Self.entries
        entries["E3"] = "fixed"
        entries["A8"] = "below"
        var book = workbook(entries)
        try book.sheets[0].sortRows(in: range("A1:C6"), by: [SortKey(column: 0)], hasHeader: true)
        #expect(column("E", rows: 3...3, in: book.sheets[0]) == ["fixed"])
        #expect(column("A", rows: 8...8, in: book.sheets[0]) == ["below"])
    }

    @Test("A range holding merged cells is not sorted")
    func sortRefusesMergedCells() throws {
        var book = workbook()
        book.sheets[0].merge(range("A3:B3"))
        #expect(throws: SortFailure.mergedCells) {
            try book.sheets[0].sortRows(in: range("A1:C6"), by: [SortKey(column: 0)], hasHeader: true)
        }
        #expect(column("A", rows: 2...3, in: book.sheets[0]) == ["Mori", "abe"])
    }

    @Test("One selected cell stands for the data around it, header noticed")
    func dataRangeGrowsFromOneCell() {
        var entries = Self.entries
        entries["E9"] = "apart"
        let book = workbook(entries)
        let found = book.dataRange(for: range("B3"), onSheetAt: 0)
        #expect(found.range == range("A1:C6"))
        #expect(found.hasHeader)
        let numbers = workbook(["A1": "1", "A2": "2"]).dataRange(for: range("A1"), onSheetAt: 0)
        #expect(numbers.range == range("A1:A2"))
        #expect(!numbers.hasHeader)
        // A larger selection is taken as given.
        #expect(book.dataRange(for: range("A2:B4"), onSheetAt: 0).range == range("A2:B4"))
    }

    @Test("A sort is remembered and written as the sheet's sort state")
    func sortStateIsWritten() throws {
        var book = workbook()
        try book.sheets[0].sortRows(
            in: range("A1:C6"), by: [SortKey(column: 1), SortKey(column: 2, isAscending: false)], hasHeader: true)
        #expect(book.sheets[0].sortState == SortState(
            range: range("A2:C6"), keys: [SortKey(column: 1), SortKey(column: 2, isAscending: false)]))
        let xml = try savedSheet(book)
        #expect(xml.contains(
            "<sortState ref=\"A2:C6\"><sortCondition ref=\"B2:B6\"/>"
                + "<sortCondition descending=\"1\" ref=\"C2:C6\"/></sortState>"))
        let reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(reopened.sheets[0].sortState == book.sheets[0].sortState)
    }

    @Test("A file's sort state is read, and a new sort replaces it")
    func sortStateIsReadAndReplaced() throws {
        let data = try cityPackage(
            "<sortState ref=\"A2:B6\"><sortCondition descending=\"1\" ref=\"B2:B6\"/></sortState>")
        var book = try XLSXReader.workbook(from: data)
        #expect(book.sheets[0].sortState == SortState(
            range: range("A2:B6"), keys: [SortKey(column: 1, isAscending: false)]))
        try book.sheets[0].sortRows(in: range("A1:B6"), by: [SortKey(column: 0)], hasHeader: true)
        let xml = try savedSheet(book)
        #expect(xml.components(separatedBy: "<sortState").count == 2)
        #expect(xml.contains("<sortState ref=\"A2:B6\"><sortCondition ref=\"A2:A6\"/></sortState>"))
    }

    // MARK: - Filtering

    @Test("A value list hides the rows whose value is not in it")
    func filtersByValues() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["osaka", "Kyoto"], includesBlanks: false), forColumn: 1)
        #expect(book.sheets[0].hiddenRows == [2, 4])
        #expect(book.sheets[0].autoFilter?.filteredRows == [2, 4])
    }

    @Test("Blanks are shown only when the list includes them")
    func filtersBlanks() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["10"], includesBlanks: true), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 3, 4])
        book.sheets[0].setFilter(.values(["10"], includesBlanks: false), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 3, 4, 5])
    }

    @Test("Two filtered columns show only the rows both let through")
    func filtersByTwoColumns() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Tokyo"], includesBlanks: false), forColumn: 1)
        book.sheets[0].setFilter(.conditions(.init(.greaterThan, "20")), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 2, 3, 5])
        // The other column's list offers only what is still showing.
        #expect(book.sheets[0].filterValues(forColumn: 1).values == ["Osaka", "Tokyo"])
    }

    @Test("Conditions compare numbers, and two of them join with and or or")
    func filtersByNumberConditions() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(
            .conditions(.init(.greaterThanOrEqual, "20"), .init(.lessThan, "40"), matchesBoth: true), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [2, 4, 5])
        book.sheets[0].setFilter(
            .conditions(.init(.equal, "10"), .init(.equal, "40"), matchesBoth: false), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 3, 5])
        book.sheets[0].setFilter(.conditions(.init(.notEqual, "10")), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [2])
    }

    @Test("Text conditions take wildcards, which is how contains and begins with are written")
    func filtersByTextConditions() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.conditions(.init(.equal, "*o*")), forColumn: 0)
        #expect(book.sheets[0].hiddenRows == [2])
        book.sheets[0].setFilter(.conditions(.init(.equal, "s*")), forColumn: 0)
        #expect(book.sheets[0].hiddenRows == [1, 2, 4, 5])
        book.sheets[0].setFilter(.conditions(.init(.notEqual, "*o")), forColumn: 0)
        #expect(book.sheets[0].hiddenRows == [3, 4, 5])
        // A single space stands for a blank cell.
        book.sheets[0].setFilter(nil, forColumn: 0)
        book.sheets[0].setFilter(.conditions(.init(.notEqual, " ")), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [5])
    }

    @Test("Top and bottom items keep the largest or smallest numbers")
    func filtersTopItems() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.top(count: 2), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [2, 3, 5])
        book.sheets[0].setFilter(.top(count: 1, isBottom: true), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 3, 4, 5])
        book.sheets[0].setFilter(.top(count: 50, isPercent: true), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [2, 3, 5])
    }

    @Test("Rows hidden by hand stay hidden when the filter is cleared or removed")
    func filterKeepsManuallyHiddenRows() {
        var book = workbook()
        book.sheets[0].setRows(4...4, hidden: true)
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Osaka"], includesBlanks: false), forColumn: 1)
        #expect(book.sheets[0].hiddenRows == [2, 4, 5])
        #expect(book.sheets[0].autoFilter?.filteredRows == [2, 4, 5])
        book.sheets[0].clearFilterCriteria()
        #expect(book.sheets[0].hiddenRows == [4])
        #expect(book.sheets[0].autoFilter != nil)

        book.sheets[0].setFilter(.values(["Osaka"], includesBlanks: false), forColumn: 1)
        book.sheets[0].setRows(7...7, hidden: true)
        book.sheets[0].setAutoFilter(on: nil)
        #expect(book.sheets[0].hiddenRows == [4, 7])
        #expect(book.sheets[0].autoFilter == nil)
    }

    @Test("Sorting a filtered range hides the rows the filter turns away, wherever they land")
    func sortingReappliesFilter() throws {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Tokyo"], includesBlanks: false), forColumn: 1)
        try book.sheets[0].sortRows(in: range("A1:C6"), by: [SortKey(column: 1, isAscending: false)], hasHeader: true)
        #expect(column("B", rows: 2...6, in: book.sheets[0]) == ["Tokyo", "Tokyo", "Osaka", "Osaka", "Kyoto"])
        #expect(book.sheets[0].hiddenRows == [3, 4, 5])
        // The sort belongs to the filter, as Excel writes it.
        let xml = try savedSheet(book)
        #expect(xml.contains("<sortState ref=\"A2:C6\"><sortCondition descending=\"1\" ref=\"B2:B6\"/></sortState></autoFilter>"))
    }

    @Test("SUBTOTAL passes over filtered rows but counts rows hidden by hand")
    func subtotalSkipsFilteredRows() {
        var entries = Self.entries
        entries["E1"] = "=SUBTOTAL(9,C2:C6)"
        entries["E2"] = "=SUBTOTAL(109,C2:C6)"
        entries["E3"] = "=SUM(C2:C6)"
        entries["E4"] = "=AGGREGATE(9,5,C2:C6)"
        var book = workbook(entries)
        book.sheets[0].setRows(2...2, hidden: true)
        book.recalculate()
        func value(_ reference: String) -> CellValue { book.sheets[0][CellAddress(a1: reference)!].value }
        #expect(value("E1") == .number(100))
        #expect(value("E2") == .number(90))

        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Osaka"], includesBlanks: false), forColumn: 1)
        book.recalculate()
        // Osaka is rows 2 and 4 (30 and 20); row 3 is hidden by hand and by the filter.
        #expect(value("E1") == .number(50))
        #expect(value("E2") == .number(50))
        #expect(value("E3") == .number(100))
        #expect(value("E4") == .number(50))
    }

    @Test("The filter follows rows and columns inserted and removed")
    func filterFollowsStructureEdits() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.values(["Tokyo"], includesBlanks: false), forColumn: 1)
        book.sheets[0].insertRows(2, at: 0)
        #expect(book.sheets[0].autoFilter?.range == range("A3:C8"))
        #expect(book.sheets[0].autoFilter?.filteredRows == [3, 5, 7])
        #expect(book.sheets[0].hiddenRows == [3, 5, 7])

        book.sheets[0].insertColumns(1, at: 1)
        #expect(book.sheets[0].autoFilter?.range == range("A3:D8"))
        #expect(book.sheets[0].autoFilter?.columns.keys.sorted() == [2])
        book.sheets[0].removeColumns(2...2)
        #expect(book.sheets[0].autoFilter?.range == range("A3:C8"))
        #expect(book.sheets[0].autoFilter?.columns.isEmpty == true)

        // Removing the header row takes the filter with it.
        book.sheets[0].removeRows(2...2)
        #expect(book.sheets[0].autoFilter == nil)
        #expect(book.sheets[0].hiddenRows.isEmpty)
    }

    // MARK: - Files

    @Test("A file's filter is read with its value list and applied")
    func readsAndAppliesValueFilter() throws {
        let body = "<autoFilter ref=\"A1:B6\"><filterColumn colId=\"0\"><filters>"
            + "<filter val=\"Osaka\"/><filter val=\"Kyoto\"/></filters></filterColumn></autoFilter>"
        // The file hides row 3 only; the filter also turns away row 6.
        let book = try XLSXReader.workbook(from: try cityPackage(body, hidden: [3]))
        let sheet = book.sheets[0]
        #expect(sheet.autoFilter?.range == range("A1:B6"))
        #expect(sheet.autoFilter?.columns == [0: .values(["Osaka", "Kyoto"], includesBlanks: false)])
        #expect(sheet.hiddenRows == [2, 5])
        #expect(sheet.autoFilter?.filteredRows == [2, 5])
        #expect(sheet.hasFilterButton(at: CellAddress(a1: "B1")!))
        #expect(!sheet.hasFilterButton(at: CellAddress(a1: "B2")!))
        #expect(!book.unsupportedFeatures.preserved.contains(.autoFilter))
        #expect(!book.unsupportedFeatures.lost.contains(.autoFilter))
    }

    @Test("Conditions, top items and hidden buttons are read and written back")
    func roundTripsCriteria() throws {
        let body = "<autoFilter ref=\"A1:B6\">"
            + "<filterColumn colId=\"0\" hiddenButton=\"1\"><customFilters and=\"1\">"
            + "<customFilter operator=\"notEqual\" val=\"*yo*\"/><customFilter val=\"O*\"/></customFilters></filterColumn>"
            + "<filterColumn colId=\"1\"><top10 top=\"0\" val=\"3\"/></filterColumn></autoFilter>"
        let book = try XLSXReader.workbook(from: try cityPackage(body))
        let filter = try #require(book.sheets[0].autoFilter)
        #expect(filter.columns[0] == .conditions(.init(.notEqual, "*yo*"), .init(.equal, "O*"), matchesBoth: true))
        #expect(filter.columns[1] == .top(count: 3, isBottom: true))
        #expect(filter.hiddenButtons == [0])
        #expect(book.sheets[0].hiddenRows == [2, 4, 5])

        let xml = try savedSheet(book)
        #expect(xml.contains(body))
        for row in [3, 5, 6] { #expect(xml.contains("<row r=\"\(row)\" hidden=\"1\"")) }
        #expect(!xml.contains("<row r=\"2\" hidden"))
        let reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(reopened.sheets[0].autoFilter == filter)
        #expect(reopened.sheets[0].hiddenRows == [2, 4, 5])
    }

    @Test("A date group in a value list shows the dates under it")
    func readsDateGroups() throws {
        let rows = "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>Day</t></is></c></row>"
            + "<row r=\"2\"><c r=\"A2\"><v>45292</v></c></row>"   // 2024-01-01
            + "<row r=\"3\"><c r=\"A3\"><v>45323</v></c></row>"   // 2024-02-01
            + "<row r=\"4\"><c r=\"A4\"><v>45658</v></c></row>"   // 2025-01-01
        let body = "<autoFilter ref=\"A1:A4\"><filterColumn colId=\"0\"><filters>"
            + "<dateGroupItem year=\"2024\" month=\"2\" dateTimeGrouping=\"month\"/>"
            + "<dateGroupItem year=\"2025\" dateTimeGrouping=\"year\"/></filters></filterColumn></autoFilter>"
        let book = try XLSXReader.workbook(from: try package(sheetData: rows, sheetBody: body))
        #expect(book.sheets[0].hiddenRows == [1])
        #expect(try savedSheet(book).contains(body))
    }

    @Test("Columns sort from left to right by a row")
    func sortsLeftToRight() throws {
        var book = workbook(["A1": "c", "B1": "a", "C1": "b", "A2": "3", "B2": "=A2*2", "C2": "2"])
        try book.sheets[0].sortColumns(in: range("A1:C2"), by: [SortKey(column: 0)])
        #expect(column("A", rows: 1...2, in: book.sheets[0]) == ["a", "6"])
        #expect(column("B", rows: 1...1, in: book.sheets[0]) == ["b"])
        #expect(column("C", rows: 1...1, in: book.sheets[0]) == ["c"])
        // The formula went one column left, and so did what it reads.
        #expect(book.sheets[0][CellAddress(a1: "A2")!].formula == "#REF!*2")
        #expect(book.sheets[0].sortState == SortState(
            range: range("A1:C2"), keys: [SortKey(column: 0)], isLeftToRight: true))
        #expect(try savedSheet(book).contains(
            "<sortState columnSort=\"1\" ref=\"A1:C2\"><sortCondition ref=\"A1:C1\"/></sortState>"))
    }

    @Test("A custom list orders its items as listed, and the rest after them")
    func sortsByCustomList() throws {
        var book = workbook(["A1": "Day", "A2": "Wed", "A3": "zebra", "A4": "Mon", "A5": "apple", "A6": "tue"])
        let days = SortKey(column: 0, order: .customList(["Mon", "Tue", "Wed"]))
        try book.sheets[0].sortRows(in: range("A1:A6"), by: [days], hasHeader: true)
        #expect(column("A", rows: 2...6, in: book.sheets[0]) == ["Mon", "tue", "Wed", "apple", "zebra"])

        var descending = days
        descending.isAscending = false
        try book.sheets[0].sortRows(in: range("A1:A6"), by: [descending], hasHeader: true)
        #expect(column("A", rows: 2...6, in: book.sheets[0]) == ["Wed", "tue", "Mon", "apple", "zebra"])

        let reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(reopened.sheets[0].sortState?.keys == [descending])
    }

    @Test("Sorting by colour gathers the cells of that colour")
    func sortsByColour() throws {
        var book = workbook(["A1": "1", "A2": "2", "A3": "3", "A4": "4"])
        book.sheets[0][CellAddress(a1: "A2")!].style.fillColorHex = "FFFFFF00"
        book.sheets[0][CellAddress(a1: "A4")!].style.fillColorHex = "ffffff00"
        book.sheets[0][CellAddress(a1: "A3")!].style.textColorHex = "FFFF0000"
        try book.sheets[0].sortRows(
            in: range("A1:A4"), by: [SortKey(column: 0, order: .cellColor("FFFFFF00"))], hasHeader: false)
        #expect(column("A", rows: 1...4, in: book.sheets[0]) == ["2", "4", "1", "3"])
        try book.sheets[0].sortRows(
            in: range("A1:A4"), by: [SortKey(column: 0, isAscending: false, order: .fontColor("FFFF0000"))], hasHeader: false)
        #expect(column("A", rows: 1...4, in: book.sheets[0]) == ["2", "4", "1", "3"])
        try book.sheets[0].sortRows(
            in: range("A1:A4"), by: [SortKey(column: 0, order: .cellColor(nil))], hasHeader: false)
        #expect(column("A", rows: 1...4, in: book.sheets[0]) == ["1", "3", "2", "4"])
        // A sort by colour has no place in the file without a style record.
        #expect(book.sheets[0].sortState == nil)
    }

    @MainActor
    @Test("The sort panel reads a typed list and the colours of a column")
    func sortPanelHelpers() {
        #expect(SortKey.listItems(from: " Low,Medium ,, High、Top") == ["Low", "Medium", "High", "Top"])
        #expect(SortKey.presetLists.map(\.count) == [7, 7, 12, 12])
        #expect(SortOnKind(SortOnKind.cellColor.order(colors: ["FF00FF00", nil])) == .cellColor)
        #expect(SortOnKind.cellColor.order(colors: ["FF00FF00", nil]) == .cellColor("FF00FF00"))

        var book = workbook()
        book.sheets[0][CellAddress(a1: "C3")!].style.fillColorHex = "ff00ff00"
        book.sheets[0][CellAddress(a1: "C5")!].style.fillColorHex = "FFFF0000"
        book.sheets[0][CellAddress(a1: "B3")!].style.textColorHex = "FF0000FF"
        let sheet = book.sheets[0]
        #expect(sheet.sortColors(ofLine: 2, in: range("A1:C6"), isLeftToRight: false, text: false)
            == [nil, "FF00FF00", "FFFF0000"])
        #expect(sheet.sortColors(ofLine: 2, in: range("A1:C6"), isLeftToRight: true, text: true)
            == [nil, "FF0000FF"])

        let state = EditorState()
        state.activeSheetID = sheet.id
        state.sort(range("A1:C2"), by: [SortKey(column: 1)], hasHeader: false, isLeftToRight: true, in: &book)
        #expect(column("A", rows: 1...2, in: book.sheets[0]) == ["Amount", "30"])
    }

    @Test("Above and below average are measured against the column's numbers")
    func filtersAgainstTheAverage() {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].setFilter(.dynamic(.aboveAverage), forColumn: 2)
        // 30, 10, 20, 40 average 25; the blank is neither above nor below.
        #expect(book.sheets[0].hiddenRows == [2, 3, 5])
        book.sheets[0].setFilter(.dynamic(.belowAverage), forColumn: 2)
        #expect(book.sheets[0].hiddenRows == [1, 4, 5])
    }

    @Test("A date filter's period is counted from today")
    func dynamicDatePeriods() {
        // Wednesday 9 December 2026.
        let today = FormulaDates.serial(year: 2026, month: 12, day: 9)
        func period(_ kind: DynamicFilter) -> [String]? {
            kind.period(today: today).map { period in
                [period.lowerBound, period.upperBound - 1].map {
                    let date = FormulaDates.components(fromSerial: $0)
                    return "\(date.year)-\(date.month)-\(date.day)"
                }
            }
        }
        #expect(period(.today) == ["2026-12-9", "2026-12-9"])
        #expect(period(.yesterday) == ["2026-12-8", "2026-12-8"])
        #expect(period(.tomorrow) == ["2026-12-10", "2026-12-10"])
        #expect(period(.thisWeek) == ["2026-12-6", "2026-12-12"])
        #expect(period(.lastWeek) == ["2026-11-29", "2026-12-5"])
        #expect(period(.nextWeek) == ["2026-12-13", "2026-12-19"])
        #expect(period(.thisMonth) == ["2026-12-1", "2026-12-31"])
        #expect(period(.lastMonth) == ["2026-11-1", "2026-11-30"])
        #expect(period(.nextMonth) == ["2027-1-1", "2027-1-31"])
        #expect(period(.thisQuarter) == ["2026-10-1", "2026-12-31"])
        #expect(period(.lastQuarter) == ["2026-7-1", "2026-9-30"])
        #expect(period(.nextQuarter) == ["2027-1-1", "2027-3-31"])
        #expect(period(.thisYear) == ["2026-1-1", "2026-12-31"])
        #expect(period(.lastYear) == ["2025-1-1", "2025-12-31"])
        #expect(period(.nextYear) == ["2027-1-1", "2027-12-31"])
        #expect(period(.yearToDate) == ["2026-1-1", "2026-12-9"])
        #expect(period(.march) == nil)
    }

    @Test("A date filter shows the rows whose dates fall in its period")
    func filtersByDatePeriod() {
        var book = workbook(["A1": "When", "A2": "2026-12-09", "A3": "2026-11-30", "A4": "2025-03-14", "A5": "soon"])
        book.sheets[0].setAutoFilter(on: range("A1:A5"))
        let today = FormulaDates.serial(year: 2026, month: 12, day: 9)
        func hidden(_ kind: DynamicFilter) -> Set<Int> {
            var filter = book.sheets[0].autoFilter!
            filter.columns[0] = .dynamic(kind)
            return book.sheets[0].rowsFilteredOut(by: filter, today: today)
        }
        #expect(hidden(.today) == [2, 3, 4])
        #expect(hidden(.lastMonth) == [1, 3, 4])
        #expect(hidden(.thisYear) == [3, 4])
        #expect(hidden(.march) == [1, 2, 4])
        #expect(hidden(.firstQuarter) == [1, 2, 4])
        #expect(hidden(.fourthQuarter) == [3, 4])
    }

    @Test("A dynamic filter in a file is applied and written back")
    func readsDynamicFilter() throws {
        let body = "<autoFilter ref=\"A1:B6\"><filterColumn colId=\"1\">"
            + "<dynamicFilter type=\"aboveAverage\" val=\"2\"/></filterColumn></autoFilter>"
        let book = try XLSXReader.workbook(from: try cityPackage(body, hidden: []))
        #expect(book.sheets[0].autoFilter?.columns[1] == .dynamic(.aboveAverage))
        #expect(book.sheets[0].autoFilter?.isEvaluable == true)
        #expect(try savedSheet(book).contains("<dynamicFilter type=\"aboveAverage\"/>"))
    }

    @Test("Rows a dynamic filter hid when the file was saved come back if they pass now")
    func dynamicFilterDropsStaleRows() throws {
        let body = "<autoFilter ref=\"A1:B6\"><filterColumn colId=\"1\">"
            + "<dynamicFilter type=\"aboveAverage\"/></filterColumn></autoFilter>"
        var book = try XLSXReader.workbook(from: try cityPackage(body, hidden: [6]))
        #expect(book.sheets[0].hiddenRows == [1, 2, 3])
        book.sheets[0].clearFilterCriteria()
        #expect(book.sheets[0].hiddenRows.isEmpty)
    }

    @Test("A colour filter keeps the cells of one fill, and survives a save")
    func colorFilter() throws {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        for reference in ["A2", "A4"] { book.sheets[0][CellAddress(a1: reference)!].style.fillColorHex = "FFFFCC00" }
        book.sheets[0][CellAddress(a1: "A3")!].style.textColorHex = "FFFF0000"
        book.setColorFilter("ffffcc00", isText: false, forColumn: 0, onSheetAt: 0)
        #expect(book.sheets[0].hiddenRows == [2, 4, 5])

        let read = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(read.sheets[0].hiddenRows == [2, 4, 5])
        guard case .color(let color, false, _)? = read.sheets[0].filterCriterion(forColumn: 0) else {
            Issue.record("the colour filter was not read back")
            return
        }
        #expect(color?.uppercased() == "FFFFCC00")

        book.setColorFilter("FFFF0000", isText: true, forColumn: 0, onSheetAt: 0)
        #expect(book.sheets[0].hiddenRows == [1, 3, 4, 5])
        book.setColorFilter(nil, isText: false, forColumn: 0, onSheetAt: 0)
        #expect(book.sheets[0].hiddenRows == [1, 3])
        book.sheets[0].clearFilterCriteria()
        #expect(book.sheets[0].hiddenRows.isEmpty)
    }

    @Test("The filter panel offers the dynamic filters without a value")
    func panelOffersDynamicFilters() {
        #expect(FilterConditionKind.thisMonth.criterion(for: "") == .dynamic(.thisMonth))
        #expect(FilterConditionKind.aboveAverage.criterion(for: "ignored") == .dynamic(.aboveAverage))
        #expect(FilterConditionKind.equals.criterion(for: "") == nil)
        let shown = FilterConditionKind.described(.dynamic(.yearToDate))
        #expect(shown?.kind == .yearToDate)
        for kind in FilterConditionKind.allCases { #expect(!kind.title.hasPrefix("Filter.")) }
    }

    @Test("A filter Tables cannot work out keeps the file's hidden rows and its XML")
    func keepsUnknownCriteria() throws {
        let body = "<autoFilter ref=\"A1:B6\"><filterColumn colId=\"1\">"
            + "<colorFilter dxfId=\"0\"/></filterColumn>"
            + "<sortState ref=\"A2:B6\"><sortCondition ref=\"A2:A6\"/></sortState></autoFilter>"
        let book = try XLSXReader.workbook(from: try cityPackage(body, hidden: [4, 5]))
        let sheet = book.sheets[0]
        #expect(sheet.hiddenRows == [3, 4])
        #expect(sheet.autoFilter?.filteredRows == [3, 4])
        #expect(sheet.sortState == SortState(range: range("A2:B6"), keys: [SortKey(column: 0)]))
        let xml = try savedSheet(book)
        #expect(xml.contains(body))
        #expect(xml.components(separatedBy: "<autoFilter").count == 2)
    }

    @Test("A filter set in the app is written in its schema slot and read back")
    func writesNewFilter() throws {
        var book = workbook()
        book.sheets[0].setAutoFilter(on: range("A1:C6"))
        book.sheets[0].merge(range("D8:E8"))
        book.sheets[0].setFilter(.values(["Tokyo", "A&B"], includesBlanks: true), forColumn: 1)
        let xml = try savedSheet(book)
        #expect(xml.contains(
            "<autoFilter ref=\"A1:C6\"><filterColumn colId=\"1\"><filters blank=\"1\">"
                + "<filter val=\"A&amp;B\"/><filter val=\"Tokyo\"/></filters></filterColumn></autoFilter>"))
        let data = try #require(xml.range(of: "</sheetData>")), filter = try #require(xml.range(of: "<autoFilter"))
        let merges = try #require(xml.range(of: "<mergeCells"))
        #expect(data.lowerBound < filter.lowerBound && filter.lowerBound < merges.lowerBound)

        let reopened = try XLSXReader.workbook(from: try XLSXWriter.data(from: book))
        #expect(reopened.sheets[0].autoFilter?.columns == book.sheets[0].autoFilter?.columns)
        #expect(reopened.sheets[0].hiddenRows == [1, 3, 5])

        // Taking the filter away takes it out of the file too.
        book.sheets[0].setAutoFilter(on: nil)
        #expect(!(try savedSheet(book).contains("<autoFilter")))
    }
}
