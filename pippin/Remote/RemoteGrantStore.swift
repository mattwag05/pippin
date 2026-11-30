import CryptoKit
import Foundation

/// One remote client the Mac's owner approved. Only SHA-256 hashes of its
/// tokens are kept, so a leaked file grants nothing.
struct RemoteGrant: Codable, Equatable {
    let id: String
    let clientId: String
    let clientName: String
    /// The MCP endpoint the tokens were issued for (RFC 8707 audience).
    let resource: String
    let createdAt: Date
    var lastUsedAt: Date?
    var accessHash: String
    var accessExpires: Date
    var refreshHash: String
    var refreshExpires: Date
    /// Refresh tokens already exchanged. Seeing one again means it leaked,
    /// so the whole grant is revoked (OAuth 2.1 refresh token rotation).
    var spentRefreshHashes: [String]
    /// When the refresh token was last rotated.
    var rotatedAt: Date?
}

/// What `pippin remote list` shows: never a hash.
struct RemoteGrantSummary: Encodable, Equatable {
    let id: String
    let clientName: String
    let clientId: String
    let createdAt: Date
    let lastUsedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case clientName = "client_name"
        case clientId = "client_id"
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
    }
}

struct IssuedTokens: Equatable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
}

enum RemoteGrantError: Error, Equatable {
    case invalidGrant
}

/// Grants live in one 0600 JSON file. Every operation takes an exclusive
/// `flock`, re-reads the file and writes it back, so `pippin remote revoke`
/// in another process takes effect on the server's next request.
final class RemoteGrantStore: @unchecked Sendable {
    static let accessLifetime: TimeInterval = 3600
    static let refreshLifetime: TimeInterval = 30 * 86400
    static let reuseGrace: TimeInterval = 30

    let path: String

    init(path: String = RemoteGrantStore.defaultPath) {
        self.path = path
    }

    static var defaultPath: String {
        ProcessInfo.processInfo.environment["PIPPIN_REMOTE_GRANTS"]
            ?? NSHomeDirectory() + "/.config/pippin/remote-grants.json"
    }

    // MARK: Tokens

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 256 random bits, base64url. The prefix lets secret scanners spot a leak.
    static func newToken(prefix: String) -> String {
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        return prefix + raw.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Operations

    func summaries() -> [RemoteGrantSummary] {
        (try? locked { grants, _ in grants })?.map {
            RemoteGrantSummary(id: $0.id, clientName: $0.clientName, clientId: $0.clientId, createdAt: $0.createdAt, lastUsedAt: $0.lastUsedAt)
        } ?? []
    }

    func issue(clientId: String, clientName: String, resource: String, now: Date = Date()) throws -> IssuedTokens {
        let access = Self.newToken(prefix: "pip_at_")
        let refresh = Self.newToken(prefix: "pip_rt_")
        try locked { grants, dirty in
            grants.append(RemoteGrant(
                id: String(UUID().uuidString.prefix(8)).lowercased(),
                clientId: clientId, clientName: clientName, resource: resource,
                createdAt: now, lastUsedAt: nil,
                accessHash: Self.hash(access), accessExpires: now + Self.accessLifetime,
                refreshHash: Self.hash(refresh), refreshExpires: now + Self.refreshLifetime,
                spentRefreshHashes: [], rotatedAt: nil
            ))
            dirty = true
        }
        return IssuedTokens(accessToken: access, refreshToken: refresh, expiresIn: Int(Self.accessLifetime))
    }

    /// Exchange a refresh token for a new pair. The old refresh token is spent.
    func refresh(_ token: String, clientId: String, resource: String, now: Date = Date()) throws -> IssuedTokens {
        let presented = Self.hash(token)
        let access = Self.newToken(prefix: "pip_at_")
        let refresh = Self.newToken(prefix: "pip_rt_")
        let outcome: Result<Void, RemoteGrantError> = try locked { grants, dirty in
            if let reused = grants.firstIndex(where: { $0.spentRefreshHashes.contains(presented) }) {
                // Two refreshes racing with the same token (Claude refreshes both
                // early and on a 401) are not theft: only the latest spent token,
                // within a short window, is refused without revoking.
                let racing = grants[reused].spentRefreshHashes.last == presented
                    && grants[reused].rotatedAt.map { now.timeIntervalSince($0) < Self.reuseGrace } == true
                if !racing {
                    grants.remove(at: reused)
                    dirty = true
                }
                return .failure(.invalidGrant)
            }
            guard let index = grants.firstIndex(where: { $0.refreshHash == presented }),
                  grants[index].clientId == clientId,
                  grants[index].resource == resource,
                  grants[index].refreshExpires > now
            else { return .failure(.invalidGrant) }
            grants[index].spentRefreshHashes = Array((grants[index].spentRefreshHashes + [presented]).suffix(20))
            grants[index].accessHash = Self.hash(access)
            grants[index].accessExpires = now + Self.accessLifetime
            grants[index].refreshHash = Self.hash(refresh)
            grants[index].refreshExpires = now + Self.refreshLifetime
            grants[index].rotatedAt = now
            dirty = true
            return .success(())
        }
        try outcome.get()
        return IssuedTokens(accessToken: access, refreshToken: refresh, expiresIn: Int(Self.accessLifetime))
    }

    /// The grant behind a live access token for `resource`, or nil.
    func authorize(accessToken: String, resource: String, now: Date = Date()) -> RemoteGrant? {
        let presented = Self.hash(accessToken)
        return try? locked { grants, dirty in
            guard let index = grants.firstIndex(where: { $0.accessHash == presented }),
                  grants[index].resource == resource,
                  grants[index].accessExpires > now
            else { return nil }
            // Write lastUsedAt at most once a minute, not on every call.
            if (grants[index].lastUsedAt.map { now.timeIntervalSince($0) > 60 }) ?? true {
                grants[index].lastUsedAt = now
                dirty = true
            }
            return grants[index]
        }
    }

    /// Revoke one grant by id, or every grant when `id` is nil. Returns how many went.
    @discardableResult
    func revoke(id: String?) throws -> Int {
        try locked { grants, dirty in
            let before = grants.count
            grants.removeAll { id == nil || $0.id == id }
            dirty = grants.count != before
            return before - grants.count
        }
    }

    // MARK: File

    private func locked<T>(_ body: (inout [RemoteGrant], inout Bool) throws -> T) throws -> T {
        try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
        let lockFD = open(path + ".lock", O_RDWR | O_CREAT, 0o600)
        guard lockFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(lockFD) }
        while flock(lockFD, LOCK_EX) != 0 {
            guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        defer { flock(lockFD, LOCK_UN) }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var grants = (FileManager.default.contents(atPath: path)).flatMap { try? decoder.decode([RemoteGrant].self, from: $0) } ?? []
        var dirty = false
        let now = Date()
        let live = grants.filter { $0.refreshExpires > now }
        if live.count != grants.count { grants = live; dirty = true }

        let result = try body(&grants, &dirty)
        if dirty {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try PrivateFile.writeAtomically(encoder.encode(grants), to: path)
        }
        return result
    }
}
