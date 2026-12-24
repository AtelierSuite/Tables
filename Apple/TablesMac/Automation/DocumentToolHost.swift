import AppKit
import TablesEngine
import UniformTypeIdentifiers

/// Gives assistants' tools the workbooks open in windows, and the ones
/// Tables has opened lately.
@MainActor
final class DocumentToolHost: MCPWorkbookHost {
    private unowned let server: MCPServerManager

    init(server: MCPServerManager) { self.server = server }

    var isReadOnly: Bool { server.isReadOnly }

    var folders: [String] { server.folders.map(\.path) }

    private var documents: [WorkbookDocument] {
        NSApp.orderedDocuments.compactMap { $0 as? WorkbookDocument }.filter { !$0.file.isLocked }
    }

    private func document(_ id: ObjectIdentifier) throws -> WorkbookDocument {
        guard let document = documents.first(where: { ObjectIdentifier($0) == id }) else {
            throw MCPTools.Failure("The workbook has been closed.")
        }
        return document
    }

    private func description(of document: WorkbookDocument) -> MCPWorkbook {
        MCPWorkbook(
            id: ObjectIdentifier(document), name: document.displayName, path: document.fileURL.map(SpreadsheetLibrary.identifier),
            workbook: document.workbook, activeSheetID: document.activeSheet.id, selection: document.state.selection.normalized,
            isInFront: document === documents.first, hasUnsavedChanges: document.isDocumentEdited)
    }

    func openWorkbooks() -> [MCPWorkbook] { documents.map(description) }

    func recentWorkbooks() -> [MCPRecentWorkbook] {
        SpreadsheetLibrary.records.map {
            MCPRecentWorkbook(name: $0.name, path: $0.id, sheetNames: $0.sheets.map(\.name))
        }
    }

    func open(_ recent: MCPRecentWorkbook) async throws -> MCPWorkbook {
        guard let record = SpreadsheetLibrary.records.first(where: { $0.id == recent.path }),
              let url = SpreadsheetLibrary.location(of: SpreadsheetEntity(record)) else {
            throw SpreadsheetLibrary.Failure.unreachable(recent.name)
        }
        return try await open(url, scope: url)
    }

    func open(path: String) async throws -> MCPWorkbook? {
        for folder in server.folders {
            guard let scope = folder.url else { continue }
            let isScoped = scope.startAccessingSecurityScopedResource()
            defer { if isScoped { scope.stopAccessingSecurityScopedResource() } }
            if let url = MCPFolder.file(at: path, in: scope) { return try await open(url, scope: scope) }
        }
        return nil
    }

    private func open(_ url: URL, scope: URL) async throws -> MCPWorkbook {
        var releases = scope.startAccessingSecurityScopedResource()
        defer { if releases { scope.stopAccessingSecurityScopedResource() } }
        let (document, wasOpen) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        guard let document = document as? WorkbookDocument else { throw WorkbookOpener.Failure.unavailable }
        if releases, !wasOpen, document.fileURL != nil {
            document.holdAccess(to: scope)
            releases = false
        }
        return description(of: document)
    }

    func create() throws -> MCPWorkbook {
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? WorkbookDocument else {
            throw WorkbookOpener.Failure.unavailable
        }
        return description(of: document)
    }

    func save(_ id: ObjectIdentifier) async throws {
        let document = try document(id)
        guard let url = document.fileURL, let type = document.fileType else {
            throw MCPTools.Failure("The workbook hasn't been saved before. The person has to choose where with File > Save.")
        }
        guard document.isDocumentEdited else { return }
        guard document.state.editingAddress == nil else { throw WorkbookDocument.beingEdited }
        try await document.save(to: url, ofType: type, for: .saveOperation)
    }

    func edit<T>(_ id: ObjectIdentifier, _ kind: MCPChange, _ change: (inout Workbook) throws -> T) throws -> T {
        try document(id).automate(kind, change)
    }
}

extension WorkbookDocument {
    static let beingEdited = MCPTools.Failure(
        "The person is typing in a cell of this workbook. Ask them to finish, then try again.")

    /// Makes a change as one undoable step. Unlike `edit(_:)`, which keeps
    /// what part of a change it can, this makes all of it or throws.
    func automate<T>(_ kind: MCPChange, _ change: (inout Workbook) throws -> T) throws -> T {
        guard state.editingAddress == nil else { throw Self.beingEdited }
        switch kind {
        case .cells:
            break
        case .formatting(let kinds, let sheet):
            guard file.formatting(in: sheet).isSuperset(of: kinds) else {
                throw MCPTools.Failure("This kind of file can't keep that formatting.")
            }
        case .lines(let sheet):
            guard file.allowsMovingCells(in: sheet) else { throw NumbersEditPolicy.Violation.movingCells }
        case .sheets:
            guard !file.isPlainText else { throw MCPTools.Failure("A CSV or TSV file holds a single sheet.") }
        }

        let old = workbook
        var new = old
        let value = try change(&new)
        guard new != old else { return value }
        if let violation = ProtectionPolicy.reconcile(new, from: old).violation { throw violation }
        if let source = file.numbersSource,
           let violation = NumbersEditPolicy.reconcile(new, from: old, source: source).violation { throw violation }

        asUndoStep {
            edit { book in
                book = new
                if state.activeSheetID.flatMap({ new[$0] }) == nil, let first = new.visibleSheets.first {
                    state.selectSheet(first.id, in: new)
                }
                state.clampSelection(to: state.activeSheet(in: new))
                state.refreshMetrics(in: new)
            }
        }
        refreshCapabilities()
        return value
    }

    /// Undo steps end with the event that made them, and a tool's change
    /// comes with none: left open, the step would swallow the next change and
    /// the document would not count as edited.
    private func asUndoStep(_ change: () -> Void) {
        guard let undoManager else { return change() }
        while undoManager.groupingLevel > 0 { undoManager.endUndoGrouping() }
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        change()
        undoManager.endUndoGrouping()
        undoManager.groupsByEvent = true
    }
}
