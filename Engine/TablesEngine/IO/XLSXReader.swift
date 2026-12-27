import Foundation

/// Reads an Office Open XML workbook (`.xlsx`) into the app's model.
public enum XLSXReader {
    public struct ReadError: LocalizedError, Sendable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func workbook(from data: Data) throws -> Workbook {
        try workbook(from: try ZipArchive.entries(in: data))
    }

    static func workbook(from entries: [String: Data]) throws -> Workbook {
        guard let workbookEntry = entries["xl/workbook.xml"] else {
            throw ReadError(message: "The workbook is missing its main part.")
        }
        let workbookXML = try XMLLite.parse(workbookEntry)
        let relationships = parseRelationships(entries["xl/_rels/workbook.xml.rels"])
        let theme = parseTheme(entries)
        let sharedStrings = RichTextParts.stringTable(
            entries["xl/sharedStrings.xml"], theme: theme, styleSheet: entries["xl/styles.xml"])
        let (styles, namedStyles) = parseStyles(entries["xl/styles.xml"], theme: theme)
        let styleSheetElements = preservedStyleSheetElements(entries["xl/styles.xml"])
        let hasDifferentialFormats = styleSheetElements.contains { $0.name == "dxfs" }
        let styleRoot = entries["xl/styles.xml"].flatMap { try? XMLLite.parse($0) }
        let differentialStyles = parseDifferentialStyles(styleRoot, theme: theme)
        let customStyles = tableStyles(styleRoot, formats: differentialStyles, theme: theme)
        let indexedPalette = ThemeColorPalette.indexedColors(
            styleSheet: entries["xl/styles.xml"].flatMap { try? XMLLite.parse($0) }
        )

        // Workbooks written on the classic Mac epoch count days from 1904.
        // Serials are normalized to the 1900 system on the way in so nothing
        // downstream has to know which system the file used.
        let usesMacEpoch = isTrue(workbookXML.firstChild(named: "workbookPr")?.attribute("date1904"))

        var sheets: [Worksheet] = []
        var sheetPaths: [String] = []
        /// Unmodelled worksheet children, per sheet, with the element they were
        /// found on. Whether each one survives is only known once the package as
        /// a whole has been worked out, so reporting waits until then.
        var sheetFindings: [[(feature: UnsupportedFeature, elementName: String)]] = []
        /// The relationship id each sheet's `<drawing>` names, if it has one.
        var drawingIDs: [String?] = []
        /// And its `<legacyDrawing>`, the VML drawing its notes are drawn in.
        var legacyDrawingIDs: [String?] = []
        /// The relationships each sheet's links used, which are written afresh.
        var hyperlinkRelationshipIDs: [Set<String>] = []
        let sheetElements = workbookXML.firstChild(named: "sheets")?.children(named: "sheet") ?? []

        for (position, element) in sheetElements.enumerated() {
            let name = element.attribute("name") ?? Workbook.defaultSheetName(position + 1)
            let target = element.attribute("id").flatMap { relationships[$0] }
            let fallbackPath = "xl/worksheets/sheet\(position + 1).xml"
            let path = resolvePath(target) ?? fallbackPath
            // `veryHidden` is hidden too, but kept off the list of sheets
            // offered to unhide.
            let state = element.attribute("state")
            let isHidden = state == "hidden" || state == "veryHidden"
            let isVeryHidden = state == "veryHidden"

            guard let payload = entries[path] ?? entries[fallbackPath] else {
                var placeholder = Worksheet(name: name)
                placeholder.isHidden = isHidden
                placeholder.isVeryHidden = isVeryHidden
                placeholder.fileSheetID = element.attribute("sheetId").flatMap(Int.init)
                sheets.append(placeholder)
                sheetPaths.append(path)
                sheetFindings.append([])
                drawingIDs.append(nil)
                legacyDrawingIDs.append(nil)
                hyperlinkRelationshipIDs.append([])
                continue
            }
            let sheetXML = try XMLLite.parse(payload)
            var sheet: Worksheet
            if sheetXML.name == "chartsheet" {
                sheet = Worksheet(name: name)
                sheet.kind = .chart
                sheet.preservedElements = preservedChildren(of: sheetXML, hasDifferentialFormats: false)
                    .filter { ChartWriter.chartSheetChildOrder.contains($0.name) }
            } else {
                // Before the sheet is parsed: keeping its `extLst` takes the sparklines out of it.
                let sparklines = SparklineParts.groups(in: sheetXML, theme: theme, palette: indexedPalette)
                sheet = parseSheet(
                    sheetXML, name: name, sharedStrings: sharedStrings, styles: styles,
                    usesMacEpoch: usesMacEpoch, hasDifferentialFormats: hasDifferentialFormats,
                    differentialStyles: differentialStyles, theme: theme
                )
                sheet.sparklineGroups = sparklines
            }
            // The drawing is regenerated from the model on every save, so the
            // element naming it is too.
            drawingIDs.append(sheetXML.firstChild(named: "drawing")?.attribute("id"))
            legacyDrawingIDs.append(sheetXML.firstChild(named: "legacyDrawing")?.attribute("id"))
            sheet.preservedElements.removeAll { $0.name == "drawing" }
            // Links are read into the model and written afresh.
            let links = HyperlinkParts.read(sheetXML, sheetPath: entries[path] != nil ? path : fallbackPath, entries: entries)
            sheet.hyperlinks = links.links
            hyperlinkRelationshipIDs.append(links.relationshipIDs)
            sheet.preservedElements.removeAll { $0.name == "hyperlinks" }
            sheet.name = name
            sheet.isHidden = isHidden
            sheet.isVeryHidden = isVeryHidden
            sheet.fileSheetID = element.attribute("sheetId").flatMap(Int.init)
            if sheet.kind == .worksheet {
                sheet.tabColorHex = ThemeColorPalette.resolvedARGB(
                    from: sheetXML.firstChild(named: "sheetPr")?.firstChild(named: "tabColor"), theme: theme)
                sheet.codeName = sheetXML.firstChild(named: "sheetPr")?.attribute("codeName")
                let fits = sheetXML.firstChild(named: "sheetPr")?.firstChild(named: "pageSetUpPr")?.attribute("fitToPage")
                sheet.printsFittedToPages = fits == "1" || fits == "true"
                // Protection is modelled, and written from the model.
                sheet.protection = sheetXML.firstChild(named: "sheetProtection").map(SheetProtection.init)
                sheet.preservedElements.removeAll { $0.name == "sheetProtection" }
            }
            sheets.append(sheet)
            sheetPaths.append(entries[path] != nil ? path : fallbackPath)
            sheetFindings.append(unsupportedFindings(in: sheetXML))
        }

        guard !sheets.isEmpty else { throw ReadError(message: "The workbook contains no sheets.") }
        // A file claiming every sheet is hidden is malformed — Excel requires
        // one visible — and honouring it would leave the tab strip empty.
        if sheets.allSatisfy(\.isHidden) {
            sheets[0].isHidden = false
            sheets[0].isVeryHidden = false
        }
        var workbook = Workbook(sheets: sheets, definedNames: parseDefinedNames(workbookXML, sheets: sheets))
        workbook.themeAccentColors = theme.accentColors
        workbook.codeName = workbookXML.firstChild(named: "workbookPr")?.attribute("codeName")
        workbook.cellStyles = namedStyles
        workbook.settings = workbookSettings(workbookXML, sheets: sheets)
        workbook.canvases = CanvasPart.canvases(
            entries: entries,
            workbookRelationships: PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"]),
            sheets: workbook.sheets)
        adoptArrayFormulas(in: &workbook)

        // Drawings are read into the model — charts as charts, everything
        // else as anchors kept verbatim — and written afresh on save.
        let context = ChartReader.Context(workbook: workbook, theme: theme)
        var drawingPaths: Set<String> = []
        var consumedParts: Set<String> = []
        var drawingLost = false
        for index in workbook.sheets.indices {
            guard let id = drawingIDs[index] else { continue }
            let sheetPath = sheetPaths[index]
            let entry = PackagePreservation.relationships(
                in: entries[PackagePreservation.relationshipsPath(for: sheetPath)]
            ).first { $0.id == id }
            guard let entry, let path = PackagePreservation.packagePath(
                of: entry, relativeTo: PackagePreservation.directory(of: sheetPath)
            ) else {
                drawingLost = true
                continue
            }
            drawingPaths.insert(path)
            let result = DrawingReader.read(
                drawingPath: path, entries: entries, sheet: workbook.sheets[index], context: context
            )
            workbook.sheets[index].charts = result.charts
            workbook.sheets[index].preservedDrawingAnchors = result.anchors
            // The grid has to reach the far corner of everything drawn on it.
            let corners = result.charts.map(\.placement.to) + result.anchors.compactMap(\.placement?.to)
            if !workbook.sheets[index].isChartSheet, !corners.isEmpty {
                let sheet = workbook.sheets[index]
                workbook.sheets[index].rowCount = min(
                    Worksheet.maximumRowCount, max(sheet.rowCount, (corners.map(\.row).max() ?? 0) + 2)
                )
                workbook.sheets[index].columnCount = min(
                    Worksheet.maximumColumnCount, max(sheet.columnCount, (corners.map(\.column).max() ?? 0) + 2)
                )
            }
            consumedParts.formUnion(result.consumedParts)
            drawingLost = drawingLost || result.lostSomething
        }
        // Every name the drawing could reach, by relationship; a target that
        // does not survive planning is something the drawing lost.
        let drawingTargets = drawingPaths.flatMap { path in
            PackagePreservation.relationships(in: entries[PackagePreservation.relationshipsPath(for: path)])
                .compactMap { PackagePreservation.packagePath(of: $0, relativeTo: PackagePreservation.directory(of: path)) }
        }
        let anchorTargets = workbook.sheets.flatMap(\.preservedDrawingAnchors).flatMap(\.relationships)
            .filter(\.isPackagePart).map(\.target)

        // Comments are read into the model and written afresh, so their parts
        // and the relationships naming them are taken over too.
        let persons = CommentParts.persons(
            entries: entries, workbookRelationships: PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"]))
        var commentParts: Set<String> = persons.path.map { [$0] } ?? []
        var commentRelationshipIDs: [Worksheet.ID: Set<String>] = [:]
        var shapeTargets: [String] = []
        for index in workbook.sheets.indices where !workbook.sheets[index].isChartSheet {
            let found = CommentParts.read(sheetPath: sheetPaths[index], legacyDrawingID: legacyDrawingIDs[index],
                                          entries: entries, persons: persons.names)
            workbook.sheets[index].comments = found.comments
            workbook.sheets[index].preservedVMLShapes = found.preservedShapes
            workbook.sheets[index].preservedVMLRelationships = found.preservedShapeRelationships
            let controls = FormControlParts.read(
                shapes: found.controlShapes, sheetIndex: index, sheetPath: sheetPaths[index],
                workbook: workbook, entries: entries)
            workbook.sheets[index].formControls = controls.controls
            if !controls.unplaced.isEmpty {
                workbook.sheets[index].preservedVMLShapes = (found.preservedShapes ?? "") + controls.unplaced.joined()
            }
            commentParts.formUnion(found.parts)
            commentRelationshipIDs[workbook.sheets[index].id] = found.relationshipIDs
                .union(hyperlinkRelationshipIDs[index])
            shapeTargets += found.shapeTargets
            if let legacy = legacyDrawingIDs[index], found.relationshipIDs.contains(legacy) {
                workbook.sheets[index].preservedElements.removeAll { $0.name == "legacyDrawing" }
            }
        }

        var report = UnsupportedFeatureReport()
        var preserved = PackagePreservation.plan(
            entries: entries, sheets: workbook.sheets, sheetPaths: sheetPaths,
            takenOver: drawingPaths.union(consumedParts).union(commentParts),
            extraRoots: anchorTargets + shapeTargets,
            droppedSheetRelationshipIDs: commentRelationshipIDs, report: &report
        )
        preserved.styleSheetElements = styleSheetElements
        keepExternalLinks(workbookXML: workbookXML, entries: entries, into: &preserved, report: &report)
        preserved.workbookExtensions = workbookExtensions(workbookXML: workbookXML, entries: entries, preserved: preserved)
        keepValueMetadata(entries: entries, into: &preserved, report: &report)

        // An anchor whose picture or chart part did not survive goes too.
        var keptAnchor = false
        for index in workbook.sheets.indices {
            let anchors = workbook.sheets[index].preservedDrawingAnchors
            let survivors = anchors.filter { anchor in
                anchor.relationships.allSatisfy { !$0.isPackagePart || preserved.parts[$0.target] != nil }
            }
            if survivors.count < anchors.count { drawingLost = true }
            keptAnchor = keptAnchor || !survivors.isEmpty
            workbook.sheets[index].preservedDrawingAnchors = survivors
        }
        if drawingTargets.contains(where: { preserved.parts[$0] == nil && !consumedParts.contains($0) }) {
            drawingLost = true
        }
        if drawingLost {
            report.record(.chartsAndImages, isPreserved: false)
        } else if keptAnchor {
            report.record(.chartsAndImages, isPreserved: true)
        }
        for index in workbook.sheets.indices {
            // A sheet child naming a relationship id is only re-emittable while
            // the part that resolves those ids comes with it.
            if preserved.sheetRelationshipParts[workbook.sheets[index].id] == nil {
                workbook.sheets[index].preservedElements = workbook.sheets[index].preservedElements
                    .compactMap(\.withoutSheetRelationships)
            }
            if workbook.sheets[index].hasCellsBeyondLimits {
                report.record(.cellsBeyondSheetLimits, isPreserved: false)
            }
            let kept = Set(workbook.sheets[index].preservedElements.map(\.name))
            // A filter read into the model is shown and applied, not merely kept.
            for finding in sheetFindings[index]
            where finding.feature != .autoFilter || workbook.sheets[index].autoFilter == nil {
                report.record(finding.feature, isPreserved: kept.contains(finding.elementName))
            }
        }
        workbook.preservedPackage = preserved
        workbook.unsupportedFeatures = report
        workbook.documentProperties = DocumentPropertiesParts.read(from: preserved)
        readTables(workbook: &workbook, preserved: preserved, sheetPaths: sheetPaths, styles: differentialStyles)
        for table in workbook.tables {
            guard let info = table.style, let name = info.name,
                  let definition = customStyles[name.lowercased()] ?? TableStyleDefinition.builtIn(named: name, theme: theme),
                  let index = workbook.sheets.firstIndex(where: { $0.id == table.sheetID }) else { continue }
            workbook.sheets[index].tableFormats.append(TableFormat(
                range: table.range, headerRowCount: table.headerRowCount, totalsRowCount: table.totalsRowCount,
                info: info, definition: definition, defaultTextColorHex: styles.first?.textColorHex))
        }
        PivotParts.read(into: &workbook, workbookXML: workbookXML,
                        workbookRelationships: entries["xl/_rels/workbook.xml.rels"], sheetPaths: sheetPaths)
        workbook.recalculate()
        return workbook
    }

    /// Keeps the rich values cells point at, pictures in cells among them,
    /// only while both the metadata naming them and every part holding them
    /// survive: a `vm` into a table that is gone is a damaged file.
    private static func keepValueMetadata(
        entries: [String: Data], into preserved: inout PreservedPackage, report: inout UnsupportedFeatureReport
    ) {
        let richParts = entries.keys.filter { $0.hasPrefix("xl/richData/") && !PackagePreservation.isRelationshipsPart($0) }
        let metadata = valueMetadata(entries[FormulaPlan.metadataPath])
        if let metadata, richParts.allSatisfy({ preserved.parts[$0] != nil }) {
            preserved.valueMetadata = metadata
            return
        }
        guard !richParts.isEmpty || metadata != nil else { return }
        for path in preserved.parts.keys where path.hasPrefix("xl/richData/") {
            preserved.parts[path] = nil
            preserved.contentTypeOverrides["/" + path] = nil
        }
        preserved.workbookRelationships.removeAll { $0.target.hasPrefix("richData/") }
        report.record(.cellPictures, isPreserved: false)
    }

    private static func valueMetadata(_ data: Data?) -> ValueMetadata? {
        guard let data, let root = try? XMLLite.parse(data),
              let blocks = root.firstChild(named: "valueMetadata"),
              let blocksXML = XMLLite.serialize(blocks) else { return nil }
        let typeElements = root.firstChild(named: "metadataTypes")?.children(named: "metadataType") ?? []
        let types = typeElements.compactMap { XMLLite.serialize($0) }
        let futures = root.children(named: "futureMetadata").filter { $0.attribute("name") != "XLDAPR" }
        let futureXML = futures.compactMap { XMLLite.serialize($0) }
        guard types.count == typeElements.count, futureXML.count == futures.count else { return nil }
        var values = ValueMetadata(
            types: types, typeNames: typeElements.map { $0.attribute("name") ?? "" }, futureMetadata: futureXML,
            blocks: blocksXML, blockCount: blocks.children(named: "bk").count)
        if let strings = root.firstChild(named: "metadataStrings") {
            guard let xml = XMLLite.serialize(strings) else { return nil }
            values.metadataStrings = xml
        }
        if let mdx = root.firstChild(named: "mdxMetadata") {
            guard let xml = XMLLite.serialize(mdx) else { return nil }
            values.mdxMetadata = xml
        }
        return values
    }

    /// The workbook's `<extLst>` entries that are not written from the model,
    /// each kept only while every part it names is.
    private static func workbookExtensions(
        workbookXML: XMLElement, entries: [String: Data], preserved: PreservedPackage
    ) -> [WorkbookExtension] {
        var targets: [String: String] = [:]
        for entry in PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"]) {
            guard let id = entry.id, let path = PackagePreservation.packagePath(of: entry, relativeTo: "xl") else { continue }
            targets[id] = path
        }
        let written: Set<String> = [SlicerCache.pivotExtensionURI, SlicerCache.tableExtensionURI]
        return workbookXML.firstChild(named: "extLst")?.children(named: "ext").compactMap { ext in
            guard let uri = ext.attribute("uri"), !written.contains(uri) else { return nil }
            var named: [String: String] = [:]
            var complete = true
            func collect(_ element: XMLElement) {
                for (key, value) in element.qualifiedAttributes where key.contains(":") && !key.hasPrefix("xmlns") {
                    let prefix = String(key.prefix { $0 != ":" })
                    guard element.sourceNamespaceBinding(forPrefix: prefix) == WorkbookExtension.relationshipsNamespace
                    else { continue }
                    if let path = targets[value], preserved.parts[path] != nil {
                        named[value] = path
                    } else {
                        complete = false
                    }
                }
                element.children.forEach(collect)
            }
            collect(ext)
            guard complete, let xml = XMLLite.serialize(ext) else { return nil }
            return WorkbookExtension(uri: uri, xml: xml, targets: named)
        } ?? []
    }

