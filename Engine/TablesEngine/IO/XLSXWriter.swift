import Foundation

/// Serializes the app's model back into an Office Open XML workbook.
public enum XLSXWriter {
    /// `macroEnabled` writes an `.xlsm`, which keeps any macros the workbook
    /// came with. Without it the macros are left out, as Excel does when a
    /// macro workbook is saved as `.xlsx`.
    public static func data(from workbook: Workbook, macroEnabled: Bool = false) throws -> Data {
        let strings = SharedStringTable(workbook: workbook)
        let styles = StyleTable(workbook: workbook)
        let preserved = DocumentPropertiesParts.package(
            macroEnabled ? workbook.preservedPackage : workbook.preservedPackage.removingMacros(),
            writing: workbook.documentProperties)
        let drawings = DrawingPlan(workbook: workbook)
        let formulas = FormulaPlan(workbook: workbook)
        let comments = CommentPlan(workbook: workbook, preserved: preserved)
        let canvases = CanvasPart.part(for: workbook, sheetIDs: fileSheetIDs(of: workbook))
        let paths = canvases.map { _ in CanvasPart.Paths.available(in: preserved) }
        let metadata = FormulaPlan.metadataPart(dynamicArrays: formulas.usesDynamicArrays, values: preserved.valueMetadata)

        var parts: [(path: String, data: Data)] = [
            (
                "[Content_Types].xml",
                contentTypes(workbook: workbook, drawings: drawings, preserved: preserved,
                             hasMetadata: metadata != nil, comments: comments,
                             macroEnabled: macroEnabled, canvas: paths).utf8Data
            ),
            ("_rels/.rels", rootRelationships(preserved: preserved).utf8Data),
            ("xl/workbook.xml", workbookPart(
                workbook, carriedRelationshipIDs: carriedWorkbookRelationshipIDs(workbook: workbook, preserved: preserved)
            ).utf8Data),
            (
                "xl/_rels/workbook.xml.rels",
                workbookRelationships(workbook: workbook, drawings: drawings, preserved: preserved,
                                      hasMetadata: metadata != nil,
                                      hasPersons: comments.personsPath != nil,
                                      canvas: paths).utf8Data
            ),
            ("xl/styles.xml", styles.xml.utf8Data),
            ("xl/sharedStrings.xml", strings.xml.utf8Data),
        ]
        if let metadata { parts.append((FormulaPlan.metadataPath, metadata.utf8Data)) }
        if let canvases, let canvas = paths {
            parts.append((canvas.path, canvases.utf8Data))
            parts.append((canvas.propertiesPath, CanvasPart.propertiesPart.utf8Data))
            parts.append((XLSXReader.PackagePreservation.relationshipsPath(for: canvas.path),
                          CanvasPart.relationshipsPart(canvas).utf8Data))
        }
        if let personsPath = comments.personsPath {
            parts.append((personsPath, CommentParts.personsPart(comments.authors).utf8Data))
        }
        for (index, sheet) in workbook.sheets.enumerated() {
            let preservedRelationships = preserved.sheetRelationshipParts[sheet.id]
            let sheetDrawing = drawings.sheets[sheet.id]
            let path = drawings.sheetPath(at: index, of: sheet)

            // A sheet's `_rels` follows it to its new position: the file names
            // change when sheets are reordered, the contents do not. Its old
            // drawing relationship is dropped for the one we now write.
            var relationships = XLSXReader.PackagePreservation.relationships(in: preservedRelationships)
                .filter { $0.type != ChartWriter.drawingRelationshipType }
            var drawingID: String?
            if let sheetDrawing {
                let id = Self.freshRelationshipID(avoiding: Set(relationships.compactMap(\.id)))
                drawingID = id
                relationships.append(.init(
                    id: id, type: ChartWriter.drawingRelationshipType,
                    target: relativePath(from: path, to: sheetDrawing.path), targetMode: nil
                ))
            }

            // Comments: the notes part, the VML drawing they are drawn in,
            // and the threaded conversations.
            var legacyDrawingID: String?
            if let sheetComments = comments.sheets[sheet.id] {
                func relate(_ type: String, _ target: String) -> String {
                    let id = Self.freshRelationshipID(avoiding: Set(relationships.compactMap(\.id)))
                    relationships.append(.init(id: id, type: type, target: relativePath(from: path, to: target),
                                               targetMode: nil))
                    return id
                }
                legacyDrawingID = relate(CommentParts.vmlType, sheetComments.vmlPath)
                parts.append((sheetComments.vmlPath, CommentParts.vmlPart(
                    sheet.comments, preservedShapes: sheet.preservedVMLShapes,
                    controlShapes: sheet.formControls.map { FormControlParts.vml(for: $0, on: sheet, in: workbook) },
                    sheetNumber: index + 1).utf8Data))
                if let payload = sheet.preservedVMLRelationships {
                    parts.append((XLSXReader.PackagePreservation.relationshipsPath(for: sheetComments.vmlPath), payload))
                }
                if let commentsPath = sheetComments.commentsPath {
                    _ = relate(CommentParts.commentsType, commentsPath)
                    parts.append((commentsPath, CommentParts.commentsPart(sheet.comments).utf8Data))
                }
                if let threadsPath = sheetComments.threadsPath, let xml = CommentParts.threadsPart(sheet.comments) {
                    _ = relate(CommentParts.threadType, threadsPath)
                    parts.append((threadsPath, xml.utf8Data))
                }
            }

            // Links: an outside address is a relationship of its own.
            let hyperlinks = drawings.isChartSheet(sheet) ? nil : HyperlinkParts.element(
                for: sheet.hyperlinks, rowCount: sheet.rowCount, columnCount: sheet.columnCount
            ) { target in
                let id = Self.freshRelationshipID(avoiding: Set(relationships.compactMap(\.id)))
                relationships.append(.init(id: id, type: HyperlinkParts.relationshipType, target: target,
                                           targetMode: "External"))
                return id
            }

            let body: String
            if drawings.isChartSheet(sheet) {
                body = ChartWriter.chartSheet(
                    drawingRelationshipID: drawingID, preserved: sheet.preservedElements,
                    mainNamespace: mainNamespace
                )
            } else {
                // The `<controls>` list repeats where each control sits.
                var sheet = sheet
                sheet.preservedElements = sheet.preservedElements.map { element in
                    element.name == "controls"
                        ? FormControlParts.controlsElement(element, controls: sheet.formControls) : element
                }
                body = sheetPart(
                    sheet, strings: strings, styles: styles, formulas: formulas.forms[sheet.id] ?? [:],
                    hasRelationshipsPart: preservedRelationships != nil, drawingRelationshipID: drawingID,
                    legacyDrawingRelationshipID: legacyDrawingID, hyperlinks: hyperlinks,
                    valueMetadataCount: preserved.valueMetadata?.blockCount ?? 0
                )
            }
            parts.append((path, body.utf8Data))
            if !relationships.isEmpty {
                parts.append((
                    XLSXReader.PackagePreservation.relationshipsPath(for: path),
                    relationshipsPart(relationships).utf8Data
                ))
            }

            guard let sheetDrawing else { continue }
            parts.append((
                sheetDrawing.path,
                ChartWriter.drawing(
                    charts: sheetDrawing.charts.map { ($0.chart, $0.relationshipID) },
                    preserved: sheetDrawing.anchors,
                    isChartSheet: drawings.isChartSheet(sheet)
                ).utf8Data
            ))
            var drawingRelationships: [XLSXReader.PackagePreservation.RelationshipEntry] = []
            for anchor in sheetDrawing.anchors {
                for relationship in anchor.relationships
                where !drawingRelationships.contains(where: { $0.id == relationship.id }) {
                    drawingRelationships.append(.init(
                        id: relationship.id, type: relationship.type,
                        target: !relationship.isPackagePart
                            ? relationship.target : relativePath(from: sheetDrawing.path, to: relationship.target),
                        targetMode: relationship.isExternal ? "External" : nil
                    ))
                }
            }
            for entry in sheetDrawing.charts {
                drawingRelationships.append(.init(
                    id: entry.relationshipID, type: ChartWriter.chartRelationshipType,
                    target: relativePath(from: sheetDrawing.path, to: entry.path), targetMode: nil
                ))
                parts.append((entry.path, ChartWriter.chartSpace(entry.chart, workbook: workbook).utf8Data))
                guard !entry.companions.isEmpty else { continue }
                var chartRelationships: [XLSXReader.PackagePreservation.RelationshipEntry] = []
                var used = Set(entry.companions.compactMap(\.companion.relationshipID))
                for companion in entry.companions {
                    parts.append((companion.path, companion.companion.data))
                    let id = companion.companion.relationshipID ?? XLSXWriter.freshRelationshipID(avoiding: used)
                    used.insert(id)
                    chartRelationships.append(.init(
                        id: id, type: companion.companion.relationshipType,
                        target: relativePath(from: entry.path, to: companion.path), targetMode: nil
                    ))
                }
                parts.append((
                    XLSXReader.PackagePreservation.relationshipsPath(for: entry.path),
                    relationshipsPart(chartRelationships).utf8Data
                ))
            }
            if !drawingRelationships.isEmpty {
                parts.append((
                    XLSXReader.PackagePreservation.relationshipsPath(for: sheetDrawing.path),
                    relationshipsPart(drawingRelationships).utf8Data
                ))
            }
        }
        // A control's `ctrlProps` part is kept, with its state brought up to date.
        var updatedParts: [String: Data] = [:]
        for sheet in workbook.sheets {
            for (range, path) in sheet.tableFilterParts {
                guard let data = preserved.parts[path] else { continue }
                let root = try XMLLite.parse(data)
                let old = root.firstChild(named: "autoFilter")
                let filter = sheet.tableFilters[range]
                if old.flatMap(AutoFilter.init(element:))?.xml == filter?.xml { continue }
                if let old { root.removeChild(old) }
                if let filter {
                    let element = try XMLLite.parse(Data(filter.xml.utf8))
                    element.declareNamespaces(["": mainNamespace])
                    root.insertChild(element, at: 0)
                }
                guard let updated = XMLLite.serialize(root) else { throw ZipError.corruptEntry(path) }
                updatedParts[path] = Data(updated.utf8)
            }
            for control in sheet.formControls {
                guard let path = control.source.propertiesPart, let data = preserved.parts[path],
                      let updated = FormControlParts.properties(data, for: control, on: sheet, in: workbook)
                else { continue }
                updatedParts[path] = updated
            }
        }
        for path in preserved.parts.keys.sorted() {
            parts.append((path, updatedParts[path] ?? preserved.parts[path] ?? Data()))
        }
        return try ZipArchive.archive(entries: parts)
    }

