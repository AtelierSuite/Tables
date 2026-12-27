import Foundation

/// A name a workbook binds to a formula, as `<definedNames>` declares it.
///
/// The definition is an arbitrary formula — most often an absolute range such
/// as `Sheet1!$A$2:$A$10`, but a constant or a whole expression is just as
/// legal, so it is stored as text and parsed only when something asks for it.
public struct DefinedName: Hashable, Sendable {
    /// Excel matches names case-insensitively. The original spelling is kept
    /// anyway: it is what the file and the formula bar show.
    public var name: String
    /// The definition, stored without a leading `=`, like a cell's formula.
    public var formula: String
    /// The sheet the name is scoped to. `nil` is workbook scope, which is what
    /// a `<definedName>` without a `localSheetId` means. The file identifies
    /// the sheet by position, but positions move when sheets are added,
    /// deleted or dragged, and a scope that drifts would quietly answer the
    /// wrong sheet's formulas — so the binding is to the sheet itself.
    public var scope: Worksheet.ID?
    /// A name the file asks to keep out of sight, as add-ins and Excel's own
    /// features leave behind. It still works in formulas, and is written back
    /// hidden, but is not offered for editing.
    public var isHidden: Bool

    public init(name: String, formula: String, scope: Worksheet.ID?, isHidden: Bool = false) {
        self.name = name
        self.formula = formula
        self.scope = scope
        self.isHidden = isHidden
    }

    /// Excel keeps its own entries — print areas, filter ranges — in the same
    /// list under a reserved prefix. They are never usable inside a formula.
    public var isBuiltIn: Bool { name.lowercased().hasPrefix(Self.builtInPrefix) }

    public static let builtInPrefix = "_xlnm."
}

/// Something a workbook carries that Tables can show but not edit.
///
/// The distinction the user cares about is not which OOXML part it lives in
/// but whether saving keeps it, so these name features, not file structure.
public enum UnsupportedFeature: String, CaseIterable, Hashable, Sendable, Comparable {
    case conditionalFormatting
    case dataValidation
    case autoFilter
    case frozenPanes
    case sheetProtection
    case printSetup
    case comments
    case hyperlinks
    case tables
    case chartsAndImages
    case sparklines
    case pivotTables
    case slicers
    case documentProperties
    case macros
    /// Excel's custom views: named sets of view and print settings.
    case customViews
    /// Objects embedded from other apps, such as a Word document.
    case embeddedObjects
    /// A Numbers table's formatting, kept but not editable, where the table
    /// has no list of styles for changes to go in.
    case formatting
    /// A Numbers document's fonts, borders and the like, kept but not
    /// editable.
    case fontsAndBorders
    /// The text formatting of a Numbers cell holding rich text, whose runs
    /// of text are formatted on their own.
    case richTextFormatting
    /// A Numbers table's categories.
    case categories
    /// Formulas Tables can't read, or works out differently, so keeps the
    /// result the file had.
    case unreadFormulas
    /// Formulas that read cells in other workbooks.
    case externalLinks
    /// Connections to outside data and the queries that refresh from them.
    case dataConnections
    /// Add-ins that run inside Excel's task panes.
    case addIns
    /// Scenarios, consolidation sources and watched cells.
    case whatIfAnalysis
    /// The Power Pivot data model.
    case dataModel
    /// Pictures placed in cells, and linked data types.
    case cellPictures
    /// Rows past `Worksheet.maximumRowCount` or columns past `maximumColumnCount`.
    case cellsBeyondSheetLimits
    /// Formulas of a legacy workbook that could only be read as their results.
    case formulasAsValues

