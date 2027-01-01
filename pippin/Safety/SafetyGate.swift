import Foundation

/// A small JSON state file: read whole, replaced in one rename, mode 0600.
/// `SafetyGate.exclusively` keeps two calls, or two servers, from changing it at once.
private func loadState<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
    FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(type, from: $0) }
}

private func saveState(_ value: some Encodable, _ path: String) throws {
    try PrivateFile.writeAtomically(JSONEncoder().encode(value), to: path)
}

/// Sliding-window call counts per tool, kept on disk so a server restart does
/// not reset them.
struct RateLimiter {
    let path: String

    /// Seconds until a call is allowed again, or nil when one is allowed now.
    func retryAfter(tool: String, limit: SafetyPolicy.Limit, now: Date) -> Int? {
        let cutoff = now.timeIntervalSince1970 - Double(limit.perSeconds)
        let recent = (loadState([String: [Double]].self, path)?[tool] ?? []).filter { $0 > cutoff }.sorted()
        guard recent.count >= limit.max else { return nil }
        // The call that must age out before the count drops below the limit.
        let blocking = limit.max > 0 ? recent[recent.count - limit.max] : now.timeIntervalSince1970
        return max(1, Int((blocking + Double(limit.perSeconds) - now.timeIntervalSince1970).rounded(.up)))
    }

    func record(tool: String, limit: SafetyPolicy.Limit, now: Date) throws {
        var state = loadState([String: [Double]].self, path) ?? [:]
        let cutoff = now.timeIntervalSince1970 - Double(limit.perSeconds)
        state[tool] = (state[tool] ?? []).filter { $0 > cutoff } + [now.timeIntervalSince1970]
        try saveState(state, path)
    }
}

/// What an `idempotencyKey` did the first time, kept for 24 hours.
struct IdempotencyStore {
    static let lifetime: TimeInterval = 24 * 3600

    struct Record: Codable, Equatable {
        let tool: String
        let hash: String
        let at: Double
        /// Nil until the action finishes: a record with no result means the
        /// outcome is unknown (timed out, or the server died mid-action).
        var result: String?
    }

    let path: String

    private func load(now: Date) -> [String: Record] {
        (loadState([String: Record].self, path) ?? [:]).filter { now.timeIntervalSince1970 - $0.value.at < Self.lifetime }
    }

    func record(for key: String, now: Date) -> Record? {
        load(now: now)[key]
    }

    /// `nil` removes the key, so a clean failure can be tried again.
    func set(_ record: Record?, for key: String, now: Date) throws {
        var state = load(now: now)
        state[key] = record
        try saveState(state, path)
    }
}

/// The one place every mutating MCP tool call passes through: policy, the
/// owner's approval, confirm tokens, rate limits, the action log, undo records and idempotency keys.
/// `MCPDispatcher` calls `run` for any tool whose effect is not `.readOnly`.
final class SafetyGate: @unchecked Sendable {
    static let shared = SafetyGate(window: ApprovalWindow.live)
    static let tokenLifetime: TimeInterval = 300
    static let reservedArguments = ["confirmToken", "idempotencyKey"]

    let policyPath: String
    let stateDir: String
    let batches = BatchCalls()
    let now: @Sendable () -> Date
    let desk: ApprovalDesk
    let standing: StandingApprovals
    /// What the owner said to stop asking about.
    let always: AlwaysAllow
    /// Where approved attachments wait for Mail to pick them up.
    private let outgoing: String
    private let whoIsHidden: @Sendable (String) -> String
    private let isHidden: @Sendable (String) -> Bool

    // Confirm tokens live only here, so a server restart forgets them all.
    private let lock = NSLock()
    private var tokens: [String: (hash: String, caller: String, expires: Date)] = [:]
    private var usedTokens: Set<String> = []

