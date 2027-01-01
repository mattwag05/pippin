import Foundation

/// Where the safety model keeps its files. Both locations take an environment
/// override so tests and e2e checks never touch the user's own.
enum SafetyPaths {
    // Under XCTest the defaults move to a per-process temp directory: a test
    // that reaches the dispatcher without injecting a gate must not write the
    // developer's real action log or read their real policy.
    private static let testRoot: String? = NSClassFromString("XCTestCase") == nil
        ? nil : NSTemporaryDirectory() + "pippin-safety-tests-\(ProcessInfo.processInfo.processIdentifier)"

    static func approvalsPath() -> String {
        if let override = ProcessInfo.processInfo.environment["PIPPIN_APPROVALS"], !override.isEmpty { return override }
        if let testRoot { return testRoot + "/approvals.json" }
        return NSHomeDirectory() + "/.config/pippin/approvals.json"
    }

    static func policyPath() -> String {
        if let override = ProcessInfo.processInfo.environment["PIPPIN_POLICY"], !override.isEmpty { return override }
        if let testRoot { return testRoot + "/policy.json" }
        return NSHomeDirectory() + "/.config/pippin/policy.json"
    }

    /// Action log, rate-limit and idempotency state, undo sidecars.
    static func stateDir() -> String {
        if let override = ProcessInfo.processInfo.environment["PIPPIN_STATE_DIR"], !override.isEmpty { return override }
        if let testRoot { return testRoot + "/state" }
        return NSHomeDirectory() + "/.local/share/pippin"
    }
}

/// The rules in `policy.json`: what an MCP client may do with each tool.
struct SafetyPolicy: Equatable {
    enum Rule: String, Codable {
        case allow, deny, confirm
        /// The owner must allow each call through an approval form.
        case approve

        /// How much each rule asks for; a floor never lowers one.
        var strictness: Int {
            switch self {
            case .allow: return 0
            case .confirm: return 1
            case .approve: return 2
            case .deny: return 3
            }
        }
    }

    struct Limit: Codable, Equatable {
        let max: Int
        let perSeconds: Int

        private enum CodingKeys: String, CodingKey {
            case max
            case perSeconds = "per_seconds"
        }
    }

    /// Keys are a tool name, `<prefix>*` or `*`.
    var rules: [String: Rule] = [:]
    var limits: [String: Limit] = [:]

    static let sendTools: Set = ["mail_send", "mail_reply", "mail_forward", "messages_send"]

    private static func isDelete(_ toolName: String) -> Bool {
        toolName.hasSuffix("_delete")
    }

    /// The built-in policy, used for any tool no rule in the file matches.
    static func defaultRule(for tool: MCPTool) -> Rule {
        guard tool.effect != .readOnly else { return .allow }
        if ProtectedAction.isAlwaysProtected(tool.name) { return .approve }
        return sendTools.contains(tool.name) || isDelete(tool.name) ? .confirm : .allow
    }

    /// The sources of a rule that no line in the file set.
    static let ownSources: Set = ["default", "built-in"]

    static func defaultLimit(for _: String) -> Limit? { nil }

    /// The most specific key that matches: exact name, then the longest
    /// `prefix*`, then `*`.
    private static func bestMatch<Value>(_ table: [String: Value], _ toolName: String) -> (key: String, value: Value)? {
        if let exact = table[toolName] { return (toolName, exact) }
        return table
            .filter { $0.key.hasSuffix("*") && toolName.hasPrefix($0.key.dropLast()) }
            .max { $0.key.count < $1.key.count }
            .map { ($0.key, $0.value) }
    }

    /// `source` is the matching key in the file, `default`, or `built-in`
    /// where the file asks for less than a protected tool needs. No setting
    /// lets a caller send, delete or disclose without the owner's own yes;
    /// the file can only refuse such a tool or ask for more.
    func rule(for tool: MCPTool) -> (rule: Rule, source: String) {
        let chosen = fileRule(for: tool)
        if tool.effect != .readOnly, ProtectedAction.isAlwaysProtected(tool.name), chosen.rule.strictness < Rule.approve.strictness {
            return (.approve, "built-in")
        }
        return chosen
    }

