import Foundation

/// Imports an Apple Numbers document into a workbook.
///
/// Numbers places any number of free-standing tables on each sheet, where a
/// workbook has one grid per sheet, so every table becomes a worksheet of its
/// own — what Numbers itself does when it exports to Excel. Cells come across
/// with the values Numbers last calculated.
///
/// Alongside the workbook comes a `NumbersSource`: the document as it was
/// read, which `NumbersWriter` patches to save changes back to it.
public enum NumbersReader {
    public enum Failure: LocalizedError, Sendable {
        case notANumbersDocument
        case unsupportedStorage

        public var errorDescription: String? {
            switch self {
            case .notANumbersDocument:
                return "This file isn’t a Numbers document Tables can read."
            case .unsupportedStorage:
                return """
                    This Numbers document was saved by a version of Numbers too old for Tables to read. \
                    Open it in Numbers and save it again, then try again.
                    """
            }
        }
    }

    static let strokeEdges: [(field: Int, edge: BorderEdge)] = [
        (4, .leading), (5, .trailing), (6, .top), (7, .bottom)
    ]

    private static func readStrokes(_ sidecar: ProtobufMessage, archive: IWAArchive, into sheet: inout Worksheet) {
        for (field, edge) in strokeEdges {
            let vertical = field < 6
            for reference in sidecar.messages(field) {
                guard let layer = archive[reference]?.message, let index = layer.int(1),
                      (0..<(vertical ? sheet.columnCount : sheet.rowCount)).contains(index) else { continue }
                for run in layer.messages(2) {
                    let limit = vertical ? sheet.rowCount : sheet.columnCount
                    guard let origin = run.int(1), origin >= 0, origin < limit,
                          let length = run.int(2), length > 0,
                          let stroke = run.message(3), let width = stroke.float(2), width > 0,
                          stroke.message(6)?.int(1) != 2 else { continue }
                    var line: BorderLineStyle = width < 0.75 ? .hair : width < 1.5 ? .thin : width < 2.5 ? .medium : .thick
                    if let pattern = stroke.message(6), pattern.int(1) == 0 {
                        let count = pattern.int(3) ?? 0
                        if count >= 6 { line = width >= 1.5 ? .mediumDashDotDot : .dashDotDot }
                        else if count == 4 { line = width >= 1.5 ? .mediumDashDot : .dashDot }
                        else if stroke.int(3) == 1 { line = .dotted }
                        else { line = width >= 1.5 ? .mediumDashed : .dashed }
                    }
                    let side = BorderSide(lineStyle: line, colorHex: stroke.message(1).flatMap(NumbersStyles.color))
                    for offset in origin..<(origin + min(length, limit - origin)) {
                        let address = CellAddress(row: vertical ? offset : index, column: vertical ? index : offset)
                        sheet[address].style.borderSides[edge] = side
                    }
                }
            }
        }
    }

    /// Reads a document saved as a single file: a ZIP archive with the
    /// document's objects in its `Index` folder.
    public static func workbook(from data: Data) throws -> Workbook {
        try document(from: data).workbook
    }

    /// Reads a document saved as a package, which keeps those objects in an
    /// `Index.zip` inside the package, or in an `Index` folder.
    public static func workbook(from package: FileWrapper) throws -> Workbook {
        try document(from: package).workbook
    }

    public static func workbook(entries: [String: Data]) throws -> Workbook {
        try document(entries: entries.map { ($0.key, $0.value) }, layout: .singleFile).workbook
    }

    public static func document(from data: Data) throws -> (workbook: Workbook, source: NumbersSource) {
        let entries = try ZipArchive.orderedEntries(in: data)
        let indexes = entries.filter { $0.path == "Index.zip" }
        guard let index = indexes.first else {
            return try document(entries: entries, layout: .singleFile, container: data)
        }
        guard indexes.count == 1, !entries.contains(where: { $0.path.hasPrefix("Index/") }) else {
            throw Failure.notANumbersDocument
        }
        let inner = try ZipArchive.orderedEntries(in: index.data)
        var paths = Set(entries.map(\.path))
        guard inner.allSatisfy({ paths.insert($0.path).inserted }) else { throw Failure.notANumbersDocument }
        let flattened = entries.filter { $0.path != "Index.zip" } + inner
        return try document(entries: flattened, layout: .singleFile)
    }

    public static func document(from package: FileWrapper) throws -> (workbook: Workbook, source: NumbersSource) {
        guard package.isDirectory, let children = package.fileWrappers else { throw Failure.notANumbersDocument }
        if let index = children["Index.zip"], index.isRegularFile, let index = index.regularFileContents {
            return try document(
                entries: ZipArchive.orderedEntries(in: index), layout: .packageWithIndexArchive, package: package,
                container: index
            )
        }
        guard let folder = children["Index"] else { throw Failure.notANumbersDocument }
        var entries: [(path: String, data: Data)] = []
        collect(folder, path: "Index", into: &entries)
        return try document(entries: entries, layout: .packageWithIndexFolder, package: package)
    }

    private static func collect(_ wrapper: FileWrapper, path: String, into entries: inout [(path: String, data: Data)]) {
        // Asking a folder for its contents, or a file for its children,
        // raises an exception.
        if wrapper.isRegularFile, let contents = wrapper.regularFileContents {
            entries.append((path, contents))
        }
        guard wrapper.isDirectory else { return }
        for (name, child) in (wrapper.fileWrappers ?? [:]).sorted(by: { $0.key < $1.key }) {
            collect(child, path: path + "/" + name, into: &entries)
        }
    }

