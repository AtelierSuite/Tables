import Foundation
import TablesEngine
import UniformTypeIdentifiers

extension UTType {
    /// The Office Open XML workbook type, declared by the system.
    static let openXMLWorkbook = UTType("org.openxmlformats.spreadsheetml.sheet") ?? .data
    /// The `.xlsm` workbook, which may carry macros. It does not conform to
    /// the plain workbook type, so it is asked about in its own right.
    static let macroEnabledWorkbook = UTType("org.openxmlformats.spreadsheetml.sheet.macroenabled") ?? .data
    /// A Numbers document saved as a single file, as Numbers saves by default.
    /// Imported rather than looked up, so that a system without Numbers'
    /// declarations can't leave it falling back on a type everything matches.
    static let numbersDocument = UTType(importedAs: "com.apple.iwork.numbers.sffnumbers")
    /// A Numbers document saved as a package, as older versions saved them.
    static let numbersPackage = UTType(importedAs: "com.apple.iwork.numbers.numbers")
    static let workbookTemplate = UTType(importedAs: "org.openxmlformats.spreadsheetml.template")
    static let macroEnabledWorkbookTemplate = UTType(importedAs: "org.openxmlformats.spreadsheetml.template.macroenabled")
    static let openDocumentSpreadsheet = UTType(importedAs: "org.oasis-open.opendocument.spreadsheet")
    static let binaryWorkbook = UTType(importedAs: "com.microsoft.excel.xlsb")
    static let legacyWorkbook = UTType(importedAs: "com.microsoft.excel.xls")
}

/// What a file Tables opens holds, and how it is read and written: an entire
/// workbook, from `.xlsx`, `.xlsm` or `.csv`, or imported from Numbers, a
/// template, `.ods` or `.xls`.
///
/// Both apps' documents keep one of these, so a file opens and saves the same
/// way on the iPhone, the iPad and the Mac.
struct WorkbookFile {
    /// Kinds that are read but never written: a file of one stays as it was.
    static let importedContentTypes: [UTType] = [
        .workbookTemplate, .macroEnabledWorkbookTemplate, .openDocumentSpreadsheet, .legacyWorkbook, .binaryWorkbook
    ]
    static let readableContentTypes: [UTType] = [
        .openXMLWorkbook, .macroEnabledWorkbook, .commaSeparatedText, .tabSeparatedText,
        .numbersDocument, .numbersPackage
    ] + importedContentTypes
    static let writableContentTypes: [UTType] = readableContentTypes

    var workbook: Workbook
    /// Whether the file is delimited text, which keeps values but no styling,
    /// so formatting applied to it would be thrown away on save. Settable
    /// because the file can be converted into a workbook while open.
    var isPlainText: Bool
    /// Whether the file is an `.xlsm`, the only kind that keeps macros.
    var isMacroEnabled: Bool
    /// The Numbers document the workbook was read from, which saving
    /// patches with the workbook's changes. Nil for any other kind of file.
    let numbersSource: NumbersSource?

    /// The password the file is locked with on save. Nil for one that isn't.
    var password: String?
    /// The file as it was read, while it is one that can't be written back:
    /// locked and not yet opened, or of a kind Tables only reads.
    private(set) var original: Data?
    private(set) var isLocked = false
    private var isReadOnlyKind = false

    /// Whether the file is of a kind Tables only reads, so nothing changes
    /// until it is saved as a workbook.
    var isImported: Bool { isReadOnlyKind && !isLocked }

    /// Opens a locked file with its password.
    mutating func unlock(with password: String) throws {
        guard isLocked, let original else { return }
        let opened = try WorkbookImport.open(original, password: password)
        workbook = opened.workbook
        self.password = opened.password
        isLocked = false
        if opened.origin != .workbook { isReadOnlyKind = true }
        if !isReadOnlyKind { self.original = nil }
    }

    /// The file has been saved as a workbook, and is one from here on.
    mutating func finishImport() {
        guard isImported else { return }
        isReadOnlyKind = false
        original = nil
    }

    /// Whether the file is a Numbers document, which keeps only the changes
    /// `NumbersEditPolicy` allows.
    var isNumbers: Bool { numbersSource != nil }

    var numbersEditingSource: NumbersSource? {
        guard let numbersSource else { return nil }
        return (try? numbersSource.includingSheets(of: workbook)) ?? numbersSource
    }

    /// Whether rows and columns can be inserted into and deleted from a sheet:
    /// in a Numbers document, only where nothing Tables can't move depends on
    /// where its cells are.
    func allowsMovingCells(in sheetID: Worksheet.ID?) -> Bool {
        guard let source = numbersEditingSource else { return true }
        guard let sheetID, let table = source.tables[sheetID], let imported = source.imported[sheetID] else { return false }
        return NumbersEditPolicy.canMoveCells(in: table, imported: imported, source: source)
    }

    /// The formatting a sheet keeps: none in delimited text, and in a Numbers
    /// document only what `NumbersEditPolicy` can save.
    func formatting(in sheetID: Worksheet.ID?) -> FormattingKinds {
        if isPlainText { return [] }
        guard let source = numbersEditingSource else { return .all }
        guard let sheetID, let table = source.tables[sheetID] else { return [] }
        return NumbersEditPolicy.formatting(in: table)
    }

    /// What the opened file used that Tables cannot edit. Empty for anything we
    /// authored ourselves and for CSV, which has no such features to begin with.
    var unsupportedFeatures: UnsupportedFeatureReport { numbersSource?.features ?? workbook.unsupportedFeatures }

