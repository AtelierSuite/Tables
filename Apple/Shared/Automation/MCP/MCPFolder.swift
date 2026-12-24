import Foundation

/// A folder assistants may open workbooks from, kept across launches.
struct MCPFolder: Codable, Identifiable, Hashable, Sendable {
    var path: String
    var bookmark: String

    var id: String { path }

    init?(_ url: URL) {
        guard let bookmark = WorkbookFiles.bookmark(for: url) else { return nil }
        path = url.standardizedFileURL.path
        self.bookmark = bookmark
    }

    /// The folder where it is now, with its bookmark renewed if it has gone
    /// stale. One that can't be reached, as on a disk not connected, stays as it was.
    var renewed: MCPFolder {
        guard let data = Data(base64Encoded: bookmark) else { return self }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: WorkbookFiles.bookmarkResolution,
                                 relativeTo: nil, bookmarkDataIsStale: &isStale) else { return self }
        guard isStale || url.standardizedFileURL.path != path else { return self }
        return MCPFolder(url) ?? self
    }

    var url: URL? { SpreadsheetLibrary.resolve(bookmark) }

    static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~/") }

    /// The file a path leads to once every symlink and `..` is followed, or
    /// nil when there is none or it lies outside the folder.
    static func file(at path: String, in folder: URL) -> URL? {
        guard isPath(path) else { return nil }
        let full = path.hasPrefix("~/") ? home + path.dropFirst() : path
        guard let root = realPath(folder.path), let file = realPath(full) else { return nil }
        let rootParts = URL(filePath: root).pathComponents, parts = URL(filePath: file).pathComponents
        guard parts.count > rootParts.count, parts.starts(with: rootParts) else { return nil }
        return URL(filePath: file)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The person's own home folder: in the sandbox, `NSHomeDirectory()` is the app's container.
    private static var home: String {
        getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) } ?? NSHomeDirectory()
    }
}
