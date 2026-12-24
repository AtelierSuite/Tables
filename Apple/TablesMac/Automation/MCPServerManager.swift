import Foundation
import Network
import Observation
import Security

/// Runs the MCP server assistants on this Mac connect to, as set in Settings.
@MainActor
@Observable
final class MCPServerManager {
    static let shared = MCPServerManager()

    static let port: UInt16 = 48127
    private static let enabledKey = "MCPServerEnabled"
    private static let readOnlyKey = "MCPServerReadOnly"
    private static let foldersKey = "MCPAuthorizedFolders"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            update()
        }
    }

    var isReadOnly: Bool {
        didSet { UserDefaults.standard.set(isReadOnly, forKey: Self.readOnlyKey) }
    }

    private(set) var isRunning = false
    private(set) var lastError: String?
    private(set) var folders: [MCPFolder]
    private var token = ""

    @ObservationIgnored private var listener: LoopbackHTTPListener?
    @ObservationIgnored private var service: MCPService?
    /// Tells one run of the server from the next, so a late failure of an old one is ignored.
    @ObservationIgnored private var run: UUID?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private lazy var host = DocumentToolHost(server: self)

    var endpoint: String { "http://127.0.0.1:\(Self.port)\(MCPService.path)" }

    var clientConfiguration: String {
        let configuration: JSONValue = ["mcpServers": ["tables": [
            "type": "http", "url": .string(endpoint), "headers": ["Authorization": .string("Bearer " + token)],
        ]]]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(configuration)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        isReadOnly = defaults.bool(forKey: Self.readOnlyKey)
        folders = defaults.data(forKey: Self.foldersKey)
            .flatMap { try? JSONDecoder().decode([MCPFolder].self, from: $0) } ?? []
        let renewed = folders.map(\.renewed)
        if renewed != folders { setFolders(renewed) }
    }

    // MARK: - Running

    func startIfEnabled() {
        if isEnabled { update() }
    }

    /// Starts or stops the server to match the setting, one change after
    /// another, so turning it off and on again finds the port free.
    private func update() {
        enqueue { [self] in
            if isEnabled { await start() } else { await stop() }
        }
    }

    private func enqueue(_ change: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await change()
        }
    }

    private func start() async {
        guard run == nil else { return }
        lastError = nil
        let run = UUID()
        self.run = run
        do {
            if token.isEmpty { token = try MCPTokenKeychain.load() ?? "" }
            if token.isEmpty { token = try Self.makeToken() }
            let service = try await MCPService(port: Self.port, tools: MCPTools(host: host)) { [weak self] in
                await self?.acceptedToken ?? ""
            }
            self.service = service
            let listener = try LoopbackHTTPListener(port: Self.port, onFailure: { [weak self] error in
                Task { @MainActor in self?.enqueue { await self?.fail(error, in: run) } }
            }, handler: { await service.respond(to: $0) })
            try await listener.start()
            self.listener = listener
            isRunning = true
        } catch {
            await fail(error, in: run)
        }
    }

    private func stop() async {
        lastError = nil
        await tearDown()
    }

    private func tearDown() async {
        let (listener, service) = (listener, service)
        (self.listener, self.service, run) = (nil, nil, nil)
        isRunning = false
        await listener?.stop()
        await service?.stop()
    }

    private func fail(_ error: any Error, in run: UUID) async {
        guard self.run == run else { return }
        if let error = error as? NWError, case .posix(.EADDRINUSE) = error {
            lastError = String(format: String(localized: "Settings.MCP.PortInUse"), String(Self.port))
        } else {
            lastError = error.localizedDescription
        }
        await tearDown()
    }

    /// Asked for with each request, so a new token shuts out old clients at once.
    private var acceptedToken: String { isEnabled ? token : "" }

    // MARK: - Token

    func regenerateToken() {
        do {
            token = try Self.makeToken()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try MCPTokenKeychain.save(token)
        return token
    }

    // MARK: - Folders

    func addFolder(_ url: URL) {
        guard let folder = MCPFolder(url) else {
            lastError = CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: url.path]).localizedDescription
            return
        }
        setFolders(folders.filter { $0.id != folder.id } + [folder])
    }

    func removeFolder(_ folder: MCPFolder) {
        setFolders(folders.filter { $0.id != folder.id })
    }

    private func setFolders(_ new: [MCPFolder]) {
        var seen: Set<String> = []
        folders = new.filter { seen.insert($0.id).inserted }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.foldersKey)
    }
}