    public var label: String {
        switch self {
        case .conditionalFormatting: return String(localized: "UnsupportedFeature.ConditionalFormatting", bundle: .engine)
        case .dataValidation: return String(localized: "UnsupportedFeature.DataValidation", bundle: .engine)
        case .autoFilter: return String(localized: "UnsupportedFeature.AutoFilter", bundle: .engine)
        case .frozenPanes: return String(localized: "UnsupportedFeature.FrozenPanes", bundle: .engine)
        case .sheetProtection: return String(localized: "UnsupportedFeature.SheetProtection", bundle: .engine)
        case .printSetup: return String(localized: "UnsupportedFeature.PrintSetup", bundle: .engine)
        case .comments: return String(localized: "UnsupportedFeature.Comments", bundle: .engine)
        case .hyperlinks: return String(localized: "UnsupportedFeature.Hyperlinks", bundle: .engine)
        case .tables: return String(localized: "UnsupportedFeature.Tables", bundle: .engine)
        case .chartsAndImages: return String(localized: "UnsupportedFeature.ChartsAndImages", bundle: .engine)
        case .sparklines: return String(localized: "UnsupportedFeature.Sparklines", bundle: .engine)
        case .pivotTables: return String(localized: "UnsupportedFeature.PivotTables", bundle: .engine)
        case .slicers: return String(localized: "UnsupportedFeature.Slicers", bundle: .engine)
        case .documentProperties: return String(localized: "UnsupportedFeature.DocumentProperties", bundle: .engine)
        case .macros: return String(localized: "UnsupportedFeature.Macros", bundle: .engine)
        case .customViews: return String(localized: "UnsupportedFeature.CustomViews", bundle: .engine)
        case .embeddedObjects: return String(localized: "UnsupportedFeature.EmbeddedObjects", bundle: .engine)
        case .formatting: return String(localized: "UnsupportedFeature.Formatting", bundle: .engine)
        case .fontsAndBorders: return String(localized: "UnsupportedFeature.FontsAndBorders", bundle: .engine)
        case .richTextFormatting: return String(localized: "UnsupportedFeature.RichTextFormatting", bundle: .engine)
        case .categories: return String(localized: "UnsupportedFeature.Categories", bundle: .engine)
        case .unreadFormulas: return String(localized: "UnsupportedFeature.UnreadFormulas", bundle: .engine)
        case .externalLinks: return String(localized: "UnsupportedFeature.ExternalLinks", bundle: .engine)
        case .dataConnections: return String(localized: "UnsupportedFeature.DataConnections", bundle: .engine)
        case .addIns: return String(localized: "UnsupportedFeature.AddIns", bundle: .engine)
        case .whatIfAnalysis: return String(localized: "UnsupportedFeature.WhatIfAnalysis", bundle: .engine)
        case .dataModel: return String(localized: "UnsupportedFeature.DataModel", bundle: .engine)
        case .cellPictures: return String(localized: "UnsupportedFeature.CellPictures", bundle: .engine)
        case .cellsBeyondSheetLimits: return String(localized: "UnsupportedFeature.CellsBeyondSheetLimits", bundle: .engine)
        case .formulasAsValues: return String(localized: "UnsupportedFeature.FormulasAsValues", bundle: .engine)
        }
    }

    /// Ordered by declaration so a notice always lists features the same way.
    public static func < (lhs: UnsupportedFeature, rhs: UnsupportedFeature) -> Bool {
        guard let left = allCases.firstIndex(of: lhs), let right = allCases.firstIndex(of: rhs) else {
            return lhs.rawValue < rhs.rawValue
        }
        return left < right
    }
}

/// What a file was found to contain that Tables cannot edit, split by whether
/// saving will keep it.
public struct UnsupportedFeatureReport: Hashable, Sendable {
    /// Written back byte-for-byte exactly as the file had it.
    public private(set) var preserved: Set<UnsupportedFeature> = []
    /// Found, but gone the moment the user saves.
    public private(set) var lost: Set<UnsupportedFeature> = []

    public init(preserved: Set<UnsupportedFeature> = [], lost: Set<UnsupportedFeature> = []) {
        self.preserved = preserved
        self.lost = lost
    }

    public var isEmpty: Bool { preserved.isEmpty && lost.isEmpty }

    /// Records a sighting. A feature that is lost anywhere is reported as lost:
    /// telling someone their comments are safe when one sheet's are not is
    /// worse than saying nothing.
    public mutating func record(_ feature: UnsupportedFeature, isPreserved: Bool) {
        guard isPreserved else {
            preserved.remove(feature)
            lost.insert(feature)
            return
        }
        guard !lost.contains(feature) else { return }
        preserved.insert(feature)
    }

