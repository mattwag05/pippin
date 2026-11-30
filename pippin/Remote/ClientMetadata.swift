import Foundation

/// An OAuth client described by a Client ID Metadata Document: the client id
/// is an https URL whose JSON lists the client's name and redirect URIs.
struct ClientMetadata: Equatable, Sendable {
    let clientId: String
    let clientName: String
    let redirectURIs: [String]

    /// Loopback redirects match on scheme, host and path, any port (RFC 8252 §7.3).
    /// Everything else must match exactly.
    func allows(redirectURI: String) -> Bool {
        if redirectURIs.contains(redirectURI) { return true }
        guard let asked = URLComponents(string: redirectURI), Self.isLoopback(asked) else { return false }
        return redirectURIs.contains { registered in
            guard let reg = URLComponents(string: registered), Self.isLoopback(reg) else { return false }
            return reg.scheme == asked.scheme && reg.host == asked.host && reg.path == asked.path
        }
    }

    private static func isLoopback(_ url: URLComponents) -> Bool {
        url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host ?? "")
    }

    /// Parse and check a fetched document against the URL it came from.
    static func parse(_ data: Data, clientId: String) throws -> ClientMetadata {
        guard let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientMetadataError.invalid("not a JSON object")
        }
        guard doc["client_id"] as? String == clientId else {
            throw ClientMetadataError.invalid("client_id in the document does not match its URL")
        }
        guard let redirects = doc["redirect_uris"] as? [String], !redirects.isEmpty else {
            throw ClientMetadataError.invalid("redirect_uris missing")
        }
        // MCP: every redirect URI MUST be https or a loopback address.
        for uri in redirects {
            guard let parts = URLComponents(string: uri), parts.scheme == "https" || isLoopback(parts) else {
                throw ClientMetadataError.invalid("redirect URI \(uri) is neither https nor loopback")
            }
        }
        if let method = doc["token_endpoint_auth_method"] as? String, method != "none" {
            throw ClientMetadataError.invalid("only public clients (token_endpoint_auth_method none) are supported")
        }
        let host = URL(string: clientId)?.host ?? clientId
        let name = (doc["client_name"] as? String).map(sanitizeName) ?? host
        return ClientMetadata(clientId: clientId, clientName: name.isEmpty ? host : name, redirectURIs: redirects)
    }

    /// Printable, single-line, at most 60 characters: the name lands in a dialog.
    static func sanitizeName(_ raw: String) -> String {
        let printable = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        return String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces).prefix(60).description
    }
}

enum ClientMetadataError: Error, Equatable, CustomStringConvertible {
    case badClientId(String)
    case blockedHost(String)
    case fetchFailed(String)
    case invalid(String)

    var description: String {
        switch self {
        case let .badClientId(why): return "client_id is not a usable metadata URL: \(why)"
        case let .blockedHost(host): return "client_id host \(host) resolves to a private address"
        case let .fetchFailed(why): return "could not fetch client metadata: \(why)"
        case let .invalid(why): return "client metadata is invalid: \(why)"
        }
    }
}

/// Fetches client metadata documents without letting a caller aim the server
/// at the local network: https on the default port, a public DNS name, every
/// resolved address public, no redirects, 64 KB, 5 seconds.
enum ClientMetadataFetcher {
    typealias Fetch = @Sendable (String) async throws -> ClientMetadata

    static let live: Fetch = { clientId in
        let url = try validate(clientId)
        let host = url.host ?? ""
        try await detachBlocking { try checkResolvesPublic(host) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch {
            throw ClientMetadataError.fetchFailed(error.localizedDescription)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ClientMetadataError.fetchFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard data.count <= 65536 else { throw ClientMetadataError.fetchFailed("document larger than 64 KB") }
        return try ClientMetadata.parse(data, clientId: clientId)
    }

    static func validate(_ clientId: String) throws -> URL {
        guard let parts = URLComponents(string: clientId), let url = parts.url else { throw ClientMetadataError.badClientId("not a URL") }
        guard parts.scheme == "https" else { throw ClientMetadataError.badClientId("must be https") }
        guard parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil else {
            throw ClientMetadataError.badClientId("no port, credentials or fragment allowed")
        }
        guard let host = parts.host, host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".internal"),
              !host.hasSuffix(".localhost"), !isIPLiteral(host)
        else { throw ClientMetadataError.badClientId("host must be a public DNS name") }
        guard !parts.path.isEmpty, parts.path != "/" else { throw ClientMetadataError.badClientId("must have a path") }
        return url
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return inet_pton(AF_INET, bare, &v4) == 1 || inet_pton(AF_INET6, bare, &v6) == 1
    }

    /// shortcut: checks DNS once before the fetch, so a rebinding resolver
    /// could still swap the address; upgrade to pinning the checked address if
    /// this ever fetches anything with credentials.
    static func checkResolvesPublic(_ host: String) throws {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &head) == 0, let first = head else {
            throw ClientMetadataError.fetchFailed("cannot resolve \(host)")
        }
        defer { freeaddrinfo(head) }
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let entry = node {
            if let addr = entry.pointee.ai_addr, !isPublic(addr) { throw ClientMetadataError.blockedHost(host) }
            node = entry.pointee.ai_next
        }
    }

    static func isPublic(_ addr: UnsafePointer<sockaddr>) -> Bool {
        switch Int32(addr.pointee.sa_family) {
        case AF_INET:
            let bytes = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
            return isPublicV4(bytes)
        case AF_INET6:
            let bytes = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) } }
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF { return isPublicV4(Array(bytes[12...])) }
            if bytes.allSatisfy({ $0 == 0 }) || bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false } // :: and ::1
            if bytes[0] & 0xFE == 0xFC { return false } // fc00::/7 unique local
            if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return false } // fe80::/10 link local
            if bytes[0] == 0xFF { return false } // multicast
            if bytes[0] == 0x20, bytes[1] == 0x02 { return false } // 6to4 wraps an IPv4 address
            if bytes[0 ..< 4] == [0x00, 0x64, 0xFF, 0x9B] { return false } // NAT64
            return true
        default:
            return false
        }
    }

    static func isPublicV4(_ b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168): return false
        case (172, 16 ... 31): return false
        case (100, 64 ... 127): return false // CGNAT, includes Tailscale addresses
        case (192, 0), (198, 18 ... 19): return false // IETF protocol assignments, benchmarking
        case (224 ... 255, _): return false
        default: return true
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                        newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void)
        {
            completionHandler(nil)
        }
    }
}
