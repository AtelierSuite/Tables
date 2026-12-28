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
        _ = DocumentController()
        application.delegate = shared
        application.mainMenu = MainMenu.make()
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
        ScreenshotWindow.listen()
        #endif
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        MCPServerManager.shared.startIfEnabled()
        // A plain launch should begin with the standard document picker.
        // Defer until AppKit has finished restoring or opening launch items.
        DispatchQueue.main.async { [weak self] in
            guard let self, NSApp.orderedDocuments.isEmpty, !WorkbookDocument.isAskingForPassword else { return }
            DocumentController.shared.openDocument(self)
        }
        #endif
        #if DEBUG
        if let stage = ScreenshotStage.requested {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ScreenshotStage.stage(stage) }
        }
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = DocumentController.shared as? DocumentController, controller.isQuitRefused else {
            return .terminateNow
        }
        controller.isQuitRefused = false
        return .terminateCancel
    }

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
    private(set) var isTerminating = false

    override func terminate(_ sender: Any?) {
        isTerminating = true
        defer { isTerminating = false }
        super.terminate(sender)
    }
}

/// The app's document controller, made first so it is the shared one.
final class DocumentController: NSDocumentController {
    /// The type a new workbook is saved as unless the user picks another.
    override var defaultType: String? { UTType.openXMLWorkbook.identifier }

    /// Whether a cell didn't take what was typed as the app was quitting, which keeps it open.
    var isQuitRefused = false

    /// The Dock, scripts and logging out quit with an Apple event, which doesn't start with `terminate(_:)`.
    private var isQuitting: Bool {
        (NSApp as? Application)?.isTerminating == true
            || NSAppleEventManager.shared().currentAppleEvent?.eventID == AEEventID(kAEQuitApplication)
    }

    /// AppKit asks this as the app quits, before it saves the documents marked as edited. One being typed in isn't
    /// marked yet, and saving one AppKit is still checking would hang.
    override var hasEditedDocuments: Bool {
        guard isQuitting else { return super.hasEditedDocuments }
        let documents = documents.compactMap { $0 as? WorkbookDocument }
        repeat {
            isQuitRefused = !documents.allSatisfy { $0.markLastChange() }
            guard !isQuitRefused else { return false }
            documents.forEach { $0.waitUntilIdle() }
        } while documents.contains { $0.isChangeUnmarked }
        return super.hasEditedDocuments
    }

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
