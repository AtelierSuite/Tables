import Foundation
import Network
import os
import Testing
@testable import Tables
@testable import TablesEngine

@MainActor
private final class StubHost: MCPWorkbookHost {
    final class Document {
        var name: String
        var workbook: Workbook
        init(_ name: String, _ workbook: Workbook) { (self.name, self.workbook) = (name, workbook) }
    }

    var documents: [Document]
    var isReadOnly = false
    var folders = ["/Allowed"]
    var unfinished = 0
    var whileFinishing: () -> Void = {}
    init(_ documents: [Document]) { self.documents = documents }

    private func describe(_ document: Document) -> MCPWorkbook {
        MCPWorkbook(id: ObjectIdentifier(document), name: document.name, path: "/Files/\(document.name).xlsx",
                    workbook: document.workbook, activeSheetID: document.workbook.sheets[0].id)
    }

    func openWorkbooks() -> [MCPWorkbook] { documents.map(describe) }
    func recentWorkbooks() -> [MCPRecentWorkbook] {
        [MCPRecentWorkbook(name: "Old", path: "/Files/Old.xlsx", sheetNames: ["Sheet 1"])]
    }
    func open(_ recent: MCPRecentWorkbook) async throws -> MCPWorkbook {
        documents.append(Document(recent.name, Workbook()))
        return describe(documents[documents.count - 1])
    }
    func open(path: String) async throws -> MCPWorkbook? {
        guard path.hasPrefix("/Allowed/") else { return nil }
        documents.append(Document((path as NSString).lastPathComponent, Workbook()))
        return describe(documents[documents.count - 1])
    }
    func create() throws -> MCPWorkbook {
        documents.append(Document("Untitled", Workbook()))
        return describe(documents[documents.count - 1])
    }
    func save(_ id: ObjectIdentifier) async throws {}
    func edit<T>(_ id: ObjectIdentifier, _ kind: MCPChange, _ change: (inout Workbook) throws -> T) throws -> T {
        let document = try #require(documents.first { ObjectIdentifier($0) == id })
        var copy = document.workbook
        let value = try change(&copy)
        guard unfinished == 0 else { throw MCPTools.StepUnfinished() }
        document.workbook = copy
        return value
    }
    func letStepFinish() async throws {
        unfinished -= 1
        whileFinishing()
        await Task.yield()
    }
}

@MainActor
private func expenses() throws -> StubHost.Document {
    var workbook = Workbook(sheets: [Worksheet(name: "Expenses"), Worksheet(name: "Notes")])
    let rows = [["Item", "Amount", "Double"], ["Taxi", "1200", "=B2*2"], ["Lunch", "800", "=B3*2"], ["Taxi", "300", "=B4*2"]]
    try WorkbookAutomation.enter(rows.map { $0.map { .typed($0) } }, at: CellAddress(a1: "A1")!, sheet: 0, in: &workbook)
    return StubHost.Document("Expenses", workbook)
}

@MainActor
@Suite("Assistants' tools")
struct MCPToolsTests {
    private func call(_ host: StubHost, _ tool: MCPTools.Tool, _ arguments: MCPTools.Arguments = [:]) async throws -> JSONValue {
        try await MCPTools(host: host).call(tool, arguments)
    }

    @Test("Workbooks are listed with their sheets and headings, recent ones apart")
    func listing() async throws {
        let list = try await call(StubHost([expenses()]), .listWorkbooks)
        let sheet = try #require(list["open"]?.array?.first?["sheets"]?.array?.first)
        #expect(sheet["used_range"] == "A1:C4")
        #expect(sheet["headings"] == ["A": "Item", "B": "Amount", "C": "Double"])
        #expect(list["recent"]?.array?.first?["name"] == "Old")
    }

    @Test("Recent workbooks and files in the allowed folders open, and nothing else")
    func opening() async throws {
        let host = StubHost([])
        #expect(try await call(host, .listWorkbooks)["folders"] == ["/Allowed"])
        #expect(try await call(host, .openWorkbook, ["workbook": "old"])["name"] == "Old")
        #expect(try await call(host, .openWorkbook, ["workbook": "/Allowed/Plan.xlsx"])["name"] == "Plan.xlsx")
        for path: JSONValue in ["/Elsewhere/Plan.xlsx", "Plan.xlsx"] {
            await #expect(throws: MCPTools.Failure.self) { try await self.call(host, .openWorkbook, ["workbook": path]) }
        }
        #expect(host.documents.count == 2)
    }