    /// Plain wording for the notice shown when such a document opens.
    public var noticeMessage: String {
        // Languages that do not separate list items with a comma get their own
        // separator, so a translated notice reads as a list in that language.
        let separator = String(localized: "Common.ListSeparator", bundle: .engine)
        var lines: [String] = []
        if !preserved.isEmpty {
            lines.append(String(
                format: String(localized: "UnsupportedFeature.Notice.Preserved", bundle: .engine),
                preserved.sorted().map(\.label).joined(separator: separator)
            ))
        }
        if !lost.isEmpty {
            lines.append(String(
                format: String(localized: "UnsupportedFeature.Notice.Lost", bundle: .engine),
                lost.sorted().map(\.label).joined(separator: separator)
            ))
        }
        return lines.joined(separator: "\n\n")
    }
}

/// The raw XML of an element Tables does not model, kept so that opening and
/// saving a file does not delete it.
///
/// Both the parts this appears in — `<worksheet>` and `<styleSheet>` — fix the
/// order of their children by schema, so the name is what decides where the
/// fragment goes back in.
public struct PreservedElement: Hashable, Sendable {
    public var name: String
    /// The fragment itself, namespace declarations and all.
    public var xml: String

    /// Worksheet children that name a relationship id rather than carrying
    /// their target inline. They are only meaningful while the sheet's own
    /// `_rels` part survives alongside them, and a dangling id is what makes
    /// Excel offer to repair a file.
    public static let relationshipDependentNames: Set<String> = [
        "hyperlinks", "legacyDrawing", "legacyDrawingHF", "controls", "tableParts", "drawing",
    ]

    public var needsSheetRelationships: Bool { Self.relationshipDependentNames.contains(name) }

    /// An `<extLst>` without the slicers named by `ids`, and without its
    /// slicer list once that is empty.
    public func removingSlicers(withIDs ids: Set<String>) -> PreservedElement? {
        guard name == "extLst", xml.contains("slicerList"),
              let root = try? XMLLite.parse(Data(xml.utf8)) else { return self }
        for ext in root.children(named: "ext") {
            guard let list = ext.firstChild(named: "slicerList") else { continue }
            for slicer in list.children(named: "slicer") where ids.contains(slicer.attribute("id") ?? "") {
                list.removeChild(slicer)
            }
            if list.children.isEmpty { root.removeChild(ext) }
        }
        guard !root.children.isEmpty, let xml = XMLLite.serialize(root) else { return nil }
        return PreservedElement(name: name, xml: xml)
    }

    /// The `<extLst>` entries that name their parts by sheet relationship.
    static let relationshipListNames: Set<String> = ["slicerList", "timelineRefs"]

    /// The fragment as it can stand on a sheet whose `_rels` part is gone:
    /// nil when all of it names relationships, and an `<extLst>` without the
    /// slicer and timeline lists, which name their parts by relationship.
    public var withoutSheetRelationships: PreservedElement? {
        if needsSheetRelationships { return nil }
        return removingExtensions(holding: Self.relationshipListNames)
    }

    /// An `<extLst>` without its timeline list.
    public var withoutTimelines: PreservedElement? { removingExtensions(holding: ["timelineRefs"]) }

    private func removingExtensions(holding names: Set<String>) -> PreservedElement? {
        guard name == "extLst", names.contains(where: xml.contains),
              let root = try? XMLLite.parse(Data(xml.utf8)) else { return self }
        for ext in root.children(named: "ext") where ext.children.contains(where: { names.contains($0.name) }) {
            root.removeChild(ext)
        }
        guard !root.children.isEmpty, let xml = XMLLite.serialize(root) else { return nil }
        return PreservedElement(name: name, xml: xml)
    }
}

/// The parts of `xl/metadata.xml` that give cells their rich values, such as
/// pictures placed in cells, kept as the file wrote them.
public struct ValueMetadata: Hashable, Sendable {
    /// Every `<metadataType>`, in order: a block's `t` counts from 1 in this list.
    public var types: [String]
    /// The names of those types, in the same order.
    public var typeNames: [String]
    /// Each `<futureMetadata>` but the dynamic-array one, which Tables writes itself.
    public var futureMetadata: [String]
    public var metadataStrings: String?
    public var mdxMetadata: String?
    /// The `<valueMetadata>` element.
    public var blocks: String
    /// How many blocks it holds, so a `vm` past them is never written.
    public var blockCount: Int

