import Foundation

extension Workbook {
    /// The cells a new PivotTable would summarize when made from `selection`:
    /// the table the selection is in, the selection itself when it is more
    /// than a cell, or the block of filled cells around it.
    public func pivotSourceSuggestion(for selection: CellRange, on sheetID: Worksheet.ID) -> PivotSource? {
        guard let sheet = self[sheetID] else { return nil }
        let selection = selection.normalized
        if let table = tables.first(where: { $0.sheetID == sheetID && $0.range.contains(selection.start) }) {
            return .worksheet(sheet: nil, reference: nil, name: table.name)
        }
        let range = selection.start == selection.end ? sheet.currentRegion(around: selection.start) : selection
        guard range.start.row < range.end.row else { return nil }
        return .worksheet(sheet: sheet.name, reference: range.a1, name: nil)
    }

    /// Makes a PivotTable of `source` on a sheet of its own, with nothing in
    /// it until fields are placed. Nothing changes when it throws.
    @discardableResult
    public mutating func addPivotTable(from source: PivotSource) throws -> PivotTable.ID {
        guard case .worksheet = source else { throw PivotRefreshError.externalSource }
        var copy = self
        let cacheID = (copy.pivotCaches.map(\.cacheID).max() ?? 0) + 1
        var number = 1
        func taken(_ number: Int) -> Bool {
            copy.preservedPackage.parts["xl/pivotCache/pivotCacheDefinition\(number).xml"] != nil
                || copy.preservedPackage.parts["xl/pivotTables/pivotTable\(number).xml"] != nil
        }
        while taken(number) { number += 1 }
        var nameNumber = copy.pivotTables.count + 1
        while copy.pivotTables.contains(where: { $0.name == "PivotTable\(nameNumber)" }) { nameNumber += 1 }
        let name = "PivotTable\(nameNumber)"

        let cache = PivotCache(
            cacheID: cacheID, partPath: "xl/pivotCache/pivotCacheDefinition\(number).xml",
            recordsPath: "xl/pivotCache/pivotCacheRecords\(number).xml", source: source, fields: [], records: [])
        guard let found = copy.pivotSourceRange(of: cache) else { throw PivotRefreshError.sourceNotFound }
        let sourceIndex = copy.index(of: found.sheetID) ?? copy.sheets.count - 1
        let sheetID = copy.addSheet(named: name, at: sourceIndex + 1)
        let partPath = "xl/pivotTables/pivotTable\(number).xml"
        // Two rows are left above it for the filters it may be given.
        let origin = CellAddress(row: 2, column: 0)
        let pivot = PivotTable(
            name: name, sheetID: sheetID, partPath: partPath, cacheID: cacheID,
            location: CellRange(start: origin, end: origin))

        copy.preservedPackage.parts[cache.partPath] = PivotParts.newCacheDefinition()
        copy.preservedPackage.parts[XLSXReader.PackagePreservation.relationshipsPath(for: cache.partPath)] =
            PivotParts.relationshipsPart(type: PivotParts.cacheRecordsType, target: "pivotCacheRecords\(number).xml")
        copy.preservedPackage.parts[partPath] = PivotParts.newTableDefinition(name: name, cacheID: cacheID)
        copy.preservedPackage.parts[XLSXReader.PackagePreservation.relationshipsPath(for: partPath)] =
            PivotParts.relationshipsPart(
                type: PivotParts.cacheDefinitionType, target: "../pivotCache/pivotCacheDefinition\(number).xml")
        let types = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        copy.preservedPackage.contentTypeOverrides["/" + cache.partPath] = types + "pivotCacheDefinition+xml"
        copy.preservedPackage.contentTypeOverrides["/xl/pivotCache/pivotCacheRecords\(number).xml"] = types + "pivotCacheRecords+xml"
        copy.preservedPackage.contentTypeOverrides["/" + partPath] = types + "pivotTable+xml"
        copy.preservedPackage.workbookRelationships.append(PreservedRelationship(
            type: PivotParts.cacheDefinitionType, target: "pivotCache/pivotCacheDefinition\(number).xml"))
        copy.preservedPackage.sheetRelationshipParts[sheetID] = PivotParts.relationshipsPart(
            type: PivotParts.tableType, target: "../pivotTables/pivotTable\(number).xml")

        copy.pivotCaches.append(cache)
        copy.pivotTables.append(pivot)
        let at = copy.pivotCaches.count - 1, index = copy.pivotTables.count - 1
        try copy.readPivotSource(cacheAt: at)
        try copy.layOutPivotTable(at: index, rewritesFilters: true)
        try copy.writePivotCacheParts(at: at)
        copy.recalculate()
        self = copy
        return pivot.id
    }
}

extension PivotParts {
    static let cacheDefinitionType = relationships + "/pivotCacheDefinition"

