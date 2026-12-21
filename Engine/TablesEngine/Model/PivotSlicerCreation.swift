import Foundation

extension Workbook {
    /// The fields of a PivotTable that have no slicer yet.
    public func pivotFieldsWithoutSlicer(of pivot: PivotTable) -> [Int] {
        let sliced = slicerCaches(for: pivot).map { $0.sourceName.lowercased() }
        let cache = pivotCache(pivot.cacheID)
        return pivot.fields.indices.filter {
            cache?.formula(for: $0) == nil && !sliced.contains(pivot.fields[$0].name.lowercased())
        }
    }

    /// Gives a PivotTable a slicer on one of its fields, with a button for
    /// each of the field's items, beside the PivotTable. A field that has
    /// one already keeps it. Nothing changes when it throws.
    @discardableResult
    public mutating func addSlicer(to pivotID: PivotTable.ID, field: Int) throws -> SlicerCache.ID {
        guard let index = pivotTables.firstIndex(where: { $0.id == pivotID }),
              let at = pivotCaches.firstIndex(where: { $0.cacheID == pivotTables[index].cacheID }),
              let sheetIndex = self.index(of: pivotTables[index].sheetID),
              pivotTables[index].fields.indices.contains(field) else { throw PivotRefreshError.missing }
        guard pivotCaches[at].fields.indices.contains(field), pivotCaches[at].formula(for: field) == nil else {
            throw PivotRefreshError.unsupported(.calculatedFields)
        }
        let fieldName = pivotTables[index].fields[field].name
        if let existing = slicerCaches(for: pivotTables[index]).first(where: {
            $0.sourceName.caseInsensitiveCompare(fieldName) == .orderedSame
        }) { return existing.id }
        if let blocker = pivotTables[index].blocker(in: pivotCaches[at]) { throw blocker }

        var copy = self
        let before = copy.pivotTables[index]
        copy.adoptPivotCaptions(at: index)
        copy.pivotCaches[at].fields[field].usesSharedItems = true
        copy.syncPivotItems(cacheAt: at, pivotAt: index, alsoFields: [field])
        try copy.layOutPivotTable(at: index, rewritesFilters: true, previous: before)
        try copy.writePivotCacheParts(at: at)
        let pivotCacheID = try copy.extensionCacheID(ofCacheAt: at)

        // The cache names the PivotTable's sheet by the number the file gives it.
        let sheetNumber = XLSXWriter.fileSheetIDs(of: copy)[sheetIndex]
        copy.sheets[sheetIndex].fileSheetID = sheetNumber

        var number = 1
        while copy.preservedPackage.parts["xl/slicerCaches/slicerCache\(number).xml"] != nil
            || copy.preservedPackage.parts["xl/slicers/slicer\(number).xml"] != nil { number += 1 }
        let names = copy.slicerNames(for: fieldName)
        var cache = SlicerCache(
            partPath: "xl/slicerCaches/slicerCache\(number).xml", extensionURI: SlicerCache.pivotExtensionURI,
            name: names.cache, sourceName: fieldName)
        cache.targets = [SlicerCache.Target(sheetNumber: sheetNumber, name: copy.pivotTables[index].name)]
        cache.pivotCacheID = pivotCacheID
        cache.items = copy.pivotTables[index].fields[field].items.compactMap { item in
            item.sharedIndex.map { SlicerCache.Item(sharedIndex: $0, isSelected: !item.isHidden) }
        }
        cache.captions = [fieldName]

        let slicerPath = "xl/slicers/slicer\(number).xml"
        copy.preservedPackage.parts[cache.partPath] = PivotParts.newSlicerCacheDefinition(cache)
        copy.preservedPackage.parts[slicerPath] = PivotParts.newSlicerPart(
            name: names.slicer, cache: names.cache, caption: fieldName)
        copy.preservedPackage.contentTypeOverrides["/" + cache.partPath] = "application/vnd.ms-excel.slicerCache+xml"
        copy.preservedPackage.contentTypeOverrides["/" + slicerPath] = "application/vnd.ms-excel.slicer+xml"
        copy.preservedPackage.workbookRelationships.append(PreservedRelationship(
            type: PivotParts.slicerCacheType, target: "slicerCaches/slicerCache\(number).xml"))
        copy.definedNames.append(DefinedName(name: names.cache, formula: "#N/A", scope: nil))

        let sheetID = copy.sheets[sheetIndex].id
        let relationship = PivotParts.addingRelationship(
            type: PivotParts.slicerType, target: "../slicers/slicer\(number).xml",
            to: copy.preservedPackage.sheetRelationshipParts[sheetID])
        copy.preservedPackage.sheetRelationshipParts[sheetID] = relationship.part
        guard let list = PivotParts.addingSlicer(
            relationshipID: relationship.id, to: copy.sheets[sheetIndex].preservedElements.first { $0.name == "extLst" }
        ) else { throw PivotRefreshError.unreadablePart }
        copy.sheets[sheetIndex].preservedElements.removeAll { $0.name == "extLst" }
        copy.sheets[sheetIndex].preservedElements.append(list)

        // Excel's own size for a new slicer, to the right of the PivotTable
        // and of the slicers it has.
        let metrics = SheetMetrics(sheet: copy.sheets[sheetIndex])
        let location = copy.pivotTables[index].location.normalized
        let frame = CGRect(
            x: metrics.x(ofColumn: location.end.column + 2) + Double(copy.slicerCaches(for: before).count) * 156,
            y: metrics.y(ofRow: location.start.row), width: 144, height: 198.75)
        copy.sheets[sheetIndex].grow(toContain: frame)
        let sheet = copy.sheets[sheetIndex]
        let shapeID = (sheet.preservedDrawingAnchors.map(\.largestShapeID).max() ?? 1) + 1
        guard let made = PreservedDrawingAnchor.anchor(
            PivotParts.slicerFrame(id: shapeID, name: names.slicer, frame: frame),
            anchoring: .twoCell, frame: frame, in: sheet) else { throw PivotRefreshError.unreadablePart }
        var placement = made.placement
        placement.editAs = "oneCell"
        copy.sheets[sheetIndex].preservedDrawingAnchors.append(PreservedDrawingAnchor(
            xml: made.xml.replacingOccurrences(of: "<xdr:twoCellAnchor", with: "<xdr:twoCellAnchor editAs=\"oneCell\""),
            relationships: [], largestShapeID: shapeID, placement: placement, isChart: false, picture: nil))

        copy.slicerCaches.append(cache)
        copy.recalculate()
        self = copy
        return cache.id
    }

