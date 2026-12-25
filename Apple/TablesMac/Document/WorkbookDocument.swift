import AppKit
import SwiftUI
import TablesEngine
import TablesMacros
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted by a `WorkbookDocument` whenever its workbook or editing
    /// session changes, so its window can bring itself up to date.
    static let workbookDocumentDidChange = Notification.Name("WorkbookDocumentDidChange")
}

/// A workbook open on the Mac: the `WorkbookFile` it was read from, and the
/// editing session in its window.
///
/// Every change to the workbook goes through `edit(_:)`, which is where undo
/// steps are registered — the workbook as it was, rather than an inverse
/// operation, since the workbook is a value whose copies share whatever a
/// change left alone — and where a Numbers document takes back whatever part
/// of a change it couldn't save.
@MainActor
final class WorkbookDocument: NSDocument {
    private(set) var file = WorkbookFile()
    let state = EditorState()
    let macroRunner = MacroRunner()

    var workbook: Workbook { file.workbook }
    var activeSheet: Worksheet { state.activeSheet(in: file.workbook) }

    /// A run of changes this close together, of one kind, undoes as one step.
    private static let coalescingInterval: TimeInterval = 1
    private var lastScope: EditScope?
    private var lastChange = Date.distantPast
    /// Ends an edit's undo step with the edit, not with the event it is made in.
    var endsStepAtOnce = false
    /// Whether AppKit has yet to mark the document as edited for its latest change, as it does a moment after.
    var isChangeUnmarked = false

    override init() {
        super.init()
        hasUndoManager = true
        undoManager?.levelsOfUndo = 100
        prepareSession()
    }

    override class var autosavesInPlace: Bool { true }

    /// What gives access to the file when an assistant opened it, needed to save it until the document closes.
    private var heldAccess: URL?

    /// Takes over an access already started, and ends it on closing.
    func holdAccess(to url: URL) {
        heldAccess?.stopAccessingSecurityScopedResource()
        heldAccess = url
    }

    override func close() {
        super.close()
        heldAccess?.stopAccessingSecurityScopedResource()
        heldAccess = nil
    }

    override func makeWindowControllers() {
        addWindowController(WorkbookWindowController())
    }

    // MARK: - Reading and writing

    // Documents are read and written on the main thread: neither
    // `canConcurrentlyReadDocuments` nor `canAsynchronouslyWrite` is on.

