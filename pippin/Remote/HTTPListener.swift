import Foundation
import Network

/// A minimal HTTP/1.1 server on 127.0.0.1 for `mcp-server --http`. TLS is the
/// job of the proxy in front (Tailscale Serve), so this only ever sees the
/// local proxy. One request per connection; requests are size-capped.
final class HTTPListener: @unchecked Sendable {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 1024 * 1024
    static let readTimeout: TimeInterval = 15
    /// Far more than a few agents need, and few enough that nobody can use up this process's sockets.
    static let maxConnections = 256

    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private let listener: NWListener
    private let handler: Handler
    private let queue = DispatchQueue(label: "pippin.http")
    /// How many connections are open. Touched only on `queue`.
    private var open = 0

    init(port: UInt16, handler: @escaping Handler) throws {
        let params = NWParameters.tcp
        guard let nwPort = NWEndpoint.Port(rawValue: port), port != 0 else { throw NWError.posix(.EINVAL) }
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        self.handler = handler
    }

    /// Start listening; returns once the socket is bound, or throws.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume() }
                case let .failed(error): if once.claim() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection) {
        guard open < Self.maxConnections else { return connection.cancel() }
        open += 1
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .cancelled:
                // The last state there is; letting go of the handler lets go of the connection.
                connection?.stateUpdateHandler = nil
                self?.open -= 1
            case .failed: connection?.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
        // Whichever comes first wins: a full request, or the read deadline.
        let settled = OnceFlag()
        queue.asyncAfter(deadline: .now() + Self.readTimeout) {
            if settled.claim() { connection.cancel() }
        }
        receive(connection, buffer: Data()) { [handler] result in
            guard settled.claim() else { return }
            let work = Task {
                let response: HTTPResponse = switch result {
                case let .success(request): await handler(request)
                case let .failure(status): HTTPResponse(status: status.rawValue)
                }
                connection.send(content: Self.serialize(response), completion: .contentProcessed { _ in connection.cancel() })
            }
            // Nothing more is expected; an end or an error here means the client left.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
                if isComplete || error != nil { work.cancel() }
            }
        }
    }

    enum ParseFailure: Int, Error {
        case badRequest = 400
        case lengthRequired = 411
        case tooLarge = 413
        case headersTooLarge = 431
    }

    private func receive(_ connection: NWConnection, buffer: Data, done: @escaping @Sendable (Result<HTTPRequest, ParseFailure>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            // Chunk framing can't make a request much bigger than its body.
            guard buffer.count <= Self.maxHeaderBytes + 2 * Self.maxBodyBytes else { return done(.failure(.tooLarge)) }
            switch Self.parse(buffer) {
            case let .complete(request): done(.success(request))
            case let .failed(failure): done(.failure(failure))
            case .needMore:
                if isComplete || error != nil { connection.cancel(); return }
                self?.receive(connection, buffer: buffer, done: done)
            }
        }
    }

    enum ParseState {
        case needMore
        case complete(HTTPRequest)
        case failed(ParseFailure)
    }

    static func parse(_ buffer: Data) -> ParseState {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeaderBytes ? .failed(.headersTooLarge) : .needMore
        }
        guard headerEnd.lowerBound <= maxHeaderBytes,
              let head = String(data: buffer[buffer.startIndex ..< headerEnd.lowerBound], encoding: .utf8)
        else { return .failed(.headersTooLarge) }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .failed(.badRequest) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .failed(.badRequest) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // A repeated security-relevant header is ambiguous: refuse it.
            if headers[name] != nil, ["authorization", "content-length", "transfer-encoding", "origin", "host"].contains(name) {
                return .failed(.badRequest)
            }
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }

        // HTTP/1.1 requires Host (RFC 9112 §3.2); the handler's Host check relies on it.
        guard headers["host"] != nil else { return .failed(.badRequest) }

        let rest = buffer[headerEnd.upperBound...]
        let body: Data
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            guard headers["content-length"] == nil else { return .failed(.badRequest) }
            switch decodeChunked(Data(rest)) {
            case .needMore: return .needMore
            case let .failed(failure): return .failed(failure)
            case let .done(data): body = data
            }
        } else if let lengthText = headers["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { return .failed(.badRequest) }
            guard length <= maxBodyBytes else { return .failed(.tooLarge) }
            guard rest.count >= length else { return .needMore }
            body = Data(rest.prefix(length))
        } else if headers["transfer-encoding"] != nil {
            return .failed(.badRequest)
        } else {
            body = Data()
        }

        let target = String(requestLine[1])
        let components = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value ?? ""
        }
        return .complete(HTTPRequest(
            method: String(requestLine[0]), path: components?.path ?? target, query: query, headers: headers, body: body
        ))
    }

    enum ChunkState {
        case needMore
        case done(Data)
        case failed(ParseFailure)
    }

    static func decodeChunked(_ data: Data) -> ChunkState {
        var output = Data()
        var index = data.startIndex
        while true {
            guard let lineEnd = data[index...].range(of: Data("\r\n".utf8)) else { return .needMore }
            let sizeText = String(decoding: data[index ..< lineEnd.lowerBound], as: UTF8.self)
                .split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                return .failed(.badRequest)
            }
            let chunkStart = lineEnd.upperBound
            if size == 0 {
                // Trailers are not used by any MCP client; require the final CRLF.
                return data[chunkStart...].starts(with: Data("\r\n".utf8)) ? .done(output) : .needMore
            }
            // Subtract, never add: the sender picks `size`, and a sum could overflow and stop the server.
            guard size <= maxBodyBytes - output.count else { return .failed(.tooLarge) }
            guard data.distance(from: chunkStart, to: data.endIndex) - 2 >= size else { return .needMore }
            let chunkEnd = data.index(chunkStart, offsetBy: size)
            output.append(data[chunkStart ..< chunkEnd])
            index = data.index(chunkEnd, offsetBy: 2)
        }
    }

    static func serialize(_ response: HTTPResponse) -> Data {
        let reasons = [200: "OK", 202: "Accepted", 302: "Found", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                       404: "Not Found", 405: "Method Not Allowed", 421: "Misdirected Request", 411: "Length Required", 413: "Content Too Large",
                       429: "Too Many Requests", 431: "Request Header Fields Too Large", 500: "Internal Server Error"]
        var head = "HTTP/1.1 \(response.status) \(reasons[response.status] ?? "Status")\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        headers["X-Content-Type-Options"] = "nosniff"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            // Header values come from our own code, but never let one split the response.
            head += "\(name): \(value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: ""))\r\n"
        }
        head += "\r\n"
        return Data(head.utf8) + response.body
    }
}

private final class OnceFlag: @unchecked Sendable {
    private var claimed = false
    private let lock = NSLock()
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