    @Test("Paths and symlinks leading out of a folder are refused")
    func containment() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appending(path: "MCPFolder-\(UUID().uuidString)")
        defer { try? files.removeItem(at: base) }
        let folder = base.appending(path: "Work"), sibling = base.appending(path: "Work 2")
        for directory in [folder.appending(path: "Sub"), sibling] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for file in [folder.appending(path: "Sub/In.xlsx"), sibling.appending(path: "Out.xlsx")] { try Data().write(to: file) }
        let link = { (name: String, target: URL) in
            try files.createSymbolicLink(at: base.appending(path: name), withDestinationURL: target)
        }
        try link("Work/Leak.xlsx", sibling.appending(path: "Out.xlsx"))
        try link("Work/LeakFolder", sibling)
        try link("Work/Alias.xlsx", folder.appending(path: "Sub/In.xlsx"))
        try link("Shortcut", folder)

        func opens(_ path: String, in root: URL) -> String? {
            MCPFolder.file(at: base.path + "/" + path, in: root)?.lastPathComponent
        }
        #expect(opens("Work/Sub/In.xlsx", in: folder) == "In.xlsx")
        #expect(opens("Work/Sub/../Sub/In.xlsx", in: folder) == "In.xlsx")
        #expect(opens("Work/Alias.xlsx", in: folder) == "In.xlsx")
        #expect(opens("Shortcut/Sub/In.xlsx", in: folder) == "In.xlsx")
        #expect(opens("Work/Sub/In.xlsx", in: base.appending(path: "Shortcut")) == "In.xlsx")
        for path in ["Work 2/Out.xlsx", "Work/../Work 2/Out.xlsx", "Work/Leak.xlsx", "Work/LeakFolder/Out.xlsx",
                     "Work/Missing.xlsx", "Work"] {
            #expect(opens(path, in: folder) == nil)
        }
        #expect(MCPFolder.file(at: "Sub/In.xlsx", in: folder) == nil)
    }

    @Test("Folders are kept with a bookmark that finds them again")
    func folderBookmarks() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "MCPFolder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let folder = try #require(MCPFolder(url))
        let kept = try JSONDecoder().decode(MCPFolder.self, from: JSONEncoder().encode(folder))
        #expect(kept == folder)
        #expect(kept.url?.lastPathComponent == url.lastPathComponent)
        var unreachable = folder
        unreachable.bookmark = Data("gone".utf8).base64EncodedString()
        #expect(unreachable.renewed == unreachable)
    }

    @Test("Read-only mode refuses every tool that changes something")
    func readOnly() async throws {
        let host = try StubHost([expenses()])
        host.isReadOnly = true
        let before = host.documents[0].workbook
        let samples: [String: JSONValue] = [
            "start": "A1", "rows": [["X"]], "range": "A1:A2", "content": "X", "column": "A", "axis": "rows", "at": "1",
            "sheet": "Notes", "name": "New",
        ]
        let changing = MCPTools.Tool.allCases.filter(\.changesWorkbooks)
        #expect(changing.count == 13)
        for tool in changing {
            let required = tool.inputSchema["required"]?.array?.compactMap(\.string) ?? []
            let arguments = samples.filter { required.contains($0.key) }
            let error = await #expect(throws: MCPTools.Failure.self) { try await self.call(host, tool, arguments) }
            #expect(error?.message.contains("read-only") == true)
        }
        #expect(host.documents.count == 1 && host.documents[0].workbook == before)
        #expect(try await call(host, .listWorkbooks)["read_only"] == true)
        #expect(try await call(host, .readRange, ["range": "A2"])["rows"] == [["Taxi"]])
        #expect(try await call(host, .calculate, ["formula": "=SUM(B:B)"])["value"] == 2300)
        #expect(try await call(host, .openWorkbook, ["workbook": "Old"])["name"] == "Old")
        for tool in MCPTools.Tool.allCases where tool.isReadOnly {
            #expect(!tool.changesWorkbooks)
        }
        host.isReadOnly = false
        _ = try await call(host, .clearRange, ["workbook": "Expenses", "sheet": "Expenses", "range": "A2"])
        #expect(host.documents[0].workbook != before)
    }

    @Test("With several workbooks or sheets, a change has to say which")
    func choosing() async throws {
        let host = try StubHost([expenses(), StubHost.Document("Budget", Workbook())])
        await #expect(throws: MCPTools.Failure.self) { try await self.call(host, .readRange) }
        await #expect(throws: MCPTools.Failure.self) {
            try await self.call(host, .clearRange, ["workbook": "Expenses", "range": "A1"])
        }
        await #expect(throws: MCPTools.Failure.self) {
            try await self.call(host, .deleteSheet, ["workbook": "Expenses", "sheet": " "])
        }
        #expect(host.documents[0].workbook.sheets.count == 2)
        #expect(try await call(host, .readRange, ["workbook": "expenses.xlsx", "range": "A2"])["rows"] == [["Taxi"]])
        #expect(try await call(host, .readRange, ["workbook": "/Files/Budget.xlsx"])["workbook"] == "Budget")
    }

    @Test("Cells read as shown or as formulas, a limited number at a time")
    func reading() async throws {
        let host = try StubHost([expenses()])
        #expect(try await call(host, .readRange, ["range": "A2:C2"])["rows"] == [["Taxi", "1200", "2400"]])
        #expect(try await call(host, .readRange, ["range": "A2:C2", "content": "formulas"])["rows"] == [["Taxi", 1200, "=B2*2"]])
        let part = try await call(host, .readRange, ["range": "A1:B9000"])
        #expect(part["range"] == "A1:B2500")
        #expect(part["next_range"] == "A2501:B9000")
        let found = try await call(host, .findRows, ["column": "Item", "condition": "Taxi"])
        #expect(found["rows"]?.array?.compactMap { $0["row"] } == [2, 4])
        #expect(try await call(host, .calculate, ["formula": "=SUMIF(A:A,\"Taxi\",B:B)"])["value"] == 1500)
    }

    @Test("Hidden formulas stay hidden")
    func hiddenFormulas() async throws {
        let document = try expenses()
        let address = CellAddress(a1: "C2")!
        document.workbook.sheets[0][address].style.isFormulaHidden = true
        document.workbook.sheets[0].protect()
        #expect(try await call(StubHost([document]), .readRange, ["range": "C2", "content": "formulas"])["rows"] == [["2400"]])
    }

    @Test("Writing enters text as typed, numbers as they are, and leaves null alone")
    func writing() async throws {
        let host = try StubHost([expenses()])
        let result = try await call(host, .writeCells, [
            "sheet": "Expenses", "start": "A2", "rows": [["Bus", .number(0.1234567890123)], [.null, true], ["'007", "=1/0"]],
        ])
        let sheet = host.documents[0].workbook.sheets[0]
        #expect(result["range"] == "A2:B4")
        #expect(result["errors"] == [["cell": "B4", "error": "#DIV/0!"]])
        #expect(sheet[CellAddress(a1: "B2")!].value == .number(0.1234567890123))
        #expect(sheet[CellAddress(a1: "C2")!].value == .number(0.2469135780246))
        #expect(sheet[CellAddress(a1: "A3")!].value == .text("Lunch"))
        #expect(sheet[CellAddress(a1: "B3")!].value == .boolean(true))
        #expect(sheet[CellAddress(a1: "A4")!].value == .text("007"))
    }

    @Test("Added rows go under their headings, with formulas filled down")
    func appending() async throws {
        let host = try StubHost([expenses()])
        let result = try await call(host, .appendRows, [
            "sheet": "Expenses", "rows": [["Item": "Tea", "Amount": 250], ["amount": 5, "A": "Gum"]],
        ])
        #expect(result["rows"] == [5, 6])
        #expect(try await call(host, .readRange, ["range": "A5:C6"])["rows"] == [["Tea", "250", "500"], ["Gum", "5", "10"]])
        let before = host.documents[0].workbook
        await #expect(throws: MCPTools.Failure.self) {
            try await self.call(host, .appendRows, ["sheet": "Expenses", "rows": [["Item": "Pen"], ["Price": 5]]])
        }
        #expect(host.documents[0].workbook == before)
    }

    @Test("Ranges fill, sort, clear and take formatting")
    func ranges() async throws {
        let host = try StubHost([expenses()])
        _ = try await call(host, .fillRange, ["sheet": "Expenses", "range": "D2:D4", "content": "=B2+1"])
        #expect(try await call(host, .readRange, ["range": "D2:D4"])["rows"] == [["1201"], ["801"], ["301"]])
        _ = try await call(host, .clearRange, ["sheet": "Expenses", "range": "C1:D4"])
        _ = try await call(host, .sortRange, ["sheet": "Expenses", "range": "A1:B4", "column": "Amount", "order": "ascending"])
        #expect(try await call(host, .readRange)["rows"] == [["Item", "Amount"], ["Taxi", "300"], ["Lunch", "800"], ["Taxi", "1200"]])
        _ = try await call(host, .formatCells, [
            "sheet": "Expenses", "range": "B2:B4", "number_format": "#,##0.00", "bold": true, "fill_color": "#ffcc00",
        ])
        let cell = host.documents[0].workbook.sheets[0][CellAddress(a1: "B4")!]
        #expect(cell.style.isBold)
        #expect(cell.style.fillColorHex == "FFFFCC00")
        #expect(try await call(host, .readRange, ["range": "B4"])["rows"] == [["1,200.00"]])
        await #expect(throws: MCPTools.Failure.self) {
            try await self.call(host, .formatCells, ["sheet": "Expenses", "range": "B2", "text_color": "red"])
        }
    }

    @Test("Rows, columns and sheets come and go, with formulas following")
    func structure() async throws {
        let host = try StubHost([expenses()])
        _ = try await call(host, .insertLines, ["sheet": "Expenses", "axis": "rows", "at": "2", "count": 2])
        #expect(try await call(host, .readRange, ["range": "C4", "content": "formulas"])["rows"] == [["=B4*2"]])
        _ = try await call(host, .deleteLines, ["sheet": "Expenses", "axis": "rows", "at": "2", "count": 2])
        _ = try await call(host, .deleteLines, ["sheet": "Expenses", "axis": "columns", "at": "C"])
        #expect(try await call(host, .readRange, ["range": "A2:C2"])["rows"] == [["Taxi", "1200", ""]])
        await #expect(throws: WorkbookAutomation.Failure.self) {
            try await self.call(host, .deleteLines, ["sheet": "Expenses", "axis": "rows", "at": "1", "count": 10_000])
        }
        #expect(try await call(host, .addSheet, ["name": "2027"])["sheets"] == ["Expenses", "Notes", "2027"])
        #expect(try await call(host, .renameSheet, ["sheet": "2027", "name": "Plan"])["sheets"] == ["Expenses", "Notes", "Plan"])
        #expect(try await call(host, .deleteSheet, ["sheet": "Notes"])["sheets"] == ["Expenses", "Plan"])
    }

    @Test("Numbers far outside the sheet are refused", arguments: [
        "1048577", "9223372036854775807", "9223372036854775808", "-9223372036854775808", "0", "ZZZZZZZZZZZZZZZZZZZZ",
    ])
    func hugeNumbers(_ number: String) async throws {
        let host = try StubHost([expenses()])
        let before = host.documents[0].workbook
        let samples: [(MCPTools.Tool, MCPTools.Arguments)] = ["rows", "columns"].flatMap { axis in
            [MCPTools.Tool.insertLines, .deleteLines].flatMap { tool in
                [(tool, ["axis": .string(axis), "at": .string(number), "count": 10_000])]
                    + (Double(number).map { [(tool, ["axis": .string(axis), "at": "1", "count": .number($0)])] } ?? [])
            }
        } + [
            (.writeCells, ["start": .string("A" + number), "rows": [["X"], ["Y"]]]),
            (.writeCells, ["start": .string(number + "1"), "rows": [["X", "Y"]]]),
            (.fillRange, ["range": .string("A1:A" + number), "content": "X"]),
            (.clearRange, ["range": .string("A" + number + ":B" + number)]),
            (.sortRange, ["range": "A1:B4", "column": .string(number)]),
            (.formatCells, ["range": .string("A" + number), "bold": true]),
            (.readRange, ["range": .string("A" + number + ":A" + number)]),
            (.findRows, ["column": .string(number), "condition": "X"]),
        ]
        for (tool, arguments) in samples {
            await #expect(throws: (any Error).self, "\(tool) \(arguments)") {
                try await self.call(host, tool, arguments.merging(["sheet": "Expenses"]) { $1 })
            }
        }
        #expect(host.documents[0].workbook == before)
    }

    @Test("Arguments are held to the tool's schema")
    func arguments() async throws {
        let host = try StubHost([expenses()])
        for arguments: MCPTools.Arguments in [[:], ["formula": 3], ["formula": "=1", "sheeet": "Expenses"]] {
            await #expect(throws: MCPTools.Failure.self) { try await self.call(host, .calculate, arguments) }
        }
        await #expect(throws: MCPTools.Failure.self) { try await self.call(host, .readRange, ["content": "raw"]) }
    }
}

