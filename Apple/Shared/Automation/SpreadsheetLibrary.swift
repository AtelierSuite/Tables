import AppIntents
import CoreSpotlight
import CoreTransferable
import Foundation
import TablesEngine
import UniformTypeIdentifiers

/// A spreadsheet file Tables has opened, as Siri and Spotlight know it.
/// Unlike `WorkbookEntity`, which carries a copy of a workbook between
/// Shortcuts actions, this points at the file itself, and actions taking one
/// read and save that file.
struct SpreadsheetEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Intent.Spreadsheet.Type")
    static let defaultQuery = SpreadsheetQuery()

    let id: String

    @Property(title: "Intent.Workbook.Name")
    var name: String

    @Property(title: "Intent.Workbook.Sheets")
    var sheetNames: [String]

    /// Each sheet's column headings, as `Sheet: Heading, Heading…`.
    @Property(title: "Intent.Spreadsheet.Headers")
    var headers: [String]

    let bookmark: String

    init(_ record: SpreadsheetLibrary.Record) {
        id = record.id
        bookmark = record.bookmark
        name = record.name
        sheetNames = record.sheets.map(\.name)
        headers = record.sheets.filter { !$0.headers.isEmpty }.map {
            $0.name + ": " + $0.headers.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(sheetNames.joined(separator: ", "))",
            image: .init(systemName: "tablecells")
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentType = UTType.spreadsheet.identifier
        attributes.contentDescription = headers.joined(separator: "\n")
        attributes.keywords = sheetNames + headers
        return attributes
    }

    var url: URL? { SpreadsheetLibrary.location(of: self) }
}

struct SpreadsheetQuery: EntityStringQuery {
    func entities(for identifiers: [SpreadsheetEntity.ID]) async throws -> [SpreadsheetEntity] {
        let records = SpreadsheetLibrary.records
        return identifiers.compactMap { id in records.first { $0.id == id }.map(SpreadsheetEntity.init) }
    }

    func entities(matching string: String) async throws -> [SpreadsheetEntity] {
        let needle = string.trimmingCharacters(in: .whitespaces)
        return SpreadsheetLibrary.records.filter { record in
            record.name.localizedCaseInsensitiveContains(needle)
                || record.sheets.contains { sheet in
                    sheet.name.localizedCaseInsensitiveContains(needle)
                        || sheet.headers.contains { $0.localizedCaseInsensitiveContains(needle) }
                }
        }.map(SpreadsheetEntity.init)
    }

    func suggestedEntities() async throws -> [SpreadsheetEntity] {
        SpreadsheetLibrary.records.map(SpreadsheetEntity.init)
    }
}

extension SpreadsheetEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(importedAs: "org.openxmlformats.spreadsheetml.sheet")) { entity in
            try XLSXWriter.data(from: try SpreadsheetLibrary.open(entity).workbook)
        }
        DataRepresentation(exportedContentType: .commaSeparatedText) { entity in
            let file = try SpreadsheetLibrary.open(entity)
            return CSVCodec.data(from: file.workbook.sheets[try WorkbookAutomation.sheetIndex(nil, in: file.workbook)])
        }
    }
}

/// The spreadsheets Tables has opened, newest first, kept so Siri can find
/// one by name, sheet or heading and act on it while it is closed.
enum SpreadsheetLibrary {
    struct Sheet: Codable, Equatable, Sendable {
        var name: String
        var headers: [String]
    }