    // Formulas number links by position, so stop at the first missing slot.
    private static func keepExternalLinks(
        workbookXML: XMLElement, entries: [String: Data], into preserved: inout PreservedPackage,
        report: inout UnsupportedFeatureReport
    ) {
        let relationships = PackagePreservation.relationships(in: entries["xl/_rels/workbook.xml.rels"])
        let references = workbookXML.firstChild(named: "externalReferences")?.children(named: "externalReference") ?? []
        let prefix = "xl/externalLinks/"
        guard !references.isEmpty || entries.keys.contains(where: { $0.hasPrefix(prefix) }) else { return }
        var kept: Set<String> = []
        for reference in references {
            guard let id = reference.attribute("id"),
                  let link = relationships.first(where: { $0.id == id && $0.type.hasSuffix("/externalLink") }),
                  let path = PackagePreservation.packagePath(of: link, relativeTo: "xl"),
                  path.hasPrefix(prefix), preserved.parts[path] != nil else { break }
            preserved.externalLinkPaths.append(path)
            kept.insert(path)
            kept.insert(PackagePreservation.relationshipsPath(for: path))
        }
        if !references.isEmpty && preserved.externalLinkPaths.count == references.count {
            report.record(.externalLinks, isPreserved: true)
            return
        }
        for path in preserved.parts.keys where path.hasPrefix(prefix) && !kept.contains(path) {
            preserved.parts[path] = nil
            preserved.contentTypeOverrides["/" + path] = nil
        }
        preserved.workbookRelationships.removeAll {
            let path = PackagePreservation.absolutePath($0.target, relativeTo: "xl")
            return path.hasPrefix(prefix) && !kept.contains(path)
        }
        report.record(.externalLinks, isPreserved: false)
    }

    /// The unmodelled children of one worksheet that are worth telling the user
    /// about. `<pageMargins>` is left out deliberately: near every generator
    /// writes one, and naming it would make the notice appear for files that
    /// have nothing a user would recognise as a lost feature.
    private static func unsupportedFindings(
        in root: XMLElement
    ) -> [(feature: UnsupportedFeature, elementName: String)] {
        var findings: [(feature: UnsupportedFeature, elementName: String)] = []
        for child in root.children {
            let feature: UnsupportedFeature?
            switch child.name {
            case "conditionalFormatting": feature = .conditionalFormatting
            case "autoFilter": feature = .autoFilter
            case "tableParts": feature = .tables
            case "rowBreaks", "colBreaks", "legacyDrawingHF":
                // The page setup itself, its print options and the header
                // and footer text are editable; breaks and pictures in a
                // header are only kept.
                feature = .printSetup
            case "protectedRanges": feature = .sheetProtection
            case "scenarios", "dataConsolidate", "cellWatches": feature = .whatIfAnalysis
            case "customSheetViews": feature = .customViews
            case "oleObjects": feature = .embeddedObjects
            case "sheetViews":
                // Without a pane split this is only where the cursor was left,
                // which nobody would call a feature.
                // A frozen pane is modelled now; a plain split still is not.
                let isSplit = child.children(named: "sheetView").contains { view in
                    guard let pane = view.firstChild(named: "pane") else { return false }
                    return !["frozen", "frozenSplit"].contains(pane.attribute("state") ?? "")
                }
                feature = isSplit ? .frozenPanes : nil
            case "extLst":
                // Excel 2010's additions, each in an `ext` of its own. The ones
                // a person would recognise are named; the rest come along
                // silently, as the other unremarkable sheet settings do.
                let contents = Set(child.children(named: "ext").filter { !namesRelationship($0) }
                    .flatMap { $0.children.map(\.name) })
                if contents.contains("conditionalFormattings") { findings.append((.conditionalFormatting, child.name)) }
                feature = nil
            default:
                feature = nil
            }
            if let feature { findings.append((feature, child.name)) }
        }
        return findings
    }