    public init(types: [String], typeNames: [String], futureMetadata: [String], blocks: String, blockCount: Int) {
        self.types = types
        self.typeNames = typeNames
        self.futureMetadata = futureMetadata
        self.blocks = blocks
        self.blockCount = blockCount
    }
}

/// An `<ext>` of `xl/workbook.xml` carried through a save: the timeline caches'
/// declarations, the data model's, and others Tables does not write itself.
public struct WorkbookExtension: Hashable, Sendable {
    public var uri: String
    public var xml: String
    /// The parts it names, by the relationship id the file used.
    public var targets: [String: String]

    public init(uri: String, xml: String, targets: [String: String]) {
        self.uri = uri
        self.xml = xml
        self.targets = targets
    }

    static let relationshipsNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The extension with each relationship id it names replaced by the id its
    /// part is now written under, or nil when one of those parts is not.
    public func xml(relationshipIDs: [String: String]) -> String? {
        guard !targets.isEmpty else { return xml }
        guard let root = try? XMLLite.parse(Data(xml.utf8)) else { return nil }
        var complete = true
        func renumber(_ element: XMLElement) {
            for (key, value) in element.qualifiedAttributes where key.contains(":") && !key.hasPrefix("xmlns") {
                let prefix = String(key.prefix { $0 != ":" })
                guard element.sourceNamespaceBinding(forPrefix: prefix) == Self.relationshipsNamespace else { continue }
                guard let id = targets[value].flatMap({ relationshipIDs[$0] }) else {
                    complete = false
                    continue
                }
                element.setAttribute(String(key.drop { $0 != ":" }.dropFirst()), id)
            }
            element.children.forEach(renumber)
        }
        renumber(root)
        return complete ? XMLLite.serialize(root, inheritedNamespaces: ["r": Self.relationshipsNamespace]) : nil
    }
}

/// One entry of a `_rels` part, kept as the file wrote it.
///
/// The identifier is deliberately absent: relationship ids are only meaningful
/// within one part, and the ones we re-emit are renumbered around our own.
public struct PreservedRelationship: Hashable, Sendable {
    public var type: String
    public var target: String
    /// `"External"` for a target outside the package, absent otherwise.
    public var targetMode: String?

    public init(type: String, target: String, targetMode: String? = nil) {
        self.type = type
        self.target = target
        self.targetMode = targetMode
    }
}

/// The pieces of an opened package that Tables does not generate and carries
/// through a save untouched.
public struct PreservedPackage: Hashable, Sendable {
    /// Retained ZIP entries, keyed by their path in the package.
    public var parts: [String: Data] = [:]
    /// `<Default>` content types, keyed by extension, that retained parts need.
    public var contentTypeDefaults: [String: String] = [:]
    /// `<Override>` content types, keyed by the absolute part name.
    public var contentTypeOverrides: [String: String] = [:]
    /// Entries to re-emit in `_rels/.rels` beside the one we generate.
    public var rootRelationships: [PreservedRelationship] = []
    /// Entries to re-emit in `xl/_rels/workbook.xml.rels`.
    public var workbookRelationships: [PreservedRelationship] = []
    /// Whole `_rels` parts for individual sheets, kept verbatim because the
    /// sheet XML we also preserve refers to their ids by name. Keyed by sheet
    /// rather than by path: a sheet's position, and so its file name, moves.
    public var sheetRelationshipParts: [Worksheet.ID: Data] = [:]
    /// Children of `xl/styles.xml` we regenerate around rather than rewrite.
    /// Differential formats especially: preserved conditional formatting names
    /// them by position, so dropping them would leave every rule pointing at a
    /// table that is no longer there.
    public var styleSheetElements: [PreservedElement] = []
    /// The kept external link parts, in the order formulas number them: `[1]` is the first.
    public var externalLinkPaths: [String] = []
    /// Entries of the workbook's `<extLst>` written back as they were read.
    public var workbookExtensions: [WorkbookExtension] = []
    /// What cells' `vm` attributes point at: the pictures placed in cells.
    public var valueMetadata: ValueMetadata?

    public var isEmpty: Bool {
        parts.isEmpty && sheetRelationshipParts.isEmpty && styleSheetElements.isEmpty && workbookExtensions.isEmpty
            && valueMetadata == nil
    }

    public static let macroProjectRelationshipType = "http://schemas.microsoft.com/office/2006/relationships/vbaProject"