@MainActor
@Suite("Assistants' undo steps")
struct AssistantUndoTests {
    private final class Text { var value = "" }

    private func append(_ letter: String, to text: Text, with manager: UndoManager) {
        let old = text.value
        text.value += letter
        register(old, text, manager)
    }

    private func register(_ old: String, _ text: Text, _ manager: UndoManager) {
        manager.registerUndo(withTarget: text) { text in
            MainActor.assumeIsolated {
                let current = text.value
                text.value = old
                register(current, text, manager)
            }
        }
    }

    private func finish(_ manager: UndoManager) async throws {
        for _ in 0..<200 where manager.groupingLevel > 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(manager.groupingLevel == 0)
    }

    @Test("An assistant's change never closes or joins the person's step")
    func separateSteps() async throws {
        let (manager, text) = (UndoManager(), Text())
        append("a", to: text, with: manager)
        #expect(throws: MCPTools.StepUnfinished.self) {
            try manager.asOwnStep { append("X", to: text, with: manager) }
        }
        #expect(text.value == "a" && manager.groupingLevel == 1)
        try await finish(manager)

        for letter in ["B", "C"] { try manager.asOwnStep { append(letter, to: text, with: manager) } }
        #expect(manager.groupingLevel == 0 && manager.groupsByEvent)
        append("d", to: text, with: manager)
        try await finish(manager)