    /// Excel's own entries share the `<definedNames>` list. Print areas and
    /// print titles stand on their own and describe intent we would otherwise
    /// destroy, so they survive a round trip untouched. The rest — chiefly
    /// `_xlnm._FilterDatabase` — describe parts we do not write, and handing
    /// one back would point Excel at an autofilter that is no longer in the
    /// file, which it reports as damage.
    private static let preservedBuiltInNames: Set<String> = ["_xlnm.print_area", "_xlnm.print_titles"]

    private static func parseDefinedNames(_ root: XMLElement, sheets: [Worksheet]) -> [DefinedName] {
        var result: [DefinedName] = []
        for element in root.firstChild(named: "definedNames")?.children(named: "definedName") ?? [] {
            guard let name = element.attribute("name")?.trimmed, !name.isEmpty else { continue }
            let formula = element.text.trimmed
            guard !formula.isEmpty else { continue }

            let lowered = name.lowercased()
            if lowered.hasPrefix(DefinedName.builtInPrefix), !preservedBuiltInNames.contains(lowered) { continue }

            var scope: Worksheet.ID?
            if let position = element.attribute("localSheetId").flatMap(Int.init) {
                // A scope pointing at a sheet we could not read is not a
                // workbook-scoped name: keeping it would let it shadow one.
                guard sheets.indices.contains(position) else { continue }
                scope = sheets[position].id
            }
            result.append(DefinedName(name: name, formula: FormulaDialect.fromFile(formula), scope: scope,
                                      isHidden: isTrue(element.attribute("hidden"))))
        }
        return result
    }

    // MARK: - Package plumbing

    private static func parseRelationships(_ data: Data?) -> [String: String] {
        guard let data, let root = try? XMLLite.parse(data) else { return [:] }
        var result: [String: String] = [:]
        for relationship in root.children(named: "Relationship") {
            guard let id = relationship.attribute("Id"), let target = relationship.attribute("Target") else { continue }
            result[id] = target
        }
        return result
    }

    /// Relationship targets are relative to `xl/` unless already absolute.
    private static func resolvePath(_ target: String?) -> String? {
        guard var target else { return nil }
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        while target.hasPrefix("../") { target.removeFirst(3) }
        return target.hasPrefix("xl/") ? target : "xl/" + target
    }

    /// Reads the workbook's colour scheme. The theme part is optional, and
    /// generators that omit it still mean the standard Office colours, so a
    /// missing or unreadable part falls back rather than losing every colour.
    private static func parseTheme(_ entries: [String: Data]) -> ThemeColorScheme {
        let payload = entries["xl/theme/theme1.xml"]
            ?? entries.first { $0.key.hasPrefix("xl/theme/") && $0.key.hasSuffix(".xml") }?.value
        guard let payload, let root = try? XMLLite.parse(payload) else { return .office }
        return ThemeColorScheme(themeXML: root)
    }

    // MARK: - Styles

    /// The formats Excel means by the ids a file leaves undefined. 37–40 pad
    /// a positive number by the `)` a negative one ends in, and 41 and 43 are
    /// the accounting formats without a currency symbol.
    static let builtInNumberFormats: [Int: String] = [
        0: "General", 1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00",
        9: "0%", 10: "0.00%", 11: "0.00E+00", 12: "# ?/?", 13: "# ??/??",
        14: "mm-dd-yy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy",
        18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss",
        22: "m/d/yy h:mm",
        27: "yyyy/m/d", 28: "yyyy年m月d日", 29: "yyyy年m月d日", 30: "m/d/yy",
        31: "yyyy年m月d日", 32: "h時mm分", 33: "h時mm分ss秒", 34: "yyyy年m月", 35: "m月d日", 36: "yyyy/m/d",
        50: "yyyy/m/d", 51: "yyyy年m月d日", 52: "yyyy年m月", 53: "m月d日", 54: "m/d/yy",
        55: "yyyy年m月", 56: "m月d日", 57: "yyyy年m月", 58: "m月d日",
        37: "#,##0_);(#,##0)", 38: "#,##0_);[Red](#,##0)",
        39: "#,##0.00_);(#,##0.00)", 40: "#,##0.00_);[Red](#,##0.00)",
        41: #"_(* #,##0_);_(* \(#,##0\);_(* "-"_);_(@_)"#,
        43: #"_(* #,##0.00_);_(* \(#,##0.00\);_(* "-"??_);_(@_)"#,
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mmss.0", 48: "##0.0E+0", 49: "@",
    ]

    private static func parseStyles(
        _ data: Data?, theme: ThemeColorScheme
    ) -> (formats: [CellStyle], named: [NamedCellStyle]) {
        guard let data, let root = try? XMLLite.parse(data) else { return ([CellStyle.default], []) }
        let palette = ThemeColorPalette.indexedColors(styleSheet: root)

        var numberFormats = builtInNumberFormats
        for entry in root.firstChild(named: "numFmts")?.children(named: "numFmt") ?? [] {
            guard let id = entry.attribute("numFmtId").flatMap(Int.init),
                  let code = entry.attribute("formatCode") else { continue }
            numberFormats[id] = code
        }

        struct FontSpec {
            var bold = false, italic = false, underline = false, strike = false
            var size: Double = 12
            var name = "Helvetica Neue"
            var colorHex: String?
        }

        let fonts: [FontSpec] = (root.firstChild(named: "fonts")?.children(named: "font") ?? []).map { element in
            var spec = FontSpec()
            func enabled(_ key: String) -> Bool {
                guard let child = element.firstChild(named: key) else { return false }
                return !["0", "false", "off", "none"].contains(child.attribute("val")?.lowercased() ?? "1")
            }
            spec.bold = enabled("b")
            spec.italic = enabled("i")
            spec.underline = enabled("u")
            spec.strike = enabled("strike")
            if let size = element.firstChild(named: "sz")?.attribute("val").flatMap(Double.init) {
                spec.size = size
            }
            if let name = element.firstChild(named: "name")?.attribute("val") { spec.name = name }
            spec.colorHex = ThemeColorPalette.resolvedARGB(
                from: element.firstChild(named: "color"), theme: theme, indexed: palette
            )
            return spec
        }

        struct FillSpec {
            var colorHex: String?
            var pattern: FillPattern?
            var gradient: FillGradient?
        }

        func color(_ element: XMLElement?) -> String? {
            ThemeColorPalette.resolvedARGB(from: element, theme: theme, indexed: palette)
        }

        let fills: [FillSpec] = (root.firstChild(named: "fills")?.children(named: "fill") ?? []).map { element in
            if let gradient = element.firstChild(named: "gradientFill") {
                let stops = gradient.children(named: "stop").map { stop in
                    GradientStop(
                        position: stop.attribute("position").flatMap(Double.init) ?? 0,
                        colorHex: color(stop.firstChild(named: "color"))
                    )
                }
                guard !stops.isEmpty else { return FillSpec() }
                func fraction(_ name: String) -> Double { gradient.attribute(name).flatMap(Double.init) ?? 0 }
                let kind: FillGradient.Kind = gradient.attribute("type") == "path"
                    ? .path(left: fraction("left"), right: fraction("right"), top: fraction("top"), bottom: fraction("bottom"))
                    : .linear(degree: fraction("degree"))
                let model = FillGradient(kind: kind, stops: stops)
                return FillSpec(colorHex: model.stops[0].colorHex, gradient: model)
            }
            guard let pattern = element.firstChild(named: "patternFill") else { return FillSpec() }
            let type = pattern.attribute("patternType")
            let foreground = color(pattern.firstChild(named: "fgColor"))
            switch type {
            case "none":
                return FillSpec()
            case nil, "solid":
                return FillSpec(colorHex: foreground)
            default:
                // The pattern is drawn in fgColor over bgColor. A token we
                // don't know still means a pattern, so it degrades to 50%.
                return FillSpec(
                    colorHex: color(pattern.firstChild(named: "bgColor")),
                    pattern: FillPattern(type: type.flatMap(FillPatternType.init) ?? .mediumGray, colorHex: foreground)
                )
            }
        }

        struct BorderSpec {
            var sides: [BorderEdge: BorderSide] = [:]
            var diagonal: DiagonalBorder?
        }

        let borders: [BorderSpec] = (root.firstChild(named: "borders")?.children(named: "border") ?? [])
            .map { element in
                var spec = BorderSpec()
                for edge in BorderEdge.allCases {
                    guard let side = element.firstChild(named: edge.ooxmlTag),
                          let style = side.attribute("style"), style != "none" else { continue }
                    // An unrecognised token still means "there is a rule here",
                    // so an exotic style degrades to thin rather than vanishing.
                    spec.sides[edge] = BorderSide(
                        lineStyle: BorderLineStyle(rawValue: style) ?? .thin,
                        colorHex: ThemeColorPalette.resolvedARGB(
                            from: side.firstChild(named: "color"), theme: theme, indexed: palette
                        )
                    )
                }

                // The directions live on <border>, the style on <diagonal>; a
                // file may carry one without the other and means nothing by it.
                let goesUp = isTrue(element.attribute("diagonalUp"))
                let goesDown = isTrue(element.attribute("diagonalDown"))
                if let diagonal = element.firstChild(named: "diagonal"),
                   let style = diagonal.attribute("style"), style != "none", goesUp || goesDown {
                    spec.diagonal = DiagonalBorder(
                        lineStyle: BorderLineStyle(rawValue: style) ?? .thin,
                        colorHex: ThemeColorPalette.resolvedARGB(
                            from: diagonal.firstChild(named: "color"), theme: theme, indexed: palette
                        ),
                        goesUp: goesUp,
                        goesDown: goesDown
                    )
                }
                return spec
            }

        func format(of element: XMLElement) -> CellStyle {
            var style = CellStyle()
            if let fontIndex = element.attribute("fontId").flatMap(Int.init), fonts.indices.contains(fontIndex) {
                let font = fonts[fontIndex]
                style.isBold = font.bold
                style.isItalic = font.italic
                style.isUnderlined = font.underline
                style.isStruckThrough = font.strike
                style.fontSize = font.size
                style.fontName = font.name
                style.textColorHex = font.colorHex
            }
            if let fillIndex = element.attribute("fillId").flatMap(Int.init), fills.indices.contains(fillIndex) {
                style.fillColorHex = fills[fillIndex].colorHex
                style.fillPattern = fills[fillIndex].pattern
                style.fillGradient = fills[fillIndex].gradient
            }
            if let borderIndex = element.attribute("borderId").flatMap(Int.init),
               borders.indices.contains(borderIndex) {
                style.borderSides = borders[borderIndex].sides
                style.diagonalBorder = borders[borderIndex].diagonal
            }
            if let formatID = element.attribute("numFmtId").flatMap(Int.init) {
                style.numberFormat = numberFormats[formatID] ?? "General"
            }
            if let alignment = element.firstChild(named: "alignment") {
                // A spread is set after the alignment it falls back to, which clears it.
                switch alignment.attribute("horizontal") {
                case "left": style.horizontalAlignment = .leading
                case "center": style.horizontalAlignment = .center
                case "right": style.horizontalAlignment = .trailing
                case "justify":
                    style.horizontalAlignment = .leading
                    style.horizontalSpread = .justify
                case "distributed":
                    style.horizontalAlignment = .center
                    style.horizontalSpread = .distributed
                case "centerContinuous":
                    style.horizontalAlignment = .center
                    style.horizontalSpread = .centerAcrossSelection
                default: style.horizontalAlignment = .automatic
                }
                switch alignment.attribute("vertical") {
                case "top": style.verticalAlignment = .top
                case "center": style.verticalAlignment = .middle
                case "justify":
                    style.verticalAlignment = .top
                    style.verticalSpread = .justify
                case "distributed":
                    style.verticalAlignment = .middle
                    style.verticalSpread = .distributed
                // OOXML's default for a missing or unrecognised `vertical` is bottom.
                default: style.verticalAlignment = .bottom
                }
                style.shrinksToFit = isTrue(alignment.attribute("shrinkToFit"))
                style.wrapsText = isTrue(alignment.attribute("wrapText"))
                style.indent = alignment.attribute("indent").flatMap(Int.init).map { max(0, $0) } ?? 0
                if let rotation = alignment.attribute("textRotation").flatMap(Int.init),
                   rotation == CellStyle.stackedTextRotation || (0...180).contains(rotation) {
                    style.textRotation = rotation
                }
                if let order = alignment.attribute("readingOrder").flatMap(Int.init).flatMap(ReadingOrder.init) {
                    style.readingOrder = order
                }
            }
            if let protection = element.firstChild(named: "protection") {
                // Both have a default that differs from absence's: locked
                // unless turned off, hidden only when turned on.
                if let locked = protection.attribute("locked") { style.isLocked = isTrue(locked) }
                style.isFormulaHidden = isTrue(protection.attribute("hidden"))
            }
            style.hasQuotePrefix = isTrue(element.attribute("quotePrefix"))
            return style
        }

        let styleFormats = root.firstChild(named: "cellStyleXfs")?.children(named: "xf") ?? []
        var named: [NamedCellStyle] = []
        var namesByFormat: [Int: String] = [:]
        for element in root.firstChild(named: "cellStyles")?.children(named: "cellStyle") ?? [] {
            guard let name = element.attribute("name"), !named.contains(where: { $0.name == name }),
                  let formatIndex = element.attribute("xfId").flatMap(Int.init),
                  styleFormats.indices.contains(formatIndex) else { continue }
            let source = styleFormats[formatIndex]
            var style = NamedCellStyle(
                name: name, builtinID: element.attribute("builtinId").flatMap(Int.init), format: format(of: source))
            style.outlineLevel = element.attribute("iLevel").flatMap(Int.init)
            style.isHidden = isTrue(element.attribute("hidden"))
            style.isCustomizedBuiltin = isTrue(element.attribute("customBuiltin"))
            style.appliedParts = source.attributes.filter { $0.key.hasPrefix("apply") }
            named.append(style)
            if namesByFormat[formatIndex] == nil { namesByFormat[formatIndex] = name }
        }
        // The writer puts Normal first; a file without one keeps its styles
        // only when the first of them can stand in as the default.
        if let normal = named.firstIndex(where: \.isNormal), normal != 0 {
            named.insert(named.remove(at: normal), at: 0)
        }
        let baseName = named.first.flatMap { $0.isNormal ? $0.name : nil }
        if baseName == nil { named = [] }

        let formats = root.firstChild(named: "cellXfs")?.children(named: "xf") ?? []
        guard !formats.isEmpty else { return ([CellStyle.default], named) }
        return (formats.map { element in
            var style = format(of: element)
            if let name = element.attribute("xfId").flatMap(Int.init).flatMap({ namesByFormat[$0] }),
               name != baseName, named.contains(where: { $0.name == name }) {
                style.styleName = name
            }
            return style
        }, named)
    }