    // MARK: - Drawings

    /// Where every sheet's drawing and charts go in the package, worked out
    /// before anything is written because the content types, the workbook's
    /// relationships and the sheets themselves all have to agree on it.
    public struct DrawingPlan: Sendable {
        public struct ChartEntry: Sendable {
            public var chart: Chart
            public var path: String
            public var relationshipID: String
            /// The style, colour and user shape parts carried over with a chart
            /// from a file.
            public var companions: [(companion: ChartCompanion, path: String)] = []
        }

        public struct SheetDrawing: Sendable {
            public var path: String
            public var charts: [ChartEntry]
            public var anchors: [PreservedDrawingAnchor]
        }

        public var sheets: [Worksheet.ID: SheetDrawing] = [:]
        /// Chart sheets with something to show. One emptied of its chart is
        /// written as a blank worksheet instead: the schema requires a chart
        /// sheet to have a drawing.
        private var chartSheets: Set<Worksheet.ID> = []

        public init(workbook: Workbook) {
            // Part names are numbered clear of anything carried over: a chart
            // we could not model may well be sitting at `chart1.xml` already.
            var taken = Set(workbook.preservedPackage.parts.keys)
            func allocate(_ stem: String) -> String {
                var number = 1
                while taken.contains("\(stem)\(number).xml") { number += 1 }
                let path = "\(stem)\(number).xml"
                taken.insert(path)
                return path
            }

            for sheet in workbook.sheets {
                let charts = sheet.isChartSheet ? Array(sheet.charts.prefix(1)) : sheet.charts
                guard !charts.isEmpty || !sheet.preservedDrawingAnchors.isEmpty else { continue }
                if sheet.isChartSheet { chartSheets.insert(sheet.id) }

                let reserved = Set(sheet.preservedDrawingAnchors.flatMap(\.relationships).map(\.id))
                var used = reserved
                let entries = charts.map { chart in
                    let id = XLSXWriter.freshRelationshipID(avoiding: used)
                    used.insert(id)
                    let companions = (chart.original?.companions ?? []).map { companion in
                        (companion: companion, path: allocate(companion.stem))
                    }
                    return ChartEntry(
                        chart: chart, path: allocate("xl/charts/chart"), relationshipID: id, companions: companions
                    )
                }
                sheets[sheet.id] = SheetDrawing(
                    path: allocate("xl/drawings/drawing"), charts: entries,
                    anchors: sheet.preservedDrawingAnchors
                )
            }
        }

        public func isChartSheet(_ sheet: Worksheet) -> Bool { chartSheets.contains(sheet.id) }

        public func sheetPath(at index: Int, of sheet: Worksheet) -> String {
            isChartSheet(sheet)
                ? "xl/chartsheets/sheet\(index + 1).xml"
                : "xl/worksheets/sheet\(index + 1).xml"
        }
    }

    /// The first `rIdN` not already in use in a part's relationships.
    public static func freshRelationshipID(avoiding used: Set<String>) -> String {
        var number = 1
        while used.contains("rId\(number)") { number += 1 }
        return "rId\(number)"
    }

    /// A relationship target relative to the part that holds it, which is how
    /// Excel writes them and how every reader resolves them.
    public static func relativePath(from source: String, to target: String) -> String {
        let sourceDirectory = XLSXReader.PackagePreservation.directory(of: source)
            .split(separator: "/").map(String.init)
        let targetComponents = target.split(separator: "/").map(String.init)
        var shared = 0
        while shared < sourceDirectory.count, shared < targetComponents.count - 1,
              sourceDirectory[shared] == targetComponents[shared] {
            shared += 1
        }
        let ups = Array(repeating: "..", count: sourceDirectory.count - shared)
        return (ups + targetComponents[shared...]).joined(separator: "/")
    }

    private static func relationshipsPart(_ entries: [XLSXReader.PackagePreservation.RelationshipEntry]) -> String {
        var xml = declaration
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for entry in entries {
            xml += "<Relationship Id=\"\(XMLLite.escape(entry.id ?? ""))\""
            xml += " Type=\"\(XMLLite.escape(entry.type))\""
            xml += " Target=\"\(XMLLite.escape(entry.target))\""
            if let mode = entry.targetMode { xml += " TargetMode=\"\(XMLLite.escape(mode))\"" }
            xml += "/>"
        }
        xml += "</Relationships>"
        return xml
    }

    private static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let mainNamespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    // MARK: - Package parts