    /// The package path of the compiled macro project, when one was kept.
    public var macroProjectPath: String? {
        workbookRelationships.lazy
            .filter { $0.type == Self.macroProjectRelationshipType && $0.targetMode != "External" }
            .map { XLSXReader.PackagePreservation.absolutePath($0.target, relativeTo: "xl") }
            .first { parts[$0] != nil }
    }

    /// The same package with the macros taken out, for saving to a format
    /// that cannot hold them: an `.xlsx` that declares a macro project is one
    /// Excel refuses to open at all.
    public func removingMacros() -> PreservedPackage {
        var package = self
        // The parts themselves, and the `_rels` naming their signatures.
        let dropped = parts.keys.filter { $0.hasPrefix("xl/vbaProject") || $0.hasPrefix("xl/_rels/vbaProject") }
        for path in dropped {
            package.parts[path] = nil
            package.contentTypeOverrides["/" + path] = nil
        }
        package.workbookRelationships.removeAll { $0.type == Self.macroProjectRelationshipType }
        return package
    }
}

/// A collection of worksheets — the whole document.
public struct Workbook: Hashable, Sendable {
    public var sheets: [Worksheet]
    public var definedNames: [DefinedName]
    /// Package parts carried through from the file this workbook was read from.
    public var preservedPackage = PreservedPackage()
    /// What that file used that we cannot edit, for the notice shown on open.
    public var unsupportedFeatures = UnsupportedFeatureReport()
    /// Title, author and the rest, as `docProps` holds them.
    public var documentProperties = DocumentProperties()
    /// The theme's six accent colours, as six-digit RGB. Chart series without
    /// a colour of their own take these in turn, exactly as Excel draws them.
    public var themeAccentColors = ThemeColorScheme.office.accentColors
    /// The file's tables, so structured references in formulas resolve.
    public var tables: [TableDefinition] = []
    /// The file's PivotTables, read from the parts kept for a save.
    public var pivotTables: [PivotTable] = []
    /// The caches those PivotTables summarize: their fields and records.
    public var pivotCaches: [PivotCache] = []
    /// The caches of the file's slicers.
    public var slicerCaches: [SlicerCache] = []
    /// The named cell styles, in file order. Normal comes first when present.
    public var cellStyles: [NamedCellStyle] = []
    /// Sheets laid out together as tables on one page; see `SheetCanvas`.
    /// A sheet on none of them is a grid of its own.
    public var canvases: [SheetCanvas] = []
    /// The name the macros know the workbook by, `ThisWorkbook` unless the
    /// file renamed it. Like a sheet's, it binds the workbook to its module.
    public var codeName: String?
    /// Calculation, protection and window settings carried through from the
    /// file's workbook part.
    public var settings = WorkbookSettings()
    var calculationMemo = CalculationMemoBox()

    /// Whether the file came with macros that a save can carry through.
    public var hasMacros: Bool { preservedPackage.macroProjectPath != nil }

    /// The compiled macro project, `vbaProject.bin`, exactly as it was read.
    public var macroProject: Data? { preservedPackage.macroProjectPath.flatMap { preservedPackage.parts[$0] } }

    public init(sheets: [Worksheet], definedNames: [DefinedName] = []) {
        self.sheets = sheets.isEmpty ? [Worksheet(name: Workbook.defaultSheetName(1))] : sheets
        self.definedNames = definedNames
    }

    public init() {
        self.init(sheets: [Worksheet(name: Workbook.defaultSheetName(1))])
    }

    /// "Sheet 3" in the user's language, for sheets the app names itself.
    public static func defaultSheetName(_ position: Int) -> String {
        String(format: String(localized: "Workbook.Sheet.DefaultName", bundle: .engine), position)
    }

    /// The definition a formula living on `sheetID` sees for `name`.
    ///
    /// A name scoped to that sheet wins over a workbook-scoped one spelled the
    /// same way, and a name scoped to any *other* sheet is invisible: matching
    /// it would let one sheet's private definition answer another sheet's
    /// formula. Excel's own `_xlnm.` entries never resolve.
    public func definedName(_ name: String, visibleFrom sheetID: Worksheet.ID?) -> DefinedName? {
        let matches = definedNames.filter {
            !$0.isBuiltIn && $0.name.compare(name, options: .caseInsensitive) == .orderedSame
        }
        if let sheetID, let scoped = matches.first(where: { $0.scope == sheetID }) {
            return scoped
        }
        return matches.first { $0.scope == nil }
    }