        for expected in ["aBC", "aB", "a", ""] {
            manager.undo()
            #expect(text.value == expected)
        }
        #expect(!manager.canUndo)
        for expected in ["a", "aB", "aBC", "aBCd"] {
            manager.redo()
            #expect(text.value == expected)
        }
        #expect(!manager.canRedo)
        try await finish(manager)
    }

    private let write: MCPTools.Arguments = ["sheet": "Expenses", "start": "A1", "rows": [["Changed"]]]

    @Test("A tool waits for the person's step and starts over from what they left")
    func waiting() async throws {
        let document = try expenses()
        let host = StubHost([document])
        host.unfinished = 2
        host.whileFinishing = { document.workbook.sheets[0][CellAddress(a1: "B1")!] = Cell(value: .text("Typed")) }
        _ = try await MCPTools(host: host).call(.writeCells, write)
        #expect(document.workbook.sheets[0][CellAddress(a1: "A1")!].value == .text("Changed"))
        #expect(document.workbook.sheets[0][CellAddress(a1: "B1")!].value == .text("Typed"))

        host.unfinished = 1
        host.whileFinishing = { host.isReadOnly = true }
        await #expect(throws: MCPTools.Failure.self) { try await MCPTools(host: host).call(.clearRange, ["range": "A1", "sheet": "Expenses"]) }
        #expect(document.workbook.sheets[0][CellAddress(a1: "A1")!].value == .text("Changed"))
    }

    @Test("A tool gives up when the step stays open or the call is cancelled")
    func givingUp() async throws {
        let document = try expenses()
        let before = document.workbook
        let host = StubHost([document])
        host.unfinished = .max
        await #expect(throws: MCPTools.Failure.self) {
            try await MCPTools(host: host).call(.writeCells, write, patience: .milliseconds(20))
        }
        let call = Task { try await MCPTools(host: host).call(.writeCells, write) }
        host.whileFinishing = {
            host.unfinished = 0
            call.cancel()
        }
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(document.workbook == before)
    }
}

