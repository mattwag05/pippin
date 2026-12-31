import Foundation

/// Preparation stops at the same boundary where a direct call would ask or act.
struct BatchReview: Error {
    var request: ActionApprovalRequest?
    var fingerprint: String = ""
    var routine = false
    /// The switch that would end the question, if there is one.
    var always: AlwaysAllow.Action?
}

actor BatchCalls {
    struct Plan: Sendable {
        let id = UUID().uuidString
        let reviews: [BatchReview]
        let authorized: @Sendable () -> Bool
        let batchRule: SafetyPolicy.Rule
        var rows: [JSONValue] = []
        var expires: Date
        var approved = false
    }

    private var plans: [String: Plan] = [:]
    private var working: Set<String> = []

    func begin(_ key: String, now: Date) throws -> Plan? {
        plans = plans.filter { $0.value.expires > now }
        guard working.insert(key).inserted else { throw SafetyError.approvalBusy(retryAfter: 2) }
        return plans.removeValue(forKey: key)
    }

    func end(_ key: String, keeping plan: Plan?) {
        working.remove(key)
        plans[key] = plan
    }

    static func schema(_ original: JSONValue) -> JSONValue {
        guard case var .object(root) = original, case var .object(props)? = root["properties"] else { return original }
        props["calls"] = .object(["description": .string("Use calls alone. All other top-level options apply only to entries."), "type": .string("array"), "minItems": .int(1), "maxItems": .int(100),
                                  "items": Schema.object(properties: ["tool": Schema.string("Granted tool"), "arguments": .object(["type": .string("object")])], required: ["tool", "arguments"])])
        root["properties"] = .object(props)
        root["required"] = nil
        return .object(root)
    }
}