    struct Record: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var bookmark: String
        var sheets: [Sheet]
    }

    enum Failure: Error, LocalizedError {
        case unreachable(String)
        case readOnly(String)

        var errorDescription: String? {
            switch self {
            case .unreachable(let name):
                return String(format: String(localized: "Automation.Error.Unreachable"), name)
            case .readOnly(let name):
                return String(format: String(localized: "Automation.Error.ReadOnly"), name)
            }
        }
    }

    private static let recordsKey = "SpreadsheetLibrary.Records"
    private static let currentKey = "SpreadsheetLibrary.Current"
    private static let currentSheetKey = "SpreadsheetLibrary.CurrentSheet"
    private static let limit = 40
    private static let headerLimit = 30

    static var records: [Record] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey) else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    /// The spreadsheet open on screen, if there is one.
    static var current: SpreadsheetEntity? {
        guard let id = UserDefaults.standard.string(forKey: currentKey) else { return nil }
        return records.first { $0.id == id }.map(SpreadsheetEntity.init)
    }

    static func identifier(for url: URL) -> String { url.standardizedFileURL.path }

    static func entityIdentifier(for url: URL) -> EntityIdentifier {
        EntityIdentifier(for: SpreadsheetEntity.self, identifier: identifier(for: url))
    }

    static func record(for workbook: Workbook, at url: URL) -> Record? {
        guard let bookmark = WorkbookFiles.bookmark(for: url) else { return nil }
        let sheets = workbook.sheets.filter { !$0.isHidden && !$0.isChartSheet }.map { sheet in
            Sheet(name: sheet.name, headers: Array(WorkbookAutomation.headers(of: sheet).prefix(headerLimit)))
        }
        return Record(id: identifier(for: url), name: url.deletingPathExtension().lastPathComponent,
                      bookmark: bookmark, sheets: sheets)
    }

    /// Notes a workbook that has been opened, saved or closed, and hands it
    /// to Spotlight when its name, sheets or headings changed. The headings
    /// are read off the main thread, since a large sheet takes a moment to scan.
    static func remember(_ workbook: Workbook, at url: URL, isCurrent: Bool? = nil, showing sheet: String? = nil) {
        if isCurrent == true { makeCurrent(url, showing: sheet) } else if isCurrent == false { resignCurrent(url) }
        Task.detached(priority: .utility) {
            guard let record = record(for: workbook, at: url), store(record) else { return }
            try? await CSSearchableIndex.default().indexAppEntities([SpreadsheetEntity(record)])
        }
    }

    static func makeCurrent(_ url: URL, showing sheet: String? = nil) {
        UserDefaults.standard.set(identifier(for: url), forKey: currentKey)
        UserDefaults.standard.set(sheet, forKey: currentSheetKey)
    }

    /// Notes the sheet showing in a spreadsheet, if it is the one on screen.
    static func show(_ sheet: String, in url: URL) {
        guard UserDefaults.standard.string(forKey: currentKey) == identifier(for: url) else { return }
        UserDefaults.standard.set(sheet, forKey: currentSheetKey)
    }

    /// The sheet an action names, or, in the spreadsheet on screen, the one
    /// showing, if it is still there.
    static func sheet(_ name: String?, in entity: SpreadsheetEntity, of workbook: Workbook) -> String? {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        guard UserDefaults.standard.string(forKey: currentKey) == entity.id,
              let showing = UserDefaults.standard.string(forKey: currentSheetKey),
              workbook.sheets.contains(where: { $0.name == showing }) else { return nil }
        return showing
    }

    /// Notes that a spreadsheet has left the screen, unless another took its place.
    static func resignCurrent(_ url: URL) {
        guard UserDefaults.standard.string(forKey: currentKey) == identifier(for: url) else { return }
        UserDefaults.standard.removeObject(forKey: currentKey)
        UserDefaults.standard.removeObject(forKey: currentSheetKey)
    }

    private static let lock = NSLock()

    /// Keeps a record, newest first, in place of any for the same file under
    /// an earlier name. Returns whether anything Siri shows changed.
    @discardableResult
    static func store(_ record: Record) -> Bool {
        let changed = lock.withLock { () -> Bool in
            let existing = records
            if let kept = existing.first(where: { $0.id == record.id }),
               kept.name == record.name, kept.sheets == record.sheets {
                return false
            }
            var all = existing.filter { $0.id != record.id }
            let renamed = all.filter { resolve($0.bookmark).map(identifier(for:)) == record.id }.map(\.id)
            all.removeAll { renamed.contains($0.id) }
            all.insert(record, at: 0)
            save(all, dropping: renamed)
            return true
        }
        if changed { TablesShortcuts.updateAppShortcutParameters() }
        return changed
    }

    /// Writes the records, keeping the newest, and takes those dropped out of Spotlight.
    private static func save(_ all: [Record], dropping removed: [String] = []) {
        let dropped = removed + all.dropFirst(limit).map(\.id)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(all.prefix(limit))), forKey: recordsKey)
        guard !dropped.isEmpty else { return }
        Task.detached {
            try? await CSSearchableIndex.default().deleteAppEntities(identifiedBy: dropped, ofType: SpreadsheetEntity.self)
        }
    }

    /// Where a spreadsheet's file is now. A file that moved or was renamed
    /// keeps its record, under its new name, and a stale bookmark is renewed.
    static func location(of entity: SpreadsheetEntity) -> URL? {
        guard let data = Data(base64Encoded: entity.bookmark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: WorkbookFiles.bookmarkResolution,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let id = identifier(for: url)
        guard stale || id != entity.id, let bookmark = WorkbookFiles.bookmark(for: url) else { return url }
        let moved = lock.withLock { () -> Record? in
            var all = records
            guard let index = all.firstIndex(where: { $0.id == entity.id }) else { return nil }
            all[index].id = id
            all[index].bookmark = bookmark
            all[index].name = url.deletingPathExtension().lastPathComponent
            let record = all[index]
            all.removeAll { $0.id == id && $0 != record }
            save(all, dropping: entity.id == id ? [] : [entity.id])
            return record
        }
        if UserDefaults.standard.string(forKey: currentKey) == entity.id {
            UserDefaults.standard.set(id, forKey: currentKey)
        }
        if let moved, moved.id != entity.id {
            Task.detached { try? await CSSearchableIndex.default().indexAppEntities([SpreadsheetEntity(moved)]) }
        }
        return url
    }

    static func resolve(_ bookmark: String) -> URL? {
        guard let data = Data(base64Encoded: bookmark) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: WorkbookFiles.bookmarkResolution,
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    /// The spreadsheet an action names, or the one on screen when it names
    /// none. With neither, `ask` is thrown so Siri asks which one to use.
    static func target(_ entity: SpreadsheetEntity?, else ask: @autoclosure () -> Error) throws -> SpreadsheetEntity {
        guard let entity = entity ?? current else { throw ask() }
        return entity
    }

    static func contentType(of url: URL) -> UTType {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension) ?? .openXMLWorkbook
    }

    /// Reads a spreadsheet's file. Any changes waiting in an open copy are
    /// saved first, since the read is coordinated.
    static func open(_ entity: SpreadsheetEntity) throws -> WorkbookFile {
        guard let url = entity.url else { throw Failure.unreachable(entity.name) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<WorkbookFile, Error> = .failure(Failure.unreachable(entity.name))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result { try WorkbookFile(file: FileWrapper(url: target), contentType: contentType(of: url)) }
        }
        if let coordinationError { throw coordinationError }
        let file = try result.get()
        if file.isLocked { throw Failure.unreachable(entity.name) }
        return file
    }

    /// Reads a spreadsheet, changes it and saves it in place, all under one
    /// coordinated access so an open copy neither loses nor overwrites the
    /// change. Returns whatever `change` returns.
    @discardableResult
    static func change<T>(_ entity: SpreadsheetEntity, sheet: String? = nil,
                          _ change: (inout Workbook) throws -> T) throws -> T {
        guard let url = entity.url else { throw Failure.unreachable(entity.name) }
        let type = contentType(of: url)
        guard !WorkbookFile.isImported(type) else { throw Failure.readOnly(entity.name) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var outcome: Result<(T, Workbook), Error> = .failure(Failure.unreachable(entity.name))
        NSFileCoordinator().coordinate(
            readingItemAt: url, options: [], writingItemAt: url, options: .forReplacing, error: &coordinationError
        ) { readURL, writeURL in
            outcome = Result {
                var file = try WorkbookFile(file: FileWrapper(url: readURL), contentType: type)
                guard !file.isLocked, !file.isImported else { throw Failure.readOnly(entity.name) }
                let original = file.workbook
                let value = try change(&file.workbook)
                if let violation = ProtectionPolicy.reconcile(file.workbook, from: original).violation { throw violation }
                let exportIndex = try WorkbookAutomation.sheetIndex(self.sheet(sheet, in: entity, of: file.workbook), in: file.workbook)
                let existing = WorkbookFile.isNumbers(type) ? try? FileWrapper(url: readURL) : nil
                let wrapper = try file.fileWrapper(contentType: type, existing: existing, exportSheetIndex: exportIndex)
                try wrapper.write(to: writeURL, options: .atomic, originalContentsURL: readURL)
                return (value, file.workbook)
            }
        }
        if let coordinationError { throw coordinationError }
        let (value, workbook) = try outcome.get()
        if let record = record(for: workbook, at: url) { store(record) }
        return value
    }
}