    public static func document(
        entries: [(path: String, data: Data)], layout: NumbersSource.Layout, package: FileWrapper? = nil,
        container: Data? = nil
    ) throws -> (workbook: Workbook, source: NumbersSource) {
        let archive = IWAArchive(entries: Dictionary(entries, uniquingKeysWith: { _, last in last }))
        guard let document = archive[documentIdentifier], document.type == ObjectType.document else {
            throw Failure.notANumbersDocument
        }

        let mergeOwners = MergeOwners(archive: archive)
        let language = Self.language(of: document.message)
        var workbook = Workbook()
        workbook.sheets = []
        var tables: [Worksheet.ID: NumbersSource.Table] = [:]
        var readers: [Worksheet.ID: TableReader] = [:]
        let metadataPending = !archive.patchedObjects.isDisjoint(with: archive.identifiers(ofType: ObjectType.packageMetadata))
        let calculationPending = !calculationObjects(archive).isDisjoint(with: archive.patchedObjects)
        for sheetReference in document.message.messages(1) {
            guard let sheet = archive[sheetReference]?.message else { continue }
            let sheetName = sheet.string(1) ?? ""
            let background = Self.backgroundColor(of: sheet, in: archive)
            let models = sheet.messages(2)
                .compactMap { reference in archive[reference].map { (reference.uint(1), $0) } }
                .filter { $0.1.type == ObjectType.tableInfo }
                .compactMap { infoIdentifier, info -> (
                    identifier: UInt64, message: ProtobufMessage, info: ProtobufMessage,
                    infoIdentifier: UInt64?, isPivot: Bool
                )? in
                    guard let identifier = info.message.message(2)?.uint(1),
                          let model = archive[identifier]?.message else { return nil }
                    return (identifier, model, info.message, infoIdentifier, info.message.bool(16))
                }

            var placed: [Worksheet.ID] = []
            for model in models {
                let reader = try TableReader(table: model.message, archive: archive, language: language)
                var worksheet = reader.worksheet
                let record = archive[model.message.message(49)]
                let strokes = record?.type == 6305 ? record?.message : nil
                if let strokes { readStrokes(strokes, archive: archive, into: &worksheet) }
                let trackedMerges = mergeOwners.ranges(for: model.message)
                worksheet.mergedRanges += trackedMerges.filter { !worksheet.mergedRanges.contains($0) }
                Self.fitRows(of: &worksheet, to: model.info)
                worksheet.backgroundColorHex = background
                // A sheet's one table goes by the sheet's name, as people think
                // of it; several are told apart by their own names as well.
                let tableName = model.message.string(8) ?? ""
                let name = models.count == 1 || tableName.isEmpty ? sheetName : "\(sheetName) – \(tableName)"
                worksheet.name = workbook.uniqueSheetName(basedOn: name)
                worksheet.origins = SheetOrigins()
                if model.message.bool(12) {
                    worksheet.frozenRows = min(model.message.int(9) ?? 0, max(0, worksheet.rowCount - 1))
                }
                if model.message.bool(13) {
                    worksheet.frozenColumns = min(model.message.int(10) ?? 0, max(0, worksheet.columnCount - 1))
                }
                workbook.sheets.append(worksheet)
                readers[worksheet.id] = reader
                tables[worksheet.id] = NumbersSource.Table(
                    modelIdentifier: model.identifier,
                    infoIdentifier: model.infoIdentifier,
                    sheetIdentifier: sheetReference.uint(1),
                    sharesSheet: models.count > 1,
                    sheetName: sheetName,
                    tableName: tableName,
                    uuid: mergeOwners.tableUUID(of: model.message),
                    storage: reader.storage,
                    protectedCells: reader.protectedCells,
                    isPivot: model.isPivot,
                    rowCount: model.message.int(6) ?? 0,
                    columnCount: model.message.int(7) ?? 0,
                    headerRows: model.message.int(9) ?? 0,
                    headerColumns: model.message.int(10) ?? 0,
                    footerRows: model.message.int(11) ?? 0,
                    rowHeaderBuckets: model.message.message(4)?.message(1)?.messages(2).count ?? 0,
                    rowIdentifiers: reader.identifiers.rows,
                    columnIdentifiers: reader.identifiers.columns,
                    hidden: reader.hidden,
                    hasHiddenStates: model.message.message(70)?.messages(2).first?.has(3) ?? false,
                    canFormat: model.message.message(4)?.has(5) ?? false
                        && NumbersStyles.Regions(model: model.message).hasBodyStyles,
                    hasStrokes: strokes != nil,
                    hasStrokeReference: model.message.has(49),
                    trackedMerges: Set(trackedMerges),
                    hasRichText: reader.hasRichText,
                    hasUnmergedChanges: metadataPending || archive.patchedObjects.contains(model.identifier)
                        || model.message.message(46)?.uint(1).map(archive.patchedObjects.contains) == true,
                    hasPendingParts: calculationPending || !objects(rewrittenWith: model.identifier, archive)
                        .isDisjoint(with: archive.patchedObjects),
                    canvasOrigin: Self.canvasOrigin(of: model.info),
                    showsName: model.message.bool(TableField.nameShown),
                    defaultRowHeight: model.message.double(TableField.defaultRowHeight) ?? NumbersSource.defaultRowHeight
                )
                placed.append(worksheet.id)
            }
            // A sheet of several tables is a canvas, each where Numbers has it.
            if placed.count > 1 {
                var canvas = SheetCanvas(name: sheetName, tables: [])
                for id in placed {
                    guard let table = tables[id], let worksheet = workbook[id] else { continue }
                    let below = canvas.tables.last.flatMap { last in
                        workbook[last.sheetID].map { last.y + $0.totalHeight + SheetCanvas.margin }
                    } ?? SheetCanvas.margin
                    let origin = table.canvasOrigin
                    canvas.tables.append(SheetCanvas.Table(
                        sheetID: id,
                        x: origin.map { Double($0.x) } ?? SheetCanvas.margin,
                        y: origin.map { Double($0.y) } ?? below + (table.showsName ? SheetCanvas.nameHeight : 0),
                        showsName: table.showsName,
                        name: table.tableName.isEmpty ? worksheet.name : table.tableName
                    ))
                }
                workbook.canvases.append(canvas)
            }
        }

        // Formulas name other tables by their worksheets, so they are read
        // once every table has one.
        let sheetNames = NumbersSource.sheetNames(of: workbook, tables: tables)
        for index in workbook.sheets.indices {
            let id = workbook.sheets[index].id
            guard let reader = readers[id], let table = tables[id] else { continue }
            workbook.sheets[index].nativeFilteredRows = table.hidden.filteredRows
            if let model = archive[table.modelIdentifier]?.message,
               let filterID = table.readQuickFilter(in: &workbook.sheets[index], model: model, archive: archive) {
                tables[id]?.quickFilterID = filterID
            }
            for (address, nodes) in reader.formulas {
                let context = NumbersFormula.Context(host: address, hostTable: table.uuid, sheetNames: sheetNames)
                // Only formulas that can be written back, too: they are
                // written again as rows and columns move.
                guard address.row < workbook.sheets[index].rowCount, address.column < workbook.sheets[index].columnCount,
                      let formula = NumbersFormula.formula(from: nodes, context: context),
                      NumbersFormula.nodes(for: formula, context: context) != nil else { continue }
                workbook.sheets[index][address].formula = formula
                tables[id]?.protectedCells.remove(address)
            }
            workbook.sheets[index].conditionalRules = NumbersConditionalFormats.rules(
                cells: reader.conditionalCells, archive: archive, hostTable: table.uuid, sheetNames: sheetNames
            )
        }
        if workbook.sheets.isEmpty {
            workbook.sheets = [Worksheet(name: Workbook.defaultSheetName(1))]
        }
        workbook.recalculate()
        keepNumbersResults(in: &workbook, tables: &tables, readers: readers)
        for (id, reader) in readers {
            guard let cells = tables[id]?.protectedCells, !cells.isEmpty else { continue }
            tables[id]?.protectedReferences = NumbersFormula.tables(referencedBy: cells.map { reader.formulas[$0] })
        }
        NumbersChart.read(into: &workbook, archive: archive, tables: tables)
        let source = NumbersSource(
            layout: layout, entries: entries, container: container, package: package, archive: archive,
            tables: tables, imported: workbook,
            hasLinkedContent: hasLinkedContent(archive), features: features(archive, tables: tables)
        )
        return (workbook, source)
    }