    public subscript(sheetID: Worksheet.ID) -> Worksheet? {
        get { sheets.first { $0.id == sheetID } }
        set {
            guard let newValue, let index = sheets.firstIndex(where: { $0.id == sheetID }) else { return }
            sheets[index] = newValue
        }
    }

    /// The sheets a user can actually reach — what the tab strip shows.
    public var visibleSheets: [Worksheet] { sheets.filter { !$0.isHidden } }

    /// Hides or reveals a sheet. Hiding the last visible one fails: Excel
    /// requires at least one, and a workbook without it opens to nothing.
    /// A very hidden sheet is kept off the list offered to unhide.
    @discardableResult
    public mutating func setSheet(_ sheetID: Worksheet.ID, hidden: Bool, veryHidden: Bool = false) -> Bool {
        guard let index = index(of: sheetID) else { return false }
        if sheets[index].isHidden != hidden, hidden, visibleSheets.count <= 1 { return false }
        sheets[index].isHidden = hidden
        sheets[index].isVeryHidden = hidden && veryHidden
        return true
    }

    public func index(of sheetID: Worksheet.ID) -> Int? {
        sheets.firstIndex { $0.id == sheetID }
    }

    public func sheet(named name: String) -> Worksheet? {
        sheets.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// The sheet at `index`, clamped. Delimited formats hold a single sheet, so
    /// every export path has to choose one, and none of them can be sure the
    /// index it remembered survived a sheet being deleted. A workbook always
    /// keeps at least one sheet, so there is always something to return.
    public func sheet(at index: Int) -> Worksheet {
        sheets[min(max(0, index), sheets.count - 1)]
    }

    /// A sheet name Excel accepts that doesn't collide with any existing sheet.
    public func uniqueSheetName(basedOn candidate: String) -> String {
        let base = Worksheet.sanitizedName(candidate)
        guard sheet(named: base) != nil else { return base }

        var suffix = 2
        while true {
            // The suffix has to fit inside the length limit too, so trim the
            // stem rather than overrun it.
            let tail = " \(suffix)"
            let stem = String(base.prefix(Worksheet.maximumNameLength - tail.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = stem + tail
            if sheet(named: candidate) == nil { return candidate }
            suffix += 1
        }
    }

    public mutating func addSheet(named name: String? = nil, at index: Int? = nil) -> Worksheet.ID {
        let resolved = uniqueSheetName(basedOn: name ?? Workbook.defaultSheetName(sheets.count + 1))
        let sheet = Worksheet(name: resolved)
        sheets.insert(sheet, at: min(max(0, index ?? sheets.count), sheets.count))
        return sheet.id
    }

    public mutating func duplicateSheet(_ sheetID: Worksheet.ID) -> Worksheet.ID? {
        guard let index = index(of: sheetID) else { return nil }
        var copy = sheets[index]
        copy.id = UUID()
        copy.name = uniqueSheetName(basedOn: sheets[index].name + " Copy")
        // Code names are unique, and the original's document module stays
        // with the original.
        copy.codeName = nil
        copy.fileSheetID = nil
        // Excel points a copied sheet's charts at the copy's own cells.
        for chart in copy.charts.indices {
            copy.charts[chart].id = UUID()
            // Series keep their ids: they only need to be unique within a
            // chart, and they are how a save matches them to the file's XML.
            copy.charts[chart].retarget(from: sheetID, to: copy.id)
        }
        // The copy's controls get no `ctrlProps` parts of their own; the
        // original's stay the original's.
        for control in copy.formControls.indices {
            copy.formControls[control].source.propertiesPart = nil
            if copy.formControls[control].linkedCell?.sheetID == sheetID { copy.formControls[control].linkedCell?.sheetID = copy.id }
            if copy.formControls[control].listRange?.sheetID == sheetID { copy.formControls[control].listRange?.sheetID = copy.id }
        }
        sheets.insert(copy, at: index + 1)
        return copy.id
    }

    /// Removes a sheet unless it is the only one left.
    @discardableResult
    public mutating func removeSheet(_ sheetID: Worksheet.ID) -> Bool {
        guard sheets.count > 1, let index = index(of: sheetID) else { return false }
        // Charts elsewhere that read from the sheet keep the values they were
        // showing, as Excel's do once their source is gone.
        let snapshot = self
        for sheet in sheets.indices where sheet != index {
            for chart in sheets[sheet].charts.indices {
                for series in sheets[sheet].charts[chart].series.indices {
                    let visibleOnly = sheets[sheet].charts[chart].plotsVisibleCellsOnly
                    func detach(_ source: inout ChartSource) {
                        guard source.reference?.sheetID == sheetID else { return }
                        source.cache = source.cells(in: snapshot, visibleOnly: visibleOnly).map(\.value)
                        source.reference = nil
                    }
                    detach(&sheets[sheet].charts[chart].series[series].name)
                    detach(&sheets[sheet].charts[chart].series[series].categories)
                    detach(&sheets[sheet].charts[chart].series[series].values)
                }
            }
        }
        sheets.remove(at: index)
        pruneCanvases()
        // Deleting the only visible sheet would leave the strip empty.
        if visibleSheets.isEmpty { sheets[0].isHidden = false }
        return true
    }

    public mutating func moveSheet(_ sheetID: Worksheet.ID, to destination: Int) {
        guard let index = index(of: sheetID) else { return }
        let sheet = sheets.remove(at: index)
        sheets.insert(sheet, at: min(max(0, destination), sheets.count))
        // A canvas's sheets move as one, around the one carried.
        if let canvas = canvas(containing: sheetID) {
            let members = canvas.tables.map(\.sheetID)
            let moved = members.compactMap { id in sheets.first { $0.id == id } }
            let others = sheets.filter { !canvas.contains($0.id) }
            let at = sheets[..<(self.index(of: sheetID) ?? 0)].filter { !canvas.contains($0.id) }.count
            sheets = Array(others[..<at]) + moved + Array(others[at...])
        }
        // A sheet let go in the middle of another canvas goes after it.
        for canvas in canvases where !canvas.contains(sheetID) { keepCanvasTogether(canvas) }
    }

    public mutating func renameSheet(_ sheetID: Worksheet.ID, to name: String) {
        guard let index = index(of: sheetID) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != sheets[index].name else { return }
        var candidate = self
        candidate.sheets.remove(at: index)
        let previous = sheets[index].name
        let updated = candidate.uniqueSheetName(basedOn: trimmed)
        guard updated != previous else { return }
        sheets[index].name = updated
        let names = [previous.lowercased(): updated]
        func rename(_ formula: String) -> String {
            guard formula.contains("!") else { return formula }
            return FormulaNameRewriter.rewrite(formula, sheets: names, tables: [:])
        }
        for i in sheets.indices {
            for (address, cell) in sheets[i].cells {
                guard let formula = cell.formula else { continue }
                let rewritten = rename(formula)
                if rewritten != formula {
                    sheets[i].cells[address]?.formula = rewritten
                    if cell.savedResultInputs != nil, cell.savedResultInputs != Cell.invalidatedInputs {
                        sheets[i].cells[address]?.savedResultInputs = Cell.unverifiedInputs
                    }
                }
            }
            for j in sheets[i].conditionalRules.indices {
                sheets[i].conditionalRules[j].formulas = sheets[i].conditionalRules[j].formulas.map(rename)
            }
            for j in sheets[i].dataValidations.indices {
                sheets[i].dataValidations[j].formula1 = sheets[i].dataValidations[j].formula1.map(rename)
                sheets[i].dataValidations[j].formula2 = sheets[i].dataValidations[j].formula2.map(rename)
            }
        }
        for i in definedNames.indices { definedNames[i].formula = rename(definedNames[i].formula) }
        for i in tables.indices {
            for j in tables[i].columnDetails.indices {
                tables[i].columnDetails[j].calculatedFormula = tables[i].columnDetails[j].calculatedFormula.map(rename)
            }
        }
        for i in pivotCaches.indices {
            if case .worksheet(let sheet?, let reference, let name) = pivotCaches[i].source,
               sheet.caseInsensitiveCompare(previous) == .orderedSame {
                pivotCaches[i].source = .worksheet(sheet: updated, reference: reference, name: name)
            }
        }
        recalculate()
    }
}