    private static func contentTypes(
        workbook: Workbook, drawings: DrawingPlan, preserved: PreservedPackage, hasMetadata: Bool,
        comments: CommentPlan, macroEnabled: Bool, canvas: CanvasPart.Paths?
    ) -> String {
        var xml = declaration
        xml += "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        xml += "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        xml += "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        // The two extensions above are already stated; restating either would
        // make the part invalid rather than merely redundant.
        for (ext, type) in preserved.contentTypeDefaults.sorted(by: { $0.key < $1.key })
        where ext != "rels" && ext != "xml" {
            xml += "<Default Extension=\"\(XMLLite.escape(ext))\" ContentType=\"\(XMLLite.escape(type))\"/>"
        }
        // The workbook's own type is what says the package is an `.xlsm`;
        // Excel refuses a file whose extension and type disagree, even one
        // with no macros in it yet.
        let workbookType = macroEnabled
            ? "application/vnd.ms-excel.sheet.macroEnabled.main+xml"
            : "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
        xml += "<Override PartName=\"/xl/workbook.xml\" ContentType=\"\(workbookType)\"/>"
        for (index, sheet) in workbook.sheets.enumerated() {
            let type = drawings.isChartSheet(sheet)
                ? ChartWriter.chartSheetContentType
                : "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
            xml += "<Override PartName=\"/\(drawings.sheetPath(at: index, of: sheet))\" ContentType=\"\(type)\"/>"
        }
        for drawing in drawings.sheets.values.sorted(by: { $0.path < $1.path }) {
            xml += "<Override PartName=\"/\(drawing.path)\" ContentType=\"\(ChartWriter.drawingContentType)\"/>"
            for chart in drawing.charts {
                xml += "<Override PartName=\"/\(chart.path)\" ContentType=\"\(ChartWriter.chartContentType)\"/>"
                for companion in chart.companions {
                    xml += "<Override PartName=\"/\(companion.path)\" ContentType=\"\(companion.companion.contentType)\"/>"
                }
            }
        }
        xml += "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        xml += "<Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/>"
        if hasMetadata {
            xml += "<Override PartName=\"/\(FormulaPlan.metadataPath)\" ContentType=\"\(FormulaPlan.metadataContentType)\"/>"
        }
        for sheetComments in comments.sheets.values.sorted(by: { $0.vmlPath < $1.vmlPath }) {
            xml += "<Override PartName=\"/\(sheetComments.vmlPath)\" ContentType=\"\(CommentParts.vmlContentType)\"/>"
            if let path = sheetComments.commentsPath {
                xml += "<Override PartName=\"/\(path)\" ContentType=\"\(CommentParts.commentsContentType)\"/>"
            }
            if let path = sheetComments.threadsPath {
                xml += "<Override PartName=\"/\(path)\" ContentType=\"\(CommentParts.threadContentType)\"/>"
            }
        }
        if let path = comments.personsPath {
            xml += "<Override PartName=\"/\(path)\" ContentType=\"\(CommentParts.personContentType)\"/>"
        }
        if let canvas {
            xml += "<Override PartName=\"/\(canvas.propertiesPath)\" ContentType=\"\(CanvasPart.propertiesContentType)\"/>"
        }
        for (name, type) in preserved.contentTypeOverrides.sorted(by: { $0.key < $1.key })
        where !generatedPartNames.contains(name) && !comments.generatedPartNames.contains(name) {
            xml += "<Override PartName=\"\(XMLLite.escape(name))\" ContentType=\"\(XMLLite.escape(type))\"/>"
        }
        xml += "</Types>"
        return xml
    }

    /// Part names we always write an override for ourselves, so a preserved
    /// one naming the same part is skipped rather than duplicated.
    private static let generatedPartNames: Set<String> = [
        "/xl/workbook.xml", "/xl/styles.xml", "/xl/sharedStrings.xml", "/xl/metadata.xml",
    ]

    private static func rootRelationships(preserved: PreservedPackage) -> String {
        var xml = declaration
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        xml += "<Relationship Id=\"rId1\" Type=\"\(relationshipNamespace)/officeDocument\" Target=\"xl/workbook.xml\"/>"
        xml += relationshipEntries(preserved.rootRelationships, startingAt: 2)
        xml += "</Relationships>"
        return xml
    }

    private static func workbookRelationships(
        workbook: Workbook, drawings: DrawingPlan, preserved: PreservedPackage, hasMetadata: Bool, hasPersons: Bool,
        canvas: CanvasPart.Paths?
    ) -> String {
        let sheetCount = workbook.sheets.count
        var xml = declaration
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for (index, sheet) in workbook.sheets.enumerated() {
            let type = drawings.isChartSheet(sheet) ? "chartsheet" : "worksheet"
            let target = String(drawings.sheetPath(at: index, of: sheet).dropFirst("xl/".count))
            xml += "<Relationship Id=\"rId\(index + 1)\" Type=\"\(relationshipNamespace)/\(type)\" Target=\"\(target)\"/>"
        }
        xml += "<Relationship Id=\"rId\(sheetCount + 1)\" Type=\"\(relationshipNamespace)/styles\" Target=\"styles.xml\"/>"
        xml += "<Relationship Id=\"rId\(sheetCount + 2)\" Type=\"\(relationshipNamespace)/sharedStrings\" Target=\"sharedStrings.xml\"/>"
        let carried = carriedWorkbookRelationships(preserved)
        xml += relationshipEntries(carried, startingAt: sheetCount + 3)
        var nextID = sheetCount + 3 + carried.count
        if hasMetadata {
            xml += "<Relationship Id=\"rId\(nextID)\" Type=\"\(FormulaPlan.metadataRelationshipType)\" Target=\"metadata.xml\"/>"
            nextID += 1
        }
        if hasPersons {
            xml += "<Relationship Id=\"rId\(nextID)\" Type=\"\(CommentParts.personType)\" Target=\"persons/person.xml\"/>"
            nextID += 1
        }
        if let canvas {
            xml += "<Relationship Id=\"rId\(nextID)\" Type=\"\(CanvasPart.relationshipType)\" Target=\"../\(canvas.path)\"/>"
        }
        xml += "</Relationships>"
        return xml
    }

    private static func carriedWorkbookRelationships(_ preserved: PreservedPackage) -> [PreservedRelationship] {
        preserved.workbookRelationships.filter {
            $0.type != FormulaPlan.metadataRelationshipType && $0.type != CommentParts.personType
        }
    }

    /// The id each carried-over workbook relationship is written under, by
    /// the part it reaches: what `<pivotCaches>` and the slicer caches'
    /// declarations name their parts by.
    private static func carriedWorkbookRelationshipIDs(
        workbook: Workbook, preserved: PreservedPackage
    ) -> [String: String] {
        var ids: [String: String] = [:]
        for (offset, relationship) in carriedWorkbookRelationships(preserved).enumerated()
        where relationship.targetMode != "External" {
            let path = XLSXReader.PackagePreservation.absolutePath(relationship.target, relativeTo: "xl")
            ids[path] = "rId\(workbook.sheets.count + 3 + offset)"
        }
        return ids
    }

    /// Re-emits carried-over relationships under fresh ids.
    ///
    /// Renumbering is safe here and only here: nothing in the parts we generate
    /// names these ids, because the parts they reach — the theme, the document
    /// properties — are found by relationship type instead.
    private static func relationshipEntries(
        _ relationships: [PreservedRelationship], startingAt firstID: Int
    ) -> String {
        var xml = ""
        for (offset, relationship) in relationships.enumerated() {
            xml += "<Relationship Id=\"rId\(firstID + offset)\""
            xml += " Type=\"\(XMLLite.escape(relationship.type))\""
            xml += " Target=\"\(XMLLite.escape(relationship.target))\""
            if let mode = relationship.targetMode { xml += " TargetMode=\"\(XMLLite.escape(mode))\"" }
            xml += "/>"
        }
        return xml
    }

