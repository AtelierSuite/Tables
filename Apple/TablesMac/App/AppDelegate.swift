import AppKit
import TablesEngine
import UniformTypeIdentifiers

/// The Mac app: an AppKit document app, one window per workbook.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The application holds its delegate weakly.
    private static let shared = AppDelegate()

    static func main() {
        let application = Application.shared
        application.delegate = shared
        application.mainMenu = MainMenu.make()
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ahead of the first window: the document controller has to exist
        // before anything asks for `NSDocumentController.shared`.
        _ = DocumentController.shared
        MCPServerManager.shared.startIfEnabled()
        // A plain launch should begin with the standard document picker.
        // Defer until AppKit has finished restoring or opening launch items.
        DispatchQueue.main.async { [weak self] in
            guard let self, NSApp.orderedDocuments.isEmpty, !WorkbookDocument.isAskingForPassword else { return }
            DocumentController.shared.openDocument(self)
        }
        #if DEBUG
        if let stage = ScreenshotStage.requested {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ScreenshotStage.stage(stage) }
        }
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }

    @objc func showFunctionReference(_ sender: Any?) {
        FunctionReferenceWindowController.shared.showWindow(sender)
    }

    @objc func showMacroHelp(_ sender: Any?) {
        MacroHelpWindowController.shared.showWindow(sender)
    }
}

final class Application: NSApplication {
    /// Quitting asks only about documents marked as edited, which one being typed in may not be yet.
    override func terminate(_ sender: Any?) {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? WorkbookDocument }
        guard documents.allSatisfy({ $0.markLastChange() }) else { return }
        terminate(sender, after: documents[...])
    }

    private func terminate(_ sender: Any?, after documents: ArraySlice<WorkbookDocument>) {
        guard let document = documents.first else { return super.terminate(sender) }
        document.whenIdle { self.terminate(sender, after: documents.dropFirst()) }
    }
}

/// The app's document controller, made first so it is the shared one.
final class DocumentController: NSDocumentController {
    /// The type a new workbook is saved as unless the user picks another.
    override var defaultType: String? { UTType.openXMLWorkbook.identifier }

    /// A template, or a file of a kind Tables only reads, opens as a new
    /// workbook holding what it held, and leaves the file alone.
    override func makeDocument(withContentsOf url: URL, ofType typeName: String) throws -> NSDocument {
        guard let type = UTType(typeName), WorkbookFile.isImported(type) else {
            return try super.makeDocument(withContentsOf: url, ofType: typeName)
        }
        let document = try makeDocument(for: nil, withContentsOf: url, ofType: typeName)
        let keepsMacros = type.conforms(to: .macroEnabledWorkbookTemplate)
        document.fileType = (keepsMacros ? UTType.macroEnabledWorkbook : .openXMLWorkbook).identifier
        document.displayName = url.deletingPathExtension().lastPathComponent
        return document
    }
}
