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

/// The owner's answer to an action dialog.
enum ActionDecision: Sendable, Equatable {
    case approved
    case denied
    /// Nobody answered before the dialog gave up.
    case timedOut
    /// The dialog could not be shown, so nobody was asked.
    case unavailable(String)
}

/// Shows one dialog and returns the answer. Cancelling the task takes the dialog down.
typealias ActionApprover = @Sendable (ActionApprovalRequest) async -> ActionDecision

/// Holds approvals between the dialog and the call that uses them.
///
/// An approval exists only here, in the server's memory, and only the approver
/// closure can create one. A caller gets no code, id or token for it: it can
/// only repeat the same call, and the desk matches caller and exact arguments
/// itself. An approval works once, for five minutes.
actor ApprovalDesk {
    enum Answer: Sendable, Equatable {
        case approved
        case denied
        case timedOut
        case unavailable(String)
        /// The call itself was cancelled while the dialog was open.
        case cancelled
        /// The dialog is still open; ask again with the same call.
        case pending
        /// Another caller's dialog is open, or this caller already has one.
        case busy(retryAfter: Int)
        /// Too many of this caller's requests went unapproved.
        case paused(retryAfter: Int)
    }

    struct Key: Hashable, Sendable {
        let caller: String
        let hash: String
    }

    static let approvalLifetime: TimeInterval = 300
    /// After a no, the same call is answered from memory for this long.
    static let refusalMemory: TimeInterval = 60
    /// This many unapproved requests in `pauseWindow` stop further dialogs
    /// from that caller, so nobody can be worn down into clicking Allow.
    static let refusalsBeforePause = 3
    static let pauseWindow: TimeInterval = 600

    private enum Entry {
        case open(Task<Void, Never>)
        case decided(ActionDecision, at: Date)
    }

    private let approve: ActionApprover
    private let now: @Sendable () -> Date
    private var entries: [Key: Entry] = [:]
    private var refusals: [String: [Date]] = [:]

    init(approve: @escaping ActionApprover, now: @escaping @Sendable () -> Date = { Date() }) {
        self.approve = approve
        self.now = now
    }

    /// Ask the owner, or pick up an answer already given to this exact call.
    /// Waits up to `wait` seconds of real time for the dialog.
    func ask(_ request: ActionApprovalRequest, hash: String, wait: TimeInterval) async -> Answer {
        let key = Key(caller: request.caller.id, hash: hash)
        purge()
        if let answer = take(key) { return answer }
        if entries[key] == nil {
            if let pause = pauseRemaining(request.caller.id) { return .paused(retryAfter: pause) }
            // One dialog at a time on this Mac, whoever asks.
            guard !entries.values.contains(where: { if case .open = $0 { true } else { false } }) else {
                return .busy(retryAfter: 15)
            }
            let approve = approve
            entries[key] = .open(Task { [weak self] in
                let decision = await approve(request)
                await self?.decided(key, decision)
            })
        }
        let deadline = ContinuousClock.now + .seconds(wait)
        while ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                // The caller gave up on this call: take the dialog down, so a
                // later click cannot allow something nobody is waiting for.
                withdraw(key)
                return .cancelled
            }
            if let answer = take(key) { return answer }
        }
        return .pending
    }

    private func withdraw(_ key: Key) {
        if case let .open(task)? = entries[key] { task.cancel() }
        entries[key] = nil
    }

    /// The stored answer for `key`. An approval is spent by being read.
    private func take(_ key: Key) -> Answer? {
        guard case let .decided(decision, _)? = entries[key] else { return nil }
        switch decision {
        case .approved:
            entries[key] = nil
            return .approved
        case .denied: return .denied
        case .timedOut: return .timedOut
        case let .unavailable(reason):
            // Nobody was asked, so the next call may try again at once.
            entries[key] = nil
            return .unavailable(reason)
        }
    }

    private func decided(_ key: Key, _ decision: ActionDecision) {
        // Withdrawn while the dialog was open: the answer counts for nothing.
        guard case .open? = entries[key] else { return }
        entries[key] = .decided(decision, at: now())
        if decision == .denied || decision == .timedOut {
            refusals[key.caller, default: []].append(now())
        }
    }

    private func purge() {
        let current = now()
        entries = entries.filter { _, entry in
            guard case let .decided(decision, at) = entry else { return true }
            let lifetime = decision == .approved ? Self.approvalLifetime : Self.refusalMemory
            return current.timeIntervalSince(at) < lifetime
        }
        refusals = refusals.compactMapValues { dates in
            let recent = dates.filter { current.timeIntervalSince($0) < Self.pauseWindow }
            return recent.isEmpty ? nil : recent
        }
    }

    private func pauseRemaining(_ caller: String) -> Int? {
        guard let dates = refusals[caller], dates.count >= Self.refusalsBeforePause else { return nil }
        let oldest = dates[dates.count - Self.refusalsBeforePause]
        return max(1, Int((Self.pauseWindow - now().timeIntervalSince(oldest)).rounded(.up)))
    }
}
