import Foundation
import MCP

/// Tables' tools behind the MCP SDK, which speaks the protocol and checks each request.
struct MCPService: Sendable {
    static let path = "/mcp"

    private let server: Server
    private let transport: StatelessHTTPServerTransport

    init(port: UInt16, tools: MCPTools, token: @escaping @Sendable () async -> String) async throws {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        server = Server(
            info: Implementation(name: "tables", version: version, title: "Tables"),
            instructions: MCPTools.instructions, capabilities: .init(tools: .init()),
            // Kept well under the listener's limit on connections, which these hold on to.
            configuration: .init(maximumSubscriptionStreams: 8))
        transport = StatelessHTTPServerTransport(validators: [
            OriginValidator.localhost(port: Int(port)), TokenValidator(token: token),
            AcceptHeaderValidator(mode: .requiresJSON), ContentTypeValidator(), ProtocolVersionValidator(),
        ])
        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: MCPTools.Tool.allCases.map(\.definition))
        }
        await server.setHandler(for: CallTool.self) { parameters, _ in
            guard let tool = MCPTools.Tool(rawValue: parameters.name) else {
                throw MCPError.invalidParams("Unknown tool: \(parameters.name)")
            }
            do {
                let output = try await tools.call(tool, (parameters.arguments ?? [:]).mapValues(JSONValue.init))
                return CallTool.Result(content: [.text(output.text)], isError: false)
            } catch {
                return CallTool.Result(content: [.text(error.localizedDescription)], isError: true)
            }
        }
        try await server.start(transport: transport)
    }

    func respond(to request: LoopbackRequest) async -> LoopbackResponse {
        guard request.path == Self.path else { return LoopbackResponse(status: 404) }
        let response = await transport.handleRequest(HTTPRequest(
            method: request.method, headerFields: request.headers.map { ($0.name, $0.value) }, body: request.body,
            path: request.path))
        let body: LoopbackResponse.Body = switch response.body {
        case .empty: .data(Data())
        case .data(let data): .data(data)
        case .stream(let events): .stream(events)
        }
        return LoopbackResponse(status: response.statusCode, headers: response.headers, body: body)
    }

    func stop() async { await server.stop() }
}

/// The SDK's own check is for OAuth, which needs a sign-in server.
private struct TokenValidator: HTTPRequestValidator {
    let token: @Sendable () async -> String

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) async -> HTTPResponse? {
        let parts = (request.value(forHeader: HTTPHeaderName.authorization) ?? "").split(separator: " ", maxSplits: 1)
        let expected = Array(await token().utf8)
        let given = parts.count == 2 && parts[0].lowercased() == "bearer" ? Array(parts[1].utf8) : []
        guard !expected.isEmpty, given.count == expected.count,
              zip(given, expected).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else {
            return .error(statusCode: 401, .invalidRequest("Unauthorized"), headers: ["WWW-Authenticate": "Bearer"])
        }
        return nil
    }
}

private extension MCPTools.Tool {
    var definition: Tool {
        Tool(name: rawValue, description: description, inputSchema: Value(inputSchema), title: title,
             annotations: [.title(title), .readOnly(isReadOnly), .destructive(isDestructive), .closedWorld])
    }
}

private extension JSONValue {
    init(_ value: MCP.Value) {
        self = switch value {
        case .null: .null
        case .bool(let value): .bool(value)
        case .int(let value): .number(Double(value))
        case .double(let value): .number(value)
        case .string(let value): .string(value)
        case .array(let items): .array(items.map(JSONValue.init))
        case .object(let members): .object(members.mapValues(JSONValue.init))
        }
    }
}

private extension Value {
    init(_ value: JSONValue) {
        self = switch value {
        case .null: .null
        case .bool(let value): .bool(value)
        case .number(let value): Int(exactly: value).map(Value.int) ?? .double(value)
        case .string(let value): .string(value)
        case .array(let items): .array(items.map(Value.init))
        case .object(let members): .object(members.mapValues(Value.init))
        }
    }
}
