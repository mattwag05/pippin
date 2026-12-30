import Foundation

/// Who sent a tool call, as this server established it: never anything the
/// caller said about itself. Confirm tokens, approvals, idempotency keys, rate
/// limits, log lines, undo records and jobs all belong to one caller.
///
/// Every client on the stdio transport is `local`: the pipe carries no
/// credential, so two local clients cannot be told apart.
struct CallerIdentity: Sendable, Hashable {
    /// `local`, `agent:<name>` or `oauth:<grant id>`.
    let id: String
    /// What the approval card calls it.
    let displayName: String
    /// What it may reach; nil for a caller the owner has not limited.
    var scope: AgentScope?
    var generation: String?

    static let local = CallerIdentity(id: "local", displayName: "An app on this Mac")

    static func agent(_ name: String, scope: AgentScope = AgentScope()) -> CallerIdentity {
        CallerIdentity(id: "agent:\(name)", displayName: "The agent \"\(name)\", over your private network", scope: scope)
    }

    /// What a child started for this caller needs to know about it.
    var childEnvironment: [String: String] {
        var environment = [Self.environmentKey: id]
        environment[AgentScope.environmentKey] = scope?.environmentValue
        return environment
    }

    static func oauth(grantId: String, clientName: String) -> CallerIdentity {
        CallerIdentity(id: "oauth:\(grantId)", displayName: "\(clientName), signed in remotely")
    }

    /// Set on every child the MCP server starts, so a command that reads
    /// shared state (`log`, `undo`, `job`) can keep to its caller's own, and so
    /// a command can tell an agent's call from one typed in a terminal.
    static let environmentKey = "PIPPIN_CALLER"

    /// The caller this process works for; nil for a command typed in a terminal.
    static func currentId(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let id = environment[environmentKey], !id.isEmpty { return id }
        // A server started by an older parent sets only PIPPIN_MCP.
        return environment["PIPPIN_MCP"] == "1" ? local.id : nil
    }

    /// Whether `caller` may see or act on a record that `owner` made. Records
    /// written before callers were tracked have no owner and count as local.
    static func canSee(_ owner: String?, caller: String?) -> Bool {
        guard let caller else { return true }
        return (owner ?? local.id) == caller
    }
}