    /// Takes back every formula Tables works out differently from Numbers,
    /// keeping Numbers' result: the two read some things differently —
    /// dates typed as text, numbers written as text in arrays, lookups in
    /// unsorted lists — and opening a document shouldn't change what it
    /// shows.
    ///
    /// A formula reading one that disagrees disagrees with it, though it may
    /// be right by itself, so formulas are taken back from where the
    /// disagreement starts, and the rest checked again once those show
    /// Numbers' results.
    private static func keepNumbersResults(
        in workbook: inout Workbook, tables: inout [Worksheet.ID: NumbersSource.Table], readers: [Worksheet.ID: TableReader]
    ) {
        struct Place: Hashable {
            var sheet: Int
            var address: CellAddress
        }
        let volatile = Set(["TODAY", "NOW", "RAND", "RANDBETWEEN", "RANDARRAY"])
        func changesOnOpen(_ syntax: FormulaSyntax) -> Bool {
            if case .call(let name, _) = syntax.node, volatile.contains(name) { return true }
            return syntax.children.contains(where: changesOnOpen)
        }
        var live = Set<Place>()
        for index in workbook.sheets.indices {
            for (address, cell) in workbook.sheets[index].cells {
                if let formula = cell.formula, let syntax = try? FormulaParser.parseSyntax(formula), changesOnOpen(syntax) {
                    live.insert(Place(sheet: index, address: address))
                }
            }
        }
        while true {
            var disagreeing: [Place: Cell] = [:]
            for index in workbook.sheets.indices {
                guard let reader = readers[workbook.sheets[index].id] else { continue }
                for (address, result) in reader.results {
                    let cell = workbook.sheets[index][address]
                    if cell.formula != nil, !agree(cell.value, result.value) {
                        disagreeing[Place(sheet: index, address: address)] = result
                    }
                }
            }
            guard !disagreeing.isEmpty else { return }

            let sheetIndices = Dictionary(
                workbook.sheets.enumerated().map { ($0.element.name.lowercased(), $0.offset) }, uniquingKeysWith: { $1 }
            )
            func reads(_ place: Place, from locations: Set<Place>) -> Bool {
                let formula = workbook.sheets[place.sheet][place.address].formula ?? ""
                return FormulaReferenceScanner.references(in: "=" + formula).contains { reference in
                    let sheet = reference.sheetName.map { sheetIndices[$0.lowercased()] } ?? place.sheet
                    return locations.contains { $0.sheet == sheet && reference.cells.contains($0.address) }
                }
            }
            if !live.isEmpty {
                for place in live { disagreeing[place] = nil }
                while true {
                    let more = disagreeing.keys.filter { reads($0, from: live) }
                    guard !more.isEmpty else { break }
                    live.formUnion(more)
                    for place in more { disagreeing[place] = nil }
                }
            }
            guard !disagreeing.isEmpty else { return }
            let locations = Set(disagreeing.keys)
            let starts = disagreeing.keys.filter { !reads($0, from: locations) }
            for place in starts.isEmpty ? Array(disagreeing.keys) : starts {
                workbook.sheets[place.sheet][place.address] = disagreeing[place]!
                tables[workbook.sheets[place.sheet].id]?.protectedCells.insert(place.address)
            }
            workbook.recalculate()
        }
    }

    private static func agree(_ tables: CellValue, _ numbers: CellValue) -> Bool {
        switch (tables, numbers) {
        case (.number(let ours), .number(let theirs)):
            return abs(ours - theirs) <= max(1e-9, abs(theirs) * 1e-12)
        case (.error, .error):
            return true
        case (.empty, .text(let text)), (.text(let text), .empty):
            // Numbers keeps an empty string a formula came to as nothing.
            return text.isEmpty
        default:
            return tables == numbers
        }
    }

    /// The objects saving a change to a table can rewrite: its model, its
    /// tiles, its lists of strings, styles and formulas, its row and column
    /// headers, identifiers and borders, and the stylesheet styles made for
    /// its cells go in.
    private static func objects(rewrittenWith table: UInt64, _ archive: IWAArchive) -> Set<UInt64> {
        var objects: Set<UInt64> = [table]
        guard let model = archive[table]?.message else { return objects }
        let store = model.message(4)
        objects.formUnion((store?.message(3)?.messages(1) ?? []).compactMap { $0.message(2)?.uint(1) })
        objects.formUnion((store?.message(1)?.messages(2) ?? []).compactMap { $0.uint(1) })
        objects.formUnion([2, 4, 5, 6, 11, 13, 17, 18, 22].compactMap { store?.message($0)?.uint(1) })
        objects.formUnion([46, 49].compactMap { model.message($0)?.uint(1) })
        if let borders = archive[model.message(49)]?.message {
            objects.formUnion((4...7).flatMap { borders.messages($0) }.compactMap { $0.uint(1) })
        }
        for field in 18...27 {
            let style = archive[model.message(field)]?.message.message(NumbersStyles.Number.base)
            if let stylesheet = style?.message(NumbersStyles.Number.stylesheet)?.uint(1) { objects.insert(stylesheet) }
        }
        return objects
    }

    private static func calculationObjects(_ archive: IWAArchive) -> Set<UInt64> {
        var objects = Set<UInt64>()
        for engine in archive.identifiers(ofType: ObjectType.calculationEngine) {
            objects.insert(engine)
            if let list = archive[engine]?.message.message(15)?.uint(1) { objects.insert(list) }
        }
        return objects
    }

    /// What the document has that Tables keeps exactly as it is but can't
    /// edit, for the notice shown when it opens.
    private static func features(_ archive: IWAArchive, tables: [Worksheet.ID: NumbersSource.Table]) -> UnsupportedFeatureReport {
        var report = UnsupportedFeatureReport()
        // A table with no list of styles keeps all its formatting as it was.
        if tables.values.contains(where: { !$0.canFormat }) {
            report.record(.formatting, isPreserved: true)
        } else if tables.values.contains(where: { !$0.canWriteBorders }) {
            report.record(.fontsAndBorders, isPreserved: true)
        }
        if tables.values.contains(where: { $0.canFormat && $0.hasRichText }) {
            report.record(.richTextFormatting, isPreserved: true)
        }
        if !archive.identifiers(ofType: ObjectType.chartDrawable).isEmpty
            || !archive.identifiers(ofType: ObjectType.image).isEmpty
            || !archive.identifiers(ofType: ObjectType.movie).isEmpty {
            report.record(.chartsAndImages, isPreserved: true)
        }
        if tables.values.contains(where: \.isPivot) { report.record(.pivotTables, isPreserved: true) }
        if archive.identifiers(ofType: ObjectType.groupBy).contains(where: { identifier in
            archive[identifier].map { $0.message.has(2) && $0.message.bool(6) } ?? false
        }) {
            report.record(.categories, isPreserved: true)
        }
        if archive.identifiers(ofType: ObjectType.filterSet).contains(where: { identifier in
            archive[identifier].map { $0.message.has(7) || $0.message.has(3) } ?? false
        }) {
            report.record(.autoFilter, isPreserved: true)
        }
        if tables.values.contains(where: { !$0.protectedCells.isEmpty }) {
            report.record(.unreadFormulas, isPreserved: true)
        }
        if !archive.identifiers(ofType: NumbersConditionalFormats.ObjectType.ruleSet).isEmpty {
            report.record(.conditionalFormatting, isPreserved: true)
        }
        return report
    }

