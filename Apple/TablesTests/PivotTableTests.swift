import Foundation
import Testing
@testable import TablesEngine

/// A workbook laid out the way Excel writes one with a PivotTable and a
/// slicer: a sheet of data, a sheet with the PivotTable's cells as Excel
/// left them, the cache definition and records, the PivotTable definition,
/// and a slicer on its Region field.
enum PivotFixture {
    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let x14 = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"

    /// Region, Product, Amount.
    static let rows: [(String, String, Double)] = [
        ("East", "Apples", 10), ("West", "Apples", 20), ("East", "Pears", 5),
        ("West", "Pears", 7), ("North", "Apples", 3), ("East", "Apples", 4),
    ]

    static let cacheDefinition = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <pivotCacheDefinition xmlns="\(main)" xmlns:r="\(rel)" r:id="rId1" refreshedBy="Kei" \
    refreshedDate="45000.5" createdVersion="8" refreshedVersion="8" minRefreshableVersion="3" recordCount="6">\
    <cacheSource type="worksheet"><worksheetSource ref="A1:C7" sheet="Data"/></cacheSource>\
    <cacheFields count="3">\
    <cacheField name="Region" numFmtId="0"><sharedItems count="3"><s v="East"/><s v="West"/><s v="North"/></sharedItems></cacheField>\
    <cacheField name="Product" numFmtId="0"><sharedItems count="2"><s v="Apples"/><s v="Pears"/></sharedItems></cacheField>\
    <cacheField name="Amount" numFmtId="0"><sharedItems containsSemiMixedTypes="0" containsString="0" \
    containsNumber="1" containsInteger="1" minValue="3" maxValue="20"/></cacheField>\
    </cacheFields><extLst><ext uri="{725AE2AE-9491-48be-B2B4-4EB974FC3084}" xmlns:x14="\(x14)">\
    <x14:pivotCacheDefinition pivotCacheId="1"/></ext></extLst></pivotCacheDefinition>
    """

    static let cacheRecords = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <pivotCacheRecords xmlns="\(main)" xmlns:r="\(rel)" count="6">\
    <r><x v="0"/><x v="0"/><n v="10"/></r><r><x v="1"/><x v="0"/><n v="20"/></r>\
    <r><x v="0"/><x v="1"/><n v="5"/></r><r><x v="1"/><x v="1"/><n v="7"/></r>\
    <r><x v="2"/><x v="0"/><n v="3"/></r><r><x v="0"/><x v="0"/><n v="4"/></r>\
    </pivotCacheRecords>
    """

    static let pivotTable = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <pivotTableDefinition xmlns="\(main)" name="PivotTable1" cacheId="5" applyNumberFormats="0" \
    applyBorderFormats="0" applyFontFormats="0" applyPatternFormats="0" applyAlignmentFormats="0" \
    applyWidthHeightFormats="1" dataCaption="Values" updatedVersion="8" minRefreshableVersion="3" \
    useAutoFormatting="1" itemPrintTitles="1" createdVersion="8" indent="0" outline="1" outlineData="1" \
    multipleFieldFilters="0">\
    <location ref="A3:D8" firstHeaderRow="1" firstDataRow="2" firstDataCol="1"/>\
    <pivotFields count="3">\
    <pivotField axis="axisRow" showAll="0"><items count="4"><item x="0"/><item x="2"/><item x="1"/><item t="default"/></items></pivotField>\
    <pivotField axis="axisCol" showAll="0"><items count="3"><item x="0"/><item x="1"/><item t="default"/></items></pivotField>\
    <pivotField dataField="1" showAll="0"/>\
    </pivotFields>\
    <rowFields count="1"><field x="0"/></rowFields>\
    <rowItems count="4"><i><x/></i><i><x v="1"/></i><i><x v="2"/></i><i t="grand"><x/></i></rowItems>\
    <colFields count="1"><field x="1"/></colFields>\
    <colItems count="3"><i><x/></i><i><x v="1"/></i><i t="grand"><x/></i></colItems>\
    <dataFields count="1"><dataField name="Sum of Amount" fld="2" baseField="0" baseItem="0"/></dataFields>\
    <pivotTableStyleInfo name="PivotStyleLight16" showRowHeaders="1" showColHeaders="1" showRowStripes="0" \
    showColStripes="0" showLastColumn="1"/></pivotTableDefinition>
    """

    static let slicerCache = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <slicerCacheDefinition xmlns="\(x14)" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    mc:Ignorable="x" xmlns:x="\(main)" name="Slicer_Region" sourceName="Region">\
    <pivotTables><pivotTable tabId="2" name="PivotTable1"/></pivotTables>\
    <data><tabular pivotCacheId="1"><items count="3"><i x="0" s="1"/><i x="2" s="1"/><i x="1" s="1"/></items></tabular></data>\
    </slicerCacheDefinition>
    """