@Suite("Assistants' connection")
struct LoopbackTests {
    private static func read(_ text: String, by size: Int = .max) throws -> LoopbackRequest? {
        var reader = LoopbackRequestReader()
        var rest = Data(text.utf8)[...]
        while !rest.isEmpty {
            if let request = try reader.append(Data(rest.prefix(size))) { return request }
            rest = rest.dropFirst(size)
        }
        return nil
    }

    @Test("A request is read whole, however it is split up", arguments: [1, 7, .max])
    func splitting(size: Int) throws {
        let sized = try #require(try Self.read("POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\n\r\nabc", by: size))
        #expect(sized.method == "POST" && sized.path == "/mcp")
        #expect(sized.header("host") == "localhost")
        #expect(sized.body == Data("abc".utf8))
        let head = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: Chunked\r\n\r\n"
        let chunked = try #require(try Self.read(head + "4;note=x\r\nab\r\n\r\nA\r\n0123456789\r\n0\r\nTrailer: x\r\n\r\n", by: size))
        #expect(chunked.body == Data("ab\r\n0123456789".utf8))
        #expect(try Self.read(head + "3\r\nabc\r\n0\r\n", by: size) == nil)
        #expect(try Self.read("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", by: size)?.body.isEmpty == true)
    }

    @Test("Requests that are malformed or too large are refused")
    func refusals() throws {
        let chunked = "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n"
        let limit = LoopbackRequestReader.bodyLimit
        for (text, failure) in [
            ("nonsense\r\n\r\n", LoopbackRequestReader.Failure.malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: -1\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\nHost : localhost\r\n\r\n", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nContent-Length: 3\r\n\r\nabc", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(limit + 1)\r\n\r\n", .tooLarge),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip, chunked\r\n\r\n", .unsupportedEncoding),
            (chunked + "-1\r\n", .malformed), (chunked + "\r\n", .malformed), (chunked + "3\r\nabcd\r\n", .malformed),
            (chunked + String(limit + 1, radix: 16) + "\r\n", .tooLarge),
            (chunked + "3\r\nabc\r\n" + String(limit - 2, radix: 16) + "\r\n", .tooLarge),
            ("GET / HTTP/1.1\r\nHost: localhost\r\nX: " + String(repeating: "x", count: LoopbackRequestReader.headerLimit), .tooLarge),
        ] {
            #expect(throws: failure) { try Self.read(text) }
        }
        let whole = String(repeating: "x", count: limit)
        #expect(try Self.read(chunked + String(limit, radix: 16) + "\r\n" + whole + "\r\n0\r\n\r\n")?.body.count == limit)
    }