extension SafetyGate {
    func runBatch(arguments: JSONValue?, tools: [MCPTool], visible: [MCPTool], caller: CallerIdentity,
                  context: ApprovalContext, stillAuthorized: @Sendable () -> Bool, runArgv: ArgvRunner) async throws -> String {
        guard case let .object(input)? = arguments, input.count == 1, let calls = input["calls"]?.arrayValue,
              (1 ... 100).contains(calls.count), let batch = visible.first(where: { $0.name == "batch" })
        else { throw SafetyError.batchRefused([]) }
        let policy = try SafetyPolicy.load(path: policyPath, tools: tools)
        let rule = policy.rule(for: batch)
        guard rule.rule == .allow || rule.rule == .approve else { throw SafetyError.policyDenied(tool: "batch", source: rule.source) }
        let key = caller.id + ":" + (caller.generation ?? "") + ":" + context.key
        let previous = try await batches.begin(key, now: now())
        var plan = previous
        do {
            guard stillAuthorized(), !Task.isCancelled else { throw SafetyError.accessRevoked }
            var items: [(MCPTool, JSONValue)] = []
            let completed = previous?.rows ?? []
            var reviews = Array(repeating: BatchReview(), count: completed.count)
            var errors: [JSONValue] = []
            var tokens: Set<String> = []
            let preparing = context.answer == nil && plan?.approved != true
            if !preparing {
                guard let prior = plan, prior.authorized(), prior.batchRule == rule.rule, prior.approved ? context.answer == nil : context.answer?.fingerprint == prior.id else { throw SafetyError.approvalStateInvalid }
            }
            for (index, call) in calls.enumerated() {
                let name = call["tool"]?.stringValue ?? ""
                do {
                    guard case let .object(fields) = call, fields.count == 2, case let .object(args)? = call["arguments"],
                          !["batch", "job_run", "undo"].contains(name), let tool = visible.first(where: { $0.name == name })
                    else { throw SafetyError.accessRevoked }
                    if let token = args["confirmToken"]?.stringValue, !tokens.insert(token).inserted {
                        throw SafetyError.confirmTokenReused
                    }
                    let arguments = JSONValue.object(args)
                    items.append((tool, arguments))
                    if index < completed.count { continue }
                    if preparing {
                        let child = ApprovalContext(key: ApprovalContext.key(name, arguments), forms: context.forms, pipe: context.pipe)
                        if tool.effect == .readOnly {
                            let readRule = try checkRead(tool, tools: tools)
                            try SchemaValidator.validate(args: arguments, against: tool.inputSchema)
                            _ = try tool.buildArgs(arguments)
                            let request = readRule == .approve ? ProtectedAction.request(caller: caller, tool: name, action: "read with " + name, args: arguments, preview: nil, target: nil) : nil
                            reviews.append(BatchReview(request: request, fingerprint: child.key))
                        } else {
                            do {
                                let result = try await run(tool: tool, arguments: arguments, tools: tools, caller: caller,
                                                           context: child, preparing: true, stillAuthorized: stillAuthorized, runArgv: runArgv)
                                if result.isError {
                                    let response = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
                                    errors.append(.object(["index": .int(Int64(index)), "tool": .string(name), "code": response["error"]?["code"] ?? .string("preview_failed")]))
                                    continue
                                }
                                throw SafetyError.approvalStateInvalid
                            } catch let review as BatchReview { reviews.append(review) }
                        }
                    }
                } catch {
                    errors.append(.object(["index": .int(Int64(index)), "tool": .string(name), "code": .string(agentErrorCode(for: error))]))
                }
            }
            guard errors.isEmpty else { throw SafetyError.batchRefused(errors) }
            if preparing { plan = BatchCalls.Plan(reviews: reviews, authorized: context.authorized, batchRule: rule.rule, rows: completed, expires: now() + 300) }
            guard var current = plan, current.reviews.count == calls.count else { throw SafetyError.approvalStateInvalid }
            if !current.approved {
                let protected = current.reviews.compactMap(\.request)
                let separate = current.reviews.filter { review in
                    guard !review.routine, let item = review.request else { return false }
                    return item.tool.hasSuffix("_delete") || ["mail_send", "mail_reply", "mail_forward", "mail_apply_rules", "mail_move", "messages_send", "notes_edit", "messages_exclude_remove", "calendar_edit"].contains(item.tool)
                }
                let remaining = items.dropFirst(completed.count)
                if !protected.isEmpty || rule.rule == .approve || !completed.isEmpty {
                    let kinds = Dictionary(grouping: remaining, by: { $0.0.name }).map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
                    let request = ActionApprovalRequest(caller: caller, tool: "batch", action: "do \(remaining.count) things: \(kinds)", facts: [], body: nil)
                    let list = remaining.indices.map { i in
                        let (tool, args) = items[i]
                        guard case var .object(fields) = args else { return tool.name }
                        for key in SafetyGate.reservedArguments { fields[key] = nil }
                        let request = current.reviews[i].request
                        var parts = [request?.action ?? tool.name]
                        if let request {
                            parts += request.facts.map { $0.label + ": " + $0.value }
                            if let body = request.body { parts.append("Text: " + body) }
                            fields = fields.filter { ["id", "identifier", "messageId", "expectMessageId"].contains($0.key) }
                        }
                        for key in fields.keys.sorted() {
                            if let value = fields[key] { parts.append(key + ": " + (value.stringValue ?? ArgRedactor.canonicalJSON(value))) }
                        }
                        return "\(i + 1). " + ApprovalCard.oneLine(parts.joined(separator: " · "), limit: Int.max)
                    }
                    let single = remaining.count == 1 ? current.reviews.last { $0.request != nil } : nil
                    let prompts = single.map { [$0] } ?? ([BatchReview(request: request)] + separate)
                    let start = context.answer?.stage ?? 0
                    guard start < prompts.count else { throw SafetyError.approvalStateInvalid }
                    for stage in start ..< prompts.count {
                        let prompt = prompts[stage]
                        guard let request = prompt.request else { continue }
                        // One Always allow answers the rest of its kind in this batch too.
                        if context.answer?.stage != stage, let kind = prompt.always, always.isOn(kind, for: caller) { continue }
                        let answer = try await desk.ask(request, fingerprint: current.id, context: context, always: prompt.always, stage: stage, list: stage == 0 && single == nil ? list : nil)
                        if answer.always, let kind = prompt.always { try always.set(kind, on: true, for: caller, now: now()) }
                    }
                }
                try countBatch(caller: caller, policy: policy, tool: batch)
                current.approved = true
                current.expires = now() + 600
            }
            let deadline = now() + 45
            var interrupted = false
            while current.rows.count < items.count, now() < deadline, !Task.isCancelled {
                let i = current.rows.count
                let (tool, args) = items[i]
                let review = current.reviews[i]
                var row: [String: JSONValue] = ["index": .int(Int64(i)), "tool": .string(tool.name)]
                do {
                    guard stillAuthorized(), current.authorized(), now() < current.expires else { throw SafetyError.accessRevoked }
                    let active = try SafetyPolicy.load(path: policyPath, tools: tools).rule(for: batch).rule
                    guard active == rule.rule else { throw SafetyError.policyDenied(tool: "batch", source: "file") }
                    let result: (text: String, isError: Bool)
                    if tool.effect == .readOnly {
                        let readRule = try checkRead(tool, tools: tools)
                        guard readRule != .approve || review.request != nil else { throw SafetyError.accessRevoked }
                        result = try await runArgv(tool.buildArgs(args))
                    } else {
                        var child = ApprovalContext(key: ApprovalContext.key(tool.name, args), forms: context.forms, pipe: context.pipe)
                        if review.request != nil { child.answer = ApprovalDesk.Answer(fingerprint: review.fingerprint, always: false) }
                        result = try await run(tool: tool, arguments: args, tools: tools, caller: caller, context: child,
                                               batchID: current.id, reviewedTarget: review.fingerprint, stillAuthorized: stillAuthorized, runArgv: runArgv)
                    }
                    let envelope = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
                    row["status"] = .string(result.isError ? "error" : "ok")
                    let field = result.isError ? "error" : "data"
                    row[field] = envelope[field] ?? .null
                } catch {
                    row["status"] = .string("error")
                    row["error"] = .object(["code": .string(agentErrorCode(for: error)), "message": .string(error.localizedDescription)])
                }
                current.rows.append(.object(row))
                if row["error"]?["code"] == .string("approval_target_changed") || row["error"]?["code"] == .string("access_revoked") {
                    interrupted = true
                    break
                }
            }
            var envelope: [String: JSONValue] = ["v": .int(Int64(AGENT_SCHEMA_VERSION)), "duration_ms": .int(0), "status": .string("ok"), "data": .array(current.rows)]
            let partial = current.rows.count < items.count || interrupted
            if Task.isCancelled { auditApprovalFailure(caller: caller, tool: "batch", error: MCPServerRuntimeError.cancelled) }
            if interrupted { current.rows.removeLast() }
            interrupted = interrupted || Task.isCancelled
            if interrupted { current.approved = false }
            if partial {
                envelope["partial"] = .bool(true)
                envelope["warnings"] = .array([.string(interrupted ? "Stopped. Review outcomes and submit only unfinished targets for fresh approval." : "Repeat the identical call within ten minutes to continue the remaining calls.")])
            }
            await batches.end(key, keeping: partial ? current : nil)
            return ArgRedactor.canonicalJSON(.object(envelope))
        } catch {
            if error is InputRequired { plan?.expires = now() + 300 }
            else { auditApprovalFailure(caller: caller, tool: "batch", error: error) }
            var retained = previous
            retained?.approved = false
            await batches.end(key, keeping: error is InputRequired && !Task.isCancelled ? plan : retained)
            throw error
        }
    }
}
