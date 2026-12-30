import Foundation

/// What the Mac's owner is asked to allow: one caller, one exact action.
struct ActionApprovalRequest: Sendable, Equatable {
    struct Fact: Sendable, Equatable {
        let label: String
        let value: String
    }

    let caller: CallerIdentity
    let tool: String
    /// "send an email", completing "<caller> wants to ...".
    let action: String
    /// Recipients, subject, the item's own title: short, one line each.
    let facts: [Fact]
    /// The message or note text, if the action carries one.
    let body: String?
}

/// The owner's answer to an approval request.
enum ActionDecision: Sendable, Equatable {
    case approved
    case denied
    /// Nobody answered before the form gave up.
    case timedOut
    /// The form could not be shown, so nobody was asked.
    case unavailable(String)
}

struct InputRequired: Error {
    let result: JSONValue
}

struct ApprovalContext: Sendable {
    let key: String
    var authorized: @Sendable () -> Bool = { true }
    var forms = false
    var pipe: FormPipe?
    var answer: ApprovalDesk.Answer?
    static func supports(_ capabilities: JSONValue?) -> Bool {
        guard case let .object(e)? = capabilities?["elicitation"] else { return false }
        if case .object? = e["form"] { return true }
        return e.isEmpty
    }

    static func key(_ tool: String, _ args: JSONValue?) -> String {
        (tool + "\n" + ArgRedactor.canonicalJSON(args ?? .object([:]))).sha256Hex
    }
}

actor FormPipe {
    private var pending: [String: JSONValue] = [:]
    private var closed = false

    func receive(_ response: JSONValue) {
        guard let id = response["id"]?.stringValue, pending[id] == .null else { return }
        pending[id] = response["error"] == nil ? response["result"] ?? .object([:]) : .object([:])
    }

    func close() { closed = true }

    func ask(_ form: JSONValue) async throws -> JSONValue {
        let id = UUID().uuidString
        pending[id] = .null
        defer { pending[id] = nil }
        try MCPStdioWriter.send(JSONValue.object(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string("elicitation/create"), "params": form]))
        let deadline = ContinuousClock.now + .seconds(170)
        while !closed, ContinuousClock.now < deadline {
            if let reply = pending[id], reply != .null { return reply }
            try await Task.sleep(for: .milliseconds(30))
        }
        return .object(["action": .string("cancel")])
    }
}

