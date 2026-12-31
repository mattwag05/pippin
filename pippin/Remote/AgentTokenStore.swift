import Foundation

/// One agent on your own network (for example a Hermes profile on another
/// machine) that may call `/mcp` with a token of its own. Only the SHA-256 of
/// the token is kept, so a leaked file grants nothing.
struct AgentToken: Codable, Equatable {
    let name: String
    var tokenHash: String
    let createdAt: Date
    var rotatedAt: Date?
    var expiresAt: Date
    var lastUsedAt: Date?
    /// Tool groups this agent may see, or nil for every group the server exposes.
    var apps: [String]?
    /// Write tools this agent may call, by exact tool name. Empty means read-only.
    var writeTools: [String]
    /// Accounts, calendars, lists, chats and read tools it is held to.
    var scope: AgentScope?
}

/// What one agent may do, as the server applies it to a request.
struct AgentAccess: Sendable, Equatable {
    let name: String
    let apps: Set<String>?
    let writeTools: Set<String>
    var scope = AgentScope()
}

/// What `pippin remote agent list` shows: never a hash.
struct AgentTokenSummary: Encodable, Equatable {
    let name: String
    let createdAt: Date
    let rotatedAt: Date?
    let expiresAt: Date
    let lastUsedAt: Date?
    let apps: [String]?
    let writeTools: [String]
    /// Absent keys inside are not limited, except `chats`: absent means none.
    let limits: AgentScope?

    enum CodingKeys: String, CodingKey {
        case name, apps, limits
        case createdAt = "created_at"
        case rotatedAt = "rotated_at"
        case expiresAt = "expires_at"
        case lastUsedAt = "last_used_at"
        case writeTools = "write_tools"
    }
}

enum AgentAuthFailure: Error, Equatable {
    /// No agent holds this token (never issued, rotated out, or revoked).
    case unknown
    /// The token belongs to `name` but its expiry date has passed.
    case expired(name: String)
}

enum AgentTokenError: LocalizedError, Equatable {
    case badName(String)
    case exists(String)
    case notFound(String)
    case forbiddenWriteTool(String)
    case unknownTool(String)
    case unknownReadTool(String)
    case unknownApp(String)

    var errorDescription: String? {
        switch self {
        case let .badName(name):
            "Agent name '\(name)' must be 1-32 lowercase letters, digits or dashes."
        case let .exists(name):
            "Agent '\(name)' already has a token. Use `pippin remote agent rotate \(name)` for a new one."
        case let .notFound(name):
            "No agent '\(name)'. See `pippin remote agent list`."
        case let .forbiddenWriteTool(tool):
            "\(tool) can run other commands, so it cannot be granted to an agent by name."
        case let .unknownTool(tool):
            "\(tool) is not a write tool. See `pippin mcp-server --list-tools`."
        case let .unknownReadTool(tool):
            "\(tool) is not a read tool. See `pippin mcp-server --list-tools`."
        case let .unknownApp(app):
            "Unknown tool group '\(app)'."
        }
    }
}

/// Agent tokens live in one 0600 JSON file. Every operation takes an exclusive
/// `flock`, re-reads the file and writes it back, so `pippin remote agent revoke`
/// in another process takes effect on the server's next request.
final class AgentTokenStore: @unchecked Sendable {
    static let tokenPrefix = "pip_ag_"
    static let defaultLifetimeDays = 90
    /// Tools that run other commands: granting one by name would grant everything.
    static let neverGrantable: Set<String> = ["job_run", "undo"]

    let path: String

    init(path: String = AgentTokenStore.defaultPath) {
        self.path = path
    }

    static var defaultPath: String {
        ProcessInfo.processInfo.environment["PIPPIN_REMOTE_AGENTS"]
            ?? NSHomeDirectory() + "/.config/pippin/remote-agents.json"
    }

