import SwiftUI
import TablesEngine

#if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
@main
struct TablesApp: App {
    @State private var document: TablesDocument
    private let source: URL

    init() {
        guard Bundle.main.object(forInfoDictionaryKey: "AtelierScreenshotBuild") as? Bool == true,
              let name = UserDefaults.standard.string(forKey: "ScreenshotDocument"),
              name == (name as NSString).lastPathComponent,
              !name.hasPrefix(".") else { fatalError("Run capture.sh to stage a sample document") }
        let url = URL.cachesDirectory.appending(path: "ScreenshotSamples").appending(path: name)
        source = url
        do {
            _document = State(initialValue: try TablesDocument(sample: url))
        } catch {
            fatalError("Cannot read the sample document: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                WorkbookView(document: $document, fileURL: nil)
                    .navigationTitle(source.deletingPathExtension().lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}
#else
@main
struct TablesApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: TablesDocument()) { configuration in
            WorkbookView(document: configuration.$document, fileURL: configuration.fileURL)
        }
        #if os(macOS)
        .defaultSize(width: 1080, height: 720)
        #endif
        #if os(iOS)
        .commands { WorkbookCommands() }
        #endif

        // An empty title, so the feature wall carries the header on its own.
        // With no title at all, the scene falls back to the app's name.
        DocumentGroupLaunchScene(Text(verbatim: "")) {
            NewDocumentButton("Launch.NewWorkbook", contentType: .openXMLWorkbook)
        } background: {
            DocumentLaunchBackground()
        } backgroundAccessoryView: { geometry in
            DocumentLaunchFeatureWall(geometry: geometry)
        }
    }
}
#endif
