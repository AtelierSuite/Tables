import Foundation
import Testing
@testable import TablesEngine

@Suite("Parts of a file that must survive a save")
struct FilePartFidelityTests {
    private static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// A workbook saved by Tables, then given the extra parts and edits a test needs.
    private func package(
        sheet: (inout Worksheet) -> Void = { _ in },
        parts: [String: String] = [:], overrides: [String: String] = [:],
        workbookRelationships: String = "", rootRelationships: String = "",
        workbookElements: String = "", sheetXML: (String) -> String = { $0 },
        sharedStrings: (String) -> String = { $0 }
    ) throws -> Data {
        var first = Worksheet(name: "Sheet1")
        first[CellAddress(row: 0, column: 0)] = Cell(value: .number(1))
        sheet(&first)
        var entries = try ZipArchive.orderedEntries(in: try XLSXWriter.data(from: Workbook(sheets: [first])))
        func edit(_ path: String, _ change: (String) -> String) {
            guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
            entries[index].data = Data(change(String(decoding: entries[index].data, as: UTF8.self)).utf8)
        }
        edit("[Content_Types].xml") { xml in
            xml.replacingOccurrences(of: "</Types>", with: overrides.map {
                "<Override PartName=\"/\($0.key)\" ContentType=\"\($0.value)\"/>"
            }.joined() + "</Types>")
        }
        edit("xl/_rels/workbook.xml.rels") { $0.replacingOccurrences(of: "</Relationships>", with: workbookRelationships + "</Relationships>") }
        edit("_rels/.rels") { $0.replacingOccurrences(of: "</Relationships>", with: rootRelationships + "</Relationships>") }
        edit("xl/workbook.xml") { $0.replacingOccurrences(of: "</sheets>", with: "</sheets>" + workbookElements) }
        edit("xl/worksheets/sheet1.xml", sheetXML)
        edit("xl/sharedStrings.xml", sharedStrings)
        for (path, xml) in parts { entries.append((path, Data(xml.utf8))) }
        return try ZipArchive.archive(entries: entries)
    }

    private func roundTrip(_ data: Data) throws -> (workbook: Workbook, entries: [String: Data]) {
        let workbook = try XLSXReader.workbook(from: data)
        return (workbook, try ZipArchive.entries(in: try XLSXWriter.data(from: workbook)))
    }

