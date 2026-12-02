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

    @Test("Pictures in cells and the data model are reported as lost")
    func reportedLosses() throws {
        let data = try package(
            parts: ["xl/richData/rdrichvalue.xml": "<rvData xmlns=\"http://schemas.microsoft.com/office/spreadsheetml/2017/richdata\" count=\"0\"/>",
                    "xl/model/item.data": "x"],
            overrides: ["xl/richData/rdrichvalue.xml": "application/vnd.ms-excel.rdrichvalue+xml",
                        "xl/model/item.data": "application/vnd.openxmlformats-officedocument.model+data"])
        let workbook = try XLSXReader.workbook(from: data)
        #expect(workbook.unsupportedFeatures.lost.contains(.cellPictures))
        #expect(workbook.unsupportedFeatures.lost.contains(.dataModel))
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