    /// Reads an `xsd:boolean` attribute, which may be written as `1` or `true`.
    private static func isTrue(_ value: String?) -> Bool {
        value == "1" || value == "true"
    }

    // MARK: - Sheet content

    private static func parseSheet(
        _ root: XMLElement, name: String, sharedStrings: RichTextParts.StringTable, styles: [CellStyle],
        usesMacEpoch: Bool, hasDifferentialFormats: Bool, differentialStyles: [ConditionalStyle],
        theme: ThemeColorScheme
    ) -> Worksheet {
        var sheet = Worksheet(name: name)
        var maximumRow = 0
        var maximumColumn = 0
        var sharedFormulas: [String: SharedFormula] = [:]

        // Column widths and visibility.
        for column in root.firstChild(named: "cols")?.children(named: "col") ?? [] {
            guard let first = column.attribute("min").flatMap(Int.init),
                  let last = column.attribute("max").flatMap(Int.init), first <= last else { continue }
            // Excel's grid is wider than ours, so a run can start past the
            // last column we hold; there is nothing of it to keep.
            let upper = min(last, Worksheet.maximumColumnCount)
            guard first <= upper else { continue }
            let hidden = isTrue(column.attribute("hidden"))
            // OOXML column width counts characters; convert to points.
            let width = column.attribute("width").flatMap(Double.init)
                .map { Worksheet.columnWidthPoints(characters: $0) }
            // The format of every cell in the column without one of its own.
            let style = column.attribute("style").flatMap(Int.init)
                .flatMap { styles.indices.contains($0) ? styles[$0] : nil }
                .flatMap { $0.isDefault ? nil : $0 }
            let outlineLevel = column.attribute("outlineLevel").flatMap(Int.init) ?? 0
            let collapsed = isTrue(column.attribute("collapsed"))
            for index in first...upper {
                let zeroBased = index - 1
                if hidden { sheet.hiddenColumns.insert(zeroBased) }
                if outlineLevel > 0 { sheet.columnOutline.setLevel(outlineLevel, of: zeroBased) }
                if collapsed { sheet.columnOutline.collapsed.insert(zeroBased) }
                if let style { sheet.columnStyles[zeroBased] = style }
                if let width, width > 0, isTrue(column.attribute("customWidth")) {
                    sheet.columnWidths[zeroBased] = width
                }
            }
        }

        for rowElement in root.firstChild(named: "sheetData")?.children(named: "row") ?? [] {
            guard let rowNumber = rowElement.attribute("r").flatMap(Int.init), rowNumber >= 1 else { continue }
            let rowIndex = rowNumber - 1
            maximumRow = max(maximumRow, rowNumber)

            if isTrue(rowElement.attribute("hidden")) { sheet.hiddenRows.insert(rowIndex) }
            if let level = rowElement.attribute("outlineLevel").flatMap(Int.init), level > 0 {
                sheet.rowOutline.setLevel(level, of: rowIndex)
            }
            if isTrue(rowElement.attribute("collapsed")) { sheet.rowOutline.collapsed.insert(rowIndex) }
            // `s` counts only with `customFormat`. A row's format wins over its
            // columns', so even the default one is kept when a column has its own.
            if isTrue(rowElement.attribute("customFormat")),
               let styleIndex = rowElement.attribute("s").flatMap(Int.init), styles.indices.contains(styleIndex),
               !styles[styleIndex].isDefault || !sheet.columnStyles.isEmpty {
                sheet.rowStyles[rowIndex] = styles[styleIndex]
            }
            // `ht` is already in points, the same unit as our geometry, and the
            // resize floor is an interaction limit that must not rewrite a file.
            if let height = rowElement.attribute("ht").flatMap(Double.init), height > 0 {
                if isTrue(rowElement.attribute("customHeight")) {
                    sheet.rowHeights[rowIndex] = height
                } else if height > Worksheet.defaultRowHeight {
                    // Excel fitted the row to large or wrapped text. Anything
                    // shorter than our own default is just Excel's smaller one.
                    sheet.rowHeights[rowIndex] = height
                    sheet.fittedRows.insert(rowIndex)
                }
            }

            for cellElement in rowElement.children(named: "c") {
                guard let reference = cellElement.attribute("r"),
                      let address = CellAddress(a1: reference) else { continue }
                maximumColumn = max(maximumColumn, address.column + 1)

                var cell = Cell()
                if let styleIndex = cellElement.attribute("s").flatMap(Int.init),
                   styles.indices.contains(styleIndex) {
                    cell.style = styles[styleIndex]
                }
                if let element = cellElement.firstChild(named: "f"), element.attribute("t") == "dataTable" {
                    sheet.dataTables[address] = element.attributes.filter { $0.key != "t" }
                } else if let element = cellElement.firstChild(named: "f") {
                    cell.formula = formula(from: element, at: address, shared: &sharedFormulas)
                        .map(FormulaDialect.fromFile)
                    // An array formula names the block it fills. Excel marks the
                    // dynamic ones, which spill, with cell metadata; the rest are
                    // the fixed blocks of Ctrl+Shift+Enter.
                    if element.attribute("t") == "array", let ref = element.attribute("ref"),
                       let block = CellRange(a1Range: ref)?.normalized {
                        if cellElement.attribute("cm") != nil {
                            sheet.spills[address] = block
                        } else {
                            cell.arrayExtent = ArrayExtent(rows: block.rowRange.count, columns: block.columnRange.count)
                        }
                    }
                }
                let decoded = decodeValue(cellElement, sharedStrings: sharedStrings)
                cell.value = decoded.value
                cell.richText = decoded.richText
                if cell.formula == nil { cell.valueMetadata = cellElement.attribute("vm").flatMap(Int.init) }
                if let phonetic = decoded.phonetic, case .text(let text) = cell.value {
                    sheet.phonetics[address] = PhoneticReading(text: text, xml: phonetic)
                }
                if usesMacEpoch, case .number(let serial) = cell.value,
                   CellFormatter.isDateFormat(cell.style.numberFormat) {
                    cell.value = .number(serial + macEpochOffset)
                }
                // A cell's own record, even with no `s`, wins over its row's
                // and column's format, so it is kept wherever one applies.
                if !cell.isBlank || cell.style != sheet.inheritedStyle(at: address) { sheet.cells[address] = cell }
            }
        }

        // A merged region can reach past the last populated cell, and the grid
        // has to be big enough to hold it, so these are read before the extents
        // are fixed.
        var merges: [CellRange] = []
        for element in root.firstChild(named: "mergeCells")?.children(named: "mergeCell") ?? [] {
            guard let reference = element.attribute("ref"),
                  let range = CellRange(a1Range: reference)?.normalized,
                  !range.isSingleCell else { continue }
            maximumRow = max(maximumRow, range.end.row + 1)
            maximumColumn = max(maximumColumn, range.end.column + 1)
            merges.append(range)
        }

        sheet.rowCount = max(Worksheet.defaultRowCount, min(maximumRow, Worksheet.maximumRowCount))
        sheet.columnCount = max(Worksheet.defaultColumnCount, min(maximumColumn, Worksheet.maximumColumnCount))
        sheet.hiddenRows = sheet.hiddenRows.filter { $0 < sheet.rowCount }
        sheet.rowStyles = sheet.rowStyles.filter { $0.key < sheet.rowCount }
        sheet.hiddenColumns = sheet.hiddenColumns.filter { $0 < sheet.columnCount }
        // Where each group's button goes, before or after it.
        if let outline = root.firstChild(named: "sheetPr")?.firstChild(named: "outlinePr") {
            sheet.rowOutline.summaryAfter = outline.attribute("summaryBelow").map(isTrue) ?? true
            sheet.columnOutline.summaryAfter = outline.attribute("summaryRight").map(isTrue) ?? true
        }
        sheet.rowOutline.levels = sheet.rowOutline.levels.filter { $0.key < sheet.rowCount }
        sheet.columnOutline.levels = sheet.columnOutline.levels.filter { $0.key < sheet.columnCount }
        // A collapsed mark may sit on the line just past the sheet's last.
        sheet.rowOutline.collapsed = sheet.rowOutline.collapsed.filter { $0 <= sheet.rowCount }
        sheet.columnOutline.collapsed = sheet.columnOutline.collapsed.filter { $0 <= sheet.columnCount }
        // `merge` rejects anything that would overlap what is already there, so
        // a file with contradictory regions loses the later ones rather than
        // becoming a sheet we cannot draw.
        for range in merges { sheet.merge(range) }
        // Read before the kept children are gathered, which takes the
        // validations' `x14` extension out of the tree.
        sheet.dataValidations = DataValidationParts.read(from: root)
        sheet.preservedElements = preservedChildren(
            of: root, hasDifferentialFormats: hasDifferentialFormats
        )
        sheet.conditionalRules = conditionalRules(in: root, styles: differentialStyles, theme: theme)
        readFrozenPanes(into: &sheet)
        sheet.readAutoFilter(styles: differentialStyles)
        readViewOptions(into: &sheet)
        return sheet
    }