    override nonisolated func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        guard let type = UTType(typeName) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = fileWrapper.preferredFilename ?? ""
        let file = try WorkbookFile(file: fileWrapper, contentType: type) { wasWrong in
            MainActor.assumeIsolated { Self.askForPassword(opening: name, wasWrong: wasWrong) }
        }
        MainActor.assumeIsolated {
            self.file = file
            prepareSession()
        }
    }

    override nonisolated func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        // A file wrapper isn't Sendable, so it is handed out of the main
        // actor's closure by hand; it never leaves the main thread.
        nonisolated(unsafe) var wrapper: FileWrapper?
        try MainActor.assumeIsolated { wrapper = try write(ofType: typeName) }
        guard let wrapper else { throw CocoaError(.fileWriteUnknown) }
        return wrapper
    }

    private func write(ofType typeName: String) throws -> FileWrapper {
        guard let type = UTType(typeName) else { throw CocoaError(.fileWriteUnsupportedScheme) }
        // A change after this has to mark the document as edited again, so it can't join a step from before.
        lastScope = nil
        // A Numbers document is patched rather than rewritten, from the
        // document as it is on disk.
        let existing = WorkbookFile.isNumbers(type) ? fileURL.flatMap { try? FileWrapper(url: $0) } : nil
        return try file.fileWrapper(
            contentType: type, existing: existing, exportSheetIndex: state.activeIndex(in: file.workbook)
        )
    }

    /// Asks for the password a locked file opens with. Nil when the user gives up.
    /// True while a file's password is asked for, which the launch's Open panel must not cover.
    static private(set) var isAskingForPassword = false

    private static func askForPassword(opening name: String, wasWrong: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = String(format: String(localized: "Password.Open.Title"), name)
        alert.informativeText = String(localized: wasWrong ? "Password.Open.Wrong" : "Password.Open.Message")
        alert.addButton(withTitle: String(localized: "Password.Open.Confirm"))
        alert.addButton(withTitle: String(localized: "Common.Cancel"))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        field.placeholderString = String(localized: "Protection.Password")
        field.setAccessibilityIdentifier("openPassword")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        isAskingForPassword = true
        defer { isAskingForPassword = false }
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// Sets, changes or takes away the password the workbook is saved with.
    @objc func setPassword(_ sender: Any?) {
        guard let window = windowControllers.first?.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Password.Set.Title")
        alert.informativeText = String(localized: "Password.Set.Message")
        alert.addButton(withTitle: String(localized: "Common.Done"))
        alert.addButton(withTitle: String(localized: "Common.Cancel"))
        let field = NSSecureTextField()
        field.placeholderString = String(localized: "Password.Set.Placeholder")
        field.stringValue = file.password ?? ""
        field.setAccessibilityIdentifier("savePassword")
        let again = NSSecureTextField()
        again.placeholderString = String(localized: "Password.Set.Again")
        again.stringValue = file.password ?? ""
        let stack = NSStackView(views: [field, again])
        stack.orientation = .vertical
        stack.spacing = 6
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        again.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            guard field.stringValue == again.stringValue else {
                self.state.errorMessage = String(localized: "Password.Set.Mismatch")
                return self.notify()
            }
            let password = field.stringValue.isEmpty ? nil : field.stringValue
            guard password != self.file.password else { return }
            self.file.password = password
            self.updateChangeCount(.changeDone)
        }
    }

    override nonisolated func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        // Tables can patch a Numbers document but can't make one, so Numbers
        // is offered only for the document a Numbers file was opened as.
        let isNumbers = MainActor.assumeIsolated { file.isNumbers }
        return super.writableTypes(for: saveOperation).filter { identifier in
            guard let type = UTType(identifier) else { return true }
            guard !WorkbookFile.isImported(type) else { return false }
            guard WorkbookFile.isNumbers(type) else { return true }
            return isNumbers && saveOperation != .saveAsOperation
        }
    }

    override nonisolated var fileType: String? {
        didSet { MainActor.assumeIsolated { fileTypeDidChange() } }
    }

    /// After Save As into another kind of file, the session keeps whatever
    /// that kind can: formatting once delimited text becomes a workbook,
    /// macros once a workbook becomes macro-enabled.
    private func fileTypeDidChange() {
        guard let fileType, let type = UTType(fileType), !file.isNumbers else { return }
        if !WorkbookFile.isImported(type) { file.finishImport() }
        let isText = type.conforms(to: .commaSeparatedText) || type.conforms(to: .tabSeparatedText)
        file.isPlainText = isText
        file.isMacroEnabled = type.conforms(to: .macroEnabledWorkbook)
        refreshCapabilities()
        notify()
    }

    // MARK: - Exporting

    @objc func refreshQueries(_ sender: Any?) {
        guard !file.isLocked, !file.isImported else { return }
        if state.editingAddress != nil { edit { state.commitEditing(in: &$0, then: nil) } }
        do {
            var copy = workbook
            try copy.refreshQueries()
            edit { $0 = copy }
        } catch { presentError(error) }
    }

    @objc func refreshLink(_ sender: Any?) {
        guard !file.isLocked, let window = windowControllers.first?.window else { return }
        if state.editingAddress != nil { edit { state.commitEditing(in: &$0, then: nil) } }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.openXMLWorkbook, .macroEnabledWorkbook, .binaryWorkbook, .legacyWorkbook]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                var copy = self.workbook
                try copy.refreshLink(fileName: url.lastPathComponent, data: Data(contentsOf: url))
                self.edit { $0 = copy }
            } catch { self.presentError(error) }
        }
    }

    @objc func exportAsWorkbook(_ sender: Any?) { export(as: .openXMLWorkbook) }
    @objc func exportNumbersWorkbook(_ sender: Any?) { export(as: .numbersDocument, allSheets: true) }
    @objc func exportNumbersSheet(_ sender: Any?) { export(as: .numbersDocument) }
    @objc func exportAsCSV(_ sender: Any?) { export(as: .commaSeparatedText) }
    @objc func exportAsTSV(_ sender: Any?) { export(as: .tabSeparatedText) }

    /// Writes a copy in another format, leaving the document as it is. A
    /// delimited copy holds the sheet in front.
    private func export(as type: UTType, allSheets: Bool = false) {
        guard let window = windowControllers.first?.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (displayName as NSString).deletingPathExtension
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                let index = self.state.activeIndex(in: self.workbook)
                let wrapper: FileWrapper
                if type == .numbersDocument {
                    guard !self.file.isLocked, self.file.password == nil else { throw CocoaError(.fileWriteNoPermission) }
                    let data = try allSheets ? NumbersWriter.exportWorkbook(self.workbook)
                        : NumbersWriter.exportSheet(in: self.workbook, at: index)
                    wrapper = FileWrapper(regularFileWithContents: data)
                } else {
                    wrapper = try self.file.fileWrapper(contentType: type, existing: nil, exportSheetIndex: index)
                }
                try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
            } catch {
                self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            }
        }
    }

    // MARK: - Properties

    /// Shows the title, author and the rest in a sheet on the window.
    @objc func showDocumentProperties(_ sender: Any?) {
        guard let presenter = windowControllers.first?.window?.contentViewController else { return }
        weak var sheet: NSViewController?
        let host = NSHostingController(rootView: DocumentPropertiesPanel(
            properties: workbook.documentProperties
        ) { [weak self] edited in
            if let edited { self?.edit { $0.documentProperties = edited } }
            if let sheet { presenter.dismiss(sheet) }
        })
        host.sizingOptions = .preferredContentSize
        sheet = host
        presenter.presentAsSheet(host)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(refreshQueries(_:)) {
            return !file.isLocked && !file.isImported && workbook.hasQueryTables
        }
        if item.action == #selector(refreshLink(_:)) {
            return !file.isLocked && !file.isImported && workbook.hasWorkbookLinks
        }
        if item.action == #selector(exportNumbersWorkbook(_:)) {
            return !file.isLocked && file.password == nil && NumbersWriter.canExportWorkbook(workbook)
        }
        if item.action == #selector(exportNumbersSheet(_:)) {
            return !file.isLocked && file.password == nil && !activeSheet.isChartSheet
        }
        // Delimited text and Numbers documents have nowhere to keep them.
        if item.action == #selector(showDocumentProperties(_:)) || item.action == #selector(runPageLayout(_:))
            || item.action == #selector(setPassword(_:)) {
            return !file.isPlainText && !file.isNumbers
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Page setup

    /// Shows the active sheet's page setup in a sheet on the window, in
    /// place of the system's panel: the paper and orientation are the
    /// sheet's, kept in the file, not the printer's.
    override func runPageLayout(_ sender: Any?) {
        guard let presenter = windowControllers.first?.window?.contentViewController else { return }
        let sheetID = activeSheet.id
        weak var sheet: NSViewController?
        let host = NSHostingController(rootView: PageSetupPanel(
            setup: workbook.printSetup(of: sheetID), selection: state.selection
        ) { [weak self] edited in
            if let edited { self?.edit { $0.setPrintSetup(edited, of: sheetID) } }
            if let sheet { presenter.dismiss(sheet) }
        })
        host.sizingOptions = .preferredContentSize
        sheet = host
        presenter.presentAsSheet(host)
    }

    // MARK: - Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let sheet = activeSheet
        let view = SheetPrintView(sheet: sheet, in: workbook, fileName: displayName)
        // The sheet's own paper, orientation and gridlines, over whatever
        // was last printed with.
        let info = printInfo.copy() as? NSPrintInfo ?? printInfo
        SheetPrintView.apply(sheet.pageSetup, to: info)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = displayName
        operation.printPanel.addAccessoryController(SheetPrintAccessory())
        return operation
    }

    // MARK: - Editing

    /// Makes a change to the workbook as one undoable step.
    func edit(_ change: (inout Workbook) -> Void) {
        let old = file.workbook
        var new = old
        change(&new)
        // Whatever a protected sheet or workbook doesn't allow is taken back out.
        let (permitted, refusal) = ProtectionPolicy.reconcile(new, from: old)
        if let refusal { state.errorMessage = refusal.localizedDescription }
        new = permitted
        guard new != old else { return notify() }
        if let source = file.numbersSource {
            let (allowed, violation) = NumbersEditPolicy.reconcile(new, from: old, source: source)
            if let violation { state.errorMessage = violation.localizedDescription }
            new = allowed
        }
        do { try new.refreshChangedPivotSources(from: old) }
        catch { state.errorMessage = (error as? PivotRefreshError)?.message ?? error.localizedDescription }
        file.workbook = new
        record(from: old, to: new)
        notify()
    }

    /// Makes an assistant's change, which never joins a run of the person's changes or starts one.
    func editAsOwnStep(_ change: (inout Workbook) -> Void) throws {
        guard let undoManager else { return edit(change) }
        try undoManager.asOwnStep {
            lastScope = nil
            edit(change)
            lastScope = nil
        }
    }

    /// A change to the editing session alone, such as moving the selection.
    func notify() {
        NotificationCenter.default.post(name: .workbookDocumentDidChange, object: self)
    }

    private func record(from old: Workbook, to new: Workbook) {
        guard old != new, let undoManager else { return }
        // Zooming is saved with the document, but it is no step to undo.
        guard !new.differsOnlyInZoom(from: old) else { return updateChangeCount(.changeDone) }
        let scope = new.editScope(from: old)
        let now = Date()
        defer {
            lastScope = scope
            lastChange = now
        }
        // A run of the same kind of change is one step: the step already on
        // the stack holds the workbook from before the run began.
        if scope.coalesces, scope == lastScope, undoManager.canUndo,
           now.timeIntervalSince(lastChange) < Self.coalescingInterval {
            return
        }
        let register = { self.register(restoring: old, named: scope.actionName) }
        if endsStepAtOnce, (try? undoManager.asOwnStep(register)) != nil { return }
        register()
    }

    /// Registers putting `target` back. Run from inside an undo, the inverse
    /// it registers lands on the redo stack, and the other way round.
    private func register(restoring target: Workbook, named name: String) {
        guard let undoManager else { return }
        isChangeUnmarked = true
        undoManager.registerUndo(withTarget: self) { document in
            MainActor.assumeIsolated {
                let current = document.file.workbook
                document.register(restoring: current, named: name)
                // An edit straight after an undo starts a step of its own.
                document.lastScope = nil
                document.file.workbook = target
                document.state.showRestored(target, replacing: current)
                document.notify()
            }
        }
        undoManager.setActionName(name)
    }

    // MARK: - Session

    /// Points a fresh session at the sheet the file was left on, or else the
    /// workbook's first visible sheet.
    private func prepareSession() {
        if let id = file.workbook.openingSheetID { state.selectSheet(id, in: file.workbook) }
        state.allowsComments = file.numbersEditingSource?.allowsComments(in: activeSheet.id) ?? !file.isPlainText
        state.allowsDefinedNames = !file.isPlainText && !file.isNumbers
        state.allowsFreezingPanes = !file.isPlainText && !file.isNumbers
        state.allowsDataValidation = !file.isPlainText && !file.isNumbers
        state.allowsArrangingCanvases = !file.isPlainText && (file.numbersSource?.allowsArrangingCanvases ?? true)
        state.allowsLayingOutTables = !file.isPlainText
        state.isNumbersDocument = file.isNumbers
        state.numbersSource = file.numbersSource
        refreshCapabilities()
    }

    /// What the active sheet can keep, which changes from sheet to sheet in a
    /// Numbers document.
    func refreshCapabilities() {
        state.allowsComments = file.numbersEditingSource?.allowsComments(in: activeSheet.id) ?? !file.isPlainText
        state.allowsDefinedNames = !file.isPlainText && !file.isNumbers
        state.allowsFreezingPanes = !file.isPlainText && !file.isNumbers
        state.allowsDataValidation = !file.isPlainText && !file.isNumbers
        state.allowsArrangingCanvases = !file.isPlainText && (file.numbersSource?.allowsArrangingCanvases ?? true)
        state.allowsLayingOutTables = !file.isPlainText
        state.isNumbersDocument = file.isNumbers
        state.numbersSource = file.numbersSource
        state.allowsInsertingAndDeleting = file.allowsMovingCells(in: state.activeSheetID)
        state.formatting = file.formatting(in: state.activeSheetID)
    }

    func selectSheet(_ id: Worksheet.ID) {
        if state.editingAddress != nil { edit { state.commitEditing(in: &$0, then: nil) } }
        state.selectSheet(id, in: file.workbook)
        refreshCapabilities()
        notify()
    }

    var isPlainText: Bool { file.isPlainText }
    var isNumbers: Bool { file.isNumbers }
    var isMacroEnabled: Bool { file.isMacroEnabled }
    var numbersSource: NumbersSource? { file.numbersSource }
    var unsupportedFeatures: UnsupportedFeatureReport { file.unsupportedFeatures }
}