    init(
        policyPath: String = SafetyPaths.policyPath(), stateDir: String = SafetyPaths.stateDir(),
        whoIsHidden: @escaping @Sendable (String) -> String = { MessagesCommand.whoIsHidden($0) },
        isHidden: @escaping @Sendable (String) -> Bool = { MessagesCommand.isHidden($0) },
        approve: (@Sendable (ActionApprovalRequest) async -> ActionDecision)? = nil, window: ApprovalWindow.Ask? = nil,
        standing: StandingApprovals = StandingApprovals(), outgoing: String = AgentFileAccess.ownFolder + "/outgoing",
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.whoIsHidden = whoIsHidden
        self.isHidden = isHidden
        self.policyPath = policyPath
        self.stateDir = stateDir
        self.now = now
        self.outgoing = outgoing
        self.standing = standing
        always = AlwaysAllow(beside: standing.path, log: ActionLog(path: stateDir + "/actions.jsonl"))
        desk = ApprovalDesk(directory: stateDir + "/approvals", mock: approve, window: window, now: now)
    }

    var log: ActionLog { ActionLog(path: stateDir + "/actions.jsonl") }
    private var limiter: RateLimiter { RateLimiter(path: stateDir + "/rate-limits.json") }
    private var idempotency: IdempotencyStore { IdempotencyStore(path: stateDir + "/idempotency.json") }

    /// Runs `body` while no other call, in this server or another, is in one.
    private func exclusively<T>(_ body: () throws -> T) throws -> T {
        let path = stateDir + "/state.lock"
        do { return try FileLock.hold(path, body) } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.userInfo[NSFilePathErrorKey] as? String == path {
            throw SafetyError.auditLogUnavailable(path: path, detail: error.localizedDescription)
        }
    }

    func auditApprovalFailure(caller: CallerIdentity, tool: String, error: Error) {
        let code = agentErrorCode(for: error)
        let safeTool = MCPToolRegistry.tool(named: tool)?.name ?? "unknown"
        let line = ActionLogLine(ts: timestamp(now()), id: String(UUID().uuidString.prefix(16)), phase: "outcome", tool: safeTool, rule: "approve", outcome: "refused", errorCode: code, caller: caller.id, approval: Task.isCancelled ? "cancelled" : code)
        try? log.append(line)
    }

    private func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    // MARK: - Schema

    /// The tools as `tools/list` shows them: none the policy denies,
    /// `confirmToken` only where the policy asks for one, and `idempotencyKey`
    /// only where doing it twice adds something. Every write accepts both, and
    /// any call still meets the policy itself, which may have changed since.
    func listed(_ shown: [MCPTool], known: [MCPTool]) -> [MCPToolDescriptor] {
        guard let policy = try? SafetyPolicy.load(path: policyPath, tools: known) else { return shown.map(\.descriptor) }
        return shown.compactMap { tool in
            switch policy.rule(for: tool).rule {
            case .deny: return nil
            case .confirm: return tool.descriptor(asksForToken: true, takesKey: Self.addsSomething(tool.name))
            case .allow, .approve: return tool.descriptor(asksForToken: false, takesKey: Self.addsSomething(tool.name))
            }
        }
    }

    /// A second create, send or append leaves a second item; a second delete,
    /// move or tick changes nothing.
    static func addsSomething(_ tool: String) -> Bool {
        ["_create", "_send", "_reply", "_forward", "_to_reminders", "_extract"].contains(where: tool.hasSuffix)
            || ["notes_edit", "reminders_edit", "batch", "job_run", "memos_export", "mail_attachments"].contains(tool)
    }

    /// The reserved arguments every mutating tool accepts, added to its schema
    /// here so no tool has to declare them.
    static func withReservedArguments(_ schema: JSONValue, token: Bool = true, key: Bool = true) -> JSONValue {
        guard case var .object(root) = schema, case var .object(properties)? = root["properties"] else { return schema }
        if token { properties["confirmToken"] = Schema.string("From a confirmation_required error.") }
        // A tool with no dry run of its own still gets one, answered by the gate.
        if properties["dryRun"] == nil {
            properties["dryRun"] = Schema.boolean("Preview only: nothing changes.")
        }
        if key { properties["idempotencyKey"] = Schema.string("Repeats within 24 hours return the first result.") }
        root["properties"] = .object(properties)
        return .object(root)
    }