    /// The number each sheet goes by in the file: the one it was read
    /// with, unless another sheet already has it, and the next free one
    /// for a sheet new to the file.
    static func fileSheetIDs(of workbook: Workbook) -> [Int] {
        var used: Set<Int> = []
        var ids = workbook.sheets.map { sheet -> Int? in
            guard let id = sheet.fileSheetID, id > 0, used.insert(id).inserted else { return nil }
            return id
        }
        var next = (used.max() ?? 0) + 1
        for index in ids.indices where ids[index] == nil {
            ids[index] = next
            next += 1
        }
        return ids.map { $0 ?? 0 }
    }

    private static func workbookPart(_ workbook: Workbook, carriedRelationshipIDs: [String: String] = [:]) -> String {
        var xml = declaration
        xml += "<workbook xmlns=\"\(mainNamespace)\" xmlns:r=\"\(relationshipNamespace)\">"
        let settings = workbook.settings
        var properties = settings.properties
        properties["codeName"] = workbook.codeName
        if !properties.isEmpty {
            xml += "<workbookPr\(attributes(properties, in: WorkbookSettings.propertyAttributes))/>"
        }
        if let protection = settings.protection {
            xml += "<workbookProtection\(attributes(protection, in: WorkbookSettings.protectionAttributes))/>"
        }
        xml += bookViews(of: workbook)
        xml += "<sheets>"
        let hasVisibleSheet = workbook.sheets.contains { !$0.isHidden }
        let sheetIDs = fileSheetIDs(of: workbook)
        for (index, sheet) in workbook.sheets.enumerated() {
            xml += "<sheet name=\"\(XMLLite.escape(sheet.name))\" sheetId=\"\(sheetIDs[index])\""
            // Excel refuses to open a workbook with nothing visible, so the
            // first sheet stays visible however the model got into that state.
            if sheet.isHidden, hasVisibleSheet || index > 0 {
                xml += sheet.isVeryHidden ? " state=\"veryHidden\"" : " state=\"hidden\""
            }
            xml += " r:id=\"rId\(index + 1)\"/>"
        }
        xml += "</sheets>"
        let links = workbook.preservedPackage.externalLinkPaths.compactMap { carriedRelationshipIDs[$0] }
        if !links.isEmpty, links.count == workbook.preservedPackage.externalLinkPaths.count {
            xml += "<externalReferences>"
            for id in links { xml += "<externalReference r:id=\"\(id)\"/>" }
            xml += "</externalReferences>"
        }
        // A name scoped to a sheet that is gone is dropped rather than written
        // unscoped: promoting it to workbook scope would let it answer formulas
        // it never applied to.
        let names = workbook.definedNames.compactMap { name -> (DefinedName, Int?)? in
            guard let scope = name.scope else { return (name, nil) }
            guard let position = workbook.index(of: scope) else { return nil }
            return (name, position)
        }
        // Element order inside `<workbook>` is schema-enforced: `<definedNames>`
        // sits between `<sheets>` and `<calcPr>`, and Excel rejects the part if
        // it appears anywhere else.
        if !names.isEmpty {
            xml += "<definedNames>"
            for (name, position) in names {
                xml += "<definedName name=\"\(XMLLite.escape(name.name))\""
                if let position { xml += " localSheetId=\"\(position)\"" }
                if name.isHidden { xml += " hidden=\"1\"" }
                xml += ">\(XMLLite.escape(FormulaDialect.toFile(name.formula)))</definedName>"
            }
            xml += "</definedNames>"
        }
        // Ask Excel to recalculate on open: we store our own cached results, and
        // where a function differs in the last digit its answer should win.
        var calculation = settings.calculation
        calculation["calcId"] = "0"
        calculation["fullCalcOnLoad"] = "1"
        xml += "<calcPr\(attributes(calculation, in: WorkbookSettings.calculationAttributes))/>"
        xml += PivotParts.workbookDeclarations(for: workbook, relationshipIDs: carriedRelationshipIDs)
        xml += "</workbook>"
        return xml
    }

    /// Attributes in the order the schema lists them.
    private static func attributes(_ values: [String: String], in order: [String]) -> String {
        order.compactMap { name in values[name].map { " \(name)=\"\(XMLLite.escape($0))\"" } }.joined()
    }

    /// The file's windows, with their tabs pointed at wherever their sheets
    /// now are. A sheet that is gone or hidden gives way to the first visible
    /// one, since Excel will not open on a tab it does not show.
    private static func bookViews(of workbook: Workbook) -> String {
        guard !workbook.settings.views.isEmpty else { return "" }
        let fallback = workbook.sheets.firstIndex { !$0.isHidden } ?? 0
        func position(of id: Worksheet.ID?) -> Int? { id.flatMap { workbook.index(of: $0) } }
        var xml = "<bookViews>"
        for view in workbook.settings.views {
            var values = view.attributes
            let active = position(of: view.activeSheetID).flatMap { workbook.sheets[$0].isHidden ? nil : $0 } ?? fallback
            if active != 0 { values["activeTab"] = String(active) }
            if let first = position(of: view.firstSheetID), first != 0 {
                values["firstSheet"] = String(first)
            }
            xml += "<workbookView\(attributes(values, in: WorkbookSettings.viewAttributes))/>"
        }
        return xml + "</bookViews>"
    }

    // MARK: - Worksheets

    /// The order `CT_Worksheet` fixes for the children of `<worksheet>`, from
    /// ECMA-376 Part 1 §18.3.1.99. Excel refuses to open a worksheet whose
    /// children appear in any other order, so every fragment we write — ours
    /// and the ones carried over from the file — is placed by this list.
    private static let worksheetChildOrder: [String] = [
        "sheetPr", "dimension", "sheetViews", "sheetFormatPr", "cols", "sheetData",
        "sheetCalcPr", "sheetProtection", "protectedRanges", "scenarios", "autoFilter",
        "sortState", "dataConsolidate", "customSheetViews", "mergeCells", "phoneticPr",
        "conditionalFormatting", "dataValidations", "hyperlinks", "printOptions",
        "pageMargins", "pageSetup", "headerFooter", "rowBreaks", "colBreaks",
        "customProperties", "cellWatches", "ignoredErrors", "smartTags", "drawing",
        "legacyDrawing", "legacyDrawingHF", "picture", "oleObjects", "controls",
        "webPublishItems", "tableParts", "extLst",
    ]