    init(workbook: Workbook = Workbook()) {
        self.workbook = workbook
        // A workbook made here is created now, not whenever it is first saved.
        if DocumentPropertiesParts.corePropertiesPath(in: workbook.preservedPackage) == nil,
           workbook.documentProperties.created == nil {
            self.workbook.documentProperties.created = Date()
        }
        isPlainText = false
        isMacroEnabled = false
        numbersSource = nil
    }

    /// `password` is asked for the password of a locked file, and told
    /// whether the last one it gave was wrong; without it the file opens
    /// locked, to be unlocked later.
    init(file: FileWrapper, contentType: UTType, password ask: ((_ wasWrong: Bool) -> String?)? = nil) throws {
        isMacroEnabled = contentType.conforms(to: .macroEnabledWorkbook)
        if Self.isNumbers(contentType) {
            let document = try file.isDirectory
                ? NumbersReader.document(from: file)
                : NumbersReader.document(from: file.regularFileContents ?? Data())
            workbook = document.workbook
            numbersSource = document.source
            isPlainText = false
            return
        }
        numbersSource = nil

        guard let data = file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let name = file.preferredFilename.map {
            ($0 as NSString).deletingPathExtension
        } ?? Workbook.defaultSheetName(1)

        let isImportedType = Self.isImported(contentType)
        if contentType.conforms(to: .openXMLWorkbook) || contentType.conforms(to: .macroEnabledWorkbook) || isImportedType {
            workbook = Workbook()
            isPlainText = false
            try open(data, password: ask)
            if isImportedType { isReadOnlyKind = true }
            if isReadOnlyKind { original = data }
        } else if contentType.conforms(to: .commaSeparatedText)
                    || contentType.conforms(to: .tabSeparatedText)
                    || contentType.conforms(to: .text) {
            workbook = CSVCodec.workbook(from: data, sheetName: name)
            isPlainText = true
        } else {
            // Fall back on content sniffing: ZIP packages start with "PK",
            // locked and legacy workbooks with a compound file's signature.
            if data.starts(with: [0x50, 0x4B]) || data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
                workbook = Workbook()
                isPlainText = false
                try open(data, password: ask)
                if isReadOnlyKind { original = data }
            } else {
                workbook = CSVCodec.workbook(from: data, sheetName: name)
                isPlainText = true
            }
        }
    }

    private mutating func open(_ data: Data, password ask: ((_ wasWrong: Bool) -> String?)?) throws {
        do {
            let opened = try WorkbookImport.open(data)
            workbook = opened.workbook
            if opened.origin != .workbook { isReadOnlyKind = true }
        } catch WorkbookImport.Failure.passwordNeeded {
            guard let ask else {
                original = data
                isLocked = true
                return
            }
            var wasWrong = false
            while true {
                guard let given = ask(wasWrong) else { throw CocoaError(.userCancelled) }
                do {
                    let opened = try WorkbookImport.open(data, password: given)
                    workbook = opened.workbook
                    if opened.origin != .workbook { isReadOnlyKind = true }
                    password = given
                    return
                } catch WorkbookImport.Failure.wrongPassword {
                    wasWrong = true
                }
            }
        }
    }

    /// The file for `contentType`. Delimited text holds one sheet, so saving
    /// as it writes the sheet at `exportSheetIndex`.
    func fileWrapper(contentType: UTType, existing: FileWrapper?, exportSheetIndex: Int) throws -> FileWrapper {
        if Self.isNumbers(contentType) {
            // Save preserves the original document. Sheet export creates a separate file.
            guard let numbersSource else { throw CocoaError(.fileWriteUnsupportedScheme) }
            return try NumbersWriter.fileWrapper(for: workbook, source: numbersSource, existing: existing)
        }
        // A file still locked, or of a kind that is only read, is left as it was.
        let isWorkbook = !Self.isImported(contentType)
            && (contentType.conforms(to: .openXMLWorkbook) || contentType.conforms(to: .macroEnabledWorkbook))
        if let original, isLocked || isReadOnlyKind && !isWorkbook {
            return FileWrapper(regularFileWithContents: original)
        }
        let data: Data
        // Tab separated text does not conform to the comma separated type, so
        // ask about it in its own right rather than relying on the order here.
        if contentType.conforms(to: .tabSeparatedText) {
            data = CSVCodec.data(from: workbook.sheet(at: exportSheetIndex), delimiter: "\t")
        } else if contentType.conforms(to: .commaSeparatedText) {
            data = CSVCodec.data(from: workbook.sheet(at: exportSheetIndex))
        } else {
            var workbook = workbook
            workbook.stampDocumentProperties(savedAt: Date(), by: Self.savingAuthor)
            data = try WorkbookImport.data(
                from: workbook, macroEnabled: contentType.conforms(to: .macroEnabledWorkbook), password: password)
        }
        return FileWrapper(regularFileWithContents: data)
    }

    /// The name a save records as the last author: only one the person
    /// gave Tables themselves, for signing comments. Nothing is looked up.
    static var savingAuthor: String? {
        UserDefaults.standard.string(forKey: EditorState.commentAuthorKey)
    }

    static func isImported(_ type: UTType) -> Bool {
        importedContentTypes.contains { type.conforms(to: $0) }
    }

    static func isNumbers(_ type: UTType) -> Bool {
        type.conforms(to: .numbersDocument) || type.conforms(to: .numbersPackage)
    }
}