    func countBatch(caller: CallerIdentity, policy: SafetyPolicy, tool: MCPTool) throws {
        guard let limit = policy.limit(for: tool) else { return }
        let key = caller.id == "local" ? tool.name : caller.id + " " + tool.name
        try exclusively {
            if let wait = limiter.retryAfter(tool: key, limit: limit, now: now()) {
                throw SafetyError.rateLimited(tool: tool.name, limit: limit, retryAfter: wait)
            }
            try limiter.record(tool: key, limit: limit, now: now())
        }
    }

    // MARK: - Tokens

    private func issueToken(hash: String, caller: String) -> (token: String, expires: Date) {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let expires = now().addingTimeInterval(Self.tokenLifetime)
        lock.lock()
        defer { lock.unlock() }
        tokens = tokens.filter { $0.value.expires > now() }
        tokens[token] = (hash, caller, expires)
        return (token, expires)
    }

    /// Single use: a token is spent by the first call that presents it with
    /// the right arguments in time.
    private func redeemToken(_ token: String, hash: String, caller: String, checkingOnly: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        // Another caller's token reads as unknown, and stays good for its owner.
        guard let issued = tokens[token], issued.caller == caller else {
            throw usedTokens.contains(token) ? SafetyError.confirmTokenReused : SafetyError.confirmTokenInvalid
        }
        guard issued.expires > now() else {
            tokens[token] = nil
            throw SafetyError.confirmTokenExpired
        }
        guard issued.hash == hash else { throw SafetyError.confirmTokenMismatch }
        if checkingOnly { return }
        tokens[token] = nil
        usedTokens.insert(token)
    }

    // MARK: - Reads

    /// Tools that stay available under a broken policy file: they show what is
    /// wrong with it and return nothing from the user's apps.
    static let diagnostics: Set = ["policy_show", "doctor"]

    /// A read is stopped by an explicit `deny`, or by a policy file that does
    /// not parse: a typo must not reopen a tool the owner had turned off.
    @discardableResult func checkRead(_ tool: MCPTool, tools: [MCPTool]) throws -> SafetyPolicy.Rule {
        let policy: SafetyPolicy
        do {
            policy = try SafetyPolicy.load(path: policyPath, tools: tools)
        } catch {
            if Self.diagnostics.contains(tool.name) { return .allow }
            throw error
        }
        let (rule, source) = policy.rule(for: tool)
        if rule == .deny { throw SafetyError.policyDenied(tool: tool.name, source: source) }
        return rule
    }

    // MARK: - Writes

    private static func options(_ argv: [String]) -> ArraySlice<String> {
        argv.prefix { $0 != "--" }
    }

    /// A call that only previews. `mail apply-rules` previews unless `--live`.
    private static func isDryRun(_ argv: [String]) -> Bool {
        options(argv).contains("--dry-run") || (argv.starts(with: ["mail", "apply-rules"]) && !options(argv).contains("--live"))
    }

