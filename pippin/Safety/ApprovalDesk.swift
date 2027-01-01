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
    /// Approved, and not to be asked about again.
    case approvedAlways
    case denied
    /// Nobody answered in time.
    case timedOut
    /// The question could not be shown, so nobody was asked.
    case unavailable(String)
    /// Another Pippin window is on the screen.
    case busy
}

struct InputRequired: Error {
    let result: JSONValue
}

/// An app that says it shows forms answered for the person: with an error, or
/// before anyone could have read the form. The question then goes to the window.
struct FormNotShown: Error {}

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
        pending[id] = response["error"].map { .object(["error": $0]) } ?? response["result"] ?? .object([:])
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
        // An app that has gone cannot answer, and nobody is waiting for the result.
        if let reply = pending[id], reply != .null { return reply }
        if closed { throw MCPServerRuntimeError.cancelled }
        return .object(["action": .string("cancel")])
    }
}

actor ApprovalDesk {
    /// How long a no stands for the same request before Pippin asks about it again.
    /// Long enough to stop an agent that repeats itself at once, short enough for a
    /// person who changed their mind. Three in ten minutes pause the caller anyway.
    static let denialLasts: TimeInterval = 15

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
    /// Asks on this Mac's screen, for a client that cannot show the question.
    private let window: ApprovalWindow.Ask?
    private var showing: Task<ActionDecision, Never>?
    private var clientIsGone = false

    init(
        directory: String, mock: (@Sendable (ActionApprovalRequest) async -> ActionDecision)?, window: ApprovalWindow.Ask? = nil,
        now: @escaping @Sendable () -> Date
    ) {
        self.directory = directory
        self.mock = mock
        self.window = window
        self.now = now
    }

    /// Closes an open window and opens no other: whoever called is no longer there.
    func clientGone() {
        clientIsGone = true
        showing?.cancel()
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
        if window != nil, response?["error"] != nil || (age < 1 && ["cancel", "decline"].contains(action)) { throw FormNotShown() }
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

    /// Always allow is offered in the window, and in the form of an app on this
    /// Mac. An agent on another computer holds its own end of the form, so there
    /// it could turn on its own switch.
    func ask(_ request: ActionApprovalRequest, fingerprint: String, context: ApprovalContext, always: AlwaysAllow.Action? = nil, stage: Int = 0, list: [String]? = nil) async throws -> Answer {
        let caller = request.caller.id
        let tool = request.tool
        if let answer = context.answer, answer.stage == stage {
            guard answer.fingerprint == fingerprint else { throw SafetyError.approvalTargetChanged(tool: tool) }
            return answer
        }
        guard mock != nil || window != nil || context.forms || context.pipe != nil else {
            throw SafetyError.approvalUnavailable(tool: tool, reason: "Use a client that supports approval forms.")
        }
        let date = now()
        let recent = (refusals[caller] ?? []).filter { date.timeIntervalSince($0) < 600 }
        refusals[caller] = recent
        if recent.count >= 3 { throw SafetyError.approvalPaused(retryAfter: max(1, Int(600 - date.timeIntervalSince(recent[0])))) }
        denied = denied.filter { date.timeIntervalSince($0.value) < Self.denialLasts }
        if let at = denied[caller + context.key] {
            throw SafetyError.approvalDenied(tool: tool, repeatIn: max(1, Int((Self.denialLasts - date.timeIntervalSince(at)).rounded(.up))))
        }
        for (id, card) in cards {
            if date.timeIntervalSince(card.issued) >= 300 { expire(id) }
            else if card.caller == caller {
                if date.timeIntervalSince(card.issued) < 60 { throw SafetyError.approvalBusy(retryAfter: 15) }
                discard(id)
            }
        }
        func settle(_ decision: ActionDecision) throws -> Answer {
            switch decision {
            case .approved: return Answer(fingerprint: fingerprint, always: false, stage: stage)
            case .approvedAlways: return Answer(fingerprint: fingerprint, always: always != nil, stage: stage)
            case .denied: refused(caller, context.key); throw SafetyError.approvalDenied(tool: tool)
            case .timedOut: throw SafetyError.approvalTimedOut(tool: tool)
            case let .unavailable(reason): throw SafetyError.approvalUnavailable(tool: tool, reason: reason)
            case .busy: throw SafetyError.approvalBusy(retryAfter: 15)
            }
        }
        func askOnScreen(_ window: @escaping ApprovalWindow.Ask) async throws -> Answer {
            guard !clientIsGone else { throw MCPServerRuntimeError.cancelled }
            guard showing == nil else { throw SafetyError.approvalBusy(retryAfter: 15) }
            let question = ApprovalWindow.question(request, always: always, list: list)
            let asking = Task { await window(question) }
            showing = asking
            let decision = await withTaskCancellationHandler { await asking.value } onCancel: { asking.cancel() }
            showing = nil
            guard !Task.isCancelled, !clientIsGone else { throw MCPServerRuntimeError.cancelled }
            guard context.authorized() else { throw SafetyError.accessRevoked }
            switch decision {
            // Nobody is there, so windows must not keep opening on the screen.
            case .timedOut: refusals[caller, default: []].append(now())
            case let .unavailable(reason):
                throw SafetyError.approvalUnavailable(tool: tool, reason: "Pippin could not ask on this Mac's screen: \(reason). Try again when the user is at the Mac, or they can allow it ahead with pippin approvals allow")
            default: break
            }
            return try settle(decision)
        }
        if let mock { return try await settle(mock(request)) }
        if let window, !context.forms, context.pipe == nil { return try await askOnScreen(window) }
        let state = Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        let offered = caller == CallerIdentity.local.id ? always : nil
        let (form, path) = try ApprovalCard.form(request, directory: directory, always: offered, list: list)
        cards[state] = Card(tool: tool, caller: caller, key: context.key, authorized: context.authorized, issued: now(), fingerprint: fingerprint, offersAlways: offered != nil, path: path, stage: stage)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            await self?.expire(state)
        }
        if let pipe = context.pipe {
            defer { discard(state) }
            let reply = try await pipe.ask(form)
            do {
                return try consume(state, reply, caller: caller, tool: tool, key: context.key)
            } catch let error as FormNotShown {
                guard let window else { throw error }
                return try await askOnScreen(window)
            }
        }
        throw InputRequired(result: .object([
            "resultType": .string("input_required"), "requestState": .string(state),
            "inputRequests": .object(["approval": .object(["method": .string("elicitation/create"), "params": form])]),
        ]))
    }
}