    private static func sheetPart(
        _ sheet: Worksheet, strings: SharedStringTable, styles: StyleTable, formulas: [CellAddress: FormulaPlan.Form] = [:],
        hasRelationshipsPart: Bool, drawingRelationshipID: String? = nil, legacyDrawingRelationshipID: String? = nil,
        hyperlinks: String? = nil, valueMetadataCount: Int = 0
    ) -> String {
        /// Fragments paired with their schema position, plus the order they
        /// were added in so repeatable children — several `<conditionalFormatting>`
        /// blocks, say — keep the sequence the file had them in.
        var fragments: [(order: Int, sequence: Int, xml: String)] = []
        func add(_ name: String, _ body: String) {
            let order = worksheetChildOrder.firstIndex(of: name) ?? worksheetChildOrder.count
            fragments.append((order, fragments.count, body))
        }

        // Where outline buttons go, written only when not after the group.
        var outlineProperties = ""
        if !sheet.rowOutline.summaryAfter { outlineProperties += " summaryBelow=\"0\"" }
        if !sheet.columnOutline.summaryAfter { outlineProperties += " summaryRight=\"0\"" }
        if sheet.codeName != nil || sheet.tabColorHex != nil || !outlineProperties.isEmpty || sheet.printsFittedToPages {
            var xml = "<sheetPr"
            if let codeName = sheet.codeName { xml += " codeName=\"\(XMLLite.escape(codeName))\"" }
            // The schema puts the outline's properties before the page setup's.
            var children = sheet.tabColorHex.map { "<tabColor rgb=\"\(XMLLite.escape($0))\"/>" } ?? ""
            children += outlineProperties.isEmpty ? "" : "<outlinePr\(outlineProperties)/>"
            if sheet.printsFittedToPages { children += "<pageSetUpPr fitToPage=\"1\"/>" }
            xml += children.isEmpty ? "/>" : ">\(children)</sheetPr>"
            add("sheetPr", xml)
        }
        add("dimension", "<dimension ref=\"A1:\(CellAddress(row: sheet.rowCount - 1, column: sheet.columnCount - 1).a1)\"/>")

        // Our defaults differ from Excel's, so state them: otherwise every row
        // and column we did not size explicitly would render at Excel's size.
        var xml = "<sheetFormatPr defaultRowHeight=\"\(format(sheet.standardRowHeight))\""
        xml += " defaultColWidth=\"\(format(Worksheet.columnWidthCharacters(points: Worksheet.defaultColumnWidth)))\""
        // How deep the outlines go, which sizes Excel's outline gutters.
        if sheet.rowOutline.maximumLevel > 0 { xml += " outlineLevelRow=\"\(sheet.rowOutline.maximumLevel)\"" }
        if sheet.columnOutline.maximumLevel > 0 { xml += " outlineLevelCol=\"\(sheet.columnOutline.maximumLevel)\"" }
        xml += "/>"
        add("sheetFormatPr", xml)

        // Column metadata: widths, hidden state and formats, in runs of alike
        // columns, since a format can cover every column there is.
        struct ColumnEntry: Equatable {
            var custom: Double?
            var hidden: Bool
            var style: Int?
            var outlineLevel = 0
            var collapsed = false
        }
        var columnEntries: [String] = []
        var run: (first: Int, last: Int, entry: ColumnEntry)?
        func closeRun() {
            guard let (first, last, entry) = run.map({ ($0.first, $0.last, $0.entry) }) else { return }
            let points = entry.custom ?? Worksheet.defaultColumnWidth
            let characters = max(0, Worksheet.columnWidthCharacters(points: points))
            var xml = "<col min=\"\(first + 1)\" max=\"\(last + 1)\" width=\"\(format(characters))\""
            if let style = entry.style { xml += " style=\"\(style)\"" }
            if entry.custom != nil { xml += " customWidth=\"1\"" }
            if entry.hidden { xml += " hidden=\"1\"" }
            if entry.outlineLevel > 0 { xml += " outlineLevel=\"\(entry.outlineLevel)\"" }
            if entry.collapsed { xml += " collapsed=\"1\"" }
            xml += "/>"
            columnEntries.append(xml)
            run = nil
        }
        let lastStyledColumn = sheet.columnStyles.keys.filter { $0 < Worksheet.maximumColumnCount }.max() ?? -1
        // A collapsed group's mark may sit on the column just past the last.
        let lastCollapsedColumn = sheet.columnOutline.collapsed.filter { $0 <= sheet.columnCount }.max() ?? -1
        for column in 0..<max(sheet.columnCount, lastStyledColumn + 1, lastCollapsedColumn + 1) {
            let inGrid = column < sheet.columnCount
            let entry = ColumnEntry(
                custom: inGrid ? sheet.columnWidths[column] : nil,
                hidden: inGrid && sheet.hiddenColumns.contains(column),
                style: sheet.columnStyles[column].map { styles.index(for: $0) }.flatMap { $0 == 0 ? nil : $0 },
                outlineLevel: inGrid ? sheet.columnOutline.level(of: column) : 0,
                collapsed: sheet.columnOutline.collapsed.contains(column)
            )
            guard entry.hidden || entry.custom != nil || entry.style != nil || entry.outlineLevel > 0 || entry.collapsed else {
                closeRun()
                continue
            }
            if let current = run, current.entry == entry {
                run?.last = column
            } else {
                closeRun()
                run = (column, column, entry)
            }
        }
        closeRun()
        if !columnEntries.isEmpty { add("cols", "<cols>" + columnEntries.joined() + "</cols>") }

        xml = "<sheetData>"
        // Bucketed in one pass rather than by asking the sheet for each row's
        // cells in turn: that question costs a scan of every cell in the sheet,
        // and a sheet with tens of thousands of rows would pay it that many
        // times over just to save the file once.
        var cellsByRow: [Int: [(address: CellAddress, cell: Cell)]] = [:]
        for (address, cell) in sheet.cells
        where address.row < sheet.rowCount && address.column < sheet.columnCount {
            cellsByRow[address.row, default: []].append((address, cell))
        }
        let interestingRows = Set(cellsByRow.keys)
            .union(sheet.hiddenRows)
            .union(sheet.rowHeights.keys)
            .union(sheet.rowStyles.keys)
            .union(sheet.rowOutline.levels.keys)
            .filter { $0 < sheet.rowCount }
            // A collapsed group's mark may sit on the row just past the last.
            .union(sheet.rowOutline.collapsed.filter { $0 <= sheet.rowCount })
            .sorted()

        for row in interestingRows {
            var attributes = "r=\"\(row + 1)\""
            if let height = sheet.rowHeights[row] {
                attributes += " ht=\"\(format(height))\""
                if !sheet.fittedRows.contains(row) { attributes += " customHeight=\"1\"" }
            }
            if sheet.hiddenRows.contains(row) { attributes += " hidden=\"1\"" }
            if sheet.rowOutline.level(of: row) > 0 { attributes += " outlineLevel=\"\(sheet.rowOutline.level(of: row))\"" }
            if sheet.rowOutline.collapsed.contains(row) { attributes += " collapsed=\"1\"" }
            if let style = sheet.rowStyles[row] {
                attributes += " s=\"\(styles.index(for: style))\" customFormat=\"1\""
            }

            guard var cells = cellsByRow[row], !cells.isEmpty else {
                xml += "<row \(attributes)/>"
                continue
            }
            cells.sort { $0.address.column < $1.address.column }
            xml += "<row \(attributes)>"
            for (address, cell) in cells {
                xml += cellPart(cell, at: address, strings: strings, styles: styles, formula: formulas[address],
                                dataTable: cell.formula == nil ? sheet.dataTables[address] : nil,
                                phonetic: sheet.phonetics[address].flatMap { reading in
                                    cell.value == .text(reading.text) ? reading.xml : nil
                                }, valueMetadataCount: valueMetadataCount)
            }
            xml += "</row>"
        }
        xml += "</sheetData>"
        add("sheetData", xml)

        var merges: [CellRange] = []
        for range in sheet.mergedRanges {
            let box: CellRange = range.normalized
            guard box.end.row < sheet.rowCount, box.end.column < sheet.columnCount else { continue }
            merges.append(box)
        }
        merges.sort { first, second in
            first.start == second.start ? first.end < second.end : first.start < second.start
        }
        if !merges.isEmpty {
            xml = "<mergeCells count=\"\(merges.count)\">"
            for merge in merges { xml += "<mergeCell ref=\"\(merge.a1)\"/>" }
            xml += "</mergeCells>"
            add("mergeCells", xml)
        }

        if let protection = sheet.protection { add("sheetProtection", protection.xml) }
        if let validations = DataValidationParts.element(for: sheet.dataValidations) {
            add("dataValidations", validations)
        }
        if let filter = sheet.worksheetFilter { add("autoFilter", filter.xml) }

        for element in preservedElements(of: sheet) {
            // A duplicated sheet carries its predecessor's fragments but not
            // its `_rels`, so the ids in them would resolve to nothing.
            guard let element = hasRelationshipsPart ? element : element.withoutSheetRelationships else { continue }
            add(element.name, element.xml)
        }

        if let hyperlinks { add("hyperlinks", hyperlinks) }
        if let drawingRelationshipID { add("drawing", "<drawing r:id=\"\(drawingRelationshipID)\"/>") }
        if let legacyDrawingRelationshipID {
            add("legacyDrawing", "<legacyDrawing r:id=\"\(legacyDrawingRelationshipID)\"/>")
        }

        // Sorting rather than appending in place is what keeps the carried-over
        // fragments in their schema slots instead of wherever we happened to
        // reach them.
        fragments.sort { $0.order == $1.order ? $0.sequence < $1.sequence : $0.order < $1.order }
        return declaration
            + "<worksheet xmlns=\"\(mainNamespace)\" xmlns:r=\"\(relationshipNamespace)\">"
            + fragments.map(\.xml).joined()
            + "</worksheet>"
    }