    /// The log outcome of a finished child, from its envelope.
    private static func outcome(of result: (text: String, isError: Bool), dryRun: Bool) -> (outcome: String, code: String?) {
        guard result.isError else { return (dryRun ? "dry_run" : "success", nil) }
        let code = (try? JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8)))?["error"]?["code"]?.stringValue
        return (code?.hasSuffix("outcome_unknown") == true ? "outcome_unknown" : "failed", code)
    }

    private static func outcome(of error: Error) -> String {
        switch error {
        case SafetyError.policyDenied: return "denied"
        case SafetyError.confirmationRequired: return "confirmation_required"
        case is InputRequired: return "input_required"
        case SafetyError.rateLimited: return "rate_limited"
        case MCPServerRuntimeError.cancelled: return "cancelled"
        default: return "refused"
        }
    }

    /// A summary a person can check a call against: the tool and its
    /// arguments, with bodies shown only as lengths.
    static func summary(tool: String, redactedArgs: JSONValue) -> String {
        guard case let .object(dict) = redactedArgs, !dict.isEmpty else { return "\(tool) with no arguments" }
        let parts = dict.keys.sorted().map { key -> String in
            if let length = dict[key]?["length"]?.intValue { return "\(key)=(\(length) characters, not shown)" }
            return "\(key)=\(ArgRedactor.canonicalJSON(dict[key] ?? .null))"
        }
        return "\(tool) with " + parts.joined(separator: ", ")
    }

    /// Run a mutating tool call through every control, then through `runArgv`.
    /// Returns the tool's result, or throws the refusal. `runArgv` throws only
    /// when the child could not be run to an answer. `stillAuthorized` is asked
    /// again after a wait for approval, since access can be revoked meanwhile.
    func run(
        tool: MCPTool, arguments: JSONValue?, tools: [MCPTool], caller: CallerIdentity = .local,
        context: ApprovalContext? = nil, preparing: Bool = false, batchID: String? = nil, reviewedTarget: String? = nil, stillAuthorized: @Sendable () -> Bool = { true }, runArgv: ArgvRunner
    ) async throws -> (text: String, isError: Bool) {
        let context = context ?? ApprovalContext(key: ApprovalContext.key(tool.name, arguments))
        // Reserved arguments come off before the tool's own schema sees them.
        var dict: [String: JSONValue] = [:]
        if case let .object(given)? = arguments { dict = given }
        var reserved: [String: String] = [:]
        for name in Self.reservedArguments {
            guard let value = dict.removeValue(forKey: name) else { continue }
            guard let text = value.stringValue, (1 ... 128).contains(text.count), !text.contains("\0") else {
                throw SafetyError.invalidReservedArgument(name)
            }
            reserved[name] = text
        }
        // `dryRun` on a tool that has no dry run of its own is answered here.
        var gateDryRun = false
        if tool.inputSchema["properties"]?["dryRun"] == nil, let value = dict.removeValue(forKey: "dryRun") {
            guard let flag = value.boolValue else { throw SafetyError.invalidReservedArgument("dryRun") }
            gateDryRun = flag
        }
        let isObject: Bool = { if case .object? = arguments { return true } else { return arguments == nil } }()
        var args: JSONValue? = isObject ? .object(dict) : arguments

        let loaded = Result { try SafetyPolicy.load(path: policyPath, tools: tools) }
        let rule = (try? loaded.get())?.rule(for: tool)
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16).description
        let redacted = ArgRedactor.redact(args, schema: tool.inputSchema)
        var line = ActionLogLine(
            ts: timestamp(now()), id: id, phase: "intent", tool: tool.name, args: redacted,
            rule: rule?.rule.rawValue ?? "invalid_policy", idempotencyKey: reserved["idempotencyKey"],
            caller: caller.id, batch: batchID
        )
        // No intent line, no action: a write nobody can audit does not happen.
        do {
            if !preparing { try log.append(line) }
        } catch {
            throw SafetyError.auditLogUnavailable(path: log.path, detail: error.localizedDescription)
        }
        line.phase = "outcome"
        line.args = nil
        func finish(_ outcome: String, code: String? = nil, undo: UndoInfo) {
            if preparing { return }
            line.ts = timestamp(now())
            line.outcome = outcome
            line.errorCode = code
            line.undo = undo
            try? log.append(line)
        }

        // Counts and keys belong to one caller: another can neither use them up nor read them.
        let countKey = caller.id == CallerIdentity.local.id ? tool.name : "\(caller.id) \(tool.name)"
        let namespace = caller.id + (caller.generation.map { ":" + $0 } ?? "")
        let idempotencyKey = reserved["idempotencyKey"].map { caller.id == CallerIdentity.local.id ? $0 : "\(namespace)\u{1F}\($0)" }

        // `ran`: the tool's child was started. `acting`: and not as a dry run.
        var ran = false
        var acting = false
        do {
            let policy = try loaded.get()
            guard let rule, rule.rule != .deny else {
                throw SafetyError.policyDenied(tool: tool.name, source: rule?.source ?? "default")
            }
            // Under `confirm` the token is the confirmation, so the tool's own
            // `confirm` flag is set for the caller; without a token nothing below acts.
            let hasConfirmFlag = tool.inputSchema["properties"]?["confirm"] != nil
            let hasDryRunFlag = tool.inputSchema["properties"]?["dryRun"] != nil
            // An explicit `confirm: false` or `dryRun: true` still asks for a preview only.
            let previewOnly = dict["dryRun"]?.boolValue == true || dict["confirm"]?.boolValue == false
            if rule.rule == .confirm || rule.rule == .approve || gateDryRun, hasConfirmFlag, isObject, !previewOnly {
                dict["confirm"] = .bool(true)
                args = .object(dict)
            }
            try SchemaValidator.validate(args: args, against: tool.inputSchema)
            var argv = try tool.buildArgs(args)
            let dryRun = Self.isDryRun(argv)

            // What a token and an idempotency key are bound to.
            var hashed = dict
            hashed["confirm"] = nil
            let hash = (tool.name + "\n" + ArgRedactor.canonicalJSON(.object(hashed))).sha256Hex

            /// The tool's own preview of this call, where it has one.
            func nativePreview() -> [String]? {
                var previewArgs = dict
                previewArgs["confirm"] = nil
                if hasDryRunFlag { previewArgs["dryRun"] = .bool(true) }
                guard let previewArgv = try? tool.buildArgs(.object(previewArgs)), Self.isDryRun(previewArgv) else { return nil }
                return previewArgv
            }
            if preparing, gateDryRun || dryRun { throw BatchReview() }
            if gateDryRun, !dryRun {
                if let previewArgv = nativePreview() {
                    ran = true
                    let result = try await runArgv(previewArgv)
                    finish(Self.outcome(of: result, dryRun: true).outcome, undo: .no("a dry run changes nothing"))
                    return result
                }
                // No preview in the command: the arguments were checked and the
                // argv built, and this says what would run.
                finish("dry_run", undo: .no("a dry run changes nothing"))
                return (ArgRedactor.canonicalJSON(.object([
                    "v": .int(Int64(AGENT_SCHEMA_VERSION)), "status": .string("ok"), "duration_ms": .int(0),
                    "data": .object([
                        "dry_run": .bool(true), "tool": .string(tool.name), "rule": .string(rule.rule.rawValue),
                        "would_do": .string(Self.summary(tool: tool.name, redactedArgs: redacted)), "arguments": redacted,
                    ]),
                ])), false)
            }

            if dryRun {
                ran = true
                let result = try await runArgv(argv)
                finish(Self.outcome(of: result, dryRun: true).outcome, undo: .no("a dry run changes nothing"))
                return result
            }

            if let given = reserved["idempotencyKey"], let key = idempotencyKey, let earlier = idempotency.record(for: key, now: now()) {
                guard earlier.tool == tool.name, earlier.hash == hash else { throw SafetyError.idempotencyKeyConflict(given) }
                guard let text = earlier.result,
                      case var .object(envelope)? = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
                else { throw SafetyError.priorOutcomeUnknown(tool: tool.name, key: given) }
                if preparing { throw BatchReview() }
                envelope["replayed"] = .bool(true)
                finish("replayed", undo: .no("a replay changes nothing"))
                return (ArgRedactor.canonicalJSON(.object(envelope)), false)
            }

            let limit = policy.limit(for: tool)
            if let limit, let wait = limiter.retryAfter(tool: countKey, limit: limit, now: now()) {
                throw SafetyError.rateLimited(tool: tool.name, limit: limit, retryAfter: wait)
            }

            // What the target looks like now, for a call that changes or removes one.
            // An undo is judged by the change it makes.
            let undoing = tool.name == "undo"
                ? dict["id"]?.stringValue.flatMap { Undo.planned(id: $0, stateDir: stateDir, caller: caller.id) } : nil
            let (does, with) = (undoing?.tool ?? tool.name, undoing?.inverse ?? argv)
            // Nothing of an app the person switched off is read or shown, not even to undo a change in it.
            try AgentScope.requireApp(String(does.prefix { $0 != "_" }), scope: caller.scope, caller: caller.id)
            // The owner's own policy file asks about this one every time, whatever switch is on.
            let asksAnyway = [tool, undoing.flatMap { undo in tools.first { $0.name == undo.tool } }].compactMap { $0 }.contains {
                let rule = policy.rule(for: $0)
                return rule.rule == .approve && !SafetyPolicy.ownSources.contains(rule.source)
            }
            let lookup = undoing?.lookup ?? ProtectedAction.lookup(tool: tool.name, args: .object(dict))
            var target: JSONValue?
            if let lookup, rule.rule == .approve || asksAnyway || ProtectedAction.action(tool: does, argv: with) != nil || does == "calendar_edit" {
                let read = try await runArgv(lookup)
                // Nobody can judge a call whose target cannot be shown.
                if read.isError {
                    finish("refused", code: Self.outcome(of: read, dryRun: true).code, undo: .no("nothing was done"))
                    return read
                }
                target = Undo.data(of: read)
            }
            // For the person to read. The approval is bound to the id, so a name found late or changed does not void it.
            var shownTarget = target
            if does == "messages_exclude_remove", let hidden = dict["thread"]?.stringValue ?? with.dropFirst(3).first {
                let name = await detachBlocking { [whoIsHidden] in whoIsHidden(hidden) }
                shownTarget = .object(["who": .string(name)])
            }
            let protected = ProtectedAction.action(tool: does, argv: with)
                ?? (ProtectedAction.reachesOthers(tool: does, target: target) ? "change an event other people are invited to" : nil)
                ?? (rule.rule == .approve || asksAnyway ? "use \(does)" : nil)

            if let protected {
                line.rule = SafetyPolicy.Rule.approve.rawValue
                let argsNow = JSONValue.object(dict)
                func preview() async throws -> (text: String, isError: Bool)? {
                    guard let previewArgv = nativePreview() else { return nil }
                    return try await runArgv(previewArgv)
                }
                let previewed = try await preview()
                if let previewed, previewed.isError {
                    finish("refused", code: Self.outcome(of: previewed, dryRun: true).code, undo: .no("nothing was done"))
                    return previewed
                }
                let shown = Undo.data(of: previewed)
                let files = ProtectedAction.attached(argsNow)
                // The copies of earlier, approved files are Pippin's to send, once.
                if let old = files.first(where: { $0.contains((outgoing as NSString).lastPathComponent + "/") && AgentFileAccess.isInside(AgentFileAccess.real($0), outgoing) }) {
                    throw AgentAccessError.attachNotAllowed(path: old, reason: "it is a copy Pippin made for an earlier mail")
                }
                let seenFiles = ProtectedAction.fileHashes(files)
                // An agent is not told that the chat is hidden, so only the owner reads this.
                var writesToHidden = false
                if does == "messages_send", let handle = shown?["recipient"]?.stringValue {
                    writesToHidden = await detachBlocking { [isHidden] in isHidden(handle) }
                }
                let request = ProtectedAction.request(
                    caller: caller, tool: tool.name, action: undoing == nil ? protected : "undo an earlier action: \(protected)",
                    args: argsNow, preview: shown, target: shownTarget,
                    restores: (undoing?.inverse ?? []).filter { $0.hasPrefix("--") && $0 != "--" && $0 != "--format" },
                    warnings: (!writesToHidden ? [] : shown?["new_conversation"]?.boolValue == false
                        ? ["An entry on your list of hidden conversations fits nobody Pippin knows, so it could mean this one"]
                        : ["You hid your conversation with this number or address from agents. This one does not know that"])
                        + (does == "messages_send" ? ProtectedAction.contactWarning(shown, log: log) : [])
                )
                let seen = ProtectedAction.fingerprint(args: argsNow, preview: shown, target: target)
                // The approval covers this caller, these arguments and this state of the target.
                func allowed() -> StandingApprovals.Rule? {
                    standing.match(caller: caller.id, tool: tool.name, args: argsNow, key: StandingApprovals.permission(tool.name, args: argsNow, hashes: seenFiles),
                                   preview: shown, now: now(), generation: caller.generation)
                }
                // A switch ends the question, except where the owner's own policy file asks for it.
                let kind = writesToHidden || asksAnyway ? nil : AlwaysAllow.Action.covering(tool: does, target: target)
                func switchedOn() -> Bool { kind.map { always.isOn($0, for: caller) } ?? false }
                let silent = context.answer == nil && switchedOn()
                let existing = context.answer == nil && !silent ? allowed() : nil
                if preparing {
                    let guests = target?["attendees"]
                    let localEvent = tool.name == "calendar_delete" && target?["isLocal"]?.boolValue == true &&
                        (guests == nil || guests?.arrayValue?.isEmpty == true) && argsNow["span"] == nil
                    let routine = (tool.name == "reminders_delete" || localEvent) &&
                        target?["isRecurring"]?.boolValue == false && target?["recurrence"] == nil
                    throw BatchReview(request: silent || existing != nil ? nil : request, fingerprint: seen, routine: routine, always: kind)
                }
                if let reviewedTarget, seen != reviewedTarget { throw SafetyError.approvalTargetChanged(tool: tool.name) }
                if batchID != nil, !silent, existing == nil, context.answer == nil { throw SafetyError.accessRevoked }
                var save = false
                if silent {
                    line.approval = "allowed_always"
                } else if existing != nil {
                    line.approval = "allowed_ahead"
                } else {
                    let answer = try await desk.ask(request, fingerprint: seen, context: context, always: kind)
                    save = answer.always
                    line.approval = "approved"
                }
                guard !Task.isCancelled else { throw MCPServerRuntimeError.cancelled }
                guard stillAuthorized() else { throw SafetyError.accessRevoked }
                let current = try SafetyPolicy.load(path: policyPath, tools: tools).rule(for: tool)
                guard current.rule != .deny else { throw SafetyError.policyDenied(tool: tool.name, source: current.source) }
                var after: JSONValue?
                if let lookup { after = try await Undo.data(of: runArgv(lookup)) }
                guard try await ProtectedAction.fingerprint(args: argsNow, preview: Undo.data(of: preview()), target: after) == seen else {
                    throw SafetyError.approvalTargetChanged(tool: tool.name)
                }
                if let existing, allowed()?.id != existing.id { throw SafetyError.accessRevoked }
                if silent, !switchedOn() { throw SafetyError.accessRevoked }
                if save, let kind { try always.set(kind, on: true, for: caller, now: now()) }
                if !files.isEmpty {
                    let held = try AgentFileAccess.holdForSending(files, in: outgoing)
                    guard ProtectedAction.fileHashes(held) == seenFiles else { throw SafetyError.approvalTargetChanged(tool: tool.name) }
                    var sending = dict
                    sending["attach"] = .array(held.map(JSONValue.string))
                    argv = try tool.buildArgs(.object(sending))
                }
                // Sent to the one the owner saw, not to whoever the name fits by then.
                if tool.name == "messages_send", let recipient = shown?["recipient"]?.stringValue {
                    var sending = dict
                    sending["to"] = .string(recipient)
                    argv = try tool.buildArgs(.object(sending))
                }
                if let existing { try standing.claim(existing, now: now()) }
            } else if context.answer != nil {
                throw SafetyError.approvalStateInvalid
            } else if rule.rule == .confirm {
                guard let token = reserved["confirmToken"] else {
                    // Show what would happen through the tool's own preview, where it has one.
                    var preview: JSONValue?
                    if let previewArgv = nativePreview() {
                        preview = await Undo.data(of: try? runArgv(previewArgv))
                    }
                    let issued = issueToken(hash: hash, caller: caller.id)
                    throw SafetyError.confirmationRequired(
                        tool: tool.name, token: issued.token,
                        summary: Self.summary(tool: tool.name, redactedArgs: redacted),
                        expiresAt: timestamp(issued.expires), preview: preview
                    )
                }
                try redeemToken(token, hash: hash, caller: caller.id, checkingOnly: preparing)
            }

            guard !Task.isCancelled else { throw MCPServerRuntimeError.cancelled }
            guard stillAuthorized() else { throw SafetyError.accessRevoked }
            if preparing { throw BatchReview() }
            // From here the call counts and acts. A twin of it may have passed the
            // checks above in the meantime, so the last look and the count are one step.
            try exclusively {
                if let key = idempotencyKey, idempotency.record(for: key, now: now()) != nil {
                    throw SafetyError.priorOutcomeUnknown(tool: tool.name, key: reserved["idempotencyKey"] ?? "")
                }
                if let limit {
                    if let wait = limiter.retryAfter(tool: countKey, limit: limit, now: now()) {
                        throw SafetyError.rateLimited(tool: tool.name, limit: limit, retryAfter: wait)
                    }
                    try limiter.record(tool: countKey, limit: limit, now: now())
                }
                if let key = idempotencyKey {
                    try idempotency.set(.init(tool: tool.name, hash: hash, at: now().timeIntervalSince1970, result: nil), for: key, now: now())
                }
            }
            let before = await Undo.snapshot(tool: tool.name, args: .object(dict), run: runArgv)
            ran = true
            acting = true
            let result = try await runArgv(argv)
            let (outcome, code) = Self.outcome(of: result, dryRun: false)
            var undo = UndoInfo.no(outcome == "failed" ? "the action failed" : "the outcome is unknown")
            if outcome == "success" {
                undo = await Undo.record(
                    tool: tool.name, args: .object(dict), before: before, result: Undo.data(of: result),
                    id: id, stateDir: stateDir, run: runArgv
                )
            }
            if let key = idempotencyKey, outcome != "outcome_unknown" {
                // A clean failure frees the key; a success keeps its result for replays.
                let record = IdempotencyStore.Record(tool: tool.name, hash: hash, at: now().timeIntervalSince1970, result: result.text)
                try? exclusively { try idempotency.set(outcome == "success" ? record : nil, for: key, now: now()) }
            }
            finish(outcome, code: code, undo: undo)
            return result
        } catch {
            if case let SafetyError.approvalDenied(_, repeatIn) = error { line.approval = repeatIn == nil ? "denied" : "not_asked" }
            if case SafetyError.approvalTimedOut = error { line.approval = "timed_out" }
            if case SafetyError.approvalUnavailable = error { line.approval = "unavailable" }
            // A child that timed out, crashed or never answered may have acted.
            let mapped = ran ? MCPServerRuntime.outcomeUnknownIfMutating(error, tool: tool, tools: tools) : error
            let unknown: Bool = {
                switch mapped {
                case MCPServerRuntimeError.outcomeUnknown, MCPServerRuntimeError.childCrashed, MCPServerRuntimeError.cancelled: return acting
                default: return false
                }
            }()
            if acting, !unknown, let key = idempotencyKey { try? exclusively { try idempotency.set(nil, for: key, now: now()) } }
            finish(
                unknown ? "outcome_unknown" : (ran ? "failed" : Self.outcome(of: error)), code: agentErrorCode(for: mapped),
                undo: .no(unknown ? "the outcome is unknown" : "nothing was done")
            )
            throw mapped
        }
    }
}