    /// The number a PivotTable's cache goes by among slicers, which is not
    /// the one the workbook lists it under. A cache without one is given one.
    private mutating func extensionCacheID(ofCacheAt at: Int) throws -> Int {
        let path = pivotCaches[at].partPath
        guard let data = preservedPackage.parts[path], let root = try? XMLLite.parse(data) else {
            throw PivotRefreshError.unreadablePart
        }
        if let known = PivotParts.extensionCacheID(in: root) { return known }
        let taken = Set(pivotCaches.compactMap { cache in
            preservedPackage.parts[cache.partPath].flatMap { try? XMLLite.parse($0) }
                .flatMap(PivotParts.extensionCacheID)
        })
        // Excel picks these at random from far above the numbers the workbook
        // lists its caches under, and a slicer is matched to a cache by either.
        var id = 1_000_000_001
        while taken.contains(id) { id += 1 }
        guard let updated = PivotParts.cacheDefinition(root, extensionCacheID: id) else {
            throw PivotRefreshError.unreadablePart
        }
        preservedPackage.parts[path] = updated
        return id
    }

    /// What a new slicer and its cache are called: the field's name, and
    /// `Slicer_` with the field's name as a defined name can spell it, each
    /// numbered until nothing else in the workbook has it.
    private func slicerNames(for fieldName: String) -> (slicer: String, cache: String) {
        var used: Set<String> = []
        for (path, data) in preservedPackage.parts where path.hasPrefix("xl/slicers/") {
            guard let root = try? XMLLite.parse(data) else { continue }
            for slicer in root.children(named: "slicer") { used.insert((slicer.attribute("name") ?? "").lowercased()) }
        }
        var slicer = fieldName, count = 1
        while used.contains(slicer.lowercased()) {
            slicer = "\(fieldName) \(count)"
            count += 1
        }
        let spelled = String(fieldName.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." ? $0 : "_" })
        let taken = Set(slicerCaches.map { $0.name.lowercased() } + definedNames.map { $0.name.lowercased() })
        var cache = "Slicer_" + spelled
        count = 1
        while taken.contains(cache.lowercased()) {
            cache = "Slicer_\(spelled)\(count)"
            count += 1
        }
        return (slicer, cache)
    }
}

extension PivotParts {
    static let slicerCacheType = "http://schemas.microsoft.com/office/2007/relationships/slicerCache"
    private static let cacheExtensionURI = "{725AE2AE-9491-48be-B2B4-4EB974FC3084}"
    private static let slicerListURI = "{A8765BA9-456A-4dab-B4F3-ACF838C121DE}"
    private static let compatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"