    private func fileRule(for tool: MCPTool) -> (rule: Rule, source: String) {
        guard let match = Self.bestMatch(rules, tool.name) else { return (Self.defaultRule(for: tool), "default") }
        // A read has nothing to confirm; approve still asks for consent.
        if tool.effect == .readOnly, match.value == .confirm { return (.allow, match.key) }
        return (match.value, match.key)
    }

    /// Reads are never rate limited.
    func limit(for tool: MCPTool) -> Limit? {
        guard tool.effect != .readOnly else { return nil }
        return Self.bestMatch(limits, tool.name)?.value ?? Self.defaultLimit(for: tool.name)
    }

    /// The built-in policy when the file is absent; `SafetyError.invalidPolicy`
    /// when it exists but cannot be used. A rule that names no known tool is
    /// an error too: a typo must not read as "no rule".
    static func load(path: String = SafetyPaths.policyPath(), tools: [MCPTool] = MCPToolRegistry.tools) throws -> SafetyPolicy {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch CocoaError.fileReadNoSuchFile {
            return SafetyPolicy()
        } catch {
            throw SafetyError.invalidPolicy(path: path, detail: error.localizedDescription)
        }
        struct File: Decodable {
            let rules: [String: Rule]?
            let limits: [String: Limit]?
        }
        do {
            let root = try JSONDecoder().decode([String: JSONValue].self, from: data)
            if let unknown = root.keys.sorted().first(where: { $0 != "rules" && $0 != "limits" }) {
                throw SafetyError.invalidPolicy(path: path, detail: "unknown key \"\(unknown)\" (expected rules, limits)")
            }
            let file = try JSONDecoder().decode(File.self, from: data)
            let policy = SafetyPolicy(rules: file.rules ?? [:], limits: file.limits ?? [:])
            let names = Set(tools.map(\.name))
            for key in Array(policy.rules.keys) + Array(policy.limits.keys) {
                let prefix = key.hasSuffix("*") ? String(key.dropLast()) : nil
                let known = prefix.map { prefix in !prefix.contains("*") && names.contains { $0.hasPrefix(prefix) } }
                    ?? names.contains(key)
                guard known else {
                    throw SafetyError.invalidPolicy(path: path, detail: "\"\(key)\" matches no tool")
                }
            }
            if let bad = policy.limits.first(where: { $0.value.max < 0 || $0.value.perSeconds <= 0 }) {
                throw SafetyError.invalidPolicy(path: path, detail: "limit for \"\(bad.key)\" needs max >= 0 and per_seconds > 0")
            }
            return policy
        } catch let error as SafetyError {
            throw error
        } catch {
            throw SafetyError.invalidPolicy(path: path, detail: error.localizedDescription)
        }
    }
}

/// Refusals from the safety model. All are decided before the action runs.
enum SafetyError: LocalizedError, RemediableError {
    case invalidPolicy(path: String, detail: String)
    case policyDenied(tool: String, source: String)
    case confirmationRequired(tool: String, token: String, summary: String, expiresAt: String, preview: JSONValue?)
    case confirmTokenInvalid
    case confirmTokenReused
    case confirmTokenExpired
    case confirmTokenMismatch
    case batchRefused([JSONValue])
    case approvalStateInvalid, approvalNotConfirmed, duplicateBatch
    /// `repeatIn`: the same request was refused a moment ago, so nobody was asked this time.
    case approvalDenied(tool: String, repeatIn: Int? = nil)
    case approvalTimedOut(tool: String)
    case approvalUnavailable(tool: String, reason: String)
    case approvalBusy(retryAfter: Int)
    case approvalPaused(retryAfter: Int)
    case approvalTargetChanged(tool: String)
    case invalidAgentRates
    case accessRevoked
    case switchesUnavailable(path: String)
    case rateLimited(tool: String, limit: SafetyPolicy.Limit, retryAfter: Int)
    case tooManyAtOnce(limit: Int)
    case auditLogUnavailable(path: String, detail: String)
    case idempotencyKeyConflict(String)
    case priorOutcomeUnknown(tool: String, key: String)
    case invalidReservedArgument(String)
    case actionNotFound(String)
    case undoNotSupported(id: String, reason: String)
    case alreadyUndone(String)
    case undoTargetChanged(String)
    case undoFailed(id: String, code: String, message: String)