    /// Reads the view options off the sheet's first view. They stay in the
    /// view kept for writing, which has the model's written over them.
    private static func readViewOptions(into sheet: inout Worksheet) {
        guard let element = sheet.preservedElements.first(where: { $0.name == "sheetViews" }),
              let views = try? XMLLite.parse(Data(element.xml.utf8)),
              let view = views.firstChild(named: "sheetView") else { return }
        func flag(_ name: String, default value: Bool) -> Bool {
            guard let text = view.attribute(name) else { return value }
            return isTrue(text)
        }
        sheet.showsGridLines = flag("showGridLines", default: true)
        sheet.showsHeadings = flag("showRowColHeaders", default: true)
        sheet.showsZeros = flag("showZeros", default: true)
        sheet.showsFormulas = flag("showFormulas", default: false)
        sheet.isRightToLeft = flag("rightToLeft", default: false)
        // Zero, which some writers put down, stands for the default.
        if let scale = view.attribute("zoomScale").flatMap(Double.init), scale >= 1 {
            sheet.zoomScale = min(max(Int(scale.rounded()), 10), 400)
        }
    }

    private static func tableStyles(
        _ root: XMLElement?, formats: [ConditionalStyle], theme: ThemeColorScheme
    ) -> [String: TableStyleDefinition] {
        guard let root, let styles = root.firstChild(named: "tableStyles"),
              let dxfs = root.firstChild(named: "dxfs")?.children(named: "dxf") else { return [:] }
        let palette = ThemeColorPalette.indexedColors(styleSheet: root)
        var result: [String: TableStyleDefinition] = [:]
        for style in styles.children(named: "tableStyle") {
            guard let name = style.attribute("name"), style.attribute("table").map(isTrue) != false else { continue }
            var definition = TableStyleDefinition()
            for part in style.children(named: "tableStyleElement") {
                guard let id = part.attribute("dxfId").flatMap(Int.init), formats.indices.contains(id) else { continue }
                let border = dxfs[id].firstChild(named: "border")
                func side(_ tag: String) -> BorderSide? {
                    guard let element = border?.firstChild(named: tag),
                          let token = element.attribute("style"), token != "none" else { return nil }
                    return BorderSide(lineStyle: BorderLineStyle(rawValue: token) ?? .thin,
                        colorHex: ThemeColorPalette.resolvedARGB(
                            from: element.firstChild(named: "color"), theme: theme, indexed: palette))
                }
                var look = TableElementStyle()
                look.fillColorHex = formats[id].fillColorHex
                look.textColorHex = formats[id].textColorHex
                look.bold = formats[id].isBold
                look.isItalic = formats[id].isItalic
                look.isUnderlined = formats[id].isUnderlined
                look.isStruckThrough = formats[id].isStruckThrough
                look.leading = side("left")
                look.trailing = side("right")
                look.top = side("top")
                look.bottom = side("bottom")
                look.innerHorizontal = side("horizontal")
                look.innerVertical = side("vertical")
                let size = max(1, min(Worksheet.maximumRowCount, part.attribute("size").flatMap(Int.init) ?? 1))
                switch part.attribute("type") {
                case "wholeTable": definition.wholeTable = look
                case "headerRow": definition.headerRow = look
                case "totalRow": definition.totalRow = look
                case "firstHeaderCell": definition.firstHeaderCell = look
                case "lastHeaderCell": definition.lastHeaderCell = look
                case "firstTotalCell": definition.firstTotalCell = look
                case "lastTotalCell": definition.lastTotalCell = look
                case "firstColumn": definition.firstColumn = look
                case "lastColumn": definition.lastColumn = look
                case "firstRowStripe":
                    definition.firstRowStripe = look
                    definition.firstRowSize = size
                case "secondRowStripe":
                    definition.secondRowStripe = look
                    definition.secondRowSize = size
                case "firstColumnStripe":
                    definition.firstColumnStripe = look
                    definition.firstColumnSize = size
                case "secondColumnStripe":
                    definition.secondColumnStripe = look
                    definition.secondColumnSize = size
                default: continue
                }
            }
            result[name.lowercased()] = definition
        }
        return result
    }

    /// The `<dxfs>` table, in the order rules index into it.
    ///
    /// A differential fill keeps its colour in `bgColor`, the reverse of a
    /// cell fill's `fgColor`: with no pattern named, it is solid in that colour.
    private static func parseDifferentialStyles(_ root: XMLElement?, theme: ThemeColorScheme) -> [ConditionalStyle] {
        guard let root else { return [] }
        let palette = ThemeColorPalette.indexedColors(styleSheet: root)
        func color(_ element: XMLElement?) -> String? {
            ThemeColorPalette.resolvedARGB(from: element, theme: theme, indexed: palette)
        }
        func flag(_ name: String, in font: XMLElement?) -> Bool? {
            guard let element = font?.firstChild(named: name) else { return nil }
            guard let value = element.attribute("val") else { return true }
            return isTrue(value)
        }
        return (root.firstChild(named: "dxfs")?.children(named: "dxf") ?? []).map { element in
            var style = ConditionalStyle()
            if let pattern = element.firstChild(named: "fill")?.firstChild(named: "patternFill"),
               pattern.attribute("patternType") != "none" {
                style.fillColorHex = color(pattern.firstChild(named: "bgColor"))
                    ?? color(pattern.firstChild(named: "fgColor"))
            }
            let font = element.firstChild(named: "font")
            style.textColorHex = color(font?.firstChild(named: "color"))
            style.isBold = flag("b", in: font)
            style.isItalic = flag("i", in: font)
            style.isStruckThrough = flag("strike", in: font)
            if let underline = font?.firstChild(named: "u") {
                style.isUnderlined = underline.attribute("val") != "none"
            }
            return style
        }
    }

    /// Rule types whose `<formula>` is the whole test. Excel writes one out
    /// for each of these, the text and date rules included.
    private static let formulaRuleTypes: Set<String> = [
        "expression", "containsText", "notContainsText", "beginsWith", "endsWith",
        "containsBlanks", "notContainsBlanks", "containsErrors", "notContainsErrors", "timePeriod",
    ]