    static func extensionCacheID(in definition: XMLElement) -> Int? {
        for ext in definition.firstChild(named: "extLst")?.children(named: "ext") ?? [] {
            if let id = ext.firstChild(named: "pivotCacheDefinition")?.attribute("pivotCacheId").flatMap(Int.init) {
                return id
            }
        }
        return nil
    }

    /// A cache definition with the number slicers know it by.
    static func cacheDefinition(_ root: XMLElement, extensionCacheID id: Int) -> Data? {
        let entry = "<ext xmlns=\"\(mainNamespace)\" uri=\"\(cacheExtensionURI)\">"
            + "<x14:pivotCacheDefinition pivotCacheId=\"\(id)\"/></ext>"
        if let list = root.firstChild(named: "extLst") {
            guard let ext = XMLLite.fragment(entry, namespaces: ["x14": x14Namespace]) else { return nil }
            list.insertChild(ext, at: list.children.count)
        } else {
            guard let list = XMLLite.fragment(
                "<extLst xmlns=\"\(mainNamespace)\">\(entry)</extLst>", namespaces: ["x14": x14Namespace]) else {
                return nil
            }
            root.insertChild(list, at: root.children.count)
        }
        return XMLLite.serialize(root).map { Data((declaration + $0).utf8) }
    }

    static func newSlicerCacheDefinition(_ cache: SlicerCache) -> Data {
        let targets = cache.targets.map { target in
            "<pivotTable" + (target.sheetNumber.map { " tabId=\"\($0)\"" } ?? "") + " name=\"\(XMLLite.escape(target.name))\"/>"
        }.joined()
        let items = cache.items.map { "<i x=\"\($0.sharedIndex)\"" + ($0.isSelected ? " s=\"1\"" : "") + "/>" }.joined()
        return Data("""
        \(declaration)<slicerCacheDefinition xmlns="\(x14Namespace)" xmlns:mc="\(compatibility)" mc:Ignorable="x" \
        xmlns:x="\(mainNamespace)" name="\(XMLLite.escape(cache.name))" sourceName="\(XMLLite.escape(cache.sourceName))">\
        <pivotTables>\(targets)</pivotTables>\
        <data><tabular pivotCacheId="\(cache.pivotCacheID ?? 0)"><items count="\(cache.items.count)">\(items)</items>\
        </tabular></data></slicerCacheDefinition>
        """.utf8)
    }

    static func newSlicerPart(name: String, cache: String, caption: String) -> Data {
        Data("""
        \(declaration)<slicers xmlns="\(x14Namespace)" xmlns:mc="\(compatibility)" mc:Ignorable="x" \
        xmlns:x="\(mainNamespace)"><slicer name="\(XMLLite.escape(name))" cache="\(XMLLite.escape(cache))" \
        caption="\(XMLLite.escape(caption))" rowHeight="241300"/></slicers>
        """.utf8)
    }

