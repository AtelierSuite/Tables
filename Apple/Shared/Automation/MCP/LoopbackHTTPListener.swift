import Foundation
import Network
import os

/// Takes HTTP requests from programs on this Mac alone, one per connection.
final class LoopbackHTTPListener: Sendable {
    typealias Handler = @Sendable (LoopbackRequest) async -> LoopbackResponse

    private struct State {
        var connections: [ObjectIdentifier: NWConnection] = [:]
        var start: CheckedContinuation<Void, any Error>?
        var stops: [CheckedContinuation<Void, Never>] = []
        var isCancelled = false
        var isStopped = false
    }

    static let connectionLimit = 32

    private let listener: NWListener
    private let handler: Handler
    private let onFailure: @Sendable (any Error) -> Void
    /// How long a request may take to arrive, and each part of a response to be taken.
    private let patience: Duration
    private let queue = DispatchQueue(label: "com.tsubuzaki.Tables.LoopbackHTTPListener")
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(port: UInt16, patience: Duration = .seconds(15), onFailure: @escaping @Sendable (any Error) -> Void = { _ in },
         handler: @escaping Handler) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw POSIXError(.EINVAL) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.patience = patience
        self.handler = handler
        self.onFailure = onFailure
    }

    var port: UInt16? { listener.port?.rawValue }

    /// Returns once connections are being taken, or throws, such as when
    /// another program has the port.
    func start() async throws {
        listener.stateUpdateHandler = { [weak self] in self?.listenerDidChange(to: $0) }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            accept(connection)
        }
        try await withCheckedThrowingContinuation { continuation in
            state.withLock { $0.start = continuation }
            listener.start(queue: queue)
        }
    }

    /// Returns once the port has been let go.
    func stop() async {
        close()
        await withCheckedContinuation { continuation in
            let isCancelled = state.withLock { state in
                if !state.isCancelled { state.stops.append(continuation) }
                return state.isCancelled
            }
            if isCancelled { continuation.resume() }
        }
    }

    private func close() {
        let connections = state.withLock { state in
            state.isStopped = true
            defer { state.connections = [:] }
            return Array(state.connections.values)
        }
        listener.cancel()
        connections.forEach { $0.cancel() }
    }

    private func listenerDidChange(to newState: NWListener.State) {
        let result: Result<Void, any Error>
        switch newState {
        case .ready: result = .success(())
        case .failed(let error), .waiting(let error): result = .failure(error)
        case .cancelled:
            result = .failure(CancellationError())
            let stops = state.withLock { state in
                state.isCancelled = true
                defer { state.stops = [] }
                return state.stops
            }
            stops.forEach { $0.resume() }
        default: return
        }
        let (start, wasStopped) = state.withLock { state in
            defer { state.start = nil }
            return (state.start, state.isStopped)
        }
        // Closing marks it stopped, so the cancellation that follows isn't taken for a failure of its own.
        if case .failure = result { close() }
        if let start {
            start.resume(with: result)
        } else if case .failure(let error) = result, !wasStopped {
            onFailure(error)
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let isAccepted = state.withLock { state in
            guard !state.isStopped, state.connections.count < Self.connectionLimit else { return false }
            state.connections[id] = connection
            return true
        }
        guard isAccepted else { return connection.cancel() }
        connection.start(queue: queue)
        Task {
            try? await serve(connection)
            connection.cancel()
            state.withLock { $0.connections[id] = nil }
        }
    }

    private func serve(_ connection: NWConnection) async throws {
        let response: LoopbackResponse
        do {
            guard let request = try await limited(connection, { try await Self.request(from: connection) }) else { return }
            response = await handler(request)
        } catch let failure as LoopbackRequestReader.Failure {
            response = failure.response
        }
        switch response.body {
        case .data(let data):
            try await limited(connection) { try await Self.send(response.head + data, over: connection) }
        case .stream(let parts):
            try await limited(connection) { try await Self.send(response.head, over: connection) }
            for try await part in parts {
                try await limited(connection) { try await Self.send(part, over: connection) }
            }
        }
    }

    /// Cancels the connection, and so whatever waits on it, if `body` takes too long.
    private func limited<T: Sendable>(_ connection: NWConnection, _ body: () async throws -> T) async throws -> T {
        let deadline = Task { [patience] in
            guard (try? await Task.sleep(for: patience)) != nil else { return }
            connection.cancel()
        }
        defer { deadline.cancel() }
        return try await body()
    }

    private static func request(from connection: NWConnection) async throws -> LoopbackRequest? {
        var reader = LoopbackRequestReader()
        while let data = try await receive(from: connection) {
            if let request = try reader.append(data) { return request }
        }
        return nil
    }

    private static func receive(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                if let error { return continuation.resume(throwing: error) }
                continuation.resume(returning: data?.isEmpty == false ? data : nil)
            }
        }
    }

    private static func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