    var agentCode: String {
        switch self {
        case .invalidPolicy: return "invalid_policy"
        case .policyDenied: return "policy_denied"
        case .confirmationRequired: return "confirmation_required"
        case .confirmTokenInvalid: return "confirm_token_invalid"
        case .confirmTokenReused: return "confirm_token_reused"
        case .confirmTokenExpired: return "confirm_token_expired"
        case .confirmTokenMismatch: return "confirm_token_mismatch"
        case .batchRefused: return "batch_refused"
        case .approvalStateInvalid, .duplicateBatch: return "approval_state_invalid"
        case .approvalNotConfirmed: return "approval_not_confirmed"
        case .approvalDenied: return "approval_denied"
        case .approvalTimedOut: return "approval_timed_out"
        case .approvalUnavailable: return "approval_unavailable"
        case .approvalBusy: return "approval_busy"
        case .approvalPaused: return "approval_paused"
        case .approvalTargetChanged: return "approval_target_changed"
        case .invalidAgentRates: return "invalid_agent_rates"
        case .accessRevoked: return "access_revoked"
        case .switchesUnavailable: return "switches_unavailable"
        case .rateLimited, .tooManyAtOnce: return "rate_limited"
        case .auditLogUnavailable: return "audit_log_unavailable"
        case .idempotencyKeyConflict: return "idempotency_key_conflict"
        case .priorOutcomeUnknown: return "outcome_unknown"
        case .invalidReservedArgument: return "invalid_argument"
        case .actionNotFound: return "action_not_found"
        case .undoNotSupported: return "undo_not_supported"
        case .alreadyUndone: return "already_undone"
        case .undoTargetChanged: return "undo_target_changed"
        case .undoFailed: return "undo_failed"
        }
    }

    var nextStep: NextStep {
        switch self {
        case .invalidAgentRates: return .human("Correct PIPPIN_AGENT_RATES on the server and restart it.")
        case let .invalidPolicy(path, _):
            return .human("Fix the JSON in \(path), or move that file aside to run on the built-in policy.")
        case .confirmationRequired:
            // Not a `next_call`: the repeat needs the caller's own arguments, and
            // this is the point where a host application can put a person.
            return .human("Check the summary against what was asked for (ask the user if it is theirs to approve), then repeat the call with the same arguments plus details.confirmToken.")
        case let .rateLimited(_, _, retryAfter), let .approvalBusy(retryAfter), let .approvalPaused(retryAfter):
            return .retry(after: retryAfter)
        case .tooManyAtOnce: return .retry(after: 2)
        case let .approvalUnavailable(_, reason): return .human(reason)
        case let .switchesUnavailable(path): return .human("Move \(path) aside. Pippin then asks about everything again.")
        case let .auditLogUnavailable(path, _):
            return .human("Make \(path) writable by this user.")
        default:
            return .none
        }
    }

    /// Structured fields beside `message`, merged into the error envelope.
    var details: [String: JSONValue]? {
        if case .duplicateBatch = self { return ["status": .string("duplicate")] }
        if case let .batchRefused(rows) = self { return ["calls": .array(rows)] }
        guard case let .confirmationRequired(_, token, summary, expiresAt, preview) = self else { return nil }
        var details: [String: JSONValue] = [
            "confirmToken": .string(token), "summary": .string(summary), "expires_at": .string(expiresAt),
        ]
        if let preview { details["preview"] = preview }
        return details
    }