    /// The sheet's kept fragments, with its view options and frozen pane
    /// written into the first sheet view — the one the file had, or one of
    /// our own.
    private static func preservedElements(of sheet: Worksheet) -> [PreservedElement] {
        var elements = SparklineParts.addingSparklines(sheet.sparklineGroups, to: sheet.preservedElements)
        let isFrozen = sheet.frozenRows > 0 || sheet.frozenColumns > 0
        let options = viewOptions(of: sheet)
        let index = elements.firstIndex(where: { $0.name == "sheetViews" })
        guard index != nil || isFrozen || options.contains(where: { $0.value != nil }) else { return elements }
        let pane = isFrozen ? frozenPane(for: sheet) : ""
        if let index,
           let views = try? XMLLite.parse(Data(elements[index].xml.utf8)),
           let view = views.firstChild(named: "sheetView") {
            for option in options { view.setAttribute(option.name, option.value) }
            // Excel keeps the normal view's zoom beside the current one, and
            // reads it once the sheet is shown in that view again.
            if view.attribute("zoomScaleNormal") != nil, (view.attribute("view") ?? "normal") == "normal" {
                view.setAttribute("zoomScaleNormal", sheet.zoomScale == 100 ? nil : String(sheet.zoomScale))
            }
            // The pane leads the view: it comes before any selection in the schema.
            if isFrozen, let paneElement = XMLLite.fragment(pane, namespaces: [:]) {
                view.insertChild(paneElement, at: 0)
            }
            if let xml = XMLLite.serialize(views) {
                elements[index] = PreservedElement(name: "sheetViews", xml: xml)
                return elements
            }
        }
        guard isFrozen || options.contains(where: { $0.value != nil }) else { return elements }
        let attributes = options.compactMap { option in option.value.map { " \(option.name)=\"\($0)\"" } }.joined()
        elements.removeAll { $0.name == "sheetViews" }
        elements.append(PreservedElement(
            name: "sheetViews",
            xml: "<sheetViews><sheetView\(attributes) workbookViewId=\"0\">\(pane)</sheetView></sheetViews>"))
        return elements
    }

    /// The `<sheetView>` attributes the model keeps, each with the value to
    /// write or nil where Excel's default needs none.
    private static func viewOptions(of sheet: Worksheet) -> [(name: String, value: String?)] {
        [
            ("showGridLines", sheet.showsGridLines ? nil : "0"),
            ("showRowColHeaders", sheet.showsHeadings ? nil : "0"),
            ("zoomScale", sheet.zoomScale == 100 ? nil : String(sheet.zoomScale)),
            ("showZeros", sheet.showsZeros ? nil : "0"),
            ("showFormulas", sheet.showsFormulas ? "1" : nil),
            ("rightToLeft", sheet.isRightToLeft ? "1" : nil),
        ]
    }

    /// Excel's `<pane>` for frozen rows and columns: where the split falls,
    /// the first cell below and right of it, and which quarter scrolls.
    private static func frozenPane(for sheet: Worksheet) -> String {
        let rows = sheet.frozenRows, columns = sheet.frozenColumns
        var xml = "<pane"
        if columns > 0 { xml += " xSplit=\"\(columns)\"" }
        if rows > 0 { xml += " ySplit=\"\(rows)\"" }
        xml += " topLeftCell=\"\(CellAddress(row: rows, column: columns).a1)\""
        let active = rows > 0 && columns > 0 ? "bottomRight" : (rows > 0 ? "bottomLeft" : "topRight")
        xml += " activePane=\"\(active)\" state=\"frozen\"/>"
        return xml
    }

    private static func cellPart(
        _ cell: Cell, at address: CellAddress, strings: SharedStringTable, styles: StyleTable,
        formula form: FormulaPlan.Form? = nil, dataTable: [String: String]? = nil, phonetic: String? = nil,
        valueMetadataCount: Int = 0
    ) -> String {
        var attributes = "r=\"\(address.a1)\""
        let styleIndex = styles.index(for: cell.style)
        if styleIndex != 0 { attributes += " s=\"\(styleIndex)\"" }

        var body = ""
        var isDynamic = false
        switch form {
        case .plain(let text)?:
            body += "<f>\(XMLLite.escape(text))</f>"
        case .array(let text, let block, let dynamic)?:
            body += "<f t=\"array\" ref=\"\(block.a1)\">\(XMLLite.escape(text))</f>"
            isDynamic = dynamic
        case nil:
            if let formula = cell.formula {
                body += "<f>\(XMLLite.escape(FormulaDialect.toFile(formula)))</f>"
            } else if let dataTable {
                let pairs = dataTable.sorted { $0.key < $1.key }
                    .map { " \($0.key)=\"\(XMLLite.escape($0.value))\"" }.joined()
                body += "<f t=\"dataTable\"\(pairs)/>"
            }
        }

        switch cell.value {
        case .empty:
            break
        case .number(let number) where !number.isFinite:
            attributes += " t=\"e\""
            body += "<v>#NUM!</v>"
        case .number(let number):
            body += "<v>\(exact(number))</v>"
        case .boolean(let flag):
            attributes += " t=\"b\""
            body += "<v>\(flag ? 1 : 0)</v>"
        case .error(let error):
            attributes += " t=\"e\""
            body += "<v>\(XMLLite.escape(error.ooxmlValue))</v>"
        case .text(let text):
            if cell.formula != nil {
                attributes += " t=\"str\""
                body += "<v>\(XMLLite.escape(text))</v>"
            } else {
                attributes += " t=\"s\""
                body += "<v>\(strings.index(for: text, richText: cell.richText, phonetic: phonetic))</v>"
            }
        }

        // `cm` points at the metadata marking the formula as a dynamic array;
        // the schema puts it after `t`.
        if isDynamic { attributes += " cm=\"1\"" }
        if cell.formula == nil, let index = cell.valueMetadata, index >= 1, index <= valueMetadataCount {
            attributes += " vm=\"\(index)\""
        }
        return body.isEmpty ? "<c \(attributes)/>" : "<c \(attributes)>\(body)</c>"
    }

