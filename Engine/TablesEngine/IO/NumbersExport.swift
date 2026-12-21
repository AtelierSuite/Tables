import Foundation

extension NumbersWriter {
    public static func exportSheet(in workbook: Workbook, at index: Int) throws -> Data {
        guard workbook.sheets.indices.contains(index), !workbook.sheets[index].isChartSheet else {
            throw NumbersEditPolicy.Violation.structure
        }
        let sheet = CalculationEngine.recalculated(workbook).sheets[index]
        guard (1...NumbersEditPolicy.maximumColumnCount).contains(sheet.columnCount),
              (1...Worksheet.maximumRowCount).contains(sheet.rowCount),
              sheet.cells.keys.allSatisfy(sheet.contains) else { throw NumbersEditPolicy.Violation.structure }
        let entries = try blankDocument(for: sheet)
        let source = try NumbersReader.document(entries: entries, layout: .singleFile).source
        var copy = source.imported
        guard var target = copy.sheets.first, let table = source.tables[target.id] else { throw IWAArchive.Failure.corrupt }
        target.name = sheet.name
        target.columnWidths = sheet.columnWidths
        target.rowHeights = sheet.rowHeights
        target.hiddenRows = sheet.hiddenRows
        target.hiddenColumns = sheet.hiddenColumns
        target.mergedRanges = sheet.mergedRanges
        copy.sheets[0] = target
        let names = NumbersSource.sheetNames(of: copy, tables: source.tables)
        for (address, cell) in sheet.cells {
            var result = Cell(value: cell.value, style: cell.style)
            if let formula = cell.formula {
                let context = NumbersFormula.Context(host: address, hostTable: table.uuid, sheetNames: names)
                if cell.arrayExtent == nil, NumbersFormula.nodes(for: formula, context: context) != nil {
                    result.formula = formula
                } else if cell.value.isEmpty {
                    throw NumbersEditPolicy.Violation.formula
                }
            }
            target[address] = result
        }
        copy.sheets[0] = target
        let checked = NumbersEditPolicy.reconcile(copy, from: source.imported, source: source)
        if let violation = checked.violation { throw violation }
        let wrapper = try fileWrapper(for: checked.workbook, source: source, existing: nil)
        guard let data = wrapper.regularFileContents else { throw IWAArchive.Failure.corrupt }
        return data
    }

    private static func blankDocument(for sheet: Worksheet) throws -> [(path: String, data: Data)] {
        guard let data = NumbersTemplate.data else { throw IWAArchive.Failure.corrupt }
        var entries = try ZipArchive.orderedEntries(in: data)
        let archive = IWAArchive(entries: Dictionary(entries, uniquingKeysWith: { _, last in last }))
        let modelID: UInt64 = 904538
        guard let object = archive[modelID], let mapID = object.message.message(46)?.uint(1),
              let mapObject = archive[mapID], mapObject.path == object.path,
              let index = entries.firstIndex(where: { $0.path == object.path }) else { throw IWAArchive.Failure.corrupt }
        var model = object.message
        let rows = sheet.rowCount
        let columns = sheet.columnCount
        model.set(6, uint: UInt64(rows))
        model.set(7, uint: UInt64(columns))
        let top = max(0, min(5, sheet.frozenRows, rows - 1))
        let left = max(0, min(5, sheet.frozenColumns, columns - 1))
        model.set(9, uint: UInt64(top))
        model.set(10, uint: UInt64(left))
        model.set(12, bool: top > 0)
        model.set(13, bool: left > 0)
        var map = mapObject.message
        resizeIdentifiers(&map, rows: Array(repeating: nil, count: rows), columns: Array(repeating: nil, count: columns))
        entries[index].data = archive.data(for: object.path, changing: [modelID: model, mapID: map])
        let id = UUID().uuidString
        let version = UUID().uuidString
        let properties = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>documentUUID</key><string>\(id)</string>
        <key>shareUUID</key><string>\(id)</string>
        <key>privateUUID</key><string>\(UUID().uuidString)</string>
        <key>stableDocumentUUID</key><string>\(UUID().uuidString)</string>
        <key>versionUUID</key><string>\(version)</string>
        <key>revision</key><string>0::\(version)</string>
        <key>fileFormatVersion</key><string>14.1.1</string>
        <key>isMultiPage</key><false/>
        </dict></plist>
        """
        entries.append(("Metadata/DocumentIdentifier", Data(id.utf8)))
        entries.append(("Metadata/Properties.plist", Data(properties.utf8)))
        return entries
    }
}