    var errorDescription: String? {
        switch self {
        case .invalidAgentRates: return "Set PIPPIN_AGENT_RATES to a JSON object mapping agent names to positive integer calls per minute."
        case let .invalidPolicy(path, detail):
            return "pippin's policy file at \(path) could not be used: \(detail). Every tool that changes something is refused until it parses."
        case let .policyDenied(tool, source):
            return "\(tool) is denied by policy (rule \"\(source)\"). Nothing was done."
        case let .confirmationRequired(_, _, summary, expiresAt, _):
            return "Nothing was done yet. To go ahead, repeat this call with the same arguments plus confirmToken (in details) before \(expiresAt). It will: \(summary)"
        case .confirmTokenInvalid:
            return "confirmToken is not one this server issued (tokens do not survive a server restart). Call again without it to get a new one."
        case .confirmTokenReused:
            return "confirmToken was already used. Call again without it to get a new one."
        case .confirmTokenExpired:
            return "confirmToken has expired. Call again without it to get a new one."
        case .confirmTokenMismatch:
            return "confirmToken was issued for a different tool or different arguments. Nothing was done."
        case .batchRefused: return "Supply 1 to 100 authorized calls with valid arguments. Use calls alone. Top-level dryRun, concurrency, idempotencyKey and confirmToken require entries. Nothing ran."
        case .duplicateBatch: return "This batch answer was already consumed. Check the action log for completed writes."
        case .approvalStateInvalid: return "This approval expired, was used or belongs to another request."
        case .approvalNotConfirmed: return "The answer did not confirm an offered choice."
        case let .approvalDenied(tool, repeatIn?):
            return "Pippin did not ask the user about \(tool) this time, because they answered no to this same request a moment ago. Nothing was done. Their answer is the only reason, so no setting needs changing. If the user does want it, make the same call in \(repeatIn)s and Pippin asks them again."
        case let .approvalDenied(tool, nil):
            return "Pippin asked the user about \(tool) and they answered no. Nothing was done. Their answer is the only reason, so no setting needs changing. Make the same call again only if they tell you to."
        case let .approvalTimedOut(tool):
            return "Nobody answered the approval request for \(tool), so nothing was done."
        case let .approvalUnavailable(tool, reason):
            return "\(tool) needs approval (\(reason)). Nothing was done."
        case let .approvalBusy(retryAfter):
            return "Another request is waiting. Combine related calls in a batch. Nothing was done. Retry in \(retryAfter)s."
        case let .approvalPaused(retryAfter):
            return "The user answered no to several of your requests, or left them unanswered, so Pippin will not show another for \(retryAfter)s. Nothing was done. That is the only reason, so no setting needs changing."
        case let .approvalTargetChanged(tool):
            return "What \(tool) would act on changed after the user allowed it, so nothing was done. Repeat the call to ask them again."
        case .accessRevoked:
            return "This access was revoked or changed while the call was waiting. Nothing was done."
        case let .switchesUnavailable(path):
            return "\(path), which holds what the user always allows, could not be read or written. Nothing was done."
        case let .rateLimited(tool, limit, retryAfter):
            return "\(tool) is limited to \(limit.max) calls per \(limit.perSeconds)s. Retry in \(retryAfter)s."
        case let .tooManyAtOnce(limit):
            return "You already have \(limit) calls running, the most one caller may have. This one was not started. Retry when one of them ends."
        case let .auditLogUnavailable(path, detail):
            return "The action log at \(path) could not be written (\(detail)), so nothing was done."
        case let .idempotencyKeyConflict(key):
            return "idempotencyKey \"\(key)\" was already used with different arguments. Nothing was done."
        case let .priorOutcomeUnknown(tool, key):
            return "An earlier \(tool) call with idempotencyKey \"\(key)\" ended with an unknown outcome: it may or may not have taken effect. It was not run again; check the current state."
        case let .invalidReservedArgument(name):
            return name == "dryRun" ? "Argument 'dryRun' must be true or false."
                : "Argument '\(name)' must be a string of 1 to 128 characters."
        case let .actionNotFound(id):
            return "No logged action has id \(id)."
        case let .undoNotSupported(id, reason):
            return "Action \(id) cannot be undone: \(reason)"
        case let .alreadyUndone(id):
            return "Action \(id) was already undone."
        case let .undoTargetChanged(id):
            return "The target of action \(id) no longer looks the way that action left it, so it was not changed."
        case let .undoFailed(id, code, message):
            return "Undoing action \(id) failed (\(code)): \(message)"
        }
    }
}