    /// Whether anything in the document follows cells by where they are in
    /// ways Tables can't move along with them: a chart's data, a table's
    /// categories, a filter's rules.
    private static func hasLinkedContent(_ archive: IWAArchive) -> Bool {
        if !archive.identifiers(ofType: ObjectType.chartDrawable).isEmpty { return true }
        for identifier in archive.identifiers(ofType: ObjectType.groupBy) {
            // Categories only once grouped by a column, and switched on.
            if let groupBy = archive[identifier]?.message, groupBy.has(2), groupBy.bool(6) { return true }
        }
        for identifier in archive.identifiers(ofType: ObjectType.filterSet) {
            if let filters = archive[identifier]?.message, filters.has(7) || filters.has(3) { return true }
        }
        return false
    }

    /// The colour a sheet's style fills its page with, under every table on
    /// it; nil for white, or for a fill that isn't a colour.
    private static func backgroundColor(of sheet: ProtobufMessage, in archive: IWAArchive) -> String? {
        let resolver = NumbersStyles.Resolver { archive[$0]?.message }
        let fill: String?? = resolver.value(sheet.message(SheetField.style)?.uint(1), properties: SheetField.styleProperties) {
            $0.message(SheetField.fill).map { $0.message(1).flatMap(NumbersStyles.color) }
        }
        guard let color = fill ?? nil, color != "FFFFFFFF", !color.hasPrefix("00") else { return nil }
        return color
    }

    /// The document's language, as the locale it was written in names it:
    /// `ja_JP`, say. It names the months in the dates the document shows.
    private static func language(of document: ProtobufMessage) -> String? {
        document.message(DocumentField.base)?.message(1)?.string(DocumentField.locale)
    }

    /// Sizes the rows Numbers leaves unsized, which it fits to their text.
    ///
    /// Numbers keeps the heights it fitted them to with the table's drawable,
    /// a row apiece, and those are used where they are there. Otherwise a row
    /// is as tall as its tallest cell's text and the padding round it. The
    /// table's default row height counts the gap its font asks for between
    /// lines, which Numbers doesn't draw, and the tables on a sheet are placed
    /// by what it does draw.
    private static func fitRows(of worksheet: inout Worksheet, to info: ProtobufMessage) {
        let fitted = info.message(TableInfoField.fittedRowHeights)?.message(1)?.messages(1)
            .compactMap { $0.float(2).map(Double.init) } ?? []
        guard fitted.count == worksheet.rowCount, fitted.allSatisfy({ $0 > 0 }) else {
            fitUnmeasuredRows(of: &worksheet)
            return
        }
        // The usual height is the standard one, kept off each row so evenly
        // spaced rows stay on the grid's fast path.
        let rounded = fitted.map(hundredths)
        let counts = Dictionary(rounded.map { ($0, 1) }, uniquingKeysWith: +)
        let usual = counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
            ?? NumbersSource.defaultRowHeight
        worksheet.standardRowHeight = usual
        for (row, height) in rounded.enumerated() where worksheet.rowHeights[row] == nil && height != usual {
            worksheet.rowHeights[row] = height
        }
    }

    /// Sizes every row Numbers kept no height for as it would fit it: to its
    /// tallest cell, the empty ones among them.
    private static func fitUnmeasuredRows(of worksheet: inout Worksheet) {
        let body = worksheet.tablePartStyles.last ?? CellStyle()
        let usual = hundredths(
            body.numbersLineHeight + 2 * (body.textInset ?? NumbersStyles.Resolver.defaultPadding)
        )
        worksheet.standardRowHeight = usual

        // Cells of one line in the same style are all as tall.
        var singleLines: [CellStyle: Double] = [:]
        var tallest: [Int: (height: Double, cells: Int)] = [:]
        for (address, cell) in worksheet.cells
        where worksheet.rowHeights[address.row] == nil && !worksheet.hiddenColumns.contains(address.column) {
            let inset = cell.style.textInset ?? NumbersStyles.Resolver.defaultPadding
            let height: Double?
            if cell.isBlank, !worksheet.mergedRanges.contains(where: { $0.contains(address) }) {
                height = singleLines[cell.style] ?? worksheet.numbersHeight(of: cell, at: address, inset: inset)
                singleLines[cell.style] = height
            } else {
                height = worksheet.numbersHeight(of: cell, at: address, inset: inset)
            }
            guard let height else { continue }
            let row = tallest[address.row] ?? (0, 0)
            tallest[address.row] = (max(row.height, height), row.cells + 1)
        }
        let columns = (0..<worksheet.columnCount).count { !worksheet.hiddenColumns.contains($0) }
        for (row, fit) in tallest {
            // A column without a cell of its own is an empty one of the body's.
            let height = hundredths(fit.cells < columns ? max(fit.height, usual) : fit.height)
            if height != usual { worksheet.rowHeights[row] = height }
        }
    }

    private static func hundredths(_ height: Double) -> Double { (height * 100).rounded() / 100 }

    /// Where a table's top-left corner sits on its sheet, from the geometry
    /// of the `TST.TableInfoArchive` drawable that places it.
    private static func canvasOrigin(of info: ProtobufMessage) -> CGPoint? {
        guard let position = info.message(1)?.message(1)?.message(1),
              let x = position.float(1), let y = position.float(2) else { return nil }
        return CGPoint(x: Double(x), y: Double(y))
    }

    // MARK: - Format constants

    /// Fields of a `TST.TableModelArchive` read for drawing previews and
    /// laying tables out, and written back when the layout changes.
    /// Fields of a `TN.DocumentArchive`, in the `TSA.DocumentArchive` it
    /// extends.
    enum DocumentField {
        static let base = 8
        static let locale = 4
    }

    /// Fields of a `TN.SheetArchive` and of its `TN.SheetStyleArchive`.
    enum SheetField {
        static let style = 22
        static let styleProperties = 3
        static let fill = 1
    }

    /// Fields of a `TST.TableInfoArchive`, the drawable placing a table.
    enum TableInfoField {
        /// The heights Numbers last fitted each row to.
        static let fittedRowHeights = 14
    }

    public enum TableField {
        public static let nameShown = 22
        public static let defaultRowHeight = 16
    }

    /// The document object always has this identifier.
    public static let documentIdentifier: UInt64 = 1

    /// Type numbers of the objects this reader follows.
    public enum ObjectType {
        public static let document = 1
        public static let tableInfo = 6000
        public static let tile = 6002
        public static let calculationEngine = 4000
        public static let formulaOwnerDependencies = 4008
        public static let cellRecordTile = 4009
        public static let packageMetadata = 11006
        public static let chartDrawable = 5021
        public static let image = 3005
        public static let movie = 3007
        public static let filterSet = 6220
        public static let pivotOwner = 6370
        public static let groupBy = 6373
    }
}

/// A Numbers document as it was read, kept with the workbook made from it so
/// the workbook's changes can be saved back into it.
public final class NumbersSource: @unchecked Sendable {
    func pivotOwners(for table: Table) -> [UInt64] {
        guard let uuid = table.uuid else { return [] }
        return archive.identifiers(ofType: NumbersReader.ObjectType.pivotOwner).filter {
            MergeOwners.UUID(archive[$0]?.message.message(8)) == uuid
        }
    }

    /// How the document was stored.
    public enum Layout: Sendable {
        /// A ZIP archive, as Numbers saves by default.
        case singleFile
        /// A folder holding its objects in `Index.zip`.
        case packageWithIndexArchive
        /// A folder holding its objects in an `Index` folder.
        case packageWithIndexFolder
    }