    /// Round-trip-safe number rendering: full precision, no separators.
    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.15g", value)
    }

    /// Cell values need all 17 significant digits to read back as the same double.
    static func exact(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }

    // MARK: - Shared strings

    public final class SharedStringTable {
        public private(set) var strings: [String] = []
        private var lookup: [String: Int] = [:]
        /// Strings with runs, by their place in `strings`, which holds their
        /// plain text. The same text plain and in runs are two strings.
        private var richTexts: [Int: RichText] = [:]
        private var richLookup: [RichText: Int] = [:]
        private var phonetics: [Int: String] = [:]
        private var phoneticLookup: [PhoneticKey: Int] = [:]

        private struct PhoneticKey: Hashable {
            var text: String
            var richText: RichText?
            var phonetic: String
        }
        private var referenceCount = 0

        public init(workbook: Workbook) {
            for sheet in workbook.sheets {
                for (address, cell) in sheet.cells
                where address.row < sheet.rowCount && address.column < sheet.columnCount {
                    guard cell.formula == nil, case .text(let text) = cell.value else { continue }
                    referenceCount += 1
                    let reading = sheet.phonetics[address].flatMap { $0.text == text ? $0.xml : nil }
                    _ = index(for: text, richText: cell.richText, phonetic: reading)
                }
            }
        }

        @discardableResult
        public func index(for text: String) -> Int {
            if let existing = lookup[text] { return existing }
            let index = strings.count
            strings.append(text)
            lookup[text] = index
            return index
        }

        /// The index of `text` set in `richText`'s runs, or of the plain
        /// string when it has none.
        @discardableResult
        public func index(for text: String, richText: RichText?, phonetic: String? = nil) -> Int {
            if let phonetic {
                let key = PhoneticKey(text: text, richText: richText, phonetic: phonetic)
                if let existing = phoneticLookup[key] { return existing }
                let index = strings.count
                strings.append(text)
                richTexts[index] = richText
                phonetics[index] = phonetic
                phoneticLookup[key] = index
                return index
            }
            guard let richText else { return index(for: text) }
            if let existing = richLookup[richText] { return existing }
            let index = strings.count
            strings.append(text)
            richTexts[index] = richText
            richLookup[richText] = index
            return index
        }

        public var xml: String {
            var xml = XLSXWriter.declaration
            xml += "<sst xmlns=\"\(XLSXWriter.mainNamespace)\" count=\"\(referenceCount)\" uniqueCount=\"\(strings.count)\">"
            for (index, text) in strings.enumerated() {
                if let richText = richTexts[index] {
                    xml += "<si>\(RichTextParts.xml(for: richText))\(phonetics[index] ?? "")</si>"
                } else {
                    xml += "<si><t xml:space=\"preserve\">\(RichTextParts.escaped(text))</t>\(phonetics[index] ?? "")</si>"
                }
            }
            xml += "</sst>"
            return xml
        }
    }

    // MARK: - Styles

    public final class StyleTable {
        /// Stand-in for a side whose source file named no colour.
        private let defaultBorderColorHex = "FF8E8E93"

        private var styles: [CellStyle] = [.default]
        private var lookup: [CellStyle: Int] = [.default: 0]
        private let namedStyles: [NamedCellStyle]
        /// Carried-over children of the original `<styleSheet>`.
        private let preservedElements: [PreservedElement]

        /// The order `CT_Stylesheet` fixes for the children we re-emit, from
        /// ECMA-376 Part 1 §18.8.39. They all follow `<cellStyles>`, which is
        /// the last one we generate ourselves.
        private static let trailingElementOrder = ["dxfs", "tableStyles", "colors", "extLst"]

        public init(workbook: Workbook) {
            preservedElements = workbook.preservedPackage.styleSheetElements
            namedStyles = workbook.cellStyles.first?.isNormal == true ? workbook.cellStyles : []
            for sheet in workbook.sheets {
                for cell in sheet.cells.values where !cell.style.isDefault {
                    _ = index(for: cell.style)
                }
                // Whole columns' and rows' formats, in a stable order.
                for column in sheet.columnStyles.keys.sorted() { _ = index(for: sheet.columnStyles[column]!) }
                for row in sheet.rowStyles.keys.sorted() { _ = index(for: sheet.rowStyles[row]!) }
            }
        }

        /// The children of one `<fill>`: a gradient, a pattern in its colour
        /// over the fill colour, a solid colour, or nothing. An automatic
        /// colour is written as the system foreground (64) or background (65),
        /// which is how Excel writes one and what reads back as automatic.
        static func fillXML(for style: CellStyle) -> String {
            func color(_ tag: String, _ hex: String?, system: Int) -> String {
                hex.map { "<\(tag) rgb=\"\($0)\"/>" } ?? "<\(tag) indexed=\"\(system)\"/>"
            }
            if let gradient = style.fillGradient, !gradient.stops.isEmpty {
                var xml = "<gradientFill"
                switch gradient.kind {
                case .linear(let degree):
                    if degree != 0 { xml += " degree=\"\(XLSXWriter.format(degree))\"" }
                case .path(let left, let right, let top, let bottom):
                    xml += " type=\"path\""
                    for (name, value) in [("left", left), ("right", right), ("top", top), ("bottom", bottom)] where value != 0 {
                        xml += " \(name)=\"\(XLSXWriter.format(value))\""
                    }
                }
                xml += ">"
                for stop in gradient.stops {
                    xml += "<stop position=\"\(XLSXWriter.format(stop.position))\">"
                    xml += color("color", stop.colorHex, system: 65)
                    xml += "</stop>"
                }
                return xml + "</gradientFill>"
            }
            if let pattern = style.fillPattern {
                return "<patternFill patternType=\"\(pattern.type.rawValue)\">"
                    + color("fgColor", pattern.colorHex, system: 64)
                    + color("bgColor", style.fillColorHex, system: 65)
                    + "</patternFill>"
            }
            if let fill = style.fillColorHex {
                return "<patternFill patternType=\"solid\"><fgColor rgb=\"\(fill)\"/><bgColor indexed=\"64\"/></patternFill>"
            }
            return "<patternFill patternType=\"none\"/>"
        }

        @discardableResult
        public func index(for style: CellStyle) -> Int {
            if let existing = lookup[style] { return existing }
            let index = styles.count
            styles.append(style)
            lookup[style] = index
            return index
        }

        private static let applyAttributeOrder = [
            "applyNumberFormat", "applyFont", "applyFill", "applyBorder", "applyAlignment", "applyProtection",
        ]

        static func alignmentXML(for style: CellStyle) -> String {
            var xml = "<alignment"
            switch (style.horizontalSpread, style.horizontalAlignment) {
            case (.justify, _): xml += " horizontal=\"justify\""
            case (.distributed, _): xml += " horizontal=\"distributed\""
            case (.centerAcrossSelection, _): xml += " horizontal=\"centerContinuous\""
            case (nil, .automatic): break
            case (nil, .leading): xml += " horizontal=\"left\""
            case (nil, .center): xml += " horizontal=\"center\""
            case (nil, .trailing): xml += " horizontal=\"right\""
            }
            switch (style.verticalSpread, style.verticalAlignment) {
            case (.justify, _): xml += " vertical=\"justify\""
            case (.distributed, _): xml += " vertical=\"distributed\""
            case (nil, .top): xml += " vertical=\"top\""
            case (nil, .middle): xml += " vertical=\"center\""
            case (nil, .bottom): xml += " vertical=\"bottom\""
            }
            if style.wrapsText { xml += " wrapText=\"1\"" }
            if style.shrinksToFit { xml += " shrinkToFit=\"1\"" }
            if style.indent > 0 { xml += " indent=\"\(style.indent)\"" }
            if style.textRotation != 0 { xml += " textRotation=\"\(style.textRotation)\"" }
            if style.readingOrder != .context { xml += " readingOrder=\"\(style.readingOrder.rawValue)\"" }
            return xml + "/>"
        }

        /// `<protection>` follows `<alignment>` in the schema, and is left out at its defaults.
        static func protectionXML(for style: CellStyle) -> String {
            guard !style.isLocked || style.isFormulaHidden else { return "" }
            var xml = "<protection"
            if !style.isLocked { xml += " locked=\"0\"" }
            if style.isFormulaHidden { xml += " hidden=\"1\"" }
            return xml + "/>"
        }

        /// Custom number format codes start at 164 by convention.
        private var customFormats: [String: Int] {
            var result: [String: Int] = [:]
            var nextID = 164
            for style in styles + namedStyles.map(\.format) where style.numberFormat != "General" {
                guard result[style.numberFormat] == nil else { continue }
                result[style.numberFormat] = nextID
                nextID += 1
            }
            return result
        }

        public var xml: String {
            let formats = customFormats
            var xml = XLSXWriter.declaration
            xml += "<styleSheet xmlns=\"\(XLSXWriter.mainNamespace)\">"

            if !formats.isEmpty {
                xml += "<numFmts count=\"\(formats.count)\">"
                for (code, id) in formats.sorted(by: { $0.value < $1.value }) {
                    xml += "<numFmt numFmtId=\"\(id)\" formatCode=\"\(XMLLite.escape(code))\"/>"
                }
                xml += "</numFmts>"
            }

            // Named styles' formats follow the cells', so a cell format's
            // font, fill and border ids stay its own index.
            let entries = styles + namedStyles.map(\.format)
            xml += "<fonts count=\"\(entries.count)\">"
            for style in entries {
                xml += "<font><sz val=\"\(XLSXWriter.format(style.fontSize))\"/>"
                xml += "<name val=\"\(XMLLite.escape(style.fontName))\"/>"
                if style.isBold { xml += "<b/>" }
                if style.isItalic { xml += "<i/>" }
                if style.isUnderlined { xml += "<u/>" }
                if style.isStruckThrough { xml += "<strike/>" }
                if let color = style.textColorHex { xml += "<color rgb=\"\(color)\"/>" }
                xml += "</font>"
            }
            xml += "</fonts>"

            // Indices 0 and 1 are reserved by the format for "none" and "gray125".
            xml += "<fills count=\"\(entries.count + 2)\">"
            xml += "<fill><patternFill patternType=\"none\"/></fill>"
            xml += "<fill><patternFill patternType=\"gray125\"/></fill>"
            for style in entries {
                xml += "<fill>\(Self.fillXML(for: style))</fill>"
            }
            xml += "</fills>"

            xml += "<borders count=\"\(entries.count + 1)\">"
            xml += "<border><left/><right/><top/><bottom/><diagonal/></border>"
            for style in entries {
                let diagonal = style.diagonalBorder.flatMap { $0.isVisible ? $0 : nil }
                xml += "<border"
                if diagonal?.goesUp == true { xml += " diagonalUp=\"1\"" }
                if diagonal?.goesDown == true { xml += " diagonalDown=\"1\"" }
                xml += ">"
                // Excel requires the sides in schema order, not the order we
                // happen to iterate a dictionary in.
                for edge in [BorderEdge.leading, .trailing, .top, .bottom] {
                    guard let side = style.borderSides[edge] else {
                        xml += "<\(edge.ooxmlTag)/>"
                        continue
                    }
                    xml += "<\(edge.ooxmlTag) style=\"\(side.lineStyle.rawValue)\">"
                    xml += "<color rgb=\"\(side.colorHex ?? defaultBorderColorHex)\"/>"
                    xml += "</\(edge.ooxmlTag)>"
                }
                if let diagonal {
                    xml += "<diagonal style=\"\(diagonal.lineStyle.rawValue)\">"
                    xml += "<color rgb=\"\(diagonal.colorHex ?? defaultBorderColorHex)\"/>"
                    xml += "</diagonal>"
                } else {
                    xml += "<diagonal/>"
                }
                xml += "</border>"
            }
            xml += "</borders>"

            func ids(of style: CellStyle, at index: Int) -> String {
                let formatID = style.numberFormat == "General" ? 0 : (formats[style.numberFormat] ?? 0)
                let fillID = style.hasFill ? index + 2 : 0
                let hasBorder = !style.borderSides.isEmpty || style.diagonalBorder?.isVisible == true
                let borderID = hasBorder ? index + 1 : 0
                return "numFmtId=\"\(formatID)\" fontId=\"\(index)\" fillId=\"\(fillID)\" borderId=\"\(borderID)\""
            }
            if namedStyles.isEmpty {
                xml += "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            } else {
                xml += "<cellStyleXfs count=\"\(namedStyles.count)\">"
                for (offset, named) in namedStyles.enumerated() {
                    xml += "<xf \(ids(of: named.format, at: styles.count + offset))"
                    for name in Self.applyAttributeOrder {
                        if let value = named.appliedParts[name] { xml += " \(name)=\"\(XMLLite.escape(value))\"" }
                    }
                    xml += ">\(Self.alignmentXML(for: named.format))\(Self.protectionXML(for: named.format))</xf>"
                }
                xml += "</cellStyleXfs>"
            }
            let styleIDs = Dictionary(namedStyles.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { first, _ in first })
            xml += "<cellXfs count=\"\(styles.count)\">"
            for (index, style) in styles.enumerated() {
                let parent = style.styleName.flatMap { styleIDs[$0] } ?? 0
                xml += "<xf \(ids(of: style, at: index))"
                xml += " xfId=\"\(parent)\" applyFont=\"1\" applyNumberFormat=\"1\" applyFill=\"1\" applyBorder=\"1\""
                xml += " applyAlignment=\"1\""
                let isProtectionDefault = style.isLocked && !style.isFormulaHidden
                if !isProtectionDefault { xml += " applyProtection=\"1\"" }
                if style.hasQuotePrefix { xml += " quotePrefix=\"1\"" }
                xml += ">"
                xml += Self.alignmentXML(for: style) + Self.protectionXML(for: style)
                xml += "</xf>"
            }
            xml += "</cellXfs>"
            if namedStyles.isEmpty {
                xml += "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
            } else {
                xml += "<cellStyles count=\"\(namedStyles.count)\">"
                for (offset, named) in namedStyles.enumerated() {
                    xml += "<cellStyle name=\"\(XMLLite.escape(named.name))\" xfId=\"\(offset)\""
                    if let id = named.builtinID { xml += " builtinId=\"\(id)\"" }
                    if let level = named.outlineLevel { xml += " iLevel=\"\(level)\"" }
                    if named.isHidden { xml += " hidden=\"1\"" }
                    if named.isCustomizedBuiltin { xml += " customBuiltin=\"1\"" }
                    xml += "/>"
                }
                xml += "</cellStyles>"
            }
            for element in preservedElements.sorted(by: {
                (Self.trailingElementOrder.firstIndex(of: $0.name) ?? Self.trailingElementOrder.count)
                    < (Self.trailingElementOrder.firstIndex(of: $1.name) ?? Self.trailingElementOrder.count)
            }) {
                xml += element.xml
            }
            xml += "</styleSheet>"
            return xml
        }
    }
}

private extension String {
    var utf8Data: Data { Data(utf8) }
}