    private func text(_ entries: [String: Data], _ path: String) throws -> String {
        String(decoding: try #require(entries[path], "\(path) is missing"), as: UTF8.self)
    }

    @Test("Excel ribbon definitions retain their icon relationships and report missing dependencies")
    func customRibbon() throws {
        let ribbon = "customUI/customUI14.xml"
        let links = "customUI/_rels/customUI14.xml.rels"
        let icon = "customUI/images/icon.png"
        let type = "http://schemas.microsoft.com/office/2007/relationships/ui/extensibility"
        var parts = [
            ribbon: """
            <customUI xmlns="http://schemas.microsoft.com/office/2009/07/customui"><ribbon><tabs>\
            <tab id="Tools" label="Tools"><group id="Orders" label="Orders">\
            <button id="Update" label="Update" image="icon" onAction="UpdateOrders"/>\
            </group></tab></tabs></ribbon></customUI>
            """,
            links: """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="icon" Type="\(Self.relationships)/image" Target="images/icon.png"/></Relationships>
            """,
            icon: "image data",
        ]
        func file() throws -> Data {
            try package(parts: parts, overrides: [ribbon: "application/xml", icon: "image/png"],
                        rootRelationships: #"<Relationship Id="ui" Type="\#(type)" Target="\#(ribbon)"/>"#)
        }
        let (book, entries) = try roundTrip(file())
        #expect(book.unsupportedFeatures.preserved.contains(.addIns))
        for (path, value) in parts { #expect(entries[path] == Data(value.utf8)) }
        #expect(try text(entries, "_rels/.rels").contains(type))
        parts.removeValue(forKey: icon)
        let (incomplete, saved) = try roundTrip(file())
        #expect(incomplete.unsupportedFeatures.lost.contains(.addIns))
        #expect(saved[ribbon] == nil)
        #expect(try !text(saved, "_rels/.rels").contains(type))
    }

    @Test("A chosen link source refreshes referenced cells and keeps formulas live after saving")
    func refreshExternalLink() throws {
        let path = "xl/externalLinks/externalLink1.xml"
        let relationships = "xl/externalLinks/_rels/externalLink1.xml.rels"
        let link = """
        <externalLink xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(Self.relationships)">\
        <externalBook r:id="source"><sheetNames><sheetName val="Prices"/><sheetName val="O'Brien Data"/></sheetNames>\
        <sheetDataSet><sheetData sheetId="0"><row r="1"><cell r="A1"><v>4</v></cell>\
        <cell r="C1"><v>51</v></cell></row></sheetData></sheetDataSet></externalBook></externalLink>
        """
        let rels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="source" Type="\(Self.relationships)/externalLinkPath" Target="file:///other/Unit%20Prices.xlsx" TargetMode="External"/>\
        </Relationships>
        """
        let a = CellAddress(row: 0, column: 0), b = CellAddress(row: 0, column: 1)
        let c = CellAddress(row: 0, column: 2), d = CellAddress(row: 0, column: 3)
        let e = CellAddress(row: 0, column: 4), f = CellAddress(row: 1, column: 0)
        let data = try package(sheet: { sheet in
            sheet[b] = Cell(value: .number(4), formula: "[1]Prices!A1")
            sheet[c] = Cell(value: .number(30), formula: "SUM('[1]Prices'!$A$1:$B$1)*A1")
            sheet[d] = Cell(value: .number(34), formula: "B1+C1")
            sheet[e] = Cell(value: .text("old"), formula: "'[1]O''Brien Data'!A1")
            sheet[f] = Cell(value: .text("[1]Prices!B1"), formula: "\"[1]Prices!B1\"")
        }, parts: [path: link, relationships: rels],
        overrides: [path: "application/vnd.openxmlformats-officedocument.spreadsheetml.externalLink+xml"],
        workbookRelationships: "<Relationship Id=\"link\" Type=\"\(Self.relationships)/externalLink\" Target=\"externalLinks/externalLink1.xml\"/>",
        workbookElements: "<externalReferences><externalReference r:id=\"link\"/></externalReferences>")
        var workbook = try XLSXReader.workbook(from: data)
        workbook.recalculate()
        #expect(workbook.sheets[0][c].value == .number(30))
        let before = workbook
        var prices = Worksheet(name: "Prices")
        prices[a] = Cell(value: .number(7))
        prices[b] = Cell(value: .number(9))
        prices[c] = Cell(value: .text("unreferenced"))
        var notes = Worksheet(name: "O'Brien Data")
        notes[a] = Cell(value: .text("A & B"))
        let source = try XLSXWriter.data(from: Workbook(sheets: [prices, notes]))
        #expect(throws: Workbook.LinkError.unmatched) {
            try workbook.refreshLink(fileName: "Other.xlsx", data: source)
        }
        #expect(throws: Workbook.LinkError.unsupported) {
            try workbook.refreshLink(fileName: "Unit Prices.xlsx", data: XLSXWriter.data(from: Workbook(sheets: [prices])))
        }
        #expect(workbook == before)
        try workbook.refreshLink(fileName: "Unit Prices.xlsx", data: source)
        #expect(workbook.sheets[0][b].value == .number(7))
        #expect(workbook.sheets[0][c].value == .number(16))
        #expect(workbook.sheets[0][d].value == .number(23))
        #expect(workbook.sheets[0][e].value == .text("A & B"))
        #expect(workbook.sheets[0][e].savedResultInputs == nil)
        #expect(workbook.sheets[0][c].savedResultInputs == nil)
        #expect(workbook.sheets[0][f].value == .text("[1]Prices!B1"))
        let saved = try XLSXWriter.data(from: workbook)
        let entries = try ZipArchive.entries(in: saved)
        let xml = try text(entries, path)
        #expect(xml.contains("<v>51</v>"))
        #expect(!xml.contains("unreferenced"))
        #expect(try text(entries, relationships) == rels)
        var reopened = try XLSXReader.workbook(from: saved)
        reopened.sheets[0][a] = Cell(value: .number(3))
        reopened.recalculate()
        #expect(reopened.sheets[0][c].formula == before.sheets[0][c].formula)
        #expect(reopened.sheets[0][c].value == .number(48))
        #expect(reopened.sheets[0][d].value == .number(55))
        #expect(reopened.sheets[0][e].value == .text("A & B"))
    }

    @Test("Links to other workbooks are kept, and named in the same order")
    func externalLinks() throws {
        let link = """
        <externalLink xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(Self.relationships)">\
        <externalBook r:id="rId1"><sheetNames><sheetName val="Prices"/></sheetNames></externalBook></externalLink>
        """
        let linkRels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="\(Self.relationships)/externalLinkPath" Target="Prices.xlsx" TargetMode="External"/>\
        </Relationships>
        """
        let data = try package(
            sheet: { $0[CellAddress(row: 1, column: 0)] = Cell(value: .number(4), formula: "[1]Prices!A1") },
            parts: ["xl/externalLinks/externalLink1.xml": link, "xl/externalLinks/_rels/externalLink1.xml.rels": linkRels],
            overrides: ["xl/externalLinks/externalLink1.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.externalLink+xml"],
            workbookRelationships: "<Relationship Id=\"rId90\" Type=\"\(Self.relationships)/externalLink\" Target=\"externalLinks/externalLink1.xml\"/>",
            workbookElements: "<externalReferences><externalReference r:id=\"rId90\"/></externalReferences>")
        let (workbook, entries) = try roundTrip(data)

        #expect(workbook.unsupportedFeatures.preserved.contains(.externalLinks))
        #expect(entries["xl/externalLinks/externalLink1.xml"] != nil)
        #expect(entries["xl/externalLinks/_rels/externalLink1.xml.rels"] != nil)
        let id = try #require(XLSXReader.PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"])
            .first { $0.target == "externalLinks/externalLink1.xml" }?.id)
        let book = try text(entries, "xl/workbook.xml")
        #expect(book.contains("<externalReferences><externalReference r:id=\"\(id)\"/></externalReferences>"))
        let sheets = try #require(book.range(of: "</sheets>")), references = try #require(book.range(of: "<externalReferences>"))
        #expect(sheets.upperBound <= references.lowerBound)
        #expect(try text(entries, "[Content_Types].xml").contains("/xl/externalLinks/externalLink1.xml"))
    }

    @Test("A missing external link never renumbers a later workbook")
    func missingLink() throws {
        let paths = ["externalLinks/first.xml", "externalLinks/last.xml"]
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml.externalLink+xml"
        let data = try package(
            parts: Dictionary(uniqueKeysWithValues: paths.map { ("xl/" + $0, "<externalLink/>") }),
            overrides: Dictionary(uniqueKeysWithValues: paths.map { ("xl/" + $0, type) }),
            workbookRelationships: paths.enumerated().map { index, path in
                "<Relationship Id=\"link\(index)\" Type=\"\(Self.relationships)/externalLink\" Target=\"\(path)\"/>"
            }.joined(),
            workbookElements: """
            <externalReferences><externalReference r:id="link0"/><externalReference/>\
            <externalReference r:id="link1"/></externalReferences>
            """)
        let (book, entries) = try roundTrip(data)
        #expect(book.unsupportedFeatures.lost.contains(.externalLinks))
        #expect(book.preservedPackage.externalLinkPaths == ["xl/" + paths[0]])
        let reopened = try XLSXReader.workbook(from: entries)
        #expect(reopened.preservedPackage.externalLinkPaths == book.preservedPackage.externalLinkPaths)
        #expect(entries["xl/" + paths[1]] == nil)
    }

    private func queryWorkbook(external: Bool = false, section: String? = nil) throws -> Data {
        let source = external ? #"File.Contents("other.xlsx")"# : #"Excel.CurrentWorkbook(){[Name="Sales"]}[Content]"#
        let formula = """
        section Section1;
        shared Base = let
            Source = \(source),
            #"Changed Type" = Table.TransformColumnTypes(Source, {{"Item", type text}, {"Qty", Int64.Type}})
        in #"Changed Type";
        shared #"Top Sales" = let
            Kept = Table.SelectRows(Base, each [Qty] >= 5 and [Item] <> null),
            Ordered = Table.Sort(Kept, {{"Qty", Order.Descending}}),
            Renamed = Table.RenameColumns(Ordered, {{"Qty", "Units"}})
        in Renamed;
        """
        let zip = try ZipArchive.archive(entries: [("Formulas/Section1.m", Data((section ?? formula).utf8))])
        var size = UInt32(zip.count).littleEndian
        var bytes = Data(repeating: 0, count: 4)
        withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
        bytes.append(zip)
        let xml = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rels = "http://schemas.openxmlformats.org/package/2006/relationships"
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        let parts = [
            "customXml/item1.xml": "<DataMashup xmlns=\"http://schemas.microsoft.com/DataMashup\">\(bytes.base64EncodedString())</DataMashup>",
            "xl/connections.xml": """
            <connections xmlns="\(xml)"><connection id="1" name="Query - Top Sales" type="5" refreshedVersion="8">\
            <dbPr connection="Provider=Microsoft.Mashup.OleDb.1;Data Source=$Workbook$;Location=Top Sales;Extended Properties=&quot;&quot;" \
            command="SELECT * FROM [Top Sales]"/></connection></connections>
            """,
            "xl/worksheets/_rels/sheet1.xml.rels": """
            <Relationships xmlns="\(rels)"><Relationship Id="t1" Type="\(Self.relationships)/table" Target="../tables/table1.xml"/>\
            <Relationship Id="t2" Type="\(Self.relationships)/table" Target="../tables/table2.xml"/></Relationships>
            """,
            "xl/tables/table1.xml": """
            <table xmlns="\(xml)" id="1" name="Sales" displayName="Sales" ref="A1:B4"><tableColumns count="2">\
            <tableColumn id="1" name="Item"/><tableColumn id="2" name="Qty"/></tableColumns></table>
            """,
            "xl/tables/table2.xml": """
            <table xmlns="\(xml)" id="2" name="TopSales" displayName="TopSales" tableType="queryTable" ref="D1:E2">\
            <autoFilter ref="D1:E2"/><tableColumns count="2"><tableColumn id="1" name="Item" queryTableFieldId="1"/>\
            <tableColumn id="2" name="Units" queryTableFieldId="2"/></tableColumns>\
            <tableStyleInfo name="TableStyleMedium2" showRowStripes="1"/></table>
            """,
            "xl/tables/_rels/table2.xml.rels": """
            <Relationships xmlns="\(rels)"><Relationship Id="q" Type="\(Self.relationships)/queryTable" Target="../queryTables/queryTable1.xml"/></Relationships>
            """,
            "xl/queryTables/queryTable1.xml": """
            <queryTable xmlns="\(xml)" connectionId="1" name="TopSales"><queryTableRefresh nextId="3"><queryTableFields count="2">\
            <queryTableField id="1" name="Item" tableColumnId="1"/><queryTableField id="2" name="Units" tableColumnId="2"/>\
            </queryTableFields></queryTableRefresh></queryTable>
            """,
        ]
        return try package(sheet: { sheet in
            sheet.columnCount = 8
            for (row, items) in [["Item", "Qty"], ["Pear", "5"], ["Apple", "10"], ["Lime", "3"]].enumerated() {
                for (column, text) in items.enumerated() { sheet[CellAddress(row: row, column: column)].value = .text(text) }
            }
            sheet[CellAddress(row: 0, column: 3)].value = .text("Item")
            sheet[CellAddress(row: 0, column: 4)].value = .text("Units")
            sheet[CellAddress(row: 1, column: 3)].value = .text("Cached")
            sheet[CellAddress(row: 1, column: 4)].value = .number(1)
            sheet[CellAddress(row: 0, column: 6)] = Cell(value: .number(1), formula: "SUM(TopSales[Units])")
        }, parts: parts, overrides: [
            "customXml/item1.xml": "application/xml", "xl/connections.xml": type + "connections+xml",
            "xl/tables/table1.xml": type + "table+xml", "xl/tables/table2.xml": type + "table+xml",
            "xl/queryTables/queryTable1.xml": type + "queryTable+xml",
        ], workbookRelationships: """
        <Relationship Id="c" Type="\(Self.relationships)/connections" Target="connections.xml"/>\
        <Relationship Id="m" Type="\(Self.relationships)/customXml" Target="../customXml/item1.xml"/>
        """, sheetXML: {
            $0.replacingOccurrences(of: "</worksheet>", with: """
            <tableParts xmlns:r="\(Self.relationships)" count="2"><tablePart r:id="t1"/><tablePart r:id="t2"/></tableParts></worksheet>
            """)
        })
    }

    @Test("The nested query package reader limits the formula part and rejects duplicates")
    func queryPackageLimit() throws {
        let name = "Formulas/Section1.m"
        let data = Data(repeating: 65, count: 1024)
        for compress in [true, false] {
            let zip = try ZipArchive.archive(entries: [(name, data)], compressing: compress)
            #expect(try ZipArchive.entry(name, in: zip, limit: data.count) == data)
            #expect(throws: ZipError.self) { try ZipArchive.entry(name, in: zip, limit: data.count - 1) }
        }
        let duplicate = try ZipArchive.archive(entries: [(name, data), (name, data)])
        #expect(throws: ZipError.self) { try ZipArchive.entry(name, in: duplicate, limit: data.count) }
    }

    @Test("Power Query refresh resizes linked tables and recalculates structured references")
    func localQuery() throws {
        let data = try queryWorkbook()
        var parts = try ZipArchive.entries(in: data)
        let path = "customXml/item1.xml"
        let xml = try text(parts, path)
        parts[path] = ("<?xml version=\"1.0\" encoding=\"utf-16\"?>" + xml).data(using: .utf16)
        var book = try XLSXReader.workbook(from: parts)
        #expect(book.hasQueryTables)
        try book.refreshQueries()
        #expect(book.sheets[0].tableFormats.first?.range.a1 == "D1:E3")
        let saved = try XLSXWriter.data(from: book)
        let (loaded, entries) = try roundTrip(saved)
        #expect(loaded.sheets[0][CellAddress(row: 1, column: 3)].value == .text("Apple"))
        #expect(loaded.sheets[0][CellAddress(row: 2, column: 4)].value == .number(5))
        #expect(loaded.sheets[0][CellAddress(row: 0, column: 6)].value == .number(15))
        #expect(loaded.tables.first { $0.name == "TopSales" }?.range.a1 == "D1:E3")
        #expect(loaded.sheets[0].tableFilters.keys.first?.a1 == "D1:E3")
        for key in [path, "xl/connections.xml", "xl/queryTables/queryTable1.xml", "xl/tables/_rels/table2.xml.rels"] {
            #expect(entries[key] == parts[key])
        }
        var changed = loaded
        changed.sheets[0][CellAddress(row: 1, column: 1)].value = .text("1")
        try changed.refreshQueries()
        #expect(changed.tables.first { $0.name == "TopSales" }?.range.a1 == "D1:E2")
        #expect(changed.sheets[0][CellAddress(row: 2, column: 4)].isBlank)
        #expect(changed.sheets[0][CellAddress(row: 0, column: 6)].value == .number(10))
    }

    @Test("Power Query refresh accepts the quoted query names Excel writes for names with spaces")
    func quotedQueryName() throws {
        var parts = try ZipArchive.entries(in: queryWorkbook())
        let path = "xl/connections.xml"
        let xml = try text(parts, path)
        let quoted = xml.replacingOccurrences(of: "Location=Top Sales;", with: "Location=&quot;Top Sales&quot;;")
        #expect(quoted != xml)
        parts[path] = Data(quoted.utf8)
        var book = try XLSXReader.workbook(from: parts)
        try book.refreshQueries()
        #expect(book.tables.first { $0.name == "TopSales" }?.range.a1 == "D1:E3")
        #expect(book.sheets[0][CellAddress(row: 0, column: 6)].value == .number(15))
    }

    @Test("Power Query refresh evaluates the parenthesized row filters Excel writes", arguments: [
        (#"each ([Qty] >= 5 and [Item] <> null)"#, ["Apple", "Pear"]),
        (#"each ([Item] = "Lime") or ([Qty] > 5 and ([Item] <> "Pear"))"#, ["Apple", "Lime"]),
        (#"each ([Item] = "Lime" or [Item] = "Pear") and [Qty] >= 5"#, ["Pear"]),
    ])
    func parenthesizedQueryFilter(filter: String, expected: [String]) throws {
        let section = """
        section Section1;
        shared #"Top Sales" = let
            Source = Table.TransformColumnTypes(Excel.CurrentWorkbook(){[Name="Sales"]}[Content], {{"Qty", Int64.Type}}),
            Kept = Table.SelectRows(Source, \(filter)),
            Ordered = Table.Sort(Kept, {{"Qty", Order.Descending}}),
            Renamed = Table.RenameColumns(Ordered, {{"Qty", "Units"}})
        in Renamed;
        """
        var book = try XLSXReader.workbook(from: queryWorkbook(section: section))
        try book.refreshQueries()
        let items = (1...expected.count).map { book.sheets[0][CellAddress(row: $0, column: 3)].value }
        #expect(items == expected.map(CellValue.text))
        #expect(book.tables.first { $0.name == "TopSales" }?.range.rowRange.count == expected.count + 1)
        var unbalanced = try XLSXReader.workbook(from: queryWorkbook(section: section.replacingOccurrences(of: filter, with: "each ([Qty] >= 5")))
        #expect(throws: Workbook.QueryError.self) { try unbalanced.refreshQueries() }
    }

    @Test("Unsupported Power Query sources, formulas and occupied cells leave the workbook intact")
    func queryGuards() throws {
        let original = try XLSXReader.workbook(from: queryWorkbook())
        var blocked = original
        blocked.sheets[0][CellAddress(row: 2, column: 4)].value = .text("Other")
        var formula = original
        formula.sheets[0][CellAddress(row: 1, column: 4)] = Cell(value: .number(42), formula: "6*7")
        let external = try XLSXReader.workbook(from: queryWorkbook(external: true))
        var protected = original
        protected.sheets[0].protection = SheetProtection()
        var header = original
        header.sheets[0][CellAddress(row: 0, column: 3)].value = .text("Manual")
        for before in [blocked, formula, external, protected, header] {
            var copy = before
            #expect(throws: Workbook.QueryError.self) { try copy.refreshQueries() }
            #expect(copy == before)
        }
    }

    @Test("Merging local queries expands duplicate matches and preserves unmatched rows and query definitions")
    func queryMerge() throws {
        let section = """
        section Section1;
        shared Base = Table.TransformColumnTypes(Excel.CurrentWorkbook(){[Name="Sales"]}[Content], {{"Qty", Int64.Type}});
        shared #"Top Sales" = let
            More = Table.SelectRows(Base, each [Qty] >= 5),
            Keys = Table.SelectColumns(Base, {"Item"}),
            Values = Table.Combine({Table.ReorderColumns(More, {"Qty", "Item"}), More}),
            Merged = Table.NestedJoin(Keys, {"Item"}, Values, {"Item"}, "Sales", JoinKind.LeftOuter),
            Expanded = Table.ExpandTableColumn(Merged, "Sales", {"Qty"}, {"Units"})
        in Expanded;
        """
        let data = try queryWorkbook(section: section)
        var book = try XLSXReader.workbook(from: data)
        try book.refreshQueries()
        let saved = try XLSXWriter.data(from: book)
        let entries = try ZipArchive.entries(in: saved)
        let original = try ZipArchive.entries(in: data)
        for path in ["customXml/item1.xml", "xl/queryTables/queryTable1.xml", "xl/connections.xml"] {
            #expect(entries[path] == original[path])
        }
        let sheet = try XLSXReader.workbook(from: saved).sheets[0]
        #expect((1...5).map { sheet[CellAddress(row: $0, column: 4)].value } ==
                [.number(5), .number(5), .number(10), .number(10), .empty])
        #expect(sheet[CellAddress(row: 5, column: 3)].value == .text("Lime"))
        #expect(sheet[CellAddress(row: 0, column: 6)].value == .number(30))
        for invalid in [section.replacingOccurrences(of: "in Expanded", with: "in Merged"),
                        section.replacingOccurrences(of: #"{"Units"}"#, with: #"{"Item"}"#)] {
            var copy = try XLSXReader.workbook(from: queryWorkbook(section: invalid))
            let before = copy
            #expect(throws: Workbook.QueryError.self) { try copy.refreshQueries() }
            #expect(copy == before)
        }
    }

    @Test("Append aligns columns by name and merge matches composite keys")
    func queryKeys() throws {
        let section = """
        section Section1;
        shared A = Excel.CurrentWorkbook(){[Name="A"]}[Content];
        shared B = Excel.CurrentWorkbook(){[Name="B"]}[Content];
        shared Both = Table.Combine({A, B});
        shared Project = Table.Combine({A, B}, {"Qty", "Missing"});
        shared Output = Table.ExpandTableColumn(
          Table.NestedJoin(A, {"Item", "Region"}, B, {"Code", "Region"}, "Joined", JoinKind.FullOuter),
          "Joined", {"Qty"});
        """
        let a = QueryRows(columns: ["Item", "Region"], rows: [[.text("A"), .empty], [.text("A"), .number(1)]])
        let b = QueryRows(columns: ["Region", "Code", "Qty"], rows: [
            [.number(2), .text("A"), .number(6)], [.empty, .text("A"), .number(8)],
        ])
        func run(_ name: String, kind: String = "FullOuter") throws -> QueryRows {
            var program = try PowerQueryM(section.replacingOccurrences(of: "FullOuter", with: kind)) { $0 == "A" ? a : b }
            return try program.evaluate(name)
        }
        let both = try run("Both")
        #expect(both.columns == ["Item", "Region", "Code", "Qty"])
        #expect(both.rows.last == [.empty, .empty, .text("A"), .number(8)])
        #expect(try run("Project").rows[2] == [.number(6), .empty])
        let match: [CellValue] = [.text("A"), .empty, .number(8)]
        let left: [CellValue] = [.text("A"), .number(1), .empty]
        let right: [CellValue] = [.empty, .empty, .number(6)]
        #expect(try run("Output").rows == [match, left, right])
        #expect(try run("Output", kind: "Inner").rows == [match])
        #expect(try run("Output", kind: "RightOuter").rows == [match, right])
        #expect(try run("Output", kind: "LeftAnti").rows == [left])
        #expect(try run("Output", kind: "RightAnti").rows == [right])
    }

    @Test("Local queries unpivot and pivot repeated measures and recalculate the saved output")
    func queryReshape() throws {
        let section = """
        section Section1;
        shared #"Top Sales" = let
            Base = Table.TransformColumnTypes(Excel.CurrentWorkbook(){[Name="Sales"]}[Content], {{"Qty", Int64.Type}}),
            More = Table.Combine({Base, Base}),
            Long = Table.UnpivotOtherColumns(More, {"Item"}, "Metric", "Units"),
            Wide = Table.Pivot(Long, List.Distinct(Long[Metric]), "Metric", "Units", List.Sum),
            Output = Table.RenameColumns(Wide, {{"Qty", "Units"}})
        in Output;
        """
        var book = try XLSXReader.workbook(from: queryWorkbook(section: section))
        try book.refreshQueries()
        let saved = try XLSXWriter.data(from: book)
        let sheet = try XLSXReader.workbook(from: saved).sheets[0]
        #expect((1...3).map { sheet[CellAddress(row: $0, column: 4)].value } ==
                [.number(10), .number(20), .number(6)])
        #expect(sheet[CellAddress(row: 0, column: 6)].value == .number(36))
        for invalid in [", List.MaxNotSupported", "", ", List.Combine"] {
            let code = section.replacingOccurrences(of: ", List.Sum", with: invalid)
            var copy = try XLSXReader.workbook(from: queryWorkbook(section: code))
            let before = copy
            #expect(throws: Workbook.QueryError.self) { try copy.refreshQueries() }
            #expect(copy == before)
        }
    }

    @Test("Pivot keeps missing values empty and unpivot skips nulls but keeps zero")
    func querySparsePivot() throws {
        let code = """
        section Section1;
        shared T = Excel.CurrentWorkbook(){[Name="Sales"]}[Content];
        shared Long = Table.Unpivot(T, {"A", "B"}, "Name", "Value");
        shared Wide = Table.Pivot(Long, {"B", "C", "A"}, "Name", "Value");
        shared Clash = Table.Unpivot(T, {"A"}, "B", "Value");
        shared Missing = Table.Pivot(Long, {"B"}, "Name", "Value");
        shared Repeated = Table.Pivot(Long, {"A", "A"}, "Name", "Value");
        """
        var program = try PowerQueryM(code) { _ in
            QueryRows(columns: ["ID", "A", "B"], rows: [
                [.number(1), .empty, .number(0)], [.number(2), .text("X"), .text("Y")],
            ])
        }
        #expect(try program.evaluate("Long").rows == [
            [.number(1), .text("B"), .number(0)], [.number(2), .text("A"), .text("X")],
            [.number(2), .text("B"), .text("Y")],
        ])
        let wide = try program.evaluate("Wide")
        #expect(wide.columns == ["ID", "B", "C", "A"])
        #expect(wide.rows == [
            [.number(1), .number(0), .empty, .empty], [.number(2), .text("Y"), .empty, .text("X")],
        ])
        for name in ["Clash", "Missing", "Repeated"] {
            #expect(throws: Workbook.QueryError.self) { try program.evaluate(name) }
        }
    }