    /// What Tables read of one table.
    public struct Table: Sendable {
        /// The `TST.TableModelArchive` it came from.
        public var modelIdentifier: UInt64
        /// The `TST.TableInfoArchive` drawable placing it on its sheet.
        public var infoIdentifier: UInt64?
        /// The `TN.SheetArchive` it is on, and whether other tables are too.
        public var sheetIdentifier: UInt64?
        public var sharesSheet = false
        /// The names Numbers shows for the sheet and for the table on it.
        public var sheetName = ""
        public var tableName = ""
        /// What formulas know the table by.
        public var uuid: MergeOwners.UUID?
        /// Every cell's storage, as Numbers wrote it.
        public var storage: [CellAddress: ArraySlice<UInt8>]
        /// Cells holding Numbers formulas Tables can't read, and any it
        /// couldn't take apart: both are left exactly as they are.
        public var protectedCells: Set<CellAddress>
        /// The other tables those cells' formulas refer to, by UUID, or nil
        /// when there's no telling which.
        public var protectedReferences: Set<MergeOwners.UUID>? = []
        /// Pivot tables are built from other tables by Numbers itself.
        public var isPivot: Bool
        public var rowCount: Int
        public var columnCount: Int
        public var headerRows = 0
        public var headerColumns = 0
        public var footerRows = 0
        /// How many pieces the table's row sizes are kept in.
        public var rowHeaderBuckets = 0
        /// The UUID of each row and column, by index.
        public var rowIdentifiers: [MergeOwners.UUID] = []
        public var columnIdentifiers: [MergeOwners.UUID] = []
        public var hidden = NumbersHiddenStates.Hidden()
        var quickFilterID: UInt64?
        /// Whether the table keeps a list of hidden rows and columns.
        public var hasHiddenStates = false
        /// Whether the table keeps a list of styles, and defaults for its
        /// body, for formatting to go in.
        public var canFormat = false
        public var hasStrokes = false
        var hasStrokeReference = false
        var canWriteBorders: Bool { hasStrokes || canFormat && !hasStrokeReference }
        public var trackedMerges: Set<CellRange> = []
        /// Whether any cell holds rich text, whose runs keep their own text
        /// formatting.
        public var hasRichText = false
        /// Pending metadata, table model or row and column identities block all table edits.
        public var hasUnmergedChanges = false
        var hasPendingParts = false
        /// Where the table sits on its sheet, whether Numbers shows its name
        /// above it, and how tall its rows are that record no height: what
        /// drawing the document's previews needs.
        public var canvasOrigin: CGPoint?
        public var showsName = false
        public var defaultRowHeight = NumbersSource.defaultRowHeight
    }

    public let layout: Layout
    /// The entries of the single file, or of the package's index, in order.
    public let entries: [(path: String, data: Data)]
    /// The ZIP archive those entries came from — the single file, or the
    /// package's `Index.zip` — exactly as read, so a save that changes
    /// nothing writes it back byte for byte rather than as a new archive.
    public let container: Data?
    /// The package as read, for its files outside the index.
    public let package: FileWrapper?
    public let archive: IWAArchive
    /// By the worksheet each table became.
    public let tables: [Worksheet.ID: Table]
    var sheetSidebar: UInt64? {
        let ids = Set(archive[NumbersReader.documentIdentifier]?.message.messages(1).compactMap { $0.uint(1) } ?? [])
        guard !ids.isEmpty else { return nil }
        return archive.identifiers(ofType: 205).first { id in
            guard let node = archive[id]?.message, !node.has(3) else { return false }
            let children = node.messages(2)
            return children.count == ids.count && Set(children.compactMap { archive[$0]?.message.message(3)?.uint(1) }) == ids
        }
    }

    private let expansionLock = NSLock()
    private var expansion: NumbersSource?

    private(set) var removedPaths = Set<String>()

    public func includingSheets(of workbook: Workbook) throws -> NumbersSource {
        let ids = Set(workbook.sheets.map(\.id))
        guard !ids.isEmpty, ids.count == workbook.sheets.count else { throw NumbersEditPolicy.Violation.structure }
        if ids.count == tables.count && tables.keys.allSatisfy(ids.contains), matchesCanvases(of: workbook) { return self }
        guard !tables.isEmpty else { throw NumbersEditPolicy.Violation.structure }
        expansionLock.lock()
        defer { expansionLock.unlock() }
        if let expansion, expansion.tables.count == ids.count, expansion.tables.keys.allSatisfy(ids.contains),
           expansion.matchesCanvases(of: workbook),
           workbook.sheets.allSatisfy({ expansion.tables[$0.id]?.sharesSheet != true || expansion.imported[$0.id]?.name == $0.name }) {
            return expansion
        }
        let added = workbook.sheets.filter { tables[$0.id] == nil }
        let base = try added.isEmpty ? self : adding(added)
        let removed = Set(tables.keys).subtracting(ids)
        let resized = try removed.isEmpty ? base : base.removing(removed)
        let result = try resized.matchesCanvases(of: workbook) ? resized : resized.regrouped(for: workbook)
        if result !== resized { result.removedPaths = resized.removedPaths }
        expansion = result
        return result
    }

    private func removing(_ removed: Set<Worksheet.ID>) throws -> NumbersSource {
        if removed.contains(where: { tables[$0]?.sharesSheet == true }) {
            var separated = imported
            for sheet in imported.sheets where removed.contains(sheet.id) {
                separated.removeFromCanvas(sheet.id)
            }
            let detached = try regrouped(for: separated)
            guard !removed.contains(where: { detached.tables[$0]?.sharesSheet != false }) else {
                throw NumbersEditPolicy.Violation.structure
            }
            return try detached.removing(removed)
        }
        var removal = NumbersSheetRemoval(source: self, sheets: removed)
        let remaining = try removal.entries()
        var baseline = imported
        baseline.sheets.removeAll { removed.contains($0.id) }
        let kept = tables.filter { !removed.contains($0.key) }
        let read = try NumbersReader.document(entries: remaining, layout: layout, package: package).source
        guard read.tables.count == kept.count else { throw NumbersEditPolicy.Violation.structure }
        for (before, after) in zip(baseline.sheets, read.imported.sheets) {
            guard kept[before.id]?.modelIdentifier == read.tables[after.id]?.modelIdentifier,
                  before.name == after.name, before.cells == after.cells, before.comments == after.comments
            else { throw NumbersEditPolicy.Violation.structure }
        }
        let source = NumbersSource(layout: layout, entries: remaining, package: package, archive: read.archive,
                                   tables: kept, imported: baseline, hasLinkedContent: hasLinkedContent, features: read.features)
        source.removedPaths = removedPaths.union(Set(entries.map(\.path)).subtracting(remaining.map(\.path)))
        return source
    }