    /// A `_rels` part with one more relationship, and the id it was given.
    static func addingRelationship(type: String, target: String, to part: Data?) -> (part: Data, id: String) {
        let entries = XLSXReader.PackagePreservation.relationships(in: part)
        let used = Set(entries.compactMap(\.id))
        var number = entries.count + 1
        while used.contains("rId\(number)") { number += 1 }
        let id = "rId\(number)"
        var xml = declaration + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for entry in entries + [XLSXReader.PackagePreservation.RelationshipEntry(id: id, type: type, target: target, targetMode: nil)] {
            xml += "<Relationship Id=\"\(XMLLite.escape(entry.id ?? ""))\" Type=\"\(XMLLite.escape(entry.type))\""
            xml += " Target=\"\(XMLLite.escape(entry.target))\""
            if let mode = entry.targetMode { xml += " TargetMode=\"\(XMLLite.escape(mode))\"" }
            xml += "/>"
        }
        return (Data((xml + "</Relationships>").utf8), id)
    }

    /// A sheet's `<extLst>` naming one more slicer part.
    static func addingSlicer(relationshipID: String, to element: PreservedElement?) -> PreservedElement? {
        let namespaces = ["x14": x14Namespace, "r": relationships]
        let entry = "<x14:slicer r:id=\"\(XMLLite.escape(relationshipID))\"/>"
        let ext = "<ext xmlns=\"\(mainNamespace)\" uri=\"\(slicerListURI)\"><x14:slicerList>\(entry)</x14:slicerList></ext>"
        guard let element else {
            return XMLLite.fragment("<extLst xmlns=\"\(mainNamespace)\">\(ext)</extLst>", namespaces: namespaces).flatMap { XMLLite.serialize($0) }
                .map { PreservedElement(name: "extLst", xml: $0) }
        }
        guard let root = try? XMLLite.parse(Data(element.xml.utf8)) else { return nil }
        if let list = root.children(named: "ext").compactMap({ $0.firstChild(named: "slicerList") }).first {
            guard let slicer = XMLLite.fragment(entry, namespaces: namespaces) else { return nil }
            list.insertChild(slicer, at: list.children.count)
        } else {
            guard let made = XMLLite.fragment(ext, namespaces: namespaces) else { return nil }
            root.insertChild(made, at: root.children.count)
        }
        return XMLLite.serialize(root).map { PreservedElement(name: "extLst", xml: $0) }
    }

    /// The frame a slicer is drawn in, with the box Excel leaves for apps
    /// that draw no slicers.
    static func slicerFrame(id: Int, name: String, frame: CGRect) -> String {
        func emus(_ points: Double) -> Int { Int((points * 12_700).rounded()) }
        let slicerURI = "http://schemas.microsoft.com/office/drawing/2010/slicer"
        let name = XMLLite.escape(name)
        return """
        <mc:AlternateContent xmlns:mc="\(compatibility)">\
        <mc:Choice xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" Requires="a14">\
        <xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="\(id)" name="\(name)"/>\
        <xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr>\
        <xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></xdr:xfrm>\
        <a:graphic><a:graphicData uri="\(slicerURI)"><sle:slicer xmlns:sle="\(slicerURI)" name="\(name)"/>\
        </a:graphicData></a:graphic></xdr:graphicFrame></mc:Choice>\
        <mc:Fallback><xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="0" name=""/>\
        <xdr:cNvSpPr><a:spLocks noTextEdit="1"/></xdr:cNvSpPr></xdr:nvSpPr>\
        <xdr:spPr><a:xfrm><a:off x="\(emus(frame.minX))" y="\(emus(frame.minY))"/>\
        <a:ext cx="\(emus(frame.width))" cy="\(emus(frame.height))"/></a:xfrm>\
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:solidFill><a:prstClr val="white"/></a:solidFill>\
        <a:ln w="1"><a:solidFill><a:prstClr val="green"/></a:solidFill></a:ln></xdr:spPr>\
        <xdr:txBody><a:bodyPr vertOverflow="clip" horzOverflow="clip"/><a:lstStyle/>\
        <a:p><a:r><a:rPr lang="en-US" sz="1100"/><a:t>\(name)</a:t></a:r></a:p></xdr:txBody></xdr:sp></mc:Fallback>\
        </mc:AlternateContent>
        """
    }
}