    @Test("Local query steps support append, distinct, projection and typed sorting")
    func querySteps() throws {
        let query = """
        section Section1;
        shared T = Excel.CurrentWorkbook(){[Name="Sales"]}[Content];
        shared Output = let
          Both = Table.Combine({T, T}),
          Unique = Table.Distinct(Both),
          Project = Table.SelectColumns(Unique, {"Amount", "Region"}),
          Sort = Table.Sort(Project, {"Amount", Order.Ascending}),
          Top = Table.FirstN(Table.Skip(Sort, 1), 1)
        in Top;
        """
        var program = try PowerQueryM(query) { _ in
            QueryRows(columns: ["Region", "Amount"], rows: [[.text("A"), .number(5)], [.text("B"), .number(2)]])
        }
        let result = try program.evaluate("Output")
        #expect(result.columns == ["Amount", "Region"])
        #expect(result.rows == [[.number(5), .text("A")]])
        let totals = """
        section Section1;
        shared Output = let
          Source = Excel.CurrentWorkbook(){[Name="Sales"]}[Content],
          Added = Table.AddColumn(Source, "Total", each [Price] * [Qty] + 1, type number),
          Groups = Table.Group(Added, {"Region"}, {{"Sales", each List.Sum([Total]), type nullable number},
              {"Count", each Table.RowCount(_), Int64.Type}})
        in Groups;
        """
        var grouped = try PowerQueryM(totals) { _ in
            QueryRows(columns: ["Region", "Qty", "Price"], rows: [
                [.text("A"), .number(3), .number(4)], [.text("B"), .number(1), .number(6)],
                [.text("A"), .number(4), .number(2)],
            ])
        }
        #expect(try grouped.evaluate("Output").rows == [
            [.text("A"), .number(22), .number(2)], [.text("B"), .number(7), .number(1)],
        ])
        var cyclic = try PowerQueryM("section Section1; shared A = B; shared B = A;") { _ in
            throw Workbook.QueryError.unsupported
        }
        #expect(throws: Workbook.QueryError.self) { try cyclic.evaluate("A") }
    }

    @Test("Data connections and the query tables that use them are kept")
    func connections() throws {
        let connections = """
        <connections xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <connection id="1" name="Sales" type="5" refreshedVersion="8"><dbPr connection="Provider=x" command="Sales"/></connection></connections>
        """
        let data = try package(
            parts: ["xl/connections.xml": connections],
            overrides: ["xl/connections.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.connections+xml"],
            workbookRelationships: "<Relationship Id=\"rId91\" Type=\"\(Self.relationships)/connections\" Target=\"connections.xml\"/>")
        let (workbook, entries) = try roundTrip(data)
        #expect(workbook.unsupportedFeatures.preserved.contains(.dataConnections))
        #expect(try text(entries, "xl/connections.xml").contains("name=\"Sales\""))
        #expect(try text(entries, "xl/_rels/workbook.xml.rels").contains("Target=\"connections.xml\""))
    }

    @Test("A What-If data table keeps its definition and results")
    func dataTable() throws {
        let data = try package(sheetXML: { xml in
            xml.replacingOccurrences(of: "</sheetData>", with: """
            <row r="3"><c r="B3"><f t="dataTable" ref="B3:B4" dt2D="0" dtr="0" r1="A1"/><v>10</v></c></row>\
            <row r="4"><c r="B4"><v>20</v></c></row></sheetData>
            """)
        })
        let (workbook, entries) = try roundTrip(data)
        #expect(workbook.sheets[0][CellAddress(row: 2, column: 1)].value == .number(10))
        let sheet = try text(entries, "xl/worksheets/sheet1.xml")
        #expect(sheet.contains("<c r=\"B3\"><f t=\"dataTable\" dt2D=\"0\" dtr=\"0\" r1=\"A1\" ref=\"B3:B4\"/><v>10</v></c>"))
    }

    @Test("Scenarios are kept in their schema position")
    func scenarios() throws {
        let data = try package(sheetXML: { xml in
            xml.replacingOccurrences(of: "</sheetData>", with: """
            </sheetData><scenarios><scenario name="High" count="1" user="x"><inputCells r="A1" val="9"/></scenario></scenarios>
            """)
        })
        let (workbook, entries) = try roundTrip(data)
        #expect(workbook.unsupportedFeatures.preserved.contains(.whatIfAnalysis))
        #expect(try text(entries, "xl/worksheets/sheet1.xml").contains("name=\"High\""))
    }

    @Test("The data model and the workbook's declaration of it are kept")
    func dataModel() throws {
        let x15 = "http://schemas.microsoft.com/office/spreadsheetml/2010/11/main"
        let data = try package(
            parts: ["xl/model/item.data": "x"],
            overrides: ["xl/model/item.data": "application/vnd.openxmlformats-officedocument.model+data"],
            workbookRelationships: "<Relationship Id=\"rId92\" Type=\"\(Self.relationships)/model\" Target=\"model/item.data\"/>",
            workbookElements: "<extLst><ext uri=\"{FCE2AD5D-F65C-4FA6-A056-5C36A1767C68}\" xmlns:x15=\"\(x15)\">"
                + "<x15:dataModel><x15:modelTables><x15:modelTable id=\"Sales\" name=\"Sales\" connection=\"Query - Sales\"/>"
                + "</x15:modelTables></x15:dataModel></ext></extLst>")
        let (workbook, entries) = try roundTrip(data)
        #expect(workbook.unsupportedFeatures.preserved.contains(.dataModel))
        #expect(!workbook.unsupportedFeatures.lost.contains(.dataModel))
        #expect(try text(entries, "xl/model/item.data") == "x")
        #expect(try text(entries, "xl/_rels/workbook.xml.rels").contains("Target=\"model/item.data\""))
        #expect(try text(entries, "[Content_Types].xml").contains("/xl/model/item.data"))
        #expect(try text(entries, "xl/workbook.xml").contains("<x15:modelTable connection=\"Query - Sales\" id=\"Sales\" name=\"Sales\"/>"))
    }

    private static let richData = "http://schemas.microsoft.com/office/spreadsheetml/2017/richdata"

    /// A workbook with a picture placed in A2, as Excel writes one.
    private func pictureInCell(metadata: Bool = true) throws -> Data {
        let metadataPart = """
        <metadata xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:xlrd="\(Self.richData)">\
        <metadataTypes count="1"><metadataType name="XLRICHVALUE" minSupportedVersion="120000" copy="1" pasteAll="1" \
        pasteValues="1" merge="1" splitFirst="1" rowColShift="1" clearFormats="1" clearComments="1" assign="1" coerce="1"/>\
        </metadataTypes><futureMetadata name="XLRICHVALUE" count="1"><bk><extLst>\
        <ext uri="{3e2802c4-a4d2-4d8b-9148-e3be6c30e623}"><xlrd:rvb i="0"/></ext></extLst></bk></futureMetadata>\
        <valueMetadata count="1"><bk><rc t="1" v="0"/></bk></valueMetadata></metadata>
        """
        var parts = [
            "xl/richData/rdrichvalue.xml": "<rvData xmlns=\"\(Self.richData)\" count=\"1\"><rv s=\"0\"><v>0</v><v>5</v></rv></rvData>",
            "xl/richData/richValueRel.xml": "<richValueRels xmlns=\"http://schemas.microsoft.com/office/spreadsheetml/2022/richvaluerel\" "
                + "xmlns:r=\"\(Self.relationships)\"><rel r:id=\"rId1\"/></richValueRels>",
            "xl/richData/_rels/richValueRel.xml.rels": "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"\(Self.relationships)/image\" Target=\"../media/image1.png\"/></Relationships>",
            "xl/media/image1.png": "png",
        ]
        var overrides = [
            "xl/richData/rdrichvalue.xml": "application/vnd.ms-excel.rdrichvalue+xml",
            "xl/richData/richValueRel.xml": "application/vnd.ms-excel.richvaluerel+xml",
            "xl/media/image1.png": "image/png",
        ]
        var workbookRelationships = """
        <Relationship Id="rId93" Type="http://schemas.microsoft.com/office/2017/06/relationships/rdRichValue" \
        Target="richData/rdrichvalue.xml"/>\
        <Relationship Id="rId94" Type="http://schemas.microsoft.com/office/2022/10/relationships/richValueRel" \
        Target="richData/richValueRel.xml"/>
        """
        if metadata {
            parts["xl/metadata.xml"] = metadataPart
            overrides["xl/metadata.xml"] = FormulaPlan.metadataContentType
            workbookRelationships += "<Relationship Id=\"rId95\" Type=\"\(FormulaPlan.metadataRelationshipType)\" Target=\"metadata.xml\"/>"
        }
        return try package(
            parts: parts, overrides: overrides, workbookRelationships: workbookRelationships,
            sheetXML: { xml in
                xml.replacingOccurrences(of: "</sheetData>", with:
                    "<row r=\"2\"><c r=\"A2\" t=\"e\" vm=\"1\"><v>#VALUE!</v></c></row></sheetData>")
            })
    }

    @Test("Cube strings and MDX metadata coexist with rich cell values")
    func cubeMetadata() throws {
        var entries = try ZipArchive.entries(in: pictureInCell())
        let path = "xl/metadata.xml"
        let cube = """
        <metadataStrings count="1"><s v="Sales"/></metadataStrings><mdxMetadata count="1">\
        <mdx n="0" f="v"><t c="1"><n n="0"/></t></mdx></mdxMetadata>
        """
        let xml = try text(entries, path).replacingOccurrences(of: "</metadataTypes>", with: "</metadataTypes>" + cube)
        entries[path] = Data(xml.utf8)
        let workbook = try XLSXReader.workbook(from: entries)
        let saved = try ZipArchive.entries(in: XLSXWriter.data(from: workbook))
        let metadata = try text(saved, path)
        #expect(metadata.contains("Sales"))
        #expect(metadata.contains("<mdxMetadata"))
        #expect(saved["xl/richData/rdrichvalue.xml"] != nil)
        let again = try XLSXReader.workbook(from: saved)
        #expect(again.sheets[0][CellAddress(a1: "A2")!].valueMetadata == 1)
        #expect(again.preservedPackage.valueMetadata == workbook.preservedPackage.valueMetadata)
    }

    @Test("A picture placed in a cell is kept, with the metadata its cell points at")
    func picturesInCells() throws {
        let (workbook, entries) = try roundTrip(try pictureInCell())
        #expect(workbook.unsupportedFeatures.preserved.contains(.cellPictures))
        #expect(!workbook.unsupportedFeatures.lost.contains(.cellPictures))
        #expect(workbook.sheets[0][CellAddress(a1: "A2")!].valueMetadata == 1)

        #expect(try text(entries, "xl/worksheets/sheet1.xml").contains("<c r=\"A2\" t=\"e\" vm=\"1\"><v>#VALUE!</v></c>"))
        let metadata = try text(entries, "xl/metadata.xml")
        #expect(metadata.contains("name=\"XLRICHVALUE\""))
        #expect(metadata.contains("<xlrd:rvb ") && metadata.contains(" i=\"0\"/>"))
        #expect(metadata.contains("<rc t=\"1\" v=\"0\"/></bk></valueMetadata>"))
        #expect(entries["xl/richData/rdrichvalue.xml"] != nil)
        #expect(entries["xl/richData/_rels/richValueRel.xml.rels"] != nil)
        #expect(try text(entries, "xl/media/image1.png") == "png")
        #expect(try text(entries, "xl/_rels/workbook.xml.rels").contains("richData/rdrichvalue.xml"))
        #expect(try text(entries, "[Content_Types].xml").contains("/xl/metadata.xml"))

        let again = try XLSXReader.workbook(from: try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        #expect(again.sheets[0][CellAddress(a1: "A2")!].valueMetadata == 1)
        #expect(again.preservedPackage.valueMetadata == workbook.preservedPackage.valueMetadata)
    }

    @Test("Typing over a picture in a cell lets go of it")
    func overwrittenPicture() throws {
        var workbook = try XLSXReader.workbook(from: try pictureInCell())
        workbook.sheets[0][CellAddress(a1: "A2")!].value = .number(3)
        #expect(workbook.sheets[0][CellAddress(a1: "A2")!].valueMetadata == nil)
        let sheet = String(decoding: try #require(try ZipArchive.entries(in: try XLSXWriter.data(from: workbook))["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        #expect(sheet.contains("<c r=\"A2\"><v>3</v></c>"))
    }

    @Test("Rich values and dynamic arrays share the metadata part, each numbered right")
    func sharedMetadata() throws {
        let values = ValueMetadata(
            types: ["<metadataType name=\"XLRICHVALUE\"/>"], typeNames: ["XLRICHVALUE"],
            futureMetadata: ["<futureMetadata name=\"XLRICHVALUE\" count=\"0\"/>"],
            blocks: "<valueMetadata count=\"1\"><bk><rc t=\"1\" v=\"0\"/></bk></valueMetadata>", blockCount: 1)
        let xml = try #require(FormulaPlan.metadataPart(dynamicArrays: true, values: values))
        #expect(xml.contains("<metadataTypes count=\"2\"><metadataType name=\"XLRICHVALUE\"/><metadataType name=\"XLDAPR\""))
        #expect(xml.contains("<cellMetadata count=\"1\"><bk><rc t=\"2\" v=\"0\"/></bk></cellMetadata><valueMetadata"))
        #expect(FormulaPlan.metadataPart(dynamicArrays: false, values: nil) == nil)
        #expect(FormulaPlan.metadataPart(dynamicArrays: true, values: nil) == FormulaPlan.metadataPart)
    }

    @Test("Rich values without the metadata naming them are dropped and reported as lost")
    func richValuesWithoutMetadata() throws {
        let (workbook, entries) = try roundTrip(try pictureInCell(metadata: false))
        #expect(workbook.unsupportedFeatures.lost.contains(.cellPictures))
        #expect(entries["xl/richData/rdrichvalue.xml"] == nil)
        #expect(!(try text(entries, "xl/_rels/workbook.xml.rels")).contains("richData"))
        #expect(!(try text(entries, "xl/worksheets/sheet1.xml")).contains("vm="))
    }

    @Test("Content past the grid's last row or column is reported as lost")
    func beyondLimits() throws {
        let row = Worksheet.maximumRowCount + 5
        let data = try package(sheetXML: { xml in
            xml.replacingOccurrences(of: "</sheetData>", with: "<row r=\"\(row)\"><c r=\"A\(row)\"><v>7</v></c></row></sheetData>")
        })
        #expect(try XLSXReader.workbook(from: data).unsupportedFeatures.lost.contains(.cellsBeyondSheetLimits))
        #expect(try XLSXReader.workbook(from: try package()).unsupportedFeatures.isEmpty)

        let csv = String(repeating: "1\n", count: Worksheet.maximumRowCount + 1)
        #expect(CSVCodec.workbook(from: Data(csv.utf8), sheetName: "S").unsupportedFeatures.lost.contains(.cellsBeyondSheetLimits))
    }

    @Test("ISO date cells load as dates, without a time zone shifting them")
    func isoDateCells() throws {
        let data = try package(sheetXML: { xml in
            xml.replacingOccurrences(of: "</sheetData>", with: """
            <row r="2"><c r="A2" t="d"><v>2024-01-15</v></c><c r="B2" t="d"><v>2024-01-15T18:00:00Z</v></c>\
            <c r="C2" t="d"><v>T06:00:00</v></c><c r="D2" t="d"><v>soon</v></c></row></sheetData>
            """)
        })
        let sheet = try XLSXReader.workbook(from: data).sheets[0]
        let day = FormulaDates.serial(year: 2024, month: 1, day: 15)
        #expect(sheet[CellAddress(row: 1, column: 0)].value == .number(day))
        #expect(sheet[CellAddress(row: 1, column: 1)].value == .number(day + 0.75))
        #expect(sheet[CellAddress(row: 1, column: 2)].value == .number(0.25))
        #expect(sheet[CellAddress(row: 1, column: 3)].value == .text("soon"))
    }

    @Test("Furigana on shared strings survive a save, and go when the text is edited")
    func furigana() throws {
        let data = try package(
            sheet: { $0[CellAddress(row: 0, column: 1)] = Cell(value: .text("東京")) },
            sharedStrings: { xml in
                xml.replacingOccurrences(of: "東京</t></si>", with: """
                東京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh><phoneticPr fontId="1" type="noConversion"/></si>
                """)
            })
        var workbook = try XLSXReader.workbook(from: data)
        let address = CellAddress(row: 0, column: 1)
        #expect(workbook.sheets[0].phonetics[address]?.xml.contains("トウキョウ") == true)
        let strings = try text(try ZipArchive.entries(in: try XLSXWriter.data(from: workbook)), "xl/sharedStrings.xml")
        #expect(strings.contains("<t xml:space=\"preserve\">東京</t><rPh eb=\"2\" sb=\"0\"><t>トウキョウ</t></rPh><phoneticPr fontId=\"1\" type=\"noConversion\"/>"))

        workbook.sheets[0][address].value = .text("大阪")
        let edited = try text(try ZipArchive.entries(in: try XLSXWriter.data(from: workbook)), "xl/sharedStrings.xml")
        #expect(!edited.contains("トウキョウ"))
    }
}