    /// Sends `text` and gives everything that comes back before the connection closes.
    private static func exchange(_ text: String, port: UInt16) async throws -> String {
        let connection = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        if !text.isEmpty { connection.send(content: Data(text.utf8), completion: .idempotent) }
        var reply = Data()
        while true {
            let (data, isOver) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete || error != nil))
                }
            }
            reply.append(data ?? Data())
            if isOver { return String(decoding: reply, as: UTF8.self) }
        }
    }

    private static func echo(patience: Duration = .seconds(15)) async throws -> (LoopbackHTTPListener, UInt16) {
        let listener = try LoopbackHTTPListener(port: 0, patience: patience) { request in
            guard request.path == "/stream" else { return LoopbackResponse(status: 200, body: .data(request.body)) }
            return LoopbackResponse(status: 200, body: .stream(AsyncThrowingStream { stream in
                for part in ["one ", "two"] { stream.yield(Data(part.utf8)) }
                stream.finish()
            }))
        }
        try await listener.start()
        return (listener, try #require(listener.port))
    }

    @Test("The listener answers sized, chunked and streamed messages, and closes")
    func answering() async throws {
        let (listener, port) = try await Self.echo()
        let sized = try await Self.exchange("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\nhi", port: port)
        #expect(sized.hasPrefix("HTTP/1.1 200 ") && sized.contains("Content-Length: 2\r\n") && sized.hasSuffix("\r\n\r\nhi"))
        let chunked = try await Self.exchange(
            "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n", port: port)
        #expect(chunked.hasSuffix("\r\n\r\nhi"))
        let streamed = try await Self.exchange("GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n", port: port)
        #expect(streamed.hasSuffix("\r\n\r\none two") && !streamed.contains("Content-Length"))
        #expect(try await Self.exchange("nonsense\r\n\r\n", port: port).hasPrefix("HTTP/1.1 400 "))
        await listener.stop()
    }

    @Test("Connections left idle are dropped, making room for others", .timeLimit(.minutes(1)))
    func idling() async throws {
        let (listener, port) = try await Self.echo(patience: .seconds(1))
        try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<LoopbackHTTPListener.connectionLimit {
                group.addTask { try await Self.exchange(index.isMultiple(of: 2) ? "" : "POST / HTTP/1.1\r\nHost: localhost\r\n", port: port) }
            }
            for try await reply in group { #expect(reply.isEmpty) }
        }
        #expect(try await Self.exchange("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", port: port).hasPrefix("HTTP/1.1 200 "))
        await listener.stop()
    }

    @Test("A port in use is reported once, and the port is free again after stopping")
    func portInUse() async throws {
        let (first, port) = try await Self.echo()
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let make = {
            try LoopbackHTTPListener(port: port, onFailure: { _ in failures.withLock { $0 += 1 } },
                                     handler: { _ in LoopbackResponse(status: 200) })
        }
        let second = try make()
        let error = await #expect(throws: NWError.self) { try await second.start() }
        #expect(error == .posix(.EADDRINUSE))
        await second.stop()
        await first.stop()
        let third = try make()
        try await third.start()
        await third.stop()
        #expect(failures.withLock { $0 } == 0)
    }
}