    /// The sheet's rules, highest priority first: those that test a cell,
    /// those that rank it within its range, and colour scales, data bars and
    /// icon sets. A rule of any other kind is left to the kept XML.
    private static func conditionalRules(
        in root: XMLElement, styles: [ConditionalStyle], theme: ThemeColorScheme
    ) -> [ConditionalRule] {
        func color(_ element: XMLElement?) -> String? { ThemeColorPalette.resolvedARGB(from: element, theme: theme) }
        func thresholds(_ element: XMLElement) -> [ConditionalThreshold] {
            element.children(named: "cfvo").compactMap { point in
                guard let kind = point.attribute("type").flatMap(ConditionalThreshold.Kind.init(rawValue:)) else { return nil }
                // Excel 2010 keeps the value in a child, where 2007 has an attribute.
                let value = point.attribute("val") ?? point.firstChild(named: "f")?.text
                return ConditionalThreshold(kind: kind, value: value, isInclusive: point.attribute("gte").map(isTrue) ?? true)
            }
        }
        // Excel 2010's side of each data bar, by the id its 2007 rule names.
        var extendedBars: [String: XMLElement] = [:]
        for ext in root.firstChild(named: "extLst")?.children(named: "ext") ?? [] {
            for format in ext.firstChild(named: "conditionalFormattings")?.children(named: "conditionalFormatting") ?? [] {
                for rule in format.children(named: "cfRule") {
                    if let id = rule.attribute("id"), let bar = rule.firstChild(named: "dataBar") { extendedBars[id] = bar }
                }
            }
        }

        var rules: [ConditionalRule] = []
        for element in root.children(named: "conditionalFormatting") {
            let ranges = ConditionalRule.ranges(sqref: element.attribute("sqref") ?? "")
            guard !ranges.isEmpty else { continue }
            for rule in element.children(named: "cfRule") {
                guard let type = rule.attribute("type"),
                      let priority = rule.attribute("priority").flatMap(Int.init) else { continue }
                let differential = rule.attribute("dxfId").flatMap(Int.init)
                    .flatMap { styles.indices.contains($0) ? styles[$0] : nil }
                let formulas = rule.children(named: "formula").map(\.text)
                var kind = ConditionalRule.Kind.test
                var comparison: ConditionalRule.Comparison?
                // Every kind but the three that draw for themselves is styled by a `<dxf>`.
                var needsStyle = true
                switch type {
                case "cellIs":
                    guard let parsed = rule.attribute("operator").flatMap(ConditionalRule.Comparison.init(rawValue:)),
                          formulas.count >= parsed.operandCount else { continue }
                    comparison = parsed
                case "top10":
                    kind = .rank(
                        count: rule.attribute("rank").flatMap(Int.init) ?? 10,
                        isPercent: isTrue(rule.attribute("percent")), isBottom: isTrue(rule.attribute("bottom"))
                    )
                case "aboveAverage":
                    kind = .average(
                        isAbove: rule.attribute("aboveAverage").map(isTrue) ?? true,
                        includesEqual: isTrue(rule.attribute("equalAverage")),
                        deviations: rule.attribute("stdDev").flatMap(Int.init) ?? 0
                    )
                case "duplicateValues": kind = .duplicates(isUnique: false)
                case "uniqueValues": kind = .duplicates(isUnique: true)
                case "colorScale":
                    guard let scale = rule.firstChild(named: "colorScale") else { continue }
                    let points = thresholds(scale)
                    let colors = scale.children(named: "color").compactMap(color)
                    guard points.count >= 2, points.count == colors.count else { continue }
                    kind = .colorScale(thresholds: points, colors: colors)
                    needsStyle = false
                case "dataBar":
                    guard let bar = rule.firstChild(named: "dataBar"), let barColor = color(bar.firstChild(named: "color"))
                    else { continue }
                    let points = thresholds(bar)
                    guard points.count == 2 else { continue }
                    var parsed = ConditionalDataBar(minimum: points[0], maximum: points[1], colorHex: barColor)
                    parsed.showsValue = bar.attribute("showValue").map(isTrue) ?? true
                    let id = rule.firstChild(named: "extLst")?.children(named: "ext")
                        .compactMap { $0.firstChild(named: "id")?.text }.first
                    // Excel 2010 and later draw from their own description of the bar.
                    let drawn = id.flatMap { extendedBars[$0] } ?? bar
                    if drawn !== bar {
                        let extended = thresholds(drawn)
                        if extended.count == 2 { (parsed.minimum, parsed.maximum) = (extended[0], extended[1]) }
                        parsed.hasAxis = drawn.attribute("axisPosition") != "none"
                        parsed.negativeColorHex = color(drawn.firstChild(named: "negativeFillColor")) ?? parsed.negativeColorHex
                    }
                    parsed.minimumLength = drawn.attribute("minLength").flatMap(Double.init) ?? 10
                    parsed.maximumLength = drawn.attribute("maxLength").flatMap(Double.init) ?? 90
                    kind = .dataBar(parsed)
                    needsStyle = false
                case "iconSet":
                    guard let set = rule.firstChild(named: "iconSet") else { continue }
                    let name = set.attribute("iconSet") ?? "3TrafficLights1"
                    let points = thresholds(set)
                    guard !points.isEmpty, points.count == ConditionalIcon.icons(ofSet: name).count else { continue }
                    kind = .iconSet(ConditionalIconSet(
                        name: name, thresholds: points, isReversed: isTrue(set.attribute("reverse")),
                        showsValue: set.attribute("showValue").map(isTrue) ?? true
                    ))
                    needsStyle = false
                default:
                    guard formulaRuleTypes.contains(type), !formulas.isEmpty else { continue }
                }
                guard !needsStyle || differential != nil else { continue }
                rules.append(ConditionalRule(
                    ranges: ranges, kind: kind, comparison: comparison, formulas: kind == .test ? formulas : [],
                    priority: priority, stopsIfTrue: isTrue(rule.attribute("stopIfTrue")),
                    style: needsStyle ? differential ?? ConditionalStyle() : ConditionalStyle()
                ))
            }
        }
        return rules.sorted { $0.priority < $1.priority }
    }

    /// Reads a frozen pane off the sheet's first view, and takes it — with
    /// the selections it divides the view into — out of the view kept for
    /// writing, which has the model's pane written back into it instead.
    /// A split that is not frozen stays as it was, unmodelled.
    private static func readFrozenPanes(into sheet: inout Worksheet) {
        guard let index = sheet.preservedElements.firstIndex(where: { $0.name == "sheetViews" }),
              let views = try? XMLLite.parse(Data(sheet.preservedElements[index].xml.utf8)),
              let view = views.firstChild(named: "sheetView"),
              let pane = view.firstChild(named: "pane"),
              ["frozen", "frozenSplit"].contains(pane.attribute("state") ?? "") else { return }
        func count(_ attribute: String) -> Int {
            max(0, Int(Double(pane.attribute(attribute) ?? "") ?? 0))
        }
        sheet.frozenRows = min(count("ySplit"), max(0, sheet.rowCount - 1))
        sheet.frozenColumns = min(count("xSplit"), max(0, sheet.columnCount - 1))
        view.removeChild(pane)
        for selection in view.children(named: "selection") { view.removeChild(selection) }
        if let xml = XMLLite.serialize(views) {
            sheet.preservedElements[index] = PreservedElement(name: "sheetViews", xml: xml)
        }
    }

    /// Worksheet children we neither read nor write, but keep verbatim.
    ///
    /// `<drawing>` is here even though nothing in the app draws one: without
    /// it, a chart or image part we carried through the package would sit in
    /// the file with no sheet pointing at it.
    ///
    /// `<customSheetViews>` and `<oleObjects>` are left out. A custom view is
    /// a whole second copy of the sheet's view and print settings, full of
    /// cell references that would go stale as rows and columns move, and it
    /// pairs with workbook views we do not write. An embedded object's parts
    /// live outside what the package keeps, and its picture inside the VML
    /// drawing we regenerate for notes.
    private static let preservedWorksheetChildNames: Set<String> = [
        "sheetViews", "sheetProtection", "protectedRanges", "autoFilter", "sortState",
        "phoneticPr", "conditionalFormatting", "hyperlinks",
        "printOptions", "pageMargins", "pageSetup", "headerFooter", "rowBreaks", "colBreaks",
        "ignoredErrors", "drawing", "legacyDrawing", "legacyDrawingHF", "controls", "tableParts", "extLst",
        "scenarios", "dataConsolidate", "cellWatches", "picture",
    ]

    /// The workbook part's settings beside its sheets, with each window's
    /// tab positions turned into the sheets they name.
    private static func workbookSettings(_ workbookXML: XMLElement, sheets: [Worksheet]) -> WorkbookSettings {
        func attributes(of element: XMLElement?, known: [String], except: Set<String> = []) -> [String: String] {
            guard let element else { return [:] }
            return element.attributes.filter { known.contains($0.key) && !except.contains($0.key) }
        }
        func sheetID(_ position: String?) -> Worksheet.ID? {
            guard let position = position.flatMap(Int.init), sheets.indices.contains(position) else { return nil }
            return sheets[position].id
        }
        var settings = WorkbookSettings()
        settings.properties = attributes(
            of: workbookXML.firstChild(named: "workbookPr"), known: WorkbookSettings.propertyAttributes,
            except: ["codeName", "date1904"])
        if let protection = workbookXML.firstChild(named: "workbookProtection") {
            settings.protection = attributes(of: protection, known: WorkbookSettings.protectionAttributes)
        }
        settings.views = workbookXML.firstChild(named: "bookViews")?.children(named: "workbookView").map { view in
            WorkbookWindow(
                attributes: attributes(of: view, known: WorkbookSettings.viewAttributes,
                                       except: ["activeTab", "firstSheet"]),
                activeSheetID: sheetID(view.attribute("activeTab") ?? "0"),
                firstSheetID: sheetID(view.attribute("firstSheet")))
        } ?? []
        settings.calculation = attributes(
            of: workbookXML.firstChild(named: "calcPr"), known: WorkbookSettings.calculationAttributes,
            except: ["calcId", "fullCalcOnLoad"])
        return settings
    }

    private static func preservedChildren(
        of root: XMLElement, hasDifferentialFormats: Bool
    ) -> [PreservedElement] {
        root.children.compactMap { child in
            // Excel wraps `<controls>` in markup compatibility so that older
            // readers skip it. The wrapper is kept whole, and placed by what
            // its choice holds.
            if child.name == "AlternateContent" {
                guard let wrapped = child.firstChild(named: "Choice")?.children.first,
                      wrapped.name == "controls", let xml = XMLLite.serialize(child) else { return nil }
                return PreservedElement(name: wrapped.name, xml: xml)
            }
            guard preservedWorksheetChildNames.contains(child.name) else { return nil }
            // A rule styled by a differential format indexes into the `<dxfs>`
            // table; without that table the index points at nothing.
            if child.name == "conditionalFormatting", !hasDifferentialFormats,
               child.children(named: "cfRule").contains(where: { $0.attribute("dxfId") != nil }) {
                return nil
            }
            // The phonetic font indexes into a font table we write afresh, in
            // which only the first entry is sure to exist: the default font.
            if child.name == "phoneticPr", child.attribute("fontId") != nil {
                child.setAttribute("fontId", "0")
            }
            if child.name == "extLst" {
                // Slicer and timeline lists stay for as long as the sheet's
                // relationships do, and the extensions that stand alone —
                // sparklines, Excel 2010's conditional formats and
                // validations — always.
                for ext in child.children(named: "ext")
                where namesRelationship(ext)
                    && !ext.children.contains(where: { PreservedElement.relationshipListNames.contains($0.name) }) {
                    child.removeChild(ext)
                }
                // The validations Excel 2010 keeps here are read into the model.
                for ext in child.children(named: "ext") where DataValidationParts.isValidationExtension(ext) {
                    child.removeChild(ext)
                }
                // Sparklines are read into the sheet and written from it.
                for ext in child.children(named: "ext") where SparklineParts.isSparklineExtension(ext) {
                    child.removeChild(ext)
                }
                guard !child.children.isEmpty else { return nil }
            }
            guard let xml = XMLLite.serialize(child) else { return nil }
            return PreservedElement(name: child.name, xml: xml)
        }
    }

    /// Whether anything under `element` names a relationship by id: an
    /// `r:`-prefixed attribute, however the file spells the prefix.
    private static func namesRelationship(_ element: XMLElement) -> Bool {
        let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        for (key, _) in element.qualifiedAttributes where key.contains(":") && !key.hasPrefix("xmlns") {
            let prefix = String(key.prefix { $0 != ":" })
            if element.sourceNamespaceBinding(forPrefix: prefix) == relationships { return true }
        }
        return element.children.contains(where: namesRelationship)
    }

    /// Children of `<styleSheet>` we neither read nor write, but keep so that
    /// the things indexing into them stay meaningful. `<dxfs>` is the reason
    /// this exists; `<tableStyles>` and `<colors>` are the same argument for
    /// tables and for a workbook that redefined the indexed palette.
    private static let preservedStyleSheetChildNames: Set<String> = ["dxfs", "tableStyles", "colors"]

    private static func preservedStyleSheetElements(_ data: Data?) -> [PreservedElement] {
        guard let data, let root = try? XMLLite.parse(data) else { return [] }
        return root.children.compactMap { child in
            guard preservedStyleSheetChildNames.contains(child.name),
                  let xml = XMLLite.serialize(child) else { return nil }
            return PreservedElement(name: child.name, xml: xml)
        }
    }

    // MARK: - Package preservation