actor ApprovalDesk {
    struct Answer: Sendable {
        let fingerprint: String
        let always: Bool
        var stage: Int = 0
    }

    private struct Card {
        let tool: String
        let caller: String
        let key: String
        let authorized: @Sendable () -> Bool
        let issued: Date
        let fingerprint: String
        let offersAlways: Bool
        let path: String?
        let stage: Int
    }

    private var spent: [String: (caller: String, key: String)] = [:]
    private var cards: [String: Card] = [:]
    private var denied: [String: Date] = [:]
    private var refusals: [String: [Date]] = [:]
    private let now: @Sendable () -> Date
    private let directory: String
    private let mock: (@Sendable (ActionApprovalRequest) async -> ActionDecision)?

    init(directory: String, mock: (@Sendable (ActionApprovalRequest) async -> ActionDecision)?, now: @escaping @Sendable () -> Date) {
        self.directory = directory
        self.mock = mock
        self.now = now
    }

    private func expire(_ state: String) {
        if let card = cards[state] {
            let log = ActionLog(path: (directory as NSString).deletingLastPathComponent + "/actions.jsonl")
            try? log.append(ActionLogLine(ts: ISO8601DateFormatter().string(from: now()), id: String(UUID().uuidString.prefix(16)), phase: "outcome", tool: card.tool, rule: "approve", outcome: "refused", errorCode: "approval_timed_out", caller: card.caller, approval: "expired"))
        }
        discard(state)
        spent[state] = nil
    }

    private func discard(_ state: String) {
        if let path = cards.removeValue(forKey: state)?.path { try? FileManager.default.removeItem(atPath: path) }
    }

    func consume(_ state: String?, _ response: JSONValue?, caller: String, tool: String, key: String) throws -> Answer {
        if let state, let duplicate = spent[state], duplicate.caller == caller, duplicate.key == key {
            throw SafetyError.duplicateBatch
        }
        guard let state, let card = cards[state], card.caller == caller else { throw SafetyError.approvalStateInvalid }
        discard(state)
        let age = now().timeIntervalSince(card.issued)
        guard age >= 0, age < 300, card.key == key else { throw SafetyError.approvalStateInvalid }
        guard card.authorized() else { throw SafetyError.accessRevoked }
        let action = response?["action"]?.stringValue
        let choice = response?["content"]?["decision"]?.stringValue
        if action == "cancel" { throw SafetyError.approvalTimedOut(tool: tool) }
        if action == "decline" || (action == "accept" && choice == "deny") {
            refused(caller, key)
            throw SafetyError.approvalDenied(tool: tool)
        }
        guard action == "accept", age >= 1, choice == "allow_once" || (choice == "allow_always" && card.offersAlways)
        else { throw SafetyError.approvalNotConfirmed }
        if tool == "batch" { spent[state] = (caller, key) }
        return Answer(fingerprint: card.fingerprint, always: choice == "allow_always", stage: card.stage)
    }

    private func refused(_ caller: String, _ key: String) {
        denied[caller + key] = now()
        refusals[caller, default: []].append(now())
    }

    func ask(_ request: ActionApprovalRequest, fingerprint: String, context: ApprovalContext, offersAlways: Bool = false, stage: Int = 0, list: [String]? = nil) async throws -> Answer {
        let caller = request.caller.id
        let tool = request.tool
        if let answer = context.answer, answer.stage == stage {
            guard answer.fingerprint == fingerprint else { throw SafetyError.approvalTargetChanged(tool: tool) }
            return answer
        }
        guard mock != nil || context.forms || context.pipe != nil else {
            if tool == "batch" || caller.hasPrefix("oauth:") || MCPToolRegistry.tool(named: tool)?.effect == .readOnly {
                throw SafetyError.approvalUnavailable(tool: tool, reason: "Use a client that supports approval forms.")
            }
            let name = caller.hasPrefix("agent:") ? String(caller.dropFirst(6)) : caller
            throw SafetyError.approvalUnavailable(tool: tool, reason: "Use a client with forms or review the exact action in Terminal with pippin approvals allow \(tool) --for \(name) --arguments <JSON>.")
        }
        let date = now()
        denied = denied.filter { date.timeIntervalSince($0.value) < 60 }
        if denied[caller + context.key] != nil { throw SafetyError.approvalDenied(tool: tool) }
        let recent = (refusals[caller] ?? []).filter { date.timeIntervalSince($0) < 600 }
        refusals[caller] = recent
        if recent.count >= 3 { throw SafetyError.approvalPaused(retryAfter: max(1, Int(600 - date.timeIntervalSince(recent[0])))) }
        for (id, card) in cards {
            if date.timeIntervalSince(card.issued) >= 300 { expire(id) }
            else if card.caller == caller {
                if date.timeIntervalSince(card.issued) < 60 { throw SafetyError.approvalBusy(retryAfter: 15) }
                discard(id)
            }
        }
        if let mock {
            switch await mock(request) {
            case .approved: return Answer(fingerprint: fingerprint, always: false)
            case .denied: refused(caller, context.key); throw SafetyError.approvalDenied(tool: tool)
            case .timedOut: throw SafetyError.approvalTimedOut(tool: tool)
            case let .unavailable(reason): throw SafetyError.approvalUnavailable(tool: tool, reason: reason)
            }
        }
        let state = Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        let (form, path) = try ApprovalCard.form(request, directory: directory, always: offersAlways, list: list)
        cards[state] = Card(tool: tool, caller: caller, key: context.key, authorized: context.authorized, issued: now(), fingerprint: fingerprint, offersAlways: offersAlways, path: path, stage: stage)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            await self?.expire(state)
        }
        if let pipe = context.pipe {
            defer { discard(state) }
            let reply = try await pipe.ask(form)
            return try consume(state, reply, caller: caller, tool: tool, key: context.key)
        }
        throw InputRequired(result: .object([
            "resultType": .string("input_required"), "requestState": .string(state),
            "inputRequests": .object(["approval": .object(["method": .string("elicitation/create"), "params": form])]),
        ]))
    }
}