    private func adding(_ added: [Worksheet]) throws -> NumbersSource {
        guard let data = NumbersTemplate.data else { throw IWAArchive.Failure.corrupt }
        let template = IWAArchive(entries: Dictionary(try ZipArchive.orderedEntries(in: data), uniquingKeysWith: { _, last in last }))
        var builder = NumbersSheetTemplate(archive: template, destination: archive)
        var baseline = imported
        for sheet in added {
            var blank = Worksheet(name: baseline.uniqueSheetName(basedOn: sheet.name))
            blank.id = sheet.id
            baseline.sheets.append(blank)
        }
        try builder.populate(Array(baseline.sheets.suffix(added.count)))
        let entries = builder.entries(from: entries)
        let result = try NumbersReader.document(entries: entries, layout: layout, package: package).source
        guard result.tables.count == baseline.sheets.count else { throw NumbersEditPolicy.Violation.structure }
        var expanded = tables
        for (index, sheet) in result.imported.sheets.enumerated() {
            guard let table = result.tables[sheet.id] else { throw IWAArchive.Failure.corrupt }
            let id = baseline.sheets[index].id
            if let existing = tables[id] {
                guard table.modelIdentifier == existing.modelIdentifier else { throw IWAArchive.Failure.corrupt }
            } else {
                expanded[id] = table
                baseline.sheets[index] = sheet
                baseline.sheets[index].id = id
                baseline.sheets[index].tablePartStyles = []
            }
        }
        let source = NumbersSource(layout: layout, entries: entries, package: package, archive: result.archive,
                                   tables: expanded, imported: baseline, hasLinkedContent: hasLinkedContent, features: features)
        source.removedPaths = removedPaths
        return source
    }

    /// The workbook as read, for telling what has changed since.
    public let imported: Workbook
    /// Whether charts, categories or filters follow cells by where they are,
    /// so rows and columns can't be inserted or deleted under them.
    public let hasLinkedContent: Bool
    /// What Tables keeps but can't edit.
    public let features: UnsupportedFeatureReport

    public init(
        layout: Layout, entries: [(path: String, data: Data)], container: Data? = nil, package: FileWrapper?,
        archive: IWAArchive, tables: [Worksheet.ID: Table], imported: Workbook, hasLinkedContent: Bool = false,
        features: UnsupportedFeatureReport = UnsupportedFeatureReport()
    ) {
        self.hasLinkedContent = hasLinkedContent
        self.features = features
        self.layout = layout
        self.entries = entries
        self.container = container
        self.package = package
        self.archive = archive
        self.tables = tables
        self.imported = imported
    }
}

/// Reads one table, a `TST.TableModelArchive`, into a worksheet.
private struct TableReader {
    private(set) var worksheet: Worksheet
    private(set) var storage: [CellAddress: ArraySlice<UInt8>] = [:]
    private(set) var protectedCells: Set<CellAddress> = []
    /// The nodes of each cell's formula.
    private(set) var formulas: [CellAddress: [ProtobufMessage]] = [:]
    /// What each formula came to when Numbers last worked it out.
    private(set) var results: [CellAddress: Cell] = [:]
    /// The cells with conditional highlighting, by the rule set they use.
    private(set) var conditionalCells: [UInt64: [CellAddress]] = [:]
    private(set) var identifiers: (rows: [MergeOwners.UUID], columns: [MergeOwners.UUID]) = ([], [])
    private(set) var hidden = NumbersHiddenStates.Hidden()
    private(set) var hasRichText = false

    init(table: ProtobufMessage, archive: IWAArchive, language: String? = nil) throws {
        worksheet = Worksheet(name: table.string(8) ?? "")
        let rowCount = table.int(6) ?? 0
        let columnCount = table.int(7) ?? 0
        worksheet.rowCount = min(max(rowCount, 1), Worksheet.maximumRowCount)
        worksheet.columnCount = min(max(columnCount, 1), Worksheet.maximumColumnCount)

        let regions = NumbersStyles.Regions(model: table)
        worksheet.tableEdges = TableEdges(
            headerRows: regions.headerRows, footerRows: regions.footerRows, headerColumns: regions.headerColumns)

        guard let store = table.message(4) else { return }
        let strings = Self.dataList(store.message(4), in: archive) { $0.string(3) ?? "" }
        let richText = Self.dataList(store.message(17), in: archive) { Self.text(ofRichTextPayload: $0.message(9), in: archive) }
        let menus = Self.dataList(store.message(21), in: archive) { NumbersMenu.rule($0, archive: archive) }
        var menuCells: [UInt64: [CellAddress]] = [:]
        let comments = Self.dataList(store.message(19), in: archive) { NumbersComments.read($0, archive: archive) }
        let formulaNodes = Self.dataList(store.message(6), in: archive) { $0.message(5)?.message(1)?.messages(1) ?? [] }
        let styles = Self.dataList(store.message(5), in: archive) { $0.message(4)?.uint(1) }
        let ruleSets = Self.dataList(store.message(TableStoreField.ruleSets), in: archive) { $0.message(4)?.uint(1) }
        // Numbers 10 moved the formats to a list of their own, leaving the
        // old one empty; a file may have either.
        let formats = Self.dataList(store.message(TableStoreField.formats), in: archive) { entry in
            entry.message(6).flatMap { NumbersFormats.code(for: $0, language: language) }
        }.merging(Self.dataList(store.message(TableStoreField.legacyFormats), in: archive) { entry in
            entry.message(6).flatMap { NumbersFormats.code(for: $0, language: language) }
        }) { current, _ in current }
        var formatting = Formatting(regions: regions, rowCount: rowCount, archive: archive)
        worksheet.tablePartStyles = formatting.partStyles

        // Rows are stored in tiles of a fixed number of rows each.
        let tiles = store.message(3)
        let tileSize = tiles?.int(2).flatMap { $0 > 0 ? $0 : nil } ?? NumbersSource.defaultTileSize
        for tile in tiles?.messages(1) ?? [] {
            guard let tileObject = archive[tile.message(2)]?.message else { continue }
            // Tiles saved before Numbers 5 lay cells out differently; files
            // that old are vanishingly rare, so they are asked to be re-saved.
            guard tileObject.bool(7) else { throw NumbersReader.Failure.unsupportedStorage }
            let firstRow = (tile.int(1) ?? 0) * tileSize

            for rowInfo in tileObject.messages(5) {
                let row = firstRow + (rowInfo.int(1) ?? 0)
                guard let buffer = rowInfo.bytes(6), let offsets = rowInfo.bytes(7) else { continue }
                let cells = NumbersTileRow(buffer: buffer, offsets: offsets, wide: rowInfo.bool(8)).cells
                for (column, bytes) in cells {
                    let address = CellAddress(row: row, column: column)
                    storage[address] = bytes
                    let parsed = NumbersCellStorage(bytes)
                    // A cell that can't be taken apart can't be rewritten
                    // either; guarding it like a formula keeps it as it is.
                    if let key = parsed?.key(of: NumbersComments.field), worksheet.contains(address) {
                        worksheet.comments[address] = comments[key] ?? nil
                    }
                    if parsed?.hasFormula ?? true { protectedCells.insert(address) }
                    if let key = parsed?.key(of: NumbersCellStorage.Field.control), menus[key] ?? nil != nil {
                        menuCells[key, default: []].append(address)
                    }
                    if let key = parsed?.formulaKey, let nodes = formulaNodes[key] { formulas[address] = nodes }
                    if parsed?.type == NumbersCellStorage.CellType.richText { hasRichText = true }
                    if let key = parsed?.key(of: NumbersConditionalFormats.cellField), let set = ruleSets[key] ?? nil {
                        conditionalCells[set, default: []].append(address)
                    }
                    var cell = parsed.map { $0.cell(strings: strings, richText: richText) ?? Cell() }
                    if let parsed, let base = cell?.style {
                        cell?.style = formatting.style(
                            row: row, column: column,
                            text: parsed.key(of: NumbersStyles.Field.textStyle).flatMap { styles[$0] ?? nil },
                            cell: parsed.key(of: NumbersStyles.Field.cellStyle).flatMap { styles[$0] ?? nil },
                            base: base
                        )
                        if let field = NumbersFormats.storageField(forCellType: parsed.type) ?? Self.emptyFormatField(of: parsed),
                           let key = parsed.key(of: field), let code = formats[key] ?? nil {
                            cell?.style.numberFormat = code
                        }
                        // The one control a TRUE or FALSE is set with is a checkbox.
                        if parsed.type == NumbersCellStorage.CellType.boolean,
                           parsed.field(NumbersCellStorage.Field.control) != nil {
                            cell?.style.showsCheckbox = true
                        }
                    }
                    if formulas[address] != nil { results[address] = cell ?? Cell() }
                    guard row < worksheet.rowCount, column < worksheet.columnCount, let cell else { continue }
                    worksheet[address] = cell
                }
            }
        }
        for key in menuCells.keys.sorted() {
            guard var rule = menus[key] ?? nil, let cells = menuCells[key] else { continue }
            rule.ranges = NumbersConditionalFormats.ranges(covering: cells)
            worksheet.dataValidations.append(rule)
        }
        formatHeadersAndFooters(&formatting)

        readHeaders(store, table: table, archive: archive)
        worksheet.mergedRanges = Self.mergedRanges(store, in: archive)
        readHiddenStates(table, archive: archive)
    }