    static func validName(_ name: String) -> Bool {
        (1 ... 32).contains(name.count) && name.allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }
    }

    /// Checks a requested grant against the tool registry: only real write tools,
    /// never one that runs other commands, and only known groups.
    static func checkGrant(
        apps: [String]?, writeTools: [String], readTools: [String]? = nil, tools: [MCPTool] = MCPToolRegistry.tools
    ) throws {
        for name in readTools ?? [] where tools.first(where: { $0.name == name })?.effect != .readOnly {
            throw AgentTokenError.unknownReadTool(name)
        }
        let groups = Set(tools.map(MCPDispatcher.app(of:)))
        for app in apps ?? [] where !groups.contains(app) {
            throw AgentTokenError.unknownApp(app)
        }
        for name in writeTools {
            if neverGrantable.contains(name) { throw AgentTokenError.forbiddenWriteTool(name) }
            guard let tool = tools.first(where: { $0.name == name }), tool.effect != .readOnly else {
                throw AgentTokenError.unknownTool(name)
            }
        }
    }

    // MARK: Operations

    func summaries() -> [AgentTokenSummary] {
        ((try? locked { agents, _ in agents }) ?? []).map {
            AgentTokenSummary(name: $0.name, createdAt: $0.createdAt, rotatedAt: $0.rotatedAt, expiresAt: $0.expiresAt,
                              lastUsedAt: $0.lastUsedAt, apps: $0.apps, writeTools: $0.writeTools, limits: $0.scope)
        }
    }

    /// Issues a token for a new agent and returns it. It is shown only this once.
    func add(name: String, apps: [String]?, writeTools: [String], scope: AgentScope? = nil,
             lifetimeDays: Int = AgentTokenStore.defaultLifetimeDays, now: Date = Date()) throws -> String {
        guard Self.validName(name) else { throw AgentTokenError.badName(name) }
        let token = RemoteGrantStore.newToken(prefix: Self.tokenPrefix)
        try locked { agents, dirty in
            guard !agents.contains(where: { $0.name == name }) else { throw AgentTokenError.exists(name) }
            agents.append(AgentToken(
                name: name, tokenHash: RemoteGrantStore.hash(token), createdAt: now, rotatedAt: nil,
                expiresAt: now + TimeInterval(lifetimeDays) * 86400, lastUsedAt: nil,
                apps: apps?.sorted(), writeTools: writeTools.sorted(), scope: scope
            ))
            dirty = true
        }
        return token
    }

    /// Replaces an agent's token, keeping its grant. The old token stops working at once.
    func rotate(name: String, lifetimeDays: Int = AgentTokenStore.defaultLifetimeDays, now: Date = Date()) throws -> String {
        let token = RemoteGrantStore.newToken(prefix: Self.tokenPrefix)
        try locked { agents, dirty in
            guard let index = agents.firstIndex(where: { $0.name == name }) else { throw AgentTokenError.notFound(name) }
            agents[index].tokenHash = RemoteGrantStore.hash(token)
            agents[index].rotatedAt = now
            agents[index].expiresAt = now + TimeInterval(lifetimeDays) * 86400
            dirty = true
        }
        try? removeApprovals([name])
        return token
    }

    func generation(_ name: String) throws -> String {
        try locked { agents, _ in
            guard let agent = agents.first(where: { $0.name == name && $0.expiresAt > Date() }) else { throw AgentTokenError.notFound(name) }
            return agent.tokenHash.sha256Hex
        }
    }

    /// Changes what an agent may reach, keeping its token. Applies from its next request.
    func limit(name: String, _ change: (inout AgentToken) throws -> Void) throws {
        try locked { agents, dirty in
            guard let index = agents.firstIndex(where: { $0.name == name }) else { throw AgentTokenError.notFound(name) }
            try change(&agents[index])
            dirty = true
        }
    }

    /// Revoke one agent by name, or every agent when `name` is nil. Returns how many went.
    @discardableResult
    func revoke(name: String?) throws -> Int {
        let removed = try locked { agents, dirty in
            let before = agents.count
            let names = agents.filter { name == nil || $0.name == name }.map(\.name)
            agents.removeAll { name == nil || $0.name == name }
            dirty = agents.count != before
            return names
        }
        try? removeApprovals(removed)
        return removed.count
    }

    /// The agent behind a presented token. Expired tokens are kept on file (so
    /// `list` shows them and the log can name the agent) but never authorize.
    func authorize(token: String, now: Date = Date()) -> Result<AgentAccess, AgentAuthFailure> {
        let presented = RemoteGrantStore.hash(token)
        let outcome: Result<AgentAccess, AgentAuthFailure>? = try? locked { agents, dirty in
            guard let index = agents.firstIndex(where: { $0.tokenHash == presented }) else { return .failure(.unknown) }
            let agent = agents[index]
            guard agent.expiresAt > now else { return .failure(.expired(name: agent.name)) }
            if (agent.lastUsedAt.map { now.timeIntervalSince($0) > 60 }) ?? true {
                agents[index].lastUsedAt = now
                dirty = true
            }
            var scope = agent.scope ?? AgentScope()
            scope.apps = agent.apps
            return .success(AgentAccess(
                name: agent.name, apps: agent.apps.map { Set($0) }, writeTools: Set(agent.writeTools), scope: scope
            ))
        }
        return outcome ?? .failure(.unknown)
    }

    private func removeApprovals(_ names: [String]) throws {
        let store = StandingApprovals(path: path == Self.defaultPath ? SafetyPaths.approvalsPath() : path + ".approvals")
        let ids = Set(names.map { "agent:" + $0 })
        let switches = AlwaysAllow(beside: store.path)
        if FileManager.default.fileExists(atPath: switches.path) {
            try switches.update { rows in rows.removeAll { ids.contains($0.caller) } }
        }
        guard FileManager.default.fileExists(atPath: store.path) else { return }
        try store.update { rows in rows.removeAll { ids.contains($0.caller) } }
    }

    // MARK: File

    private func locked<T>(_ body: (inout [AgentToken], inout Bool) throws -> T) throws -> T {
        try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
        return try FileLock.hold(path + ".lock") {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            // A file that exists but cannot be read is an error, never "no agents":
            // writing over it would drop every other agent without a word.
            var agents: [AgentToken] = []
            if let data = FileManager.default.contents(atPath: path), !data.isEmpty {
                agents = try decoder.decode([AgentToken].self, from: data)
            }
            var dirty = false
            let result = try body(&agents, &dirty)
            if dirty {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try PrivateFile.writeAtomically(encoder.encode(agents), to: path)
            }
            return result
        }
    }
}