    static func relationshipsPart(type: String, target: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="\(type)" Target="\(target)"/></Relationships>
        """.utf8)
    }

    /// A cache definition with nothing in it yet, for a refresh to fill.
    static func newCacheDefinition() -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <pivotCacheDefinition xmlns="\(mainNamespace)" xmlns:r="\(relationships)" r:id="rId1" refreshedBy="Tables" \
        refreshedVersion="8" minRefreshableVersion="3" createdVersion="8" recordCount="0">\
        <cacheSource type="worksheet"><worksheetSource/></cacheSource><cacheFields count="0"/></pivotCacheDefinition>
        """.utf8)
    }

    static func newTableDefinition(name: String, cacheID: Int) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <pivotTableDefinition xmlns="\(mainNamespace)" name="\(XMLLite.escape(name))" cacheId="\(cacheID)" \
        applyNumberFormats="0" applyBorderFormats="0" applyFontFormats="0" applyPatternFormats="0" \
        applyAlignmentFormats="0" applyWidthHeightFormats="1" dataCaption="Values" updatedVersion="8" \
        minRefreshableVersion="3" useAutoFormatting="1" itemPrintTitles="1" createdVersion="8" indent="0" \
        outline="1" outlineData="1" multipleFieldFilters="0">\
        <pivotTableStyleInfo name="PivotStyleLight16" showRowHeaders="1" showColHeaders="1" showRowStripes="0" \
        showColStripes="0" showLastColumn="1"/></pivotTableDefinition>
        """.utf8)
    }
}

extension Workbook {
    /// What each entry of a field's item list is called; nil for a subtotal.
    public func pivotItemLabels(of pivot: PivotTable, field: Int) -> [String?] {
        guard let cache = pivotCache(pivot.cacheID), pivot.fields.indices.contains(field),
              cache.fields.indices.contains(field) else { return [] }
        return pivot.fields[field].items.indices.map { position in
            pivot.fields[field].items[position].sharedIndex == nil
                ? nil : pivot.value(ofItem: position, field: field, in: cache).label
        }
    }

    /// What a slicer's buttons are called, by the shared item each stands for.
    public func slicerItemLabels(of slicer: SlicerCache) -> [Int: String] {
        guard let cache = slicer.pivotCacheID.flatMap(pivotCache) ?? pivotCaches.first(where: { cache in
            pivotTables.contains { $0.cacheID == cache.cacheID && slicerCaches(for: $0).contains { $0.id == slicer.id } }
        }), let field = cache.fields.first(where: { $0.name.caseInsensitiveCompare(slicer.sourceName) == .orderedSame })
        else { return [:] }
        var labels: [Int: String] = [:]
        for item in slicer.items where field.sharedItems.indices.contains(item.sharedIndex) {
            labels[item.sharedIndex] = field.sharedItems[item.sharedIndex].label
        }
        return labels
    }

    /// The PivotTable the selection is in, or a new one made of the cells
    /// around it.
    public mutating func pivotTableToEdit(at selection: CellRange, on sheetID: Worksheet.ID) throws -> PivotTable.ID {
        if let pivot = pivotTable(at: selection.normalized.start, on: sheetID) { return pivot.id }
        guard let source = pivotSourceSuggestion(for: selection, on: sheetID) else { throw PivotRefreshError.sourceNotFound }
        return try addPivotTable(from: source)
    }

    /// Makes a PivotTable what an edited copy of it says: its areas, its
    /// value fields, its totals and which items it shows, and its slicers'
    /// buttons, with a new slicer for each of `newSlicerFields`. Nothing
    /// changes when it throws.
    public mutating func applyPivotTable(
        _ edited: PivotTable, slicers: [SlicerCache.ID: Set<Int>] = [:], newSlicerFields: [Int] = []
    ) throws {
        guard let current = pivotTable(edited.id) else { throw PivotRefreshError.missing }
        var copy = self
        var wanted = current
        wanted.rowFields = edited.rowFields
        wanted.columnFields = edited.columnFields
        wanted.filters = edited.filters
        wanted.dataFields = edited.dataFields
        wanted.showsRowGrandTotals = edited.showsRowGrandTotals
        wanted.showsColumnGrandTotals = edited.showsColumnGrandTotals
        for field in wanted.fields.indices where edited.fields.indices.contains(field)
            && edited.fields[field].items.count == wanted.fields[field].items.count {
            for item in wanted.fields[field].items.indices {
                wanted.fields[field].items[item].isHidden = edited.fields[field].items[item].isHidden
            }
        }
        if wanted != current {
            try copy.updatePivotTable(edited.id) { pivot in
                pivot.rowFields = wanted.rowFields
                pivot.columnFields = wanted.columnFields
                pivot.filters = wanted.filters
                pivot.dataFields = wanted.dataFields
                pivot.showsRowGrandTotals = wanted.showsRowGrandTotals
                pivot.showsColumnGrandTotals = wanted.showsColumnGrandTotals
                for field in pivot.fields.indices where pivot.fields[field].items.count == wanted.fields[field].items.count {
                    for item in pivot.fields[field].items.indices {
                        pivot.fields[field].items[item].isHidden = wanted.fields[field].items[item].isHidden
                    }
                }
            }
        }
        for slicer in copy.slicerCaches {
            guard let selected = slicers[slicer.id],
                  selected != Set(slicer.items.filter(\.isSelected).map(\.sharedIndex)) else { continue }
            try copy.setSlicerSelection(slicer.id, selected: selected)
        }
        for field in newSlicerFields { try copy.addSlicer(to: edited.id, field: field) }
        self = copy
    }
}