    private static func emptyFormatField(of storage: NumbersCellStorage) -> UInt32? {
        guard storage.type == NumbersCellStorage.CellType.empty else { return nil }
        let present = [
            NumbersFormats.StorageField.currency,
            NumbersFormats.StorageField.number,
            NumbersFormats.StorageField.date,
        ].filter { storage.key(of: $0) != nil }
        return present.count == 1 ? present[0] : nil
    }

    /// Fields of a `TST.DataStore`, the lists a table's cells keep keys into.
    private enum TableStoreField {
        static let legacyFormats = 11
        static let ruleSets = 18
        static let formats = 22
    }

    /// What the styles of each part of a table and of each cell come to.
    private struct Formatting {
        let regions: NumbersStyles.Regions
        let rowCount: Int
        let resolver: NumbersStyles.Resolver
        private var resolved: [Key: CellStyle] = [:]

        private struct Key: Hashable {
            let text: UInt64?
            let cell: UInt64?
        }

        init(regions: NumbersStyles.Regions, rowCount: Int, archive: IWAArchive) {
            self.regions = regions
            self.rowCount = rowCount
            resolver = NumbersStyles.Resolver { archive[$0]?.message }
        }

        var partStyles: [CellStyle] {
            guard regions.hasBodyStyles else { return [] }
            return zip(regions.text, regions.cell).map { resolver.style(text: $0, cell: $1) }
        }

        /// A cell's formatting: its own styles' where it has them, else its
        /// part of the table's, over `base`, which keeps the number format.
        mutating func style(row: Int, column: Int, text: UInt64?, cell: UInt64?, base: CellStyle) -> CellStyle {
            let part = regions.part(row: row, column: column, rowCount: rowCount)
            let text = text ?? regions.text[part]
            let cell = cell ?? regions.cell[part]
            let key = Key(text: text, cell: cell)
            var style = resolved[key] ?? {
                let style = resolver.style(text: text, cell: cell)
                resolved[key] = style
                return style
            }()
            style.numberFormat = base.numberFormat
            return style
        }
    }

    /// Gives the cells of the header rows and columns and the footer rows
    /// that Numbers stores nothing for their part's formatting, which Tables
    /// keeps with each cell: a header's fill reaches across the whole row.
    private mutating func formatHeadersAndFooters(_ formatting: inout Formatting) {
        let regions = formatting.regions
        let rows = worksheet.rowCount, columns = worksheet.columnCount
        let footers = regions.footerRows > 0 ? max(0, rows - regions.footerRows)..<rows : rows..<rows
        var addresses: [CellAddress] = []
        for row in Array(0..<min(regions.headerRows, rows)) + Array(footers) {
            for column in 0..<columns { addresses.append(CellAddress(row: row, column: column)) }
        }
        for column in 0..<min(regions.headerColumns, columns) {
            for row in min(regions.headerRows, rows)..<footers.lowerBound { addresses.append(CellAddress(row: row, column: column)) }
        }
        for address in addresses where storage[address] == nil {
            var cell = worksheet[address]
            cell.style = formatting.style(row: address.row, column: address.column, text: nil, cell: nil, base: cell.style)
            worksheet[address] = cell
        }
    }

    /// The rows and columns hidden by hand, by a filter or by a pivot table.
    /// Those the table's headers mark hidden, as older versions of Numbers
    /// did, are left as they are along with the filtered ones.
    private mutating func readHiddenStates(_ table: ProtobufMessage, archive: IWAArchive) {
        identifiers = NumbersHiddenStates.identifiers(archive[table.message(46)]?.message)
        var hidden = NumbersHiddenStates.hidden(in: table, rows: identifiers.rows, columns: identifiers.columns)
        hidden.lockedRows.formUnion(worksheet.hiddenRows)
        hidden.lockedColumns.formUnion(worksheet.hiddenColumns)
        hidden.rows.subtract(hidden.lockedRows)
        hidden.columns.subtract(hidden.lockedColumns)
        worksheet.hiddenRows = hidden.rows.union(hidden.lockedRows).filter { $0 < worksheet.rowCount }
        worksheet.hiddenColumns = hidden.columns.union(hidden.lockedColumns).filter { $0 < worksheet.columnCount }
        self.hidden = hidden
    }

    // MARK: - Tables of shared values

    /// A `TST.TableDataList`: the strings, rich text and the like that cells
    /// refer to by key.
    private static func dataList<Value>(
        _ reference: ProtobufMessage?, in archive: IWAArchive, value: (ProtobufMessage) -> Value
    ) -> [UInt64: Value] {
        guard let list = archive[reference]?.message else { return [:] }
        var values: [UInt64: Value] = [:]
        for entry in list.messages(3) {
            guard let key = entry.uint(1) else { continue }
            values[key] = value(entry)
        }
        return values
    }

