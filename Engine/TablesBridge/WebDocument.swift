import Foundation
import TablesEngine

/// What a file Tables opens holds, and how it is read and written. The web's
/// counterpart of the Apple apps' `WorkbookFile`, keyed by file extension
/// rather than by uniform type, since that is what a browser hands over.
struct WebDocument {
    enum Kind: String {
        case xlsx, xlsm, csv, tsv, numbers, new

        init(fileName: String, data: Data) {
            switch (fileName as NSString).pathExtension.lowercased() {
            case "xlsx", "xltx", "ods", "xls", "xlsb": self = .xlsx
            case "xlsm", "xltm": self = .xlsm
            case "csv": self = .csv
            case "tsv", "tab": self = .tsv
            case "txt": self = Self.isPackage(data) ? .xlsx : .csv
            case "numbers": self = .numbers
            default:
                // Content sniffing, as the Apple apps fall back on.
                self = Self.isPackage(data) ? .xlsx : .csv
            }
        }

        /// ZIP packages start with "PK", locked and legacy workbooks with a
        /// compound file's signature.
        private static func isPackage(_ data: Data) -> Bool {
            data.starts(with: [0x50, 0x4B]) || data.starts(with: [0xD0, 0xCF, 0x11, 0xE0])
        }
    }

    enum SaveFormat: String {
        case xlsx, xlsm, csv, tsv, numbers

        var fileExtension: String { rawValue }
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    var workbook: Workbook
    var kind: Kind
    var fileName: String
    let numbersSource: NumbersSource?
    /// The password the workbook is locked with on save.
    var password: String?
    /// Whether the file was a template or of a kind that is only read, so
    /// what is open is a new workbook holding what it held.
    private(set) var isImported = false

    var allowsPassword: Bool { !isPlainText && !isNumbers }

    var isPlainText: Bool { kind == .csv || kind == .tsv }
    var isMacroEnabled: Bool { kind == .xlsm }
    var isNumbers: Bool { numbersSource != nil }

    var numbersEditingSource: NumbersSource? {
        guard let numbersSource else { return nil }
        return (try? numbersSource.includingSheets(of: workbook)) ?? numbersSource
    }

    init(workbook: Workbook = Workbook(), fileName: String) {
        self.workbook = workbook
        kind = .new
        self.fileName = fileName
        numbersSource = nil
    }

    init(data: Data, fileName: String, password: String? = nil) throws {
        self.fileName = fileName
        kind = Kind(fileName: fileName, data: data)
        switch kind {
        case .numbers:
            let document = try NumbersReader.document(from: data)
            workbook = document.workbook
            numbersSource = document.source
        case .xlsx, .xlsm:
            let opened = try WorkbookImport.open(data, password: password)
            workbook = opened.workbook
            self.password = opened.password
            numbersSource = nil
            let pathExtension = (fileName as NSString).pathExtension.lowercased()
            if opened.origin != .workbook || ["xltx", "xltm", "ods", "xls", "xlsb"].contains(pathExtension) {
                isImported = true
                let base = (fileName as NSString).deletingPathExtension
                self.fileName = "\(base.isEmpty ? "Untitled" : base).\(kind.rawValue)"
            }
        case .csv, .tsv, .new:
            let name = (fileName as NSString).deletingPathExtension
            workbook = CSVCodec.workbook(from: data, sheetName: name.isEmpty ? Workbook.defaultSheetName(1) : name)
            numbersSource = nil
        }
    }

    /// The formats this document can be saved as: always a workbook, the file's
    /// own kind, and the delimited text formats.
    var saveFormats: [SaveFormat] {
        var formats: [SaveFormat] = []
        if isNumbers { formats.append(.numbers) }
        if isMacroEnabled || workbook.hasMacros { formats.append(.xlsm) }
        formats.append(.xlsx)
        formats += [.csv, .tsv]
        return formats
    }

    /// The format a plain Save writes: the one the file came in.
    var defaultSaveFormat: SaveFormat {
        switch kind {
        case .xlsm: return .xlsm
        case .csv: return .csv
        case .tsv: return .tsv
        case .numbers: return .numbers
        case .xlsx, .new: return .xlsx
        }
    }

    func data(as format: SaveFormat, sheetIndex: Int) throws -> Data {
        switch format {
        case .numbers:
            // Save preserves the original document. Sheet export creates a separate file.
            guard let numbersSource else { throw Failure(errorDescription: String(localized: "Web.Error.NumbersOnly")) }
            let wrapper = try NumbersWriter.fileWrapper(for: workbook, source: numbersSource, existing: nil)
            guard let contents = wrapper.regularFileContents else {
                throw Failure(errorDescription: String(localized: "Web.Error.NumbersPackage"))
            }
            return contents
        case .tsv:
            return CSVCodec.data(from: workbook.sheet(at: sheetIndex), delimiter: "\t")
        case .csv:
            return CSVCodec.data(from: workbook.sheet(at: sheetIndex))
        case .xlsx, .xlsm:
            return try WorkbookImport.data(from: workbook, macroEnabled: format == .xlsm, password: password)
        }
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

    var unsupportedFeatures: UnsupportedFeatureReport { numbersSource?.features ?? workbook.unsupportedFeatures }
}
