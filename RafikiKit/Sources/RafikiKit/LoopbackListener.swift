import Foundation
import Network

/// Why the callback listener could not bind.
enum LoopbackListenerError: Error, LocalizedError, Equatable, Sendable {
    case portUnavailable(UInt32)
    case failed

    var errorDescription: String? {
        switch self {
        case .portUnavailable(let port):
            "cannot listen on callback port \(port): the port is already taken"
        case .failed:
            "cannot open the sign-in callback listener"
        }
    }
}

/// Reads one form-encoded parameter from a raw query without rewriting the query.
enum OIDCQuery {
    static func parameter(_ name: String, in query: String) -> String? {
        for field in query.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawName = parts.first, decode(String(rawName)) == name else { continue }
            guard parts.count == 2 else { return "" }
            return decode(String(parts[1]))
        }
        return nil
    }

    static func parameter(_ name: String, in url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let query = components.percentEncodedQuery
        else { return nil }
        return parameter(name, in: query)
    }

    private static func decode(_ text: String) -> String? {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
}

/// A loopback HTTP listener that answers the single OIDC redirect the
/// browser makes after sign-in and hands its raw query to the flow.
actor LoopbackListener {
    private static let readLimit = 16_384
    private static let connectionTimeout = Duration.seconds(5)
    private static let callbackPath = "/oidc/callback"
    private static let successBody = "Signed in. You can return to Rafiki."
    private static let notFoundBody = "Not found."

    private enum CallbackState: Sendable {
        case awaitingState
        case expected(String)
        case unrestricted
    }

    nonisolated let queries: AsyncStream<String>

    private let queue = DispatchQueue(label: "dev.graveland.rafiki.loopback")
    private let queryContinuation: AsyncStream<String>.Continuation
    private var callbackState = CallbackState.awaitingState
    private var listener: NWListener?
    private var listening = false
    private var port: UInt16?
    private var wantedPort: UInt16 = 0
    private var bindFailure: LoopbackListenerError?
    private var delivered = false
    private var closed = false
    private var nextConnectionID = 0
    private var connections: [Int: NWConnection] = [:]
    private var buffers: [Int: Data] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]

    init() {
        let (stream, continuation) = AsyncStream<String>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        queries = stream
        queryContinuation = continuation
    }

    /// Binds `127.0.0.1` to `port`, or to a free port when it is 0, and
    /// returns the port that took the bind.
    func bind(port: UInt16) async throws -> UInt16 {
        guard !closed else { throw CancellationError() }
        stopListener()
        wantedPort = port
        bindFailure = nil
        let endpointPort: NWEndpoint.Port
        if port == 0 {
            endpointPort = .any
        } else {
            guard let value = NWEndpoint.Port(rawValue: port) else {
                throw LoopbackListenerError.portUnavailable(UInt32(port))
            }
            endpointPort = value
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw Self.failure(for: port)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { await self?.stateChanged(state, of: listener) }
        }
        listener.start(queue: queue)
        for _ in 0..<200 {
            if Task.isCancelled {
                stopListener()
                throw CancellationError()
            }
            if let failure = bindFailure {
                stopListener()
                throw failure
            }
            if listening, let bound = self.port {
                return bound
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        stopListener()
        throw Self.failure(for: port)
    }

    /// Closes the listener and finishes the query stream. Later binds fail.
    func close() {
        guard !closed else { return }
        closed = true
        stopListener()
        queryContinuation.finish()
    }

    /// Requires the callback's decoded `state` to equal `state`, or accepts the
    /// first callback when `state` is nil. Before this is called, every
    /// callback is refused.
    func expectState(_ state: String?) {
        callbackState = state.map(CallbackState.expected) ?? .unrestricted
    }

    /// Binds the last port again when the listener was lost, as it can be
    /// while the app is in the background on iOS.
    func rebindIfNeeded() async {
        guard !closed, !listening, let current = port else { return }
        _ = try? await bind(port: current)
    }

    private static func failure(for port: UInt16) -> LoopbackListenerError {
        port == 0 ? .failed : .portUnavailable(UInt32(port))
    }

    private func stopListener() {
        listening = false
        if let listener {
            listener.newConnectionHandler = nil
            listener.stateUpdateHandler = nil
            listener.cancel()
        }
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
        buffers.removeAll()
        for timeout in timeouts.values {
            timeout.cancel()
        }
        timeouts.removeAll()
    }

    private func stateChanged(_ state: NWListener.State, of listener: NWListener) {
        guard self.listener === listener else { return }
        switch state {
        case .ready:
            guard let bound = listener.port?.rawValue, bound != 0 else {
                bindFailure = Self.failure(for: wantedPort)
                return
            }
            listening = true
            port = bound
        case .failed:
            listening = false
            bindFailure = Self.failure(for: wantedPort)
        case .cancelled:
            listening = false
        case .waiting:
            listening = false
        case .setup:
            break
        @unknown default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !closed, listener != nil else {
            connection.cancel()
            return
        }
        let id = nextConnectionID
        nextConnectionID += 1
        connections[id] = connection
        buffers[id] = Data()
        connection.start(queue: queue)
        let timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.connectionTimeout)
            } catch {
                return
            }
            await self?.expire(id)
        }
        timeouts[id] = timeout
        read(id)
    }

    private func read(_ id: Int) {
        guard let connection = connections[id], let buffer = buffers[id] else { return }
        let remaining = Self.readLimit - buffer.count
        guard remaining > 0 else {
            respondNotFound(id)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(remaining, 4096)) {
            [weak self] data, _, isComplete, error in
            let received = data ?? Data()
            let failed = error != nil
            Task {
                await self?.received(id, data: received, isComplete: isComplete, failed: failed)
            }
        }
    }

    private func received(_ id: Int, data: Data, isComplete: Bool, failed: Bool) {
        guard connections[id] != nil else { return }
        var buffer = buffers[id] ?? Data()
        buffer.append(data)
        buffers[id] = buffer
        if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            handle(id, head: head)
            return
        }
        if buffer.count >= Self.readLimit {
            respondNotFound(id)
            return
        }
        if isComplete || failed {
            finish(id)
            return
        }
        read(id)
    }

    private func handle(_ id: Int, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            finish(id)
            return
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET" else {
            respondNotFound(id)
            return
        }
        let target = String(parts[1])
        var host: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if name == "host" {
                host = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard let host, Self.isLoopbackHost(host) else {
            respondNotFound(id)
            return
        }
        guard target.hasPrefix(Self.callbackPath + "?") else {
            respondNotFound(id)
            return
        }
        let query = String(target.dropFirst(Self.callbackPath.count + 1))
        switch callbackState {
        case .awaitingState:
            respondNotFound(id)
            return
        case .expected(let expected):
            guard OIDCQuery.parameter("state", in: query) == expected else {
                respondNotFound(id)
                return
            }
        case .unrestricted:
            break
        }
        guard !delivered else {
            respondNotFound(id)
            return
        }
        delivered = true
        answer(id, status: "200 OK", body: Self.successBody, query: query)
    }

    /// `127.0.0.1` or `localhost`, with an optional numeric port. A name that
    /// could be rebound to loopback gets no answer.
    private static func isLoopbackHost(_ header: String) -> Bool {
        let host: String
        if let colon = header.firstIndex(of: ":") {
            let suffix = header[header.index(after: colon)...]
            guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return false
            }
            host = String(header[..<colon])
        } else {
            host = header
        }
        return host.lowercased() == "127.0.0.1" || host.lowercased() == "localhost"
    }

    private func respondNotFound(_ id: Int) {
        answer(id, status: "404 Not Found", body: Self.notFoundBody)
    }

    private func answer(_ id: Int, status: String, body: String, query: String? = nil) {
        guard let connection = connections[id] else { return }
        let head =
            "HTTP/1.1 \(status)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(
            content: Data((head + body).utf8),
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                Task { await self?.sent(id, query: query) }
            })
    }

    private func sent(_ id: Int, query: String?) {
        if let query {
            queryContinuation.yield(query)
        }
        finish(id)
    }

    private func expire(_ id: Int) {
        guard connections[id] != nil else { return }
        finish(id)
    }

    private func finish(_ id: Int) {
        timeouts.removeValue(forKey: id)?.cancel()
        if let connection = connections.removeValue(forKey: id) {
            connection.cancel()
        }
        buffers.removeValue(forKey: id)
    }
}