    /// Works out which parts of an opened package survive a save.
    ///
    /// The rule is all-or-nothing, per part: a part is kept only when every
    /// part it reaches through its own relationships is either kept too or
    /// regenerated by us, when the package declares a content type for it, and
    /// when a relationship we still write points at it. Anything failing any of
    /// those is dropped whole and reported as lost — a reference into a part
    /// that is no longer in the file is exactly what makes Excel declare the
    /// workbook damaged and offer to repair it.
    public enum PackagePreservation {
        /// Part families the writer never generates and can therefore carry
        /// through untouched.
        ///
        /// `xl/comments` has no trailing slash on purpose: Excel writes
        /// `xl/comments1.xml` while other generators write `xl/comments/…`.
        /// `xl/vbaProject` covers the macro project and the signatures that
        /// sit beside it as `xl/vbaProjectSignature….bin`.
        public static let preservablePathPrefixes = [
            "xl/theme/", "xl/comments", "xl/drawings/", "xl/tables/",
            "xl/charts/", "xl/media/", "xl/printerSettings/", "docProps/",
            "xl/vbaProject", "xl/ctrlProps/", "xl/activeX/",
            "xl/pivotCache/", "xl/pivotTables/", "xl/slicers/", "xl/slicerCaches/", "xl/timelines/", "xl/timelineCaches/",
            "xl/richData/", "xl/model/",
            "xl/externalLinks/", "xl/connections.xml", "xl/queryTables/", "customXml/", "xl/webextensions/", "customUI/",
        ]

        /// PivotTables and their caches. A cache is bound to the workbook by
        /// the `<pivotCaches>` element of `xl/workbook.xml`, which is written
        /// again from `Workbook.pivotCaches`.
        public static let pivotPathPrefixes = ["xl/pivotCache", "xl/pivotTables"]

        /// Slicers and timelines, whose caches the workbook's extensions
        /// declare: slicer caches are written again from `Workbook.slicerCaches`,
        /// timeline caches with the rest of `PreservedPackage.workbookExtensions`.
        public static let slicerPathPrefixes = ["xl/slicers/", "xl/slicerCaches/", "xl/timelines/", "xl/timelineCaches/"]

