import Foundation

extension NumbersWriter {
    public static func exportSheet(in workbook: Workbook, at index: Int) throws -> Data {
        guard workbook.sheets.indices.contains(index), !workbook.sheets[index].isChartSheet else {
            throw NumbersEditPolicy.Violation.structure
        }
        return try export([CalculationEngine.recalculated(workbook).sheets[index]])
    }

    public static func canExportWorkbook(_ workbook: Workbook) -> Bool {
        !workbook.sheets.isEmpty && workbook.sheets.allSatisfy {
            !$0.isHidden && !$0.isVeryHidden && !$0.isChartSheet && $0.columnCount <= NumbersEditPolicy.maximumColumnCount
        }
    }

    public static func exportWorkbook(_ workbook: Workbook) throws -> Data {
        guard canExportWorkbook(workbook) else {
            throw NumbersEditPolicy.Violation.structure
        }
        return try export(CalculationEngine.recalculated(workbook).sheets, canvases: workbook.canvases)
    }

    private static func export(_ sheets: [Worksheet], canvases: [SheetCanvas] = []) throws -> Data {
        guard !sheets.isEmpty else { throw NumbersEditPolicy.Violation.structure }
        for sheet in sheets {
            guard (1...NumbersEditPolicy.maximumColumnCount).contains(sheet.columnCount),
                  (1...Worksheet.maximumRowCount).contains(sheet.rowCount),
                  sheet.cells.keys.allSatisfy(sheet.contains) else { throw NumbersEditPolicy.Violation.structure }
        }
        let entries = try blankDocument(for: sheets)
        let source = try NumbersReader.document(entries: entries, layout: .singleFile).source
        var copy = source.imported
        guard copy.sheets.count == sheets.count else { throw IWAArchive.Failure.corrupt }
        for index in sheets.indices { copy.sheets[index].name = sheets[index].name }
        let names = NumbersSource.sheetNames(of: copy, tables: source.tables)
        guard names.count == sheets.count else { throw IWAArchive.Failure.corrupt }
        for (index, sheet) in sheets.enumerated() {
            var target = copy.sheets[index]
            guard let table = source.tables[target.id] else { throw IWAArchive.Failure.corrupt }
            target.columnWidths = sheet.columnWidths
            target.rowHeights = sheet.rowHeights
            target.hiddenRows = sheet.hiddenRows
            target.hiddenColumns = sheet.hiddenColumns
            target.mergedRanges = sheet.mergedRanges
            target.comments = sheet.comments.mapValues { CellComment(kind: .thread, entries: $0.entries) }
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
            target.dataValidations = sheet.dataValidations.filter(\.supportsNumbersMenu)
            if !target.dataValidations.isEmpty {
                if (try? NumbersMenu.cells(in: target)) != nil {
                    target.dataValidations = target.dataValidations.filter { rule in
                        !rule.ranges.contains { range in
                            range.addresses.contains { target[$0].formula != nil || target.mergedRange(containing: $0) != nil }
                        }
                    }
                } else {
                    target.dataValidations = []
                }
            }
            copy.sheets[index] = target
        }
        copy.canvases = try canvases.map { original in
            var canvas = original
            for i in canvas.tables.indices {
                guard let index = sheets.firstIndex(where: { $0.id == original.tables[i].sheetID }) else {
                    throw NumbersEditPolicy.Violation.structure
                }
                canvas.tables[i].sheetID = copy.sheets[index].id
                if canvas.tables[i].name == nil { canvas.tables[i].name = sheets[index].name }
            }
            return canvas
        }
        let checked = NumbersEditPolicy.reconcile(copy, from: source.imported, source: source)
        if let violation = checked.violation { throw violation }
        let wrapper = try fileWrapper(for: checked.workbook, source: source, existing: nil)
        guard let data = wrapper.regularFileContents else { throw IWAArchive.Failure.corrupt }
        return data
    }

    private static func blankDocument(for sheets: [Worksheet]) throws -> [(path: String, data: Data)] {
        guard let data = NumbersTemplate.data else { throw IWAArchive.Failure.corrupt }
        let original = try ZipArchive.orderedEntries(in: data)
        let archive = IWAArchive(entries: Dictionary(original, uniquingKeysWith: { _, last in last }))
        let id = UUID().uuidString
        let version = UUID().uuidString
        var template = NumbersSheetTemplate(archive: archive)
        try template.populate(sheets, version: version)
        var entries = template.entries(from: original)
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