    static let slicer = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <slicers xmlns="\(x14)" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    mc:Ignorable="x xr10" xmlns:x="\(main)" xmlns:xr10="http://schemas.microsoft.com/office/spreadsheetml/2016/revision10">\
    <slicer name="Region" cache="Slicer_Region" caption="Region" rowHeight="241300"/></slicers>
    """

    /// The cells Excel leaves on the PivotTable's sheet, from A3.
    static let pivotCells: [[(any Sendable)?]] = [
        ["Sum of Amount", "Column Labels", nil, nil],
        ["Row Labels", "Apples", "Pears", "Grand Total"],
        ["East", 14.0, 5.0, 19.0],
        ["North", 3.0, nil, 3.0],
        ["West", 20.0, 7.0, 27.0],
        ["Grand Total", 37.0, 12.0, 49.0],
    ]

    static func data(withSlicer: Bool = true) throws -> Data {
        var strings: [String] = []
        func cell(_ ref: String, _ value: (any Sendable)?) -> String {
            switch value {
            case let text as String:
                if !strings.contains(text) { strings.append(text) }
                return "<c r=\"\(ref)\" t=\"s\"><v>\(strings.firstIndex(of: text)!)</v></c>"
            case let number as Double:
                return "<c r=\"\(ref)\"><v>\(XLSXWriter.format(number))</v></c>"
            default:
                return ""
            }
        }
        func sheet(_ rows: [[(any Sendable)?]], firstRow: Int, tail: String = "") -> String {
            var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            xml += "<worksheet xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheetData>"
            for (offset, row) in rows.enumerated() {
                xml += "<row r=\"\(firstRow + offset)\">"
                for (column, value) in row.enumerated() {
                    xml += cell(CellAddress(row: firstRow + offset - 1, column: column).a1, value)
                }
                xml += "</row>"
            }
            return xml + "</sheetData>\(tail)</worksheet>"
        }
        let dataSheet = sheet([["Region", "Product", "Amount"]] + rows.map { [$0.0, $0.1, $0.2] }, firstRow: 1)
        let slicerList = withSlicer ? """
        <extLst><ext uri="{A8765BA9-456A-4dab-B4F3-ACF838C121DE}" xmlns:x14="\(x14)">\
        <x14:slicerList><x14:slicer r:id="rId2"/></x14:slicerList></ext></extLst>
        """ : ""
        let pivotSheet = sheet(pivotCells, firstRow: 3, tail: slicerList)
        let sharedStrings = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><sst xmlns=\"\(main)\""
            + " count=\"\(strings.count)\" uniqueCount=\"\(strings.count)\">"
            + strings.map { "<si><t>\(XMLLite.escape($0))</t></si>" }.joined() + "</sst>"

        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        var overrides = [
            ("/xl/workbook.xml", "\(type).sheet.main+xml"),
            ("/xl/worksheets/sheet1.xml", "\(type).worksheet+xml"),
            ("/xl/worksheets/sheet2.xml", "\(type).worksheet+xml"),
            ("/xl/styles.xml", "\(type).styles+xml"),
            ("/xl/sharedStrings.xml", "\(type).sharedStrings+xml"),
            ("/xl/pivotTables/pivotTable1.xml", "\(type).pivotTable+xml"),
            ("/xl/pivotCache/pivotCacheDefinition1.xml", "\(type).pivotCacheDefinition+xml"),
            ("/xl/pivotCache/pivotCacheRecords1.xml", "\(type).pivotCacheRecords+xml"),
        ]
        if withSlicer {
            overrides += [
                ("/xl/slicers/slicer1.xml", "application/vnd.ms-excel.slicer+xml"),
                ("/xl/slicerCaches/slicerCache1.xml", "application/vnd.ms-excel.slicerCache+xml"),
            ]
        }
        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + overrides.map { "<Override PartName=\"\($0.0)\" ContentType=\"\($0.1)\"/>" }.joined() + "</Types>"
        func rels(_ entries: [(String, String, String)]) -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
                + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + entries.map { "<Relationship Id=\"\($0.0)\" Type=\"\($0.1)\" Target=\"\($0.2)\"/>" }.joined()
                + "</Relationships>"
        }
        var workbookRels = [
            ("rId1", "\(rel)/worksheet", "worksheets/sheet1.xml"),
            ("rId2", "\(rel)/worksheet", "worksheets/sheet2.xml"),
            ("rId3", "\(rel)/pivotCacheDefinition", "pivotCache/pivotCacheDefinition1.xml"),
            ("rId4", "\(rel)/styles", "styles.xml"),
            ("rId5", "\(rel)/sharedStrings", "sharedStrings.xml"),
        ]
        var workbookExtensions = ""
        if withSlicer {
            workbookRels.append(("rId6", "http://schemas.microsoft.com/office/2007/relationships/slicerCache",
                                 "slicerCaches/slicerCache1.xml"))
            workbookExtensions = "<extLst><ext uri=\"{BBE1A952-AA13-448e-AADC-164F8A28A991}\" xmlns:x14=\"\(x14)\">"
                + "<x14:slicerCaches><x14:slicerCache r:id=\"rId6\"/></x14:slicerCaches></ext></extLst>"
        }
        let workbook = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets>"
            + "<sheet name=\"Data\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Pivot\" sheetId=\"2\" r:id=\"rId2\"/></sheets>"
            + (withSlicer ? "<definedNames><definedName name=\"Slicer_Region\">#N/A</definedName></definedNames>" : "")
            + "<calcPr calcId=\"191029\"/><pivotCaches><pivotCache cacheId=\"5\" r:id=\"rId3\"/></pivotCaches>"
            + workbookExtensions + "</workbook>"
        let styles = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><styleSheet xmlns=\"\(main)\">"
            + "<fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/></cellXfs>"
            + "</styleSheet>"
        var pivotSheetRels = [("rId1", "\(rel)/pivotTable", "../pivotTables/pivotTable1.xml")]
        if withSlicer {
            pivotSheetRels.append(("rId2", "http://schemas.microsoft.com/office/2007/relationships/slicer",
                                   "../slicers/slicer1.xml"))
        }
        var entries: [(path: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rels([("rId1", "\(rel)/officeDocument", "xl/workbook.xml")]).utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(rels(workbookRels).utf8)),
            ("xl/styles.xml", Data(styles.utf8)),
            ("xl/worksheets/sheet1.xml", Data(dataSheet.utf8)),
            ("xl/worksheets/sheet2.xml", Data(pivotSheet.utf8)),
            ("xl/worksheets/_rels/sheet2.xml.rels", Data(rels(pivotSheetRels).utf8)),
            ("xl/sharedStrings.xml", Data(sharedStrings.utf8)),
            ("xl/pivotTables/pivotTable1.xml", Data(pivotTable.utf8)),
            ("xl/pivotTables/_rels/pivotTable1.xml.rels", Data(rels([
                ("rId1", "\(rel)/pivotCacheDefinition", "../pivotCache/pivotCacheDefinition1.xml"),
            ]).utf8)),
            ("xl/pivotCache/pivotCacheDefinition1.xml", Data(cacheDefinition.utf8)),
            ("xl/pivotCache/_rels/pivotCacheDefinition1.xml.rels", Data(rels([
                ("rId1", "\(rel)/pivotCacheRecords", "pivotCacheRecords1.xml"),
            ]).utf8)),
            ("xl/pivotCache/pivotCacheRecords1.xml", Data(cacheRecords.utf8)),
        ]
        if withSlicer {
            entries.append(("xl/slicers/slicer1.xml", Data(slicer.utf8)))
            entries.append(("xl/slicerCaches/slicerCache1.xml", Data(slicerCache.utf8)))
        }
        return try ZipArchive.archive(entries: entries)
    }
}

@Suite("PivotTables")
struct PivotTableTests {
    private func read(withSlicer: Bool = true) throws -> Workbook {
        try XLSXReader.workbook(from: try PivotFixture.data(withSlicer: withSlicer))
    }

    private func saved(_ workbook: Workbook) throws -> [String: Data] {
        try ZipArchive.entries(in: try XLSXWriter.data(from: workbook))
    }

    private func text(_ entries: [String: Data], _ path: String) throws -> String {
        String(decoding: try #require(entries[path], "\(path) is missing"), as: UTF8.self)
    }

    /// The PivotTable's cells, row by row, as values.
    private func grid(_ workbook: Workbook, _ range: CellRange) throws -> [[CellValue]] {
        let sheet = try #require(workbook.sheet(named: "Pivot"))
        return range.rowRange.map { row in range.columnRange.map { sheet[CellAddress(row: row, column: $0)].value } }
    }

    private func values(_ rows: [[(any Sendable)?]]) -> [[CellValue]] {
        rows.map { row in
            row.map { value -> CellValue in
                switch value {
                case let text as String: return .text(text)
                case let number as Double: return .number(number)
                default: return .empty
                }
            }
        }
    }

    private func setAmount(_ workbook: inout Workbook, row: Int, _ amount: Double) throws {
        let id = try #require(workbook.sheet(named: "Data")?.id)
        workbook[id]?[CellAddress(row: row, column: 2)] = Cell(value: .number(amount))
    }

    // MARK: - Reading

    @Test("A PivotTable's definition and cache are read: fields, areas, aggregation and records")
    func readsDefinitionAndCache() throws {
        let workbook = try read()
        let cache = try #require(workbook.pivotCaches.first)
        #expect(cache.cacheID == 5)
        #expect(cache.fields.map(\.name) == ["Region", "Product", "Amount"])
        #expect(cache.fields[0].sharedItems == [.text("East"), .text("West"), .text("North")])
        #expect(cache.fields[2].usesSharedItems == false)
        #expect(cache.source == .worksheet(sheet: "Data", reference: "A1:C7", name: nil))
        #expect(cache.records.count == 6)
        #expect(cache.records[1] == [.text("West"), .text("Apples"), .number(20)])

        let pivot = try #require(workbook.pivotTables.first)
        #expect(pivot.name == "PivotTable1")
        #expect(pivot.sheetID == workbook.sheet(named: "Pivot")?.id)
        #expect(pivot.location.a1 == "A3:D8")
        #expect(pivot.rowFields == [0])
        #expect(pivot.columnFields == [1])
        #expect(pivot.filters.isEmpty)
        #expect(pivot.dataFields == [PivotDataField(name: "Sum of Amount", field: 2, aggregation: .sum)])
        #expect(pivot.fields[0].items.map(\.sharedIndex) == [0, 2, 1, nil])
        #expect(pivot.area(of: 0) == .rows && pivot.area(of: 1) == .columns && pivot.area(of: 2) == .values)
        #expect(workbook.pivotTable(at: CellAddress(row: 5, column: 1), on: pivot.sheetID)?.id == pivot.id)

        let slicer = try #require(workbook.slicerCaches.first)
        #expect(slicer.sourceName == "Region")
        #expect(slicer.captions == ["Region"])
        #expect(workbook.slicerCaches(for: pivot).count == 1)
        #expect(workbook.unsupportedFeatures.lost.isEmpty)
    }

    @Test("Laid out from its cache, a PivotTable comes out as Excel drew it")
    func layoutMatchesExcel() throws {
        let workbook = try read()
        let pivot = try #require(workbook.pivotTables.first)
        let layout = pivot.layout(from: try #require(workbook.pivotCache(pivot.cacheID)))
        #expect(layout.cells.map { $0.map(\.cellValue) } == values(PivotFixture.pivotCells))
        #expect(layout.firstHeaderRow == 1 && layout.firstDataRow == 2 && layout.firstDataColumn == 1)
        #expect(layout.rowItems.map(\.indexes) == [[0], [1], [2], [0]])
        #expect(layout.columnItems.map(\.kind) == [nil, nil, "grand"])
    }

    @Test("Index compares a cell with its row, column and grand totals")
    func indexCalculation() throws {
        let workbook = try read()
        var pivot = try #require(workbook.pivotTables.first)
        let cache = try #require(workbook.pivotCache(pivot.cacheID))
        pivot.dataFields[0].showDataAs = "index"
        #expect(pivot.blocker(in: cache) == nil)
        let layout = pivot.layout(from: cache)
        let east = try #require(layout.cells[2][1].number)
        #expect(abs(east - 14.0 * 49 / (19 * 37)) < 1e-12)
        #expect(layout.cells[5][3] == .number(1))
        #expect(layout.cells[3][2] == .blank)
    }

    private func calculatedPivot(_ expression: String = "ROUND('Net Sales'/2,2)") throws -> Workbook {
        var entries = try ZipArchive.entries(in: PivotFixture.data(withSlicer: false))
        let cache = "xl/pivotCache/pivotCacheDefinition1.xml"
        let table = "xl/pivotTables/pivotTable1.xml"
        let definition = try text(entries, cache)
            .replacingOccurrences(of: "<cacheFields count=\"3\">", with: "<cacheFields count=\"5\">")
            .replacingOccurrences(of: "</cacheFields>", with: """
            <cacheField name="Calculated" databaseField="0" formula="\(expression)"/>\
            <cacheField name="Net Sales" databaseField="0" formula="Amount-2"/></cacheFields>
            """)
        let pivot = try text(entries, table)
            .replacingOccurrences(of: "<pivotFields count=\"3\">", with: "<pivotFields count=\"5\">")
            .replacingOccurrences(of: "<pivotField dataField=\"1\" showAll=\"0\"/>", with: """
            <pivotField/><pivotField dataField="1"/><pivotField/>
            """)
            .replacingOccurrences(of: "name=\"Sum of Amount\" fld=\"2\"", with: "name=\"Calculated\" fld=\"3\"")
        entries[cache] = Data(definition.utf8)
        entries[table] = Data(pivot.utf8)
        return try XLSXReader.workbook(from: entries)
    }

    @Test("Calculated measures run on group totals and keep their cache formulas")
    func calculatedFields() throws {
        var workbook = try calculatedPivot()
        let id = workbook.pivotTables[0].id
        try workbook.refreshPivotTable(id)
        let cells = try grid(workbook, workbook.pivotTables[0].location)
        #expect(cells[2][1] == .number(6))
        #expect(cells[2][3] == .number(8.5))
        #expect(cells[3][2] == .empty)
        #expect(cells[5][3] == .number(23.5))
        let entries = try saved(workbook)
        let records = try text(entries, "xl/pivotCache/pivotCacheRecords1.xml")
        #expect(!records.contains("<m"))
        var again = try XLSXReader.workbook(from: entries)
        #expect(again.pivotCaches[0].fields[3].formula == "ROUND('Net Sales'/2,2)")
        let source = try #require(again.sheets.firstIndex { $0.name == "Data" })
        again.sheets[source][CellAddress(row: 1, column: 2)] = Cell(value: .number(20))
        try again.refreshPivotTable(again.pivotTables[0].id)
        let updated = try grid(again, again.pivotTables[0].location)
        #expect(updated[2][1] == .number(11))
        #expect(updated[5][3] == .number(28.5))
    }

    @Test("Calculated fields follow filters, source edits and value placement")
    func calculatedFieldLayout() throws {
        var workbook = try calculatedPivot("IFERROR(ROUND('Net Sales'/Amount,4),0)")
        let pivot = workbook.pivotTables[0]
        #expect(workbook.pivotFieldsWithoutSlicer(of: pivot) == [0, 1, 2])
        #expect(throws: PivotRefreshError.unsupported(.calculatedFields)) {
            try workbook.addSlicer(to: pivot.id, field: 3)
        }
        #expect(throws: PivotRefreshError.unsupported(.calculatedFields)) {
            try workbook.updatePivotTable(pivot.id) { $0.rowFields.append(3) }
        }
        let old = workbook
        let source = try #require(workbook.sheets.firstIndex { $0.name == "Data" })
        workbook.sheets[source][CellAddress(row: 1, column: 2)] = Cell(value: .number(20))
        try workbook.refreshChangedPivotSources(from: old)
        let cells = try grid(workbook, workbook.pivotTables[0].location)
        #expect(cells[5][3] == .number(0.9661))
        let cache = try #require(workbook.pivotCache(pivot.cacheID))
        try workbook.updatePivotTable(pivot.id) {
            $0.fields[0].items[0].isHidden = true
            $0.place(field: 4, in: .values, cache: cache)
        }
        #expect(workbook.pivotTables[0].dataFields.last?.aggregation == .sum)
        let updated = try grid(workbook, workbook.pivotTables[0].location)
        #expect(updated.last?.last == .number(28))
    }

    @Test("Calculated fields refuse cycles, missing inputs and unsupported expressions atomically")
    func calculatedFieldGuards() throws {
        for expression in ["Calculated + Amount", "A1 + 1", "Unknown(Amount)", "Amount + Lost"] {
            var workbook = try calculatedPivot(expression)
            let before = workbook
            #expect(throws: PivotRefreshError.unsupported(.calculatedFields)) {
                try workbook.refreshPivotTable(workbook.pivotTables[0].id)
            }
            #expect(workbook == before)
        }
        var workbook = try calculatedPivot()
        let source = try #require(workbook.sheets.firstIndex { $0.name == "Data" })
        workbook.sheets[source][CellAddress(row: 0, column: 2)] = Cell(value: .text("Changed"))
        let before = workbook
        #expect(throws: PivotRefreshError.unsupported(.calculatedFields)) {
            try workbook.refreshPivotTable(workbook.pivotTables[0].id)
        }
        #expect(workbook == before)
    }

    @Test("Multiple custom subtotals aggregate records and survive refresh on either axis")
    func customSubtotals() throws {
        for onRows in [true, false] {
            var workbook = try read(withSlicer: false)
            let id = workbook.pivotTables[0].id
            try workbook.updatePivotTable(id) { pivot in
                pivot.rowFields = onRows ? [0, 1] : []
                pivot.columnFields = onRows ? [] : [0, 1]
                pivot.fields[0].customSubtotals = [.count, .average, .max]
            }
            try workbook.refreshPivotTable(id)
            var again = try XLSXReader.workbook(from: saved(workbook))
            try again.refreshPivotTable(again.pivotTables[0].id)
            let pivot = again.pivotTables[0]
            #expect(pivot.fields[0].customSubtotals == [.count, .average, .max])
            let cache = try #require(again.pivotCache(pivot.cacheID))
            let layout = pivot.layout(from: cache)
            let items = onRows ? layout.rowItems : layout.columnItems
            for (kind, expected) in [("countA", 3.0), ("avg", 19.0 / 3), ("max", 10.0)] {
                let index = try #require(items.firstIndex { $0.kind == kind })
                let row = layout.firstDataRow + (onRows ? index : 0)
                let column = layout.firstDataColumn + (onRows ? 0 : index)
                #expect(layout.cells[row][column] == .number(expected))
            }
        }
    }

    @Test("Comparisons and running totals use the subtotal function of their own group")
    func subtotalComparisons() throws {
        var workbook = try read(withSlicer: false)
        let id = workbook.pivotTables[0].id
        try workbook.updatePivotTable(id) { pivot in
            pivot.rowFields = [0, 1]
            pivot.columnFields = []
            pivot.fields[0].customSubtotals = [.count, .average]
            pivot.dataFields[0].showDataAs = "runTotal"
            pivot.dataFields[0].baseField = 0
        }
        let again = try XLSXReader.workbook(from: saved(workbook))
        var pivot = again.pivotTables[0]
        let cache = try #require(again.pivotCaches.first)
        func subtotals(_ kind: String) -> [PivotValue] {
            let layout = pivot.layout(from: cache)
            return layout.rowItems.enumerated().compactMap { index, item in
                item.kind == kind ? layout.cells[layout.firstDataRow + index][layout.firstDataColumn] : nil
            }
        }
        #expect(subtotals("countA") == [.number(3), .number(4), .number(6)])
        #expect(subtotals("avg").first == .number(19.0 / 3))
        pivot.dataFields[0].showDataAs = "difference"
        pivot.dataFields[0].baseItem = 0
        #expect(subtotals("countA").last == .number(-1))
        pivot.dataFields[0].share = .ofRow
        #expect(pivot.blocker(in: cache) == nil)
        #expect(subtotals("countA") == Array(repeating: .number(1), count: 3))
        pivot.dataFields[0].share = .ofTotal
        #expect(pivot.blocker(in: cache) == .unsupported(.customSubtotals))
    }

    @Test("Running totals follow the selected axis and carry through empty intersections")
    func runningTotals() throws {
        let workbook = try read()
        var pivot = try #require(workbook.pivotTables.first)
        let cache = try #require(workbook.pivotCache(pivot.cacheID))
        pivot.dataFields[0].showDataAs = "runTotal"
        #expect(pivot.blocker(in: cache) == nil)
        let rows = pivot.layout(from: cache).cells
        #expect(rows[3][1] == .number(17))
        #expect(rows[3][2] == .number(5))
        #expect(rows[4][3] == .number(49))
        pivot.dataFields[0].baseField = 1
        let columns = pivot.layout(from: cache).cells
        #expect(columns[2][2] == .number(19))
        #expect(columns[4][2] == .number(27))
    }

    @Test("Pivot comparisons keep the chosen base field and item through a refresh and save")
    func comparisonBases() throws {
        var workbook = try read()
        let id = workbook.pivotTables[0].id
        try workbook.updatePivotTable(id) { pivot in
            pivot.dataFields[0].showDataAs = "difference"
            pivot.dataFields[0].baseField = 1
            pivot.dataFields[0].baseItem = 1_048_828
        }
        try workbook.refreshPivotTable(id)
        let again = try XLSXReader.workbook(from: XLSXWriter.data(from: workbook))
        var pivot = again.pivotTables[0]
        let cache = try #require(again.pivotCache(pivot.cacheID))
        #expect(pivot.dataFields[0].baseField == 1)
        #expect(pivot.dataFields[0].baseItem == 1_048_828)
        let cells = pivot.layout(from: cache).cells
        #expect(cells[2][1] == .blank)
        #expect(cells[2][2] == .number(-9))
        pivot.dataFields[0].baseItem = 1_048_829
        pivot.dataFields[0].showDataAs = "percentDiff"
        #expect(pivot.layout(from: cache).cells[2][1] == .number(1.8))
        pivot.dataFields[0].baseItem = 0
        pivot.dataFields[0].showDataAs = "percent"
        #expect(pivot.layout(from: cache).cells[2][2] == .number(5.0 / 14))
        pivot.dataFields[0].baseField = 99
        #expect(pivot.blocker(in: cache) == .unsupported(.showValuesAs))
    }

    @Test("Measures before a row or column field retain their order and formatting across refresh")
    func outerValues() throws {
        for onRows in [true, false] {
            var book = try read()
            let id = book.pivotTables[0].id
            try book.updatePivotTable(id) { pivot in
                var count = PivotDataField(name: "Count", field: 2, aggregation: .count)
                count.share = .ofRow
                pivot.dataFields.append(count)
                pivot.valuesOnRows = onRows
                pivot.valuesPosition = 0
                pivot.rowHeaderCaption = nil
                pivot.grandTotalCaption = nil
            }
            let entries = try saved(book)
            var reopened = try XLSXReader.workbook(from: entries)
            let reopenedID = reopened.pivotTables[0].id
            try reopened.refreshPivotTable(reopenedID)
            let pivot = reopened.pivotTables[0]
            #expect(pivot.valuesOnRows == onRows)
            #expect(pivot.valuesPosition == 0)
            var extended = pivot
            extended.place(field: onRows ? 1 : 0, in: onRows ? .rows : .columns)
            #expect((onRows ? extended.rowFields : extended.columnFields) == [PivotTable.valuesField, onRows ? 0 : 1, onRows ? 1 : 0])
            let cells = try grid(reopened, pivot.location)
            let sheet = try #require(reopened[pivot.sheetID])
            if onRows {
                #expect(cells[1][1] == .text("Row Labels"))
                #expect(cells[8][1] == .text("Grand Total"))
                #expect(cells[2] == [.text("Sum of Amount"), .text("East"), .number(14), .number(5), .number(19)])
                #expect(cells[5] == [.text("Count"), .text("East"), .number(2.0 / 3), .number(1.0 / 3), .number(1)])
                #expect(sheet[CellAddress(row: pivot.location.start.row + 5, column: 2)].style.numberFormat == PivotTable.shareFormat)
            } else {
                #expect(cells[1][1] == .text("Sum of Amount"))
                #expect(cells[1][3] == .text("Count"))
                #expect(cells[3] == [.text("East"), .number(14), .number(5), .number(2.0 / 3), .number(1.0 / 3), .number(19), .number(1)])
            }
        }
    }

    @Test("Measures inside a row hierarchy repeat inner labels without duplicating outer totals")
    func middleValues() throws {
        var book = try read()
        let id = book.pivotTables[0].id
        try book.updatePivotTable(id) { pivot in
            pivot.rowFields = [0, PivotTable.valuesField, 1]
            pivot.columnFields = []
            pivot.fields[0].isOutline = false
            pivot.dataFields.append(PivotDataField(name: "Count", field: 2, aggregation: .count))
        }
        let reopened = try XLSXReader.workbook(from: saved(book))
        let pivot = reopened.pivotTables[0]
        #expect(pivot.rowFields == [0, PivotTable.valuesField, 1])
        let cells = try grid(reopened, pivot.location)
        #expect(cells[1] == [.text("East"), .text("Sum of Amount"), .text("Apples"), .number(14)])
        #expect(cells[3] == [.empty, .text("Count"), .text("Apples"), .number(2)])
        #expect(cells[5].last == .number(19))
        #expect(cells[6].last == .number(3))
    }

    @Test("Values on rows preserve each measure, its format and its axis on refresh")
    func valuesOnRows() throws {
        var workbook = try read()
        let id = workbook.pivotTables[0].id
        try workbook.updatePivotTable(id) { pivot in
            pivot.valuesOnRows = true
            var count = PivotDataField(name: "Count", field: 2, aggregation: .count)
            count.share = .ofRow
            pivot.dataFields.append(count)
        }
        try workbook.refreshPivotTable(id)
        let entries = try saved(workbook)
        let xml = try text(entries, "xl/pivotTables/pivotTable1.xml")
        #expect(xml.contains("dataOnRows=\"1\""))
        let again = try XLSXReader.workbook(from: entries)
        let pivot = again.pivotTables[0]
        #expect(pivot.rowFields == [0, PivotTable.valuesField])
        var moved = pivot
        moved.valuesOnRows = false
        #expect(moved.rowFields == [0])
        #expect(moved.columnFields == [1, PivotTable.valuesField])
        #expect(pivot.columnFields == [1])
        let cells = try grid(again, pivot.location)
        #expect(cells[2] == [.text("East"), .text("Sum of Amount"), .number(14), .number(5), .number(19)])
        #expect(cells[3] == [.empty, .text("Count"), .number(2.0 / 3), .number(1.0 / 3), .number(1)])
        #expect(cells.last?.last == .number(1))
        let sheet = try #require(again[pivot.sheetID])
        #expect(sheet[CellAddress(row: pivot.location.start.row + 3, column: 2)].style.numberFormat == PivotTable.shareFormat)
    }

    // MARK: - Keeping

    @Test("An untouched PivotTable, its cache and its slicer come through a save byte for byte")
    func untouchedPartsSurvive() throws {
        let entries = try saved(try read())
        #expect(entries["xl/pivotTables/pivotTable1.xml"] == Data(PivotFixture.pivotTable.utf8))
        #expect(entries["xl/pivotCache/pivotCacheDefinition1.xml"] == Data(PivotFixture.cacheDefinition.utf8))
        #expect(entries["xl/pivotCache/pivotCacheRecords1.xml"] == Data(PivotFixture.cacheRecords.utf8))
        #expect(entries["xl/slicerCaches/slicerCache1.xml"] == Data(PivotFixture.slicerCache.utf8))
        #expect(entries["xl/slicers/slicer1.xml"] == Data(PivotFixture.slicer.utf8))
        #expect(entries["xl/pivotTables/_rels/pivotTable1.xml.rels"] != nil)
        #expect(entries["xl/pivotCache/_rels/pivotCacheDefinition1.xml.rels"] != nil)

        // The workbook declares the cache under the id its relationship now has.
        let workbookXML = try text(entries, "xl/workbook.xml")
        let relationships = XLSXReader.PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"])
        let cacheID = try #require(relationships.first { $0.target == "pivotCache/pivotCacheDefinition1.xml" }?.id)
        #expect(workbookXML.contains("<pivotCaches><pivotCache cacheId=\"5\" r:id=\"\(cacheID)\"/></pivotCaches>"))
        let slicerID = try #require(relationships.first { $0.target == "slicerCaches/slicerCache1.xml" }?.id)
        #expect(workbookXML.contains("<x14:slicerCache r:id=\"\(slicerID)\"/>"))
        #expect(workbookXML.hasSuffix("</extLst></workbook>"))

        let sheet = try text(entries, "xl/worksheets/sheet2.xml")
        #expect(sheet.contains("<x14:slicerList><x14:slicer ") && sheet.contains("r:id=\"rId2\"/></x14:slicerList>"), "\(sheet)")
        let sheetRels = try text(entries, "xl/worksheets/_rels/sheet2.xml.rels")
        #expect(sheetRels.contains("pivotTables/pivotTable1.xml") && sheetRels.contains("slicers/slicer1.xml"))
        let types = try text(entries, "[Content_Types].xml")
        #expect(types.contains("/xl/pivotTables/pivotTable1.xml"))
        #expect(types.contains("/xl/pivotCache/pivotCacheRecords1.xml"))
        #expect(types.contains("/xl/slicerCaches/slicerCache1.xml"))

        // And the saved file reads back the same.
        let again = try XLSXReader.workbook(from: try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        #expect(again.pivotTables.count == 1 && again.pivotCaches.first?.records.count == 6)
        #expect(again.slicerCaches.count == 1)
    }

    @Test("A PivotTable whose cache the workbook doesn't declare is dropped with its relationship")
    func undeclaredCacheDropsThePivot() throws {
        var entries = try ZipArchive.entries(in: try PivotFixture.data(withSlicer: false))
        let workbook = String(decoding: entries["xl/workbook.xml"]!, as: UTF8.self)
        entries["xl/workbook.xml"] = Data(workbook.replacingOccurrences(
            of: "<pivotCaches><pivotCache cacheId=\"5\" r:id=\"rId3\"/></pivotCaches>", with: "").utf8)
        let read = try XLSXReader.workbook(from: try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        #expect(read.pivotTables.isEmpty)
        #expect(read.unsupportedFeatures.lost.contains(.pivotTables))
        let out = try saved(read)
        #expect(out["xl/pivotTables/pivotTable1.xml"] == nil)
        #expect(out["xl/pivotCache/pivotCacheDefinition1.xml"] == nil)
        #expect(!(try text(out, "xl/workbook.xml")).contains("pivotCache"))
        #expect(!(try text(out, "[Content_Types].xml")).contains("pivot"))
        #expect(out["xl/worksheets/_rels/sheet2.xml.rels"].map { String(decoding: $0, as: UTF8.self) }?
            .contains("pivotTable") != true)
    }

    /// The fixture with a timeline on its PivotTable, as Excel writes one,
    /// filtering the PivotTable named `pivot`.
    private func timelineData(pivot: String = "PivotTable1") throws -> Data {
        var entries = try ZipArchive.entries(in: try PivotFixture.data(withSlicer: false))
        func edit(_ path: String, _ change: (String) -> String) {
            entries[path] = Data(change(String(decoding: entries[path]!, as: UTF8.self)).utf8)
        }
        let x15 = "http://schemas.microsoft.com/office/spreadsheetml/2010/11/main"
        edit("[Content_Types].xml") {
            $0.replacingOccurrences(of: "</Types>", with:
                "<Override PartName=\"/xl/timelines/timeline1.xml\" ContentType=\"application/vnd.ms-excel.timeline+xml\"/>"
                + "<Override PartName=\"/xl/timelineCaches/timelineCache1.xml\" ContentType=\"application/vnd.ms-excel.timelineCache+xml\"/>"
                + "</Types>")
        }
        edit("xl/_rels/workbook.xml.rels") {
            $0.replacingOccurrences(of: "</Relationships>", with:
                "<Relationship Id=\"rId9\" Type=\"http://schemas.microsoft.com/office/2011/relationships/timelineCache\""
                + " Target=\"timelineCaches/timelineCache1.xml\"/></Relationships>")
        }
        edit("xl/workbook.xml") {
            $0.replacingOccurrences(of: "</workbook>", with:
                "<extLst><ext uri=\"{D0CA8CA8-9F24-4464-BF8E-62219DCF47F9}\" xmlns:x15=\"\(x15)\">"
                + "<x15:timelineCacheRefs><x15:timelineCacheRef r:id=\"rId9\"/></x15:timelineCacheRefs></ext>"
                + "<ext uri=\"{140A7094-0E35-4892-8432-C4D2E57EDEB5}\" xmlns:x15=\"\(x15)\">"
                + "<x15:workbookPr chartTrackingRefBase=\"1\"/></ext></extLst></workbook>")
        }
        edit("xl/worksheets/_rels/sheet2.xml.rels") {
            $0.replacingOccurrences(of: "</Relationships>", with:
                "<Relationship Id=\"rId7\" Type=\"http://schemas.microsoft.com/office/2011/relationships/timeline\""
                + " Target=\"../timelines/timeline1.xml\"/></Relationships>")
        }
        edit("xl/worksheets/sheet2.xml") {
            $0.replacingOccurrences(of: "</worksheet>", with:
                "<extLst><ext uri=\"{7E03D99C-DC04-49d9-9315-930204A7B6E9}\" xmlns:x15=\"\(x15)\">"
                + "<x15:timelineRefs><x15:timelineRef r:id=\"rId7\"/></x15:timelineRefs></ext></extLst></worksheet>")
        }
        entries["xl/timelines/timeline1.xml"] = Data("""
        <timelines xmlns="\(x15)"><timeline name="Date" cache="NativeTimeline_Date" caption="Date" level="2"/></timelines>
        """.utf8)
        entries["xl/timelineCaches/timelineCache1.xml"] = Data("""
        <timelineCacheDefinition xmlns="\(x15)" name="NativeTimeline_Date" sourceName="Date">\
        <pivotTables><pivotTable tabId="2" name="\(pivot)"/></pivotTables>\
        <state minimalRefreshVersion="6" lastRefreshVersion="6" pivotCacheId="5" filterType="unknown"/></timelineCacheDefinition>
        """.utf8)
        return try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) })
    }

    @Test("A timeline, its cache and the lists naming them come through a save")
    func timelinesSurvive() throws {
        let workbook = try XLSXReader.workbook(from: try timelineData())
        #expect(!workbook.unsupportedFeatures.lost.contains(.slicers))
        let entries = try saved(workbook)
        #expect(entries["xl/timelines/timeline1.xml"] != nil)
        #expect(entries["xl/timelineCaches/timelineCache1.xml"] != nil)

        let relationships = XLSXReader.PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"])
        let cacheID = try #require(relationships.first { $0.target == "timelineCaches/timelineCache1.xml" }?.id)
        let book = try text(entries, "xl/workbook.xml")
        #expect(book.contains("<x15:timelineCacheRef r:id=\"\(cacheID)\"/>"), "\(book)")
        #expect(book.contains("chartTrackingRefBase=\"1\""))
        #expect(book.hasSuffix("</extLst></workbook>"))

        let sheet = try text(entries, "xl/worksheets/sheet2.xml")
        #expect(sheet.contains("<x15:timelineRefs><x15:timelineRef ") && sheet.contains("r:id=\"rId7\"/></x15:timelineRefs>"))
        #expect(try text(entries, "xl/worksheets/_rels/sheet2.xml.rels").contains("timelines/timeline1.xml"))
        let types = try text(entries, "[Content_Types].xml")
        #expect(types.contains("/xl/timelines/timeline1.xml") && types.contains("/xl/timelineCaches/timelineCache1.xml"))

        let again = try XLSXReader.workbook(from: try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        #expect(again.preservedPackage.parts["xl/timelineCaches/timelineCache1.xml"] != nil)
        #expect(again.preservedPackage.workbookExtensions.count == 2)
    }

    @Test("A timeline whose PivotTable is gone is dropped whole, and reported")
    func orphanedTimelineIsDropped() throws {
        let workbook = try XLSXReader.workbook(from: try timelineData(pivot: "Elsewhere"))
        #expect(workbook.unsupportedFeatures.lost.contains(.slicers))
        let entries = try saved(workbook)
        #expect(entries["xl/timelines/timeline1.xml"] == nil)
        #expect(entries["xl/timelineCaches/timelineCache1.xml"] == nil)
        let book = try text(entries, "xl/workbook.xml")
        #expect(!book.contains("timeline"))
        #expect(book.contains("chartTrackingRefBase=\"1\""))
        #expect(!(try text(entries, "xl/worksheets/sheet2.xml")).contains("timeline"))
        #expect(!(try text(entries, "xl/worksheets/_rels/sheet2.xml.rels")).contains("timeline"))
        #expect(!(try text(entries, "[Content_Types].xml")).contains("timeline"))
        #expect(!(try text(entries, "xl/_rels/workbook.xml.rels")).contains("timeline"))
    }

    // MARK: - Refreshing

    @Test("Refreshing a linked PivotTable reads the selected file and retains its external relationship")
    func refreshLinkedPivot() throws {
        let definition = "xl/pivotCache/pivotCacheDefinition1.xml"
        let rels = "xl/pivotCache/_rels/pivotCacheDefinition1.xml.rels"
        var parts = try ZipArchive.orderedEntries(in: PivotFixture.data(withSlicer: false))
        for i in parts.indices where parts[i].path == definition || parts[i].path == rels {
            var xml = String(decoding: parts[i].data, as: UTF8.self)
            xml = xml.replacingOccurrences(of: "<worksheetSource ", with: "<worksheetSource r:id=\"external\" ")
            xml = xml.replacingOccurrences(of: "</Relationships>", with:
                "<Relationship Id=\"external\" Type=\"\(PivotFixture.rel)/externalLinkPath\""
                + " Target=\"../Sales.xlsx\" TargetMode=\"External\"/></Relationships>")
            parts[i].data = Data(xml.utf8)
        }
        let data = try ZipArchive.archive(entries: parts)
        var book = try XLSXReader.workbook(from: data)
        var sales = try read(withSlicer: false)
        try setAmount(&sales, row: 1, 100)
        let source = try XLSXWriter.data(from: sales)
        #expect(book.hasWorkbookLinks)
        let before = book
        #expect(throws: Workbook.LinkError.unmatched) {
            try book.refreshLink(fileName: "Other.xlsx", data: source)
        }
        #expect(throws: Workbook.LinkError.pivot(.sourceNotFound)) {
            try book.refreshLink(fileName: "Sales.xlsx", data: XLSXWriter.data(from: Workbook()))
        }
        #expect(book == before)
        try book.refreshLink(fileName: "Sales.xlsx", data: source)
        let output = try XLSXWriter.data(from: book)
        let reopened = try XLSXReader.workbook(from: output)
        #expect(reopened.hasWorkbookLinks)
        #expect(reopened.pivotCaches.first?.source == .other("worksheet"))
        #expect(reopened.pivotCaches.first?.records.first?.last == .number(100))
        #expect(reopened.sheet(named: "Data")?[CellAddress(row: 1, column: 2)].value == .number(10))
        #expect(reopened.sheet(named: "Pivot")?[CellAddress(row: 7, column: 3)].value == .number(139))
        let entries = try ZipArchive.entries(in: output)
        #expect(try text(entries, definition).contains("r:id=\"external\""))
        #expect(try text(entries, rels).contains("../Sales.xlsx"))
    }

    @Test("Refreshing works the cells out again from the changed source and writes them back")
    func refreshUpdatesCellsAndParts() throws {
        var workbook = try read(withSlicer: false)
        try setAmount(&workbook, row: 1, 100)  // East, Apples: 10 → 100
        let id = try #require(workbook.pivotTables.first?.id)
        try workbook.refreshPivotTable(id)

        let pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.location.a1 == "A3:D8")
        #expect(try grid(workbook, pivot.location) == values([
            ["Sum of Amount", "Column Labels", nil, nil],
            ["Row Labels", "Apples", "Pears", "Grand Total"],
            ["East", 104.0, 5.0, 109.0],
            ["North", 3.0, nil, 3.0],
            ["West", 20.0, 7.0, 27.0],
            ["Grand Total", 127.0, 12.0, 139.0],
        ]))

        // Saved and opened again, the file has the new records and cells.
        let entries = try saved(workbook)
        let records = try text(entries, "xl/pivotCache/pivotCacheRecords1.xml")
        #expect(records.contains("<r><x v=\"0\"/><x v=\"0\"/><n v=\"100\"/></r>"))
        let definition = try text(entries, "xl/pivotCache/pivotCacheDefinition1.xml")
        #expect(definition.contains("maxValue=\"100\""))
        #expect(definition.contains("x14:pivotCacheDefinition"))
        let table = try text(entries, "xl/pivotTables/pivotTable1.xml")
        #expect(table.contains("<location firstDataCol=\"1\" firstDataRow=\"2\" firstHeaderRow=\"1\" ref=\"A3:D8\"/>"))
        #expect(table.contains("pivotTableStyleInfo"))
        let again = try XLSXReader.workbook(from: try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        let reopened = try #require(again.pivotTables.first)
        #expect(try grid(again, reopened.location)[2] == [.text("East"), .number(104), .number(5), .number(109)])
        #expect(again.pivotCaches.first?.records[0][2] == .number(100))
    }

    @Test("A new item in the source grows the PivotTable and joins the cache's items")
    func refreshAddsItems() throws {
        var workbook = try read(withSlicer: false)
        let data = try #require(workbook.sheet(named: "Data")?.id)
        workbook[data]?[CellAddress(row: 7, column: 0)] = Cell(value: .text("South"))
        workbook[data]?[CellAddress(row: 7, column: 1)] = Cell(value: .text("Pears"))
        workbook[data]?[CellAddress(row: 7, column: 2)] = Cell(value: .number(8))
        // The source is a fixed range, as Excel's is; widen it as a user would.
        workbook.pivotCaches[0].source = .worksheet(sheet: "Data", reference: "A1:C8", name: nil)
        let id = try #require(workbook.pivotTables.first?.id)
        try workbook.refreshPivotTable(id)

        let pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.location.a1 == "A3:D9")
        let cells = try grid(workbook, pivot.location)
        #expect(cells[5] == [.text("South"), .empty, .number(8), .number(8)])
        #expect(cells[6] == [.text("Grand Total"), .number(37), .number(20), .number(57)])
        #expect(workbook.pivotCaches[0].fields[0].sharedItems.last == .text("South"))
        let entries = try saved(workbook)
        #expect(try text(entries, "xl/pivotCache/pivotCacheDefinition1.xml").contains("<s v=\"South\"/></sharedItems>"))
        #expect(try text(entries, "xl/pivotTables/pivotTable1.xml").contains("<item x=\"3\"/>"))
    }

    @Test("Count, average, min and max summarize the same records", arguments: [
        (PivotAggregation.count, [3.0, 1.0, 2.0, 6.0]), (.average, [19.0 / 3, 3.0, 13.5, 49.0 / 6]),
        (.min, [4.0, 3.0, 7.0, 3.0]), (.max, [10.0, 3.0, 20.0, 20.0]),
    ])
    func aggregations(aggregation: PivotAggregation, totals: [Double]) throws {
        var workbook = try read(withSlicer: false)
        let id = try #require(workbook.pivotTables.first?.id)
        try workbook.updatePivotTable(id) { $0.setAggregation(aggregation, forValueAt: 0) }
        let pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.dataFields[0].name == "\(aggregation.label) of Amount")
        let cells = try grid(workbook, pivot.location)
        #expect(cells[0][0] == .text("\(aggregation.label) of Amount"))
        // The grand total column, row by row.
        #expect(cells[2...].map { $0[3] } == totals.map(CellValue.number))
        #expect(try text(try saved(workbook), "xl/pivotTables/pivotTable1.xml")
            .contains("subtotal=\"\(aggregation.rawValue)\""))
    }

    @Test("A PivotTable that would grow over other cells is left as it was")
    func refreshWontOverwrite() throws {
        var workbook = try read(withSlicer: false)
        let sheet = try #require(workbook.sheet(named: "Pivot")?.id)
        workbook[sheet]?[CellAddress(row: 8, column: 0)] = Cell(value: .text("Notes"))
        let data = try #require(workbook.sheet(named: "Data")?.id)
        workbook[data]?[CellAddress(row: 7, column: 0)] = Cell(value: .text("South"))
        workbook[data]?[CellAddress(row: 7, column: 2)] = Cell(value: .number(1))
        workbook.pivotCaches[0].source = .worksheet(sheet: "Data", reference: "A1:C8", name: nil)
        let before = workbook
        let id = try #require(workbook.pivotTables.first?.id)
        #expect(throws: PivotRefreshError.self) { try workbook.refreshPivotTable(id) }
        #expect(workbook == before)
    }

    // MARK: - Layout

    @Test("Moving a field to the rows nests it, and to the filters filters by it")
    func movingFields() throws {
        var workbook = try read(withSlicer: false)
        let id = try #require(workbook.pivotTables.first?.id)
        try workbook.updatePivotTable(id) { $0.place(field: 1, in: .rows) }
        var pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.rowFields == [0, 1] && pivot.columnFields.isEmpty)
        #expect(try grid(workbook, pivot.location) == values([
            ["Row Labels", "Sum of Amount"],
            ["East", 19.0], ["Apples", 14.0], ["Pears", 5.0],
            ["North", 3.0], ["Apples", 3.0],
            ["West", 27.0], ["Apples", 20.0], ["Pears", 7.0],
            ["Grand Total", 49.0],
        ]))
        // The cells the old layout had to its right are cleared.
        let sheet = try #require(workbook.sheet(named: "Pivot"))
        #expect(sheet[CellAddress(row: 4, column: 3)].value == .empty)

        try workbook.updatePivotTable(id) { pivot in
            pivot.place(field: 0, in: .filters)
            // West, by its place in the field's items: East, North, West.
            pivot.filters[0].selectedItem = 2
        }
        pivot = try #require(workbook.pivotTable(id))
        #expect(pivot.location.start.row == 2)
        let filtered = try #require(workbook.sheet(named: "Pivot"))
        #expect(filtered[CellAddress(row: 0, column: 0)].value == .text("Region"))
        #expect(filtered[CellAddress(row: 0, column: 1)].value == .text("West"))
        #expect(try grid(workbook, pivot.location) == values([
            ["Row Labels", "Sum of Amount"], ["Apples", 20.0], ["Pears", 7.0], ["Grand Total", 27.0],
        ]))
        let table = try text(try saved(workbook), "xl/pivotTables/pivotTable1.xml")
        #expect(table.contains("<pageFields count=\"1\"><pageField fld=\"0\" hier=\"-1\" item=\"2\"/></pageFields>"))
    }

    // MARK: - Slicers

    @Test("Turning a slicer's buttons off filters its PivotTable and is saved in its cache")
    func slicerFilters() throws {
        var workbook = try read()
        let slicer = try #require(workbook.slicerCaches.first)
        // East (0) and North (2) on; West (1) off.
        try workbook.setSlicerSelection(slicer.id, selected: [0, 2])
        let pivot = try #require(workbook.pivotTables.first)
        #expect(try grid(workbook, pivot.location) == values([
            ["Sum of Amount", "Column Labels", nil, nil],
            ["Row Labels", "Apples", "Pears", "Grand Total"],
            ["East", 14.0, 5.0, 19.0],
            ["North", 3.0, nil, 3.0],
            ["Grand Total", 17.0, 5.0, 22.0],
        ]))
        let entries = try saved(workbook)
        let cache = try text(entries, "xl/slicerCaches/slicerCache1.xml")
        #expect(cache.contains("<i s=\"1\" x=\"0\"/><i s=\"1\" x=\"2\"/><i x=\"1\"/>"))
        #expect(try text(entries, "xl/pivotTables/pivotTable1.xml").contains("<item h=\"1\" x=\"1\"/>"))
    }

    @Test("A new slicer filters its PivotTable, and is one after a save")
    func addsSlicer() throws {
        var workbook = try read(withSlicer: false)
        let pivot = try #require(workbook.pivotTables.first)
        #expect(workbook.pivotFieldsWithoutSlicer(of: pivot) == [0, 1, 2])
        let id = try workbook.addSlicer(to: pivot.id, field: 0)
        #expect(workbook.pivotFieldsWithoutSlicer(of: pivot) == [1, 2])
        #expect(try workbook.addSlicer(to: pivot.id, field: 0) == id)
        let made = try #require(workbook.slicerCaches(for: pivot).first)
        #expect(made.name == "Slicer_Region" && made.captions == ["Region"])
        #expect(Set(made.items.map(\.sharedIndex)) == [0, 1, 2] && made.items.allSatisfy(\.isSelected))
        #expect(workbook.slicerItemLabels(of: made) == [0: "East", 1: "West", 2: "North"])
        let grown = try #require(workbook.sheet(named: "Pivot"))
        let placed = try #require(grown.preservedDrawingAnchors.last?.placement)
        #expect(placed.from.column == 5 && placed.from.row == 2 && placed.to.column < grown.columnCount, "\(placed) \(grown.columnCount)")

        let entries = try saved(workbook)
        let cache = try text(entries, "xl/slicerCaches/slicerCache1.xml")
        #expect(cache.contains("<pivotTable tabId=\"2\" name=\"PivotTable1\"/>"))
        #expect(cache.contains("<tabular pivotCacheId=\"1\"><items count=\"3\">"))
        #expect(try text(entries, "xl/slicers/slicer1.xml").contains("cache=\"Slicer_Region\""))
        let workbookXML = try text(entries, "xl/workbook.xml")
        let relationships = XLSXReader.PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"])
        let cacheID = try #require(relationships.first { $0.target == "slicerCaches/slicerCache1.xml" }?.id)
        #expect(workbookXML.contains("<x14:slicerCache r:id=\"\(cacheID)\"/>"))
        #expect(workbookXML.contains("<definedName name=\"Slicer_Region\">#N/A</definedName>"))
        let sheetRelationships = XLSXReader.PackagePreservation.relationships(
            in: entries["xl/worksheets/_rels/sheet2.xml.rels"])
        let slicerID = try #require(sheetRelationships.first { $0.target == "../slicers/slicer1.xml" }?.id)
        let sheet = try text(entries, "xl/worksheets/sheet2.xml")
        #expect(sheet.contains("<x14:slicerList><x14:slicer ") && sheet.contains("r:id=\"\(slicerID)\""), "\(sheet)")
        let drawing = try #require(sheetRelationships.first { $0.type == ChartWriter.drawingRelationshipType })
        let frame = try text(entries, "xl/drawings/" + String(drawing.target.split(separator: "/").last ?? ""))
        #expect(frame.contains("<xdr:twoCellAnchor editAs=\"oneCell\"") && frame.contains("name=\"Region\"/></a:graphicData>"))
        let types = try text(entries, "[Content_Types].xml")
        #expect(types.contains("/xl/slicerCaches/slicerCache1.xml") && types.contains("/xl/slicers/slicer1.xml"))
        #expect(!sheet.contains("xmlns=\"\""), "\(sheet)")

        var again = try XLSXReader.workbook(from: try XLSXWriter.data(from: workbook))
        #expect(!again.unsupportedFeatures.lost.contains(.slicers))
        let read = try #require(again.slicerCaches.first)
        let reread = try #require(again.pivotTables.first)
        #expect(read.captions == ["Region"] && again.slicerCaches(for: reread).count == 1)
        try again.setSlicerSelection(read.id, selected: [0, 2])
        let filtered = try grid(again, try #require(again.pivotTables.first).location)
        #expect(filtered.last == values([["Grand Total", 17.0, 5.0, 22.0]])[0])
        #expect(try saved(again)["xl/drawings/" + String(drawing.target.split(separator: "/").last ?? "")] != nil)
    }

    @Test("A slicer on a field the PivotTable does not show still filters it, and a second slicer sits beside the first")
    func addsSlicerOnUnplacedField() throws {
        var workbook = try read()
        let pivot = try #require(workbook.pivotTables.first)
        try workbook.updatePivotTable(pivot.id) { $0.remove(field: 1) }
        let edited = try #require(workbook.pivotTable(pivot.id))
        try workbook.applyPivotTable(edited, newSlicerFields: [1])
        let slicers = workbook.slicerCaches(for: pivot)
        #expect(slicers.map(\.name) == ["Slicer_Region", "Slicer_Product"])
        let product = try #require(slicers.last)
        #expect(workbook.slicerItemLabels(of: product) == [0: "Apples", 1: "Pears"])
        try workbook.setSlicerSelection(product.id, selected: [1])
        let sheet = try #require(workbook.sheet(named: "Pivot"))
        let location = try #require(workbook.pivotTable(pivot.id)).location
        #expect(sheet[CellAddress(row: location.end.row, column: location.end.column)].value == .number(12))

        let entries = try saved(workbook)
        #expect(try text(entries, "xl/pivotCache/pivotCacheDefinition1.xml").contains("pivotCacheId=\"1\""))
        let sheetXML = try text(entries, "xl/worksheets/sheet2.xml")
        #expect(sheetXML.components(separatedBy: "<x14:slicer ").count == 3, "\(sheetXML)")
        #expect(!sheetXML.contains("xmlns=\"\""), "\(sheetXML)")
        let again = try XLSXReader.workbook(from: try XLSXWriter.data(from: workbook))
        #expect(again.slicerCaches.count == 2 && !again.unsupportedFeatures.lost.contains(.slicers))
    }
}