        /// A `_rels` part without the relationships of `types`.
        public static func removingRelationships(ofTypes types: Set<String>, from payload: Data) -> Data {
            guard let root = try? XMLLite.parse(payload) else { return payload }
            let dropped = root.children(named: "Relationship").filter { types.contains($0.attribute("Type") ?? "") }
            guard !dropped.isEmpty else { return payload }
            dropped.forEach(root.removeChild)
            guard let xml = XMLLite.serialize(root) else { return payload }
            return Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + xml).utf8)
        }

        /// A `_rels` part without the relationships with the given ids.
        public static func removingRelationships(withIDs ids: Set<String>, from payload: Data) -> Data {
            guard !ids.isEmpty, let root = try? XMLLite.parse(payload) else { return payload }
            let dropped = root.children(named: "Relationship").filter { ids.contains($0.attribute("Id") ?? "") }
            guard !dropped.isEmpty else { return payload }
            dropped.forEach(root.removeChild)
            guard let xml = XMLLite.serialize(root) else { return payload }
            return Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + xml).utf8)
        }

        /// `takenOver` names parts the model now holds — drawings and the
        /// charts read out of them — which count as generated, so whatever
        /// points at them stays valid. `extraRoots` are parts that something
        /// in the model names directly, such as a picture a kept anchor shows.
        public static func plan(
            entries: [String: Data], sheets: [Worksheet], sheetPaths: [String],
            takenOver: Set<String> = [], extraRoots: [String] = [],
            droppedSheetRelationshipIDs: [Worksheet.ID: Set<String>] = [:],
            report: inout UnsupportedFeatureReport
        ) -> PreservedPackage {
            let types = contentTypes(entries["[Content_Types].xml"])

            var generated: Set<String> = [
                "[Content_Types].xml", "_rels/.rels", "xl/workbook.xml",
                "xl/_rels/workbook.xml.rels", "xl/styles.xml", "xl/sharedStrings.xml",
            ]
            for index in sheets.indices { generated.insert("xl/worksheets/sheet\(index + 1).xml") }
            generated.formUnion(takenOver)

            // Candidates have to be typeable before dependencies are weighed:
            // an untypeable part is already lost, and pretending otherwise
            // would let something else be kept on the strength of it.
            let candidates = entries.keys.filter { path in
                guard !takenOver.contains(path) else { return false }
                guard preservablePathPrefixes.contains(where: path.hasPrefix) else { return false }
                guard !isRelationshipsPart(path) else { return false }
                return types.declaresType(for: path)
            }

            // Dropping one part can strand another that pointed at it, so the
            // sweep repeats until nothing more falls away.
            var retained = Set(candidates)
            var settled = false
            while !settled {
                let survivors = retained.filter { path in
                    dependencies(of: path, in: entries).allSatisfy {
                        retained.contains($0) || generated.contains($0)
                    }
                }
                settled = survivors.count == retained.count
                retained = survivors
            }

            // A sheet's `_rels` is emitted whole, so it is kept only when every
            // target in it is: rewriting it to skip one would strand whichever
            // worksheet child names that id.
            var sheetRelationshipParts: [Worksheet.ID: Data] = [:]
            for (index, sheet) in sheets.enumerated() {
                let path = relationshipsPath(for: sheetPaths[index])
                guard let original = entries[path] else { continue }
                let payload = removingRelationships(withIDs: droppedSheetRelationshipIDs[sheet.id] ?? [], from: original)
                let targets = relationships(in: payload).compactMap {
                    packagePath(of: $0, relativeTo: directory(of: sheetPaths[index]))
                }
                guard targets.allSatisfy({ retained.contains($0) || generated.contains($0) }) else { continue }
                sheetRelationshipParts[sheet.id] = payload
            }

            let rootEntries = relationships(in: entries["_rels/.rels"])
            let workbookEntries = relationships(in: entries["xl/_rels/workbook.xml.rels"])
            var roots: [String] = extraRoots
            roots += rootEntries.compactMap { packagePath(of: $0, relativeTo: "") }
            roots += workbookEntries.compactMap { packagePath(of: $0, relativeTo: "xl") }
            for (index, sheet) in sheets.enumerated() where sheetRelationshipParts[sheet.id] != nil {
                roots += relationships(in: sheetRelationshipParts[sheet.id]).compactMap {
                    packagePath(of: $0, relativeTo: directory(of: sheetPaths[index]))
                }
            }
            retained.formIntersection(reachable(from: roots, within: retained, entries: entries))

            var package = PreservedPackage()
            package.sheetRelationshipParts = sheetRelationshipParts
            for path in retained {
                package.parts[path] = entries[path]
                types.apply(to: path, in: &package)
                // The relationships of a kept part come with it; they are how
                // anything it reaches stays reachable.
                let relationshipsPath = relationshipsPath(for: path)
                if let payload = entries[relationshipsPath] { package.parts[relationshipsPath] = payload }
            }
            package.rootRelationships = rootEntries
                .filter { packagePath(of: $0, relativeTo: "").map(retained.contains) == true }
                .map(\.preserved)
            package.workbookRelationships = workbookEntries
                .filter { packagePath(of: $0, relativeTo: "xl").map(retained.contains) == true }
                .map(\.preserved)

            recordPackageFeatures(entries: entries, retained: retained, takenOver: takenOver, report: &report)
            return package
        }

        /// Notes the package-level features found in the file. A family counts
        /// as preserved only when every one of its parts survived: a workbook
        /// with two comment parts and one kept is not one whose comments are safe.
        private static func recordPackageFeatures(
            entries: [String: Data], retained: Set<String>, takenOver: Set<String>,
            report: inout UnsupportedFeatureReport
        ) {
            func note(_ feature: UnsupportedFeature, matching predicate: (String) -> Bool) {
                let found = entries.keys.filter {
                    !isRelationshipsPart($0) && !takenOver.contains($0) && predicate($0)
                }
                guard !found.isEmpty else { return }
                report.record(feature, isPreserved: found.allSatisfy(retained.contains))
            }
            note(.comments) { $0.hasPrefix("xl/comments") }
            note(.tables) { $0.hasPrefix("xl/tables/") }
            note(.chartsAndImages) {
                $0.hasPrefix("xl/charts/") || $0.hasPrefix("xl/media/") || $0.hasPrefix("xl/drawings/drawing")
            }
            note(.pivotTables) { path in pivotPathPrefixes.contains(where: path.hasPrefix) }
            note(.slicers) { path in slicerPathPrefixes.contains(where: path.hasPrefix) }
            // Core and extended properties are read and edited; only the
            // rest, such as custom properties, is merely carried through.
            note(.documentProperties) { $0.hasPrefix("docProps/") && !DocumentPropertiesParts.isModelled($0) }
            note(.macros) { $0.hasPrefix("xl/vbaProject") }
            note(.dataConnections) { $0.hasPrefix("xl/connections.xml") || $0.hasPrefix("xl/queryTables/") }
            note(.addIns) { $0.hasPrefix("xl/webextensions/") || $0.hasPrefix("customUI/") }
            note(.dataModel) { $0.hasPrefix("xl/model/") }
            note(.cellPictures) { $0.hasPrefix("xl/richData/") }
        }

        // MARK: Package graph

        private static func reachable(
            from roots: [String], within retained: Set<String>, entries: [String: Data]
        ) -> Set<String> {
            var seen: Set<String> = []
            var queue = roots.filter(retained.contains)
            while let path = queue.popLast() {
                guard seen.insert(path).inserted else { continue }
                queue += dependencies(of: path, in: entries).filter { retained.contains($0) }
            }
            return seen
        }

        private static func dependencies(of path: String, in entries: [String: Data]) -> [String] {
            relationships(in: entries[relationshipsPath(for: path)])
                .compactMap { packagePath(of: $0, relativeTo: directory(of: path)) }
        }

        /// One `<Relationship>` as the file wrote it, id included: ids matter
        /// inside a sheet's own `_rels`, which we re-emit unchanged.
        public struct RelationshipEntry: Sendable {
            public var id: String?
            public var type: String
            public var target: String
            public var targetMode: String?

            public var preserved: PreservedRelationship {
                PreservedRelationship(type: type, target: target, targetMode: targetMode)
            }
        }

        public static func relationships(in data: Data?) -> [RelationshipEntry] {
            guard let data, let root = try? XMLLite.parse(data) else { return [] }
            return root.children(named: "Relationship").compactMap { element in
                guard let type = element.attribute("Type"),
                      let target = element.attribute("Target") else { return nil }
                return RelationshipEntry(
                    id: element.attribute("Id"), type: type, target: target,
                    targetMode: element.attribute("TargetMode")
                )
            }
        }

        /// Where a relationship lands inside the package, or `nil` when it
        /// points outside it — an external hyperlink has no part to keep.
        public static func packagePath(of entry: RelationshipEntry, relativeTo directory: String) -> String? {
            // A `#` target is a place in the workbook a link jumps to.
            guard entry.targetMode != "External", !entry.target.hasPrefix("#") else { return nil }
            return absolutePath(entry.target, relativeTo: directory)
        }

        public static func absolutePath(_ target: String, relativeTo directory: String) -> String {
            if target.hasPrefix("/") { return String(target.dropFirst()) }
            var components = directory.split(separator: "/").map(String.init)
            for step in target.split(separator: "/") {
                switch step {
                case "..": if !components.isEmpty { components.removeLast() }
                case ".": break
                default: components.append(String(step))
                }
            }
            return components.joined(separator: "/")
        }

        public static func directory(of path: String) -> String {
            guard let slash = path.lastIndex(of: "/") else { return "" }
            return String(path[path.startIndex..<slash])
        }

        public static func relationshipsPath(for path: String) -> String {
            let folder = directory(of: path)
            let name = folder.isEmpty ? path : String(path.dropFirst(folder.count + 1))
            return folder.isEmpty ? "_rels/\(name).rels" : "\(folder)/_rels/\(name).rels"
        }

        public static func isRelationshipsPart(_ path: String) -> Bool { path.hasSuffix(".rels") }

        // MARK: Content types

        /// The `[Content_Types].xml` of the file being read, which is the only
        /// place that says what a part we do not understand actually is.
        public struct ContentTypes: Sendable {
            public var defaults: [String: String] = [:]
            public var overrides: [String: String] = [:]

            /// Every `.xml` part matches the `.xml` default, which is almost
            /// always the generic `application/xml` and says nothing. Some
            /// generators point it at a real type instead — the document's
            /// extended properties, say — and then it does type the part.
            private var specificXMLDefault: String? {
                guard let type = defaults["xml"], type != "application/xml", type != "text/xml" else { return nil }
                return type
            }

            public func declaresType(for path: String) -> Bool {
                if overrides["/" + path] != nil { return true }
                let ext = fileExtension(of: path)
                guard ext != "xml" else { return specificXMLDefault != nil }
                return defaults[ext] != nil
            }

            public func apply(to path: String, in package: inout PreservedPackage) {
                if let override = overrides["/" + path] {
                    package.contentTypeOverrides["/" + path] = override
                    return
                }
                let ext = fileExtension(of: path)
                // We write the generic `.xml` default ourselves, so a part
                // typed by a specific one needs an override of its own.
                if ext == "xml", let type = specificXMLDefault {
                    package.contentTypeOverrides["/" + path] = type
                    return
                }
                if let fallback = defaults[ext] { package.contentTypeDefaults[ext] = fallback }
            }

            private func fileExtension(of path: String) -> String {
                guard let dot = path.lastIndex(of: "."), dot > path.startIndex else { return "" }
                return String(path[path.index(after: dot)...]).lowercased()
            }
        }

        public static func contentTypes(_ data: Data?) -> ContentTypes {
            var types = ContentTypes()
            guard let data, let root = try? XMLLite.parse(data) else { return types }
            for element in root.children(named: "Default") {
                guard let ext = element.attribute("Extension"),
                      let type = element.attribute("ContentType") else { continue }
                types.defaults[ext.lowercased()] = type
            }
            for element in root.children(named: "Override") {
                guard let name = element.attribute("PartName"),
                      let type = element.attribute("ContentType") else { continue }
                types.overrides[name] = type
            }
            return types
        }
    }

    /// Where a shared formula was defined: its text and the cell that hosts it.
    private struct SharedFormula {
        var text: String
        var origin: CellAddress
    }

    /// Resolves a cell's `<f>` element, expanding shared formulas.
    ///
    /// Excel emits a shared formula whenever one is filled across a range: the
    /// first cell carries the text and an `si` index, and the rest carry only
    /// the index. Without expansion those cells keep their cached values but
    /// silently become static numbers.
    private static func formula(
        from element: XMLElement, at address: CellAddress, shared: inout [String: SharedFormula]
    ) -> String? {
        let text = element.text
        guard element.attribute("t") == "shared", let index = element.attribute("si") else {
            return text.isEmpty ? nil : text
        }

        if !text.isEmpty {
            shared[index] = SharedFormula(text: text, origin: address)
            return text
        }
        guard let master = shared[index] else { return nil }
        return FormulaReferenceShifter.translated(
            master.text,
            rowDelta: address.row - master.origin.row,
            columnDelta: address.column - master.origin.column
        )
    }

    /// The tables each sheet's relationships name, from the parts kept for a save.
    private static func readTables(
        workbook: inout Workbook, preserved: PreservedPackage, sheetPaths: [String], styles: [ConditionalStyle]
    ) {
        let tableType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/table"
        var tables: [TableDefinition] = []
        for (index, sheet) in workbook.sheets.enumerated() {
            let directory = PackagePreservation.directory(of: sheetPaths[index])
            for entry in PackagePreservation.relationships(in: preserved.sheetRelationshipParts[sheet.id])
            where entry.type == tableType {
                guard let path = PackagePreservation.packagePath(of: entry, relativeTo: directory),
                      let data = preserved.parts[path], let root = try? XMLLite.parse(data),
                      let name = root.attribute("displayName") ?? root.attribute("name"),
                      let ref = root.attribute("ref"), let range = CellRange(a1Range: ref)?.normalized else { continue }
                let columnElements = root.firstChild(named: "tableColumns")?.children(named: "tableColumn") ?? []
                let columns = columnElements.map { $0.attribute("name") ?? "" }
                let style = root.firstChild(named: "tableStyleInfo").map { info in
                    TableStyleInfo(
                        name: info.attribute("name"),
                        showsFirstColumn: isTrue(info.attribute("showFirstColumn")),
                        showsLastColumn: isTrue(info.attribute("showLastColumn")),
                        showsRowStripes: isTrue(info.attribute("showRowStripes")),
                        showsColumnStripes: isTrue(info.attribute("showColumnStripes")))
                }
                let details = columnElements.map { column in
                    TableColumnDetail(
                        totalsFunction: column.attribute("totalsRowFunction").flatMap { $0 == "none" ? nil : $0 },
                        totalsLabel: column.attribute("totalsRowLabel"),
                        calculatedFormula: column.firstChild(named: "calculatedColumnFormula")?.text)
                }
                let table = TableDefinition(
                    name: name, sheetID: sheet.id, range: range,
                    headerRowCount: root.attribute("headerRowCount").flatMap(Int.init) ?? 1,
                    totalsRowCount: root.attribute("totalsRowCount").flatMap(Int.init) ?? 0,
                    columns: columns, style: style, columnDetails: details)
                tables.append(table)
                if let area = table.filterRange, sheet.worksheetFilter?.range.intersects(area) != true {
                    workbook.sheets[index].readTableFilter(root, range: area, path: path, styles: styles)
                }
            }
        }
        workbook.tables = tables
    }

    /// Brings formulas written before dynamic arrays into today's meaning, and
    /// marks the cells array formulas filled.
    ///
    /// An ordinary formula from the file was calculated by Excel's old rules,
    /// under which a range standing where one value belongs collapses to the
    /// cell in line with the formula. Today's rules would spill it instead, so
    /// each such place gets the `@` that keeps the old answer — what Excel
    /// shows when it opens the same file.
    private static func adoptArrayFormulas(in workbook: inout Workbook) {
        let isRangeName = workbook.isRangeName
        for index in workbook.sheets.indices {
            let sheet = workbook.sheets[index]
            var blocks = sheet.spills
            for (address, cell) in sheet.cells {
                guard let formula = cell.formula else { continue }
                // Excel's result for a function Tables approximates is the
                // better answer until the inputs change.
                if !cell.value.isEmpty, let node = try? FormulaParser.parse(formula),
                   FormulaFunctions.callsApproximatedFunction(node) {
                    workbook.sheets[index].cells[address]?.savedResultInputs = Cell.unverifiedInputs
                }
                if let extent = cell.arrayExtent {
                    blocks[address] = CellRange(start: address, end: CellAddress(
                        row: address.row + extent.rows - 1, column: address.column + extent.columns - 1))
                } else if sheet.spills[address] == nil {
                    let converted = FormulaDialect.legacyToDynamic(formula, isRangeName: isRangeName)
                    if converted != formula { workbook.sheets[index].cells[address]?.formula = converted }
                }
            }
            for (anchor, block) in blocks {
                for address in sheet.storedAddresses(in: block) where address != anchor {
                    guard workbook.sheets[index].cells[address]?.formula == nil else { continue }
                    workbook.sheets[index].cells[address]?.isSpilled = true
                }
            }
        }
    }

    /// Days between the 1900 and 1904 epochs. Only date-formatted values are
    /// serials, so only they get shifted.
    private static let macEpochOffset = 1462.0

    /// A cell's value, with the runs of text that has them.
    private static func decodeValue(
        _ element: XMLElement, sharedStrings: RichTextParts.StringTable
    ) -> (value: CellValue, richText: RichText?, phonetic: String?) {
        switch element.attribute("t") {
        case "s":
            guard let raw = element.firstChild(named: "v")?.text.trimmed, let index = Int(raw),
                  sharedStrings.texts.indices.contains(index) else { return (.empty, nil, nil) }
            return (.text(sharedStrings.texts[index]), sharedStrings.richTexts[index], sharedStrings.phonetics[index])
        case "inlineStr":
            guard let inline = element.firstChild(named: "is") else { return (.empty, nil, nil) }
            let string = RichTextParts.string(in: inline, colors: sharedStrings.colors)
            return (.text(string.text), string.richText, nil)
        default:
            return (decodePlainValue(element), nil, nil)
        }
    }

    private static func decodePlainValue(_ element: XMLElement) -> CellValue {
        let type = element.attribute("t") ?? "n"
        switch type {
        case "str":
            return .text(element.firstChild(named: "v")?.text ?? "")
        case "b":
            return .boolean((element.firstChild(named: "v")?.text.trimmed ?? "0") == "1")
        case "e":
            let raw = element.firstChild(named: "v")?.text.trimmed ?? ""
            return .error(CellError(rawValue: raw) ?? .valueError)
        case "d":
            guard let text = element.firstChild(named: "v")?.text.trimmed, !text.isEmpty else { return .empty }
            return isoSerial(text).map(CellValue.number) ?? .text(text)
        default:
            guard let text = element.firstChild(named: "v")?.text.trimmed, !text.isEmpty else { return .empty }
            guard let number = Double(text) else { return .text(text) }
            return .number(number)
        }
    }
}

extension XLSXReader {
    /// An ISO 8601 date, date-time or time as a serial, taken as written:
    /// `2024-01-15`, `2024-01-15T09:30:00.5Z`, `T09:30`. A zone suffix is
    /// ignored, as Excel ignores it.
    static func isoSerial(_ text: String) -> Double? {
        let pattern = /^(?:(\d{4})-(\d{2})-(\d{2}))?(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?)?(?:Z|[+-]\d{2}:?\d{2})?$/
        guard let match = text.wholeMatch(of: pattern), match.1 != nil || match.4 != nil else { return nil }
        var serial = 0.0
        if let year = match.1.flatMap({ Int($0) }), let month = match.2.flatMap({ Int($0) }),
           let day = match.3.flatMap({ Int($0) }) {
            guard (1...12).contains(month), (1...FormulaDates.daysInMonth(year, month)).contains(day) else { return nil }
            serial = FormulaDates.serial(year: year, month: month, day: day)
        }
        if let hours = match.4.flatMap({ Double($0) }), let minutes = match.5.flatMap({ Double($0) }) {
            let seconds = match.6.flatMap { Double($0) } ?? 0
            let fraction = match.7.flatMap { Double("0." + $0) } ?? 0
            serial += (hours * 3600 + minutes * 60 + seconds + fraction) / 86_400
        }
        return serial
    }
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