    /// The plain text of a rich text cell, from the text storage its payload
    /// points at.
    private static func text(ofRichTextPayload reference: ProtobufMessage?, in archive: IWAArchive) -> String {
        guard let payload = archive[reference]?.message,
              let storage = archive[payload.message(1)]?.message else { return "" }
        // Paragraphs are divided by a paragraph separator, which a cell
        // shows as a line break.
        return storage.strings(3).joined().replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    // MARK: - Layout

    /// Row heights, column widths and hidden rows and columns, all of which
    /// Numbers records only where they differ from the table's defaults.
    ///
    /// The default column width comes across, since Numbers' columns are
    /// wider than ours and text would otherwise be cut short. The rows
    /// Numbers leaves unsized are fitted to their text there, which
    /// `fitRows(to:)` does once the table's drawable is known.
    private mutating func readHeaders(_ store: ProtobufMessage, table: ProtobufMessage, archive: IWAArchive) {
        let defaultWidth = table.double(17) ?? 0
        let rowBuckets = store.message(1)?.messages(2).compactMap { archive[$0]?.message } ?? []

        for header in rowBuckets.flatMap({ $0.messages(2) }) {
            guard let row = header.int(1), row < worksheet.rowCount else { continue }
            if let height = header.float(2), height > 0 { worksheet.rowHeights[row] = Double(height) }
            if (header.int(3) ?? 0) != 0 { worksheet.hiddenRows.insert(row) }
        }

        for header in archive[store.message(2)]?.message.messages(2) ?? [] {
            guard let column = header.int(1), column < worksheet.columnCount else { continue }
            if let width = header.float(2), width > 0 { worksheet.columnWidths[column] = Double(width) }
            if (header.int(3) ?? 0) != 0 { worksheet.hiddenColumns.insert(column) }
        }
        if defaultWidth > 0 {
            for column in 0..<worksheet.columnCount
            where worksheet.columnWidths[column] == nil && defaultWidth != Worksheet.defaultColumnWidth {
                worksheet.columnWidths[column] = defaultWidth
            }
        }
    }

    /// Merged regions, packed as a column in the high half of a word and a
    /// row in the low half, for the origin and the size alike.
    private static func mergedRanges(_ store: ProtobufMessage, in archive: IWAArchive) -> [CellRange] {
        guard let map = archive[store.message(13)]?.message else { return [] }
        return map.messages(1).compactMap { range in
            guard let origin = range.message(1)?.uint(1), let size = range.message(2)?.uint(1) else { return nil }
            let row = Int(origin & 0xFFFF), column = Int(origin >> 16)
            let rows = Int(size & 0xFFFF), columns = Int(size >> 16)
            guard rows > 0, columns > 0, rows * columns > 1 else { return nil }
            return CellRange(
                start: CellAddress(row: row, column: column),
                end: CellAddress(row: row + rows - 1, column: column + columns - 1)
            )
        }
    }
}

extension NumbersSource {
    /// Rows per tile when a table doesn't say.
    public static let defaultTileSize = 256
    /// Rows' height when neither they nor their table say, in points.
    public static let defaultRowHeight = 20.0

    /// The name of the worksheet each table became, by the UUID formulas
    /// know the table by.
    public static func sheetNames(of workbook: Workbook, tables: [Worksheet.ID: Table]) -> [MergeOwners.UUID: String] {
        var names: [MergeOwners.UUID: String] = [:]
        for sheet in workbook.sheets {
            if let uuid = tables[sheet.id]?.uuid { names[uuid] = sheet.name }
        }
        return names
    }

    /// The worksheets made from the tables on the same Numbers sheet as the
    /// one `id` was, in order — empty when that table has the sheet to
    /// itself.
    public func worksheets(sharingSheetWith id: Worksheet.ID, in workbook: Workbook) -> [Worksheet] {
        guard let table = tables[id], table.sharesSheet, let sheet = table.sheetIdentifier else { return [] }
        return workbook.sheets.filter { tables[$0.id]?.sheetIdentifier == sheet }
    }
}

/// Merged cells as recent versions of Numbers record them: not with the
/// table, but as ranges the calculation engine tracks for a "merge owner",
/// which refers to the table through two levels of identifiers.
public struct MergeOwners: Sendable {
    /// The UUID identifying an owner across the document, which some
    /// messages spell as a `TSP.UUID`, two 64-bit halves, and others as a
    /// `TSP.CFUUIDArchive`, four 32-bit words.
    public struct UUID: Hashable, Sendable {
        public var lower: UInt64
        public var upper: UInt64

        public init(lower: UInt64, upper: UInt64) {
            self.lower = lower
            self.upper = upper
        }

        public init?(_ message: ProtobufMessage?) {
            guard let message, let lower = message.uint(1), let upper = message.uint(2) else { return nil }
            self.lower = lower
            self.upper = upper
        }

        public init?(words message: ProtobufMessage?) {
            guard let message else { return nil }
            let words = (2...5).map { message.uint($0) ?? 0 }
            lower = words[1] << 32 | words[0]
            upper = words[3] << 32 | words[2]
        }
    }

    /// The kinds of owner, a `TSCE.FormulaOwnerDependenciesArchive`'s field 3.
    public enum OwnerKind {
        public static let table = 1
        public static let merge = 5
        public static let haunted = 35
    }

    /// Each table's stand-in owner, which is what its haunted owner names,
    /// mapped to the base owner merge ranges refer to.
    private var baseOwners: [UUID: UUID] = [:]
    private var rangesByOwner: [UUID: [CellRange]] = [:]

    public init(archive: IWAArchive) {
        // Ranges name their owner by a number internal to the engine; the
        // engine's map turns it back into the owner's UUID.
        var owners: [UInt64: UUID] = [:]
        let engine = archive.identifiers(ofType: NumbersReader.ObjectType.calculationEngine).first
        let tracker = engine.flatMap { archive[$0] }?.message.message(2)
        for entry in tracker?.message(3)?.messages(1) ?? [] {
            if let internalID = entry.uint(1), let uuid = UUID(words: entry.message(2)) { owners[internalID] = uuid }
        }

        for identifier in archive.identifiers(ofType: NumbersReader.ObjectType.formulaOwnerDependencies) {
            guard let dependencies = archive[identifier]?.message else { continue }
            switch dependencies.int(3) {
            case OwnerKind.haunted:
                if let owner = UUID(dependencies.message(1)), let base = UUID(dependencies.message(12)) {
                    baseOwners[owner] = base
                }
            case OwnerKind.merge:
                for dependency in dependencies.message(5)?.messages(2) ?? [] {
                    guard let reference = dependency.message(4),
                          let owner = reference.uint(1).flatMap({ owners[$0] }),
                          let range = reference.message(2),
                          let top = range.int(2), let left = range.int(1),
                          let bottom = range.int(4), let right = range.int(3),
                          bottom >= top, right >= left, bottom > top || right > left else { continue }
                    let cellRange = CellRange(
                        start: CellAddress(row: top, column: left),
                        end: CellAddress(row: bottom, column: right)
                    )
                    if !(rangesByOwner[owner]?.contains(cellRange) ?? false) {
                        rangesByOwner[owner, default: []].append(cellRange)
                    }
                }
            default:
                break
            }
        }
    }

    /// The UUID formulas know a `TST.TableModelArchive` by: the base owner
    /// its haunted owner stands in for.
    public func tableUUID(of table: ProtobufMessage) -> UUID? {
        UUID(table.message(84)?.message(1)).flatMap { baseOwners[$0] }
    }

    /// The merged ranges of a `TST.TableModelArchive`.
    public func ranges(for table: ProtobufMessage) -> [CellRange] {
        guard let base = tableUUID(of: table) else { return [] }
        return rangesByOwner[base] ?? []
    }
}
