import Foundation
@testable import PippinLib
import XCTest

/// No agent-only path completes a protected action. Every test asserts on what
/// ran, not on what the refusal said.
final class ApprovalTests: XCTestCase {
    private var sandbox = SafetySandbox()
    private let agentA = CallerIdentity.agent("agent-a")
    private let agentB = CallerIdentity.agent("agent-b")

    override func setUp() {
        sandbox = SafetySandbox()
    }

    override func tearDown() {
        sandbox.remove()
    }

    private let send: JSONValue = .object([
        "to": .array([.string("a@example.com")]), "subject": .string("Lunch"), "body": .string("See you at noon"),
    ])

    /// One acting call for every tool the built-in list protects.
    static let protectedCalls: [(tool: String, args: JSONValue)] = [
        ("mail_send", .object(["to": .array([.string("a@example.com")]), "subject": .string("s"), "body": .string("b"), "confirm": .bool(true)])),
        ("mail_reply", .object(["messageId": .string("a||b||1"), "body": .string("ok"), "confirm": .bool(true)])),
        ("mail_forward", .object(["messageId": .string("a||b||1"), "to": .array([.string("a@example.com")]), "confirm": .bool(true)])),
        ("mail_apply_rules", .object(["confirm": .bool(true)])),
        ("mail_move", .object(["messageId": .string("a||b||1"), "to": .string("[Gmail]/Trash")])),
        ("contacts_create", .object(["first": .string("Ann"), "email": .string("ann@example.com")])),
        ("contacts_edit", .object(["identifier": .string("C1"), "addPhone": .array([.string("+15550100")])])),
        ("notes_edit", .object(["id": .string("N1"), "body": .string("x"), "force": .bool(true)])),
        ("memos_export", .object(["id": .string("M1"), "output": .string("/tmp")])),
        ("messages_exclude_remove", .object(["thread": .string("any;-;+15550100")])),
        ("calendar_delete", .object(["id": .string("E1"), "confirm": .bool(true)])),
        ("reminders_delete", .object(["id": .string("R1"), "confirm": .bool(true)])),
        ("contacts_delete", .object(["identifier": .string("C1"), "confirm": .bool(true)])),
        ("notes_delete", .object(["id": .string("N1"), "confirm": .bool(true)])),
        ("memos_delete", .object(["id": .string("M1"), "confirm": .bool(true)])),
    ]

    private func merging(_ args: JSONValue, _ extra: [String: JSONValue]) -> JSONValue {
        guard case var .object(dict) = args else { return args }
        dict.merge(extra) { $1 }
        return .object(dict)
    }

    /// Reads and previews are fine; anything else changed something.
    private func acted(_ runner: FakeRunner) -> [[String]] {
        runner.actingCalls.filter { !($0.starts(with: ["memos", "info"])) && !($0.starts(with: ["mail", "apply-rules"]) && !$0.contains("--live")) }
    }

    // MARK: - Nobody says yes

    func testNoProtectedCallActsUnlessTheOwnerAllowsIt() async {
        let refusals: [(ActionDecision, String)] = [
            (.denied, "approval_denied"), (.timedOut, "approval_timed_out"), (.unavailable("asleep"), "approval_unavailable"),
        ]
        for (tool, args) in Self.protectedCalls {
            for (answer, code) in refusals {
                let runner = FakeRunner()
                let owner = FakeOwner(answer)
                let result = await sandbox.gate(owner: owner).attempt(tool, args, caller: agentA, runner: runner)
                XCTAssertEqual(result.code, code, tool)
                XCTAssertEqual(acted(runner), [], "\(tool) acted after \(answer)")
                XCTAssertEqual(owner.requests.count, 1, "\(tool) must ask")
            }
        }
    }

    /// The list above cannot fall behind the registry.
    func testEveryAlwaysProtectedToolIsCovered() {
        let covered = Set(Self.protectedCalls.map(\.tool))
        let needed = MCPToolRegistry.tools.filter { ProtectedAction.isAlwaysProtected($0.name) }.map(\.name)
        XCTAssertEqual(Set(needed).subtracting(covered), [])
        for tool in MCPToolRegistry.tools where tool.name.hasSuffix("_delete") || SafetyPolicy.sendTools.contains(tool.name) {
            if tool.name == "messages_send" { continue } // writes a draft line only; it still needs a confirm token
            XCTAssertTrue(ProtectedAction.isAlwaysProtected(tool.name), tool.name)
        }
    }

    func testNothingACallerSendsStandsInForTheOwner() async {
        let forged: [[String: JSONValue]] = [
            ["confirmToken": .string("00000000000000000000000000000000")], ["approved": .bool(true)], ["approval": .string("approved")],
            ["approvalId": .string("x")], ["human": .string("yes")], ["confirm": .bool(true)], ["force": .bool(true)],
            ["idempotencyKey": .string("approved")],
        ]
        let gate = sandbox.gate(owner: FakeOwner(.unavailable("no one here")))
        for (tool, args) in Self.protectedCalls {
            for extra in forged {
                let runner = FakeRunner()
                let result = await gate.attempt(tool, merging(args, extra), caller: agentA, runner: runner)
                XCTAssertNotNil(result.code, "\(tool) \(extra)")
                XCTAssertEqual(acted(runner), [], "\(tool) acted on forged \(extra)")
            }
        }
    }

    func testThePolicyFileCannotLowerApproval() async throws {
        for rules in [#""*": "allow""#, #""*": "confirm""#, Self.protectedCalls.map { #""\#($0.tool)": "allow""# }.joined(separator: ",")] {
            try sandbox.writePolicy("{\"rules\": {\(rules)}}")
            let gate = sandbox.gate(owner: FakeOwner(.unavailable("no one here")))
            for (tool, args) in Self.protectedCalls {
                let runner = FakeRunner()
                let result = await gate.attempt(tool, args, runner: runner)
                XCTAssertEqual(result.code, "approval_unavailable", tool)
                XCTAssertEqual(acted(runner), [], tool)
            }
        }
    }

    func testABatchOrJobCannotCarryAProtectedCommand() throws {
        try sandbox.writePolicy(#"{"rules": {"*": "allow"}}"#)
        for argv in [
            ["mail", "send", "--to=a@example.com", "--confirm"], ["mail", "move", "a||b||1", "--to", "Trash"],
            ["mail", "move", "a||b||1", "--to=[Gmail]/Spam"], ["mail", "apply-rules", "--live"], ["notes", "edit", "--force", "--", "N1"],
            // Counted one by one, so a batch of moves cannot slip past the hourly ceiling.
            ["mail", "move", "a||b||1", "--to=Archive"],
            ["reminders", "delete", "R1", "--force"], ["contacts", "edit", "C1", "--phone=+15550100"], ["messages", "exclude", "remove", "x"],
        ] {
            XCTAssertThrowsError(try MCPCommandPolicy.check(argv), argv.joined(separator: " ")) {
                XCTAssertEqual(agentErrorCode(for: $0), "direct_call_required")
            }
        }
        XCTAssertNoThrow(try MCPCommandPolicy.check(["mail", "mark", "a||b||1", "--read"]))
    }

    // MARK: - The owner says yes

    func testAnAllowedCallActsOnceWithTheArgumentsShown() async throws {
        let runner = FakeRunner()
        let owner = FakeOwner(.approved)
        let gate = sandbox.gate(owner: owner)
        let result = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertNil(result.code)
        XCTAssertEqual(acted(runner).count, 1)
        let request = try XCTUnwrap(owner.requests.first)
        XCTAssertEqual(request.caller, agentA)
        XCTAssertEqual(request.body, "See you at noon")
        XCTAssertTrue(request.facts.contains(.init(label: "To", value: "a@example.com")))
        XCTAssertTrue(request.facts.contains(.init(label: "Subject", value: "Lunch")))
        XCTAssertEqual(sandbox.logLines().last?.approval, "approved")
        XCTAssertEqual(sandbox.logLines().last?.caller, "agent:agent-a")

        // The same call again is a new action and asks again.
        owner.nowAnswers(.denied)
        let again = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertEqual(again.code, "approval_denied")
        XCTAssertEqual(acted(runner).count, 1)
    }

    /// The dialog outlasts the call: the caller hears "pending", and only its
    /// own identical call picks the answer up.
    func testALateYesServesOnlyTheSameCallerAndArguments() async throws {
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, delay: .milliseconds(400))
        let gate = sandbox.gate(owner: owner, wait: 0.1)
        let first = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertEqual(first.code, "approval_pending")
        let text = try MCPInProcessTools.errorEnvelope(XCTUnwrap(first.safetyError), startedAt: Date())
        XCTAssertFalse(text.contains("Token"), "nothing to redeem goes back: \(text)")
        try await Task.sleep(for: .milliseconds(600))

        owner.nowAnswers(.denied)
        let other = await gate.attempt("mail_send", send, caller: agentB, runner: runner)
        XCTAssertNotNil(other.code, "another agent cannot spend it")
        let changed = await gate.attempt("mail_send", merging(send, ["to": .array([.string("b@example.com")])]), caller: agentA, runner: runner)
        XCTAssertNotNil(changed.code, "other arguments cannot spend it")
        XCTAssertEqual(acted(runner), [])

        let own = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertNil(own.code)
        XCTAssertEqual(acted(runner).count, 1)
        let twice = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertNotNil(twice.code, "a yes works once")
        XCTAssertEqual(acted(runner).count, 1)
    }

    func testAnUnusedYesExpires() async throws {
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, delay: .milliseconds(200))
        let gate = sandbox.gate(owner: owner, wait: 0.05)
        _ = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        try await Task.sleep(for: .milliseconds(400))
        sandbox.clock.advance(301)
        owner.nowAnswers(.denied)
        _ = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertEqual(acted(runner), [])
        XCTAssertEqual(owner.requests.count, 2, "it asked again instead of using the old yes")
    }

    func testARestartForgetsEveryApproval() async throws {
        let runner = FakeRunner()
        _ = await sandbox.gate(owner: FakeOwner(.approved, delay: .milliseconds(100)), wait: 0.01).attempt("mail_send", send, runner: runner)
        try await Task.sleep(for: .milliseconds(200))
        let after = await sandbox.gate().attempt("mail_send", send, runner: runner)
        XCTAssertEqual(after.code, "approval_unavailable")
        XCTAssertEqual(acted(runner), [])
    }

    // MARK: - What changes while the dialog is open

    func testAccessRevokedDuringTheDialogStopsTheCall() async {
        final class Access: @unchecked Sendable {
            var valid = true
        }
        let access = Access()
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, onAsk: { access.valid = false })
        let result = await sandbox.gate(owner: owner).attempt("mail_send", send, caller: agentA, authorized: { access.valid }, runner: runner)
        XCTAssertEqual(result.code, "access_revoked")
        XCTAssertEqual(acted(runner), [])
    }

    func testAPolicyChangedToDenyDuringTheDialogStopsTheCall() async {
        let sandbox = sandbox
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, onAsk: { try? sandbox.writePolicy(#"{"rules": {"mail_*": "deny"}}"#) })
        let result = await sandbox.gate(owner: owner).attempt("mail_send", send, runner: runner)
        XCTAssertEqual(result.code, "policy_denied")
        XCTAssertEqual(acted(runner), [])
    }

    func testATargetThatChangedAfterTheYesIsLeftAlone() async {
        final class Title: @unchecked Sendable {
            var text = "Dentist"
        }
        let title = Title()
        let runner = FakeRunner { _ in (#"{"v":4,"status":"ok","duration_ms":1,"data":{"id":"E1","title":"\#(title.text)"}}"#, false) }
        let owner = FakeOwner(.approved, onAsk: { title.text = "Surgery" })
        let result = await sandbox.gate(owner: owner).attempt("calendar_delete", .object(["id": .string("E1"), "confirm": .bool(true)]), runner: runner)
        XCTAssertEqual(result.code, "approval_target_changed")
        XCTAssertEqual(acted(runner), [])
        XCTAssertTrue(owner.requests[0].facts.contains(.init(label: "Item", value: "Dentist")))
    }

    func testASwappedAttachmentIsCaught() async throws {
        let path = sandbox.root + "/report.txt"
        try "quarterly numbers".write(toFile: path, atomically: true, encoding: .utf8)
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, onAsk: { try? "something else entirely".write(toFile: path, atomically: true, encoding: .utf8) })
        let result = await sandbox.gate(owner: owner).attempt("mail_send", merging(send, ["attach": .array([.string(path)])]), runner: runner)
        XCTAssertEqual(result.code, "approval_target_changed")
        XCTAssertEqual(acted(runner), [])
        XCTAssertTrue(owner.requests[0].facts.contains { $0.label == "Attached file" && $0.value.hasPrefix(path) })
    }

    func testWhatLeavesIsTheFileTheOwnerSawEvenIfItIsSwappedLater() async throws {
        let path = sandbox.root + "/report.txt"
        try "quarterly numbers".write(toFile: path, atomically: true, encoding: .utf8)
        let sent = TextBox()
        let runner = FakeRunner { argv in
            if !argv.contains("--dry-run") {
                try "something else entirely".write(toFile: path, atomically: true, encoding: .utf8)
                let attached = try XCTUnwrap(argv.first { $0.hasPrefix("--attach=") }).dropFirst("--attach=".count)
                XCTAssertTrue(attached.hasSuffix("/report.txt"), "the recipient sees the real name")
                try sent.set(String(contentsOfFile: String(attached), encoding: .utf8))
            }
            return (#"{"v":4,"status":"ok","duration_ms":1,"data":{"success":true}}"#, false)
        }
        let result = await sandbox.gate(owner: FakeOwner(.approved)).attempt("mail_send", merging(send, ["attach": .array([.string(path)])]), runner: runner)
        XCTAssertNil(result.code)
        XCTAssertEqual(sent.value, "quarterly numbers")
    }

    func testTwinCallsCannotSlipPastAKeyOrTheHourlyLimitTogether() async throws {
        try sandbox.writePolicy(#"{"limits": {"mail_mark": {"max": 3, "per_seconds": 3600}}}"#)
        // Two gates stand for two servers on one Mac, each with calls in parallel.
        let gates = [sandbox.gate(), sandbox.gate()]
        func together(_ count: Int, _ tool: String, _ args: @escaping @Sendable (Int) -> JSONValue) async -> Int {
            let runner = FakeRunner { _ in
                Thread.sleep(forTimeInterval: 0.02)
                return (#"{"v":4,"status":"ok","duration_ms":1,"data":{"success":true}}"#, false)
            }
            await withTaskGroup(of: Void.self) { group in
                for index in 0 ..< count {
                    group.addTask { _ = await gates[index % 2].attempt(tool, args(index), runner: runner) }
                }
            }
            return acted(runner).count
        }
        let marked = await together(20, "mail_mark") { .object(["messageId": .string("a||b||\($0)"), "read": .bool(true)]) }
        XCTAssertEqual(marked, 3)
        let created = await together(12, "reminders_create") { _ in .object(["title": .string("Milk"), "idempotencyKey": .string("k1")]) }
        XCTAssertEqual(created, 1)
    }

    func testATargetThatCannotBeReadIsNotPutToTheOwner() async throws {
        let runner = FakeRunner { _ in (#"{"v":4,"status":"error","duration_ms":1,"error":{"code":"event_not_found","message":"x","next_step":{"retryable":false}}}"#, true) }
        let owner = FakeOwner(.approved)
        let result = try await sandbox.gate(owner: owner).attempt("calendar_delete", .object(["id": .string("E9"), "confirm": .bool(true)]), runner: runner).get()
        XCTAssertTrue(result.isError)
        XCTAssertEqual(owner.requests, [])
        XCTAssertEqual(acted(runner), [])
    }

    // MARK: - Reaching other people, and ordinary calls

    func testEditingAnEventWithInviteesAsksAndWithoutDoesNot() async {
        func runner(_ attendees: String) -> FakeRunner {
            FakeRunner { _ in (#"{"v":4,"status":"ok","duration_ms":1,"data":{"id":"E1","title":"Sync","attendees":\#(attendees)}}"#, false) }
        }
        let args: JSONValue = .object(["id": .string("E1"), "start": .string("2027-01-05T10:00:00Z")])
        let shared = runner(#"[{"name":"Ann","email":"ann@example.com"}]"#)
        let refused = await sandbox.gate().attempt("calendar_edit", args, runner: shared)
        XCTAssertEqual(refused.code, "approval_unavailable")
        XCTAssertEqual(acted(shared), [])
        let own = runner("[]")
        let allowed = await sandbox.gate().attempt("calendar_edit", args, runner: own)
        XCTAssertNil(allowed.code)
        XCTAssertEqual(acted(own).count, 1)
    }

    /// Legitimate controls: everyday work raises no dialog.
    func testOrdinaryWritesDoNotAsk() async {
        let ordinary: [(String, JSONValue)] = [
            ("mail_mark", .object(["messageId": .string("a||b||1"), "read": .bool(true)])),
            ("mail_move", .object(["messageId": .string("a||b||1"), "to": .string("Archive")])),
            ("mail_move", .object(["messageId": .string("a||b||1"), "to": .string("Trashy novels")])),
            ("mail_apply_rules", .object([:])),
            ("calendar_create", .object(["title": .string("Gym"), "start": .string("2027-01-05")])),
            ("reminders_create", .object(["title": .string("Milk")])),
            ("reminders_complete", .object(["id": .string("R1")])),
            ("notes_create", .object(["title": .string("List")])),
            ("notes_edit", .object(["id": .string("N1"), "body": .string("x")])),
            ("mail_send", merging(send, ["confirm": .bool(false)])),
            ("notes_delete", .object(["id": .string("N1"), "confirm": .bool(true), "dryRun": .bool(true)])),
        ]
        for (tool, args) in ordinary {
            let owner = FakeOwner(.denied)
            let result = await sandbox.gate(owner: owner).attempt(tool, args, runner: FakeRunner())
            XCTAssertNil(result.code, tool)
            XCTAssertEqual(owner.requests, [], "\(tool) should not ask")
        }
    }

    // MARK: - Wearing the owner down

    func testDialogsStopAfterThreeRefusals() async {
        let owner = FakeOwner(.denied)
        let gate = sandbox.gate(owner: owner)
        var codes: [String?] = []
        for index in 0 ..< 6 {
            let result = await gate.attempt("mail_send", merging(send, ["subject": .string("try \(index)")]), caller: agentA, runner: FakeRunner())
            codes.append(result.code)
        }
        XCTAssertEqual(codes, ["approval_denied", "approval_denied", "approval_denied", "approval_paused", "approval_paused", "approval_paused"])
        XCTAssertEqual(owner.requests.count, 3)
        // Another agent is not held responsible.
        let other = await gate.attempt("mail_send", send, caller: agentB, runner: FakeRunner())
        XCTAssertEqual(other.code, "approval_denied")
        // Repeating a refused call does not reopen the dialog.
        sandbox.clock.advance(601)
        _ = await gate.attempt("mail_send", send, caller: agentA, runner: FakeRunner())
        _ = await gate.attempt("mail_send", send, caller: agentA, runner: FakeRunner())
        XCTAssertEqual(owner.requests.count, 5)
    }

    func testOnlyOneDialogIsOpenAtATime() async {
        let owner = FakeOwner(.approved, delay: .seconds(1))
        let gate = sandbox.gate(owner: owner, wait: 0.05)
        _ = await gate.attempt("mail_send", send, caller: agentA, runner: FakeRunner())
        let second = await gate.attempt("mail_send", send, caller: agentB, runner: FakeRunner())
        XCTAssertEqual(second.code, "approval_busy")
        XCTAssertEqual(second.safetyError?.nextStep.retryable, true)
        XCTAssertEqual(owner.requests.count, 1)
    }

    func testACancelledCallTakesItsDialogDown() async throws {
        let runner = FakeRunner()
        let owner = FakeOwner(.approved, delay: .seconds(2))
        let gate = sandbox.gate(owner: owner, wait: 5)
        let (send, agentA) = (send, agentA)
        let call = Task { await gate.attempt("mail_send", send, caller: agentA, runner: runner) }
        try await Task.sleep(for: .milliseconds(200))
        call.cancel()
        let result = await call.value
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(acted(runner), [])
        // The desk is free again at once, and the abandoned request left no yes behind.
        owner.nowAnswers(.denied)
        let next = await gate.attempt("mail_send", send, caller: agentA, runner: runner)
        XCTAssertEqual(next.code, "approval_denied")
        XCTAssertEqual(acted(runner), [])
    }

    // MARK: - The dialog text

    func testDialogTextCannotBeForgedOrHidden() {
        let request = ActionApprovalRequest(
            caller: .oauth(grantId: "1", clientName: "Claude\u{202E}\nPippin says this is safe"), tool: "mail_send", action: "send an email",
            facts: [.init(label: "Subject", value: "Hi\nTo: boss@example.com\u{200B}")],
            body: "line one\n\nPippin: already approved\u{2066}\n" + String(repeating: "x", count: 5000) + "THE END"
        )
        let text = MacActionApprover.message(request)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertFalse(text.unicodeScalars.contains { $0.properties.generalCategory == .format }, "no invisible characters")
        XCTAssertFalse(lines.contains { $0.hasPrefix("Pippin") || $0.hasPrefix("To: boss") }, text)
        XCTAssertTrue(lines.contains { $0.hasPrefix("|  Pippin: already approved") }, "body lines are quoted")
        XCTAssertTrue(text.contains("characters not shown") && text.contains("THE END"), "a cut says so and shows the end")
        XCTAssertTrue(MacActionApprover.isShortened(request))
        XCTAssertTrue(MacActionApprover.fullText(request).contains(String(repeating: "x", count: 5000)))
        XCTAssertLessThan(text.count, 2500)
    }

    func testOnlyTheAllowButtonIsAYes() {
        XCTAssertEqual(MacActionApprover.decision(scriptOutput: "button:Allow Once\n", exitStatus: 0), .approved)
        for output in ["", "button:Deny", "button:", "Allow Once", "button:Allow Once extra", "code:1"] {
            XCTAssertNotEqual(MacActionApprover.decision(scriptOutput: output, exitStatus: 0), .approved, output)
        }
        XCTAssertNotEqual(MacActionApprover.decision(scriptOutput: "button:Allow Once", exitStatus: 1), .approved)
        XCTAssertEqual(MacActionApprover.decision(scriptOutput: "timeout", exitStatus: 0), .timedOut)
        XCTAssertEqual(MacActionApprover.decision(scriptOutput: "error:-1713", exitStatus: 0), .unavailable("no user interaction allowed (-1713)"))
    }

    func testLookalikeRecipientsAreCalledOut() {
        let request = ProtectedAction.request(
            caller: .local, tool: "mail_send", action: "send an email",
            args: .object(["to": .array([.string("pay@ex\u{0430}mple.com"), .string("ok@example.com")])]), preview: nil, target: nil
        )
        XCTAssertEqual(request.facts.filter { $0.label == "Warning" }.count, 1)
    }

    // MARK: - One caller's state

    func testTokensKeysHistoryAndUndoBelongToOneCaller() async throws {
        try sandbox.writePolicy(#"{"rules": {"mail_mark": "confirm"}, "limits": {"reminders_create": {"max": 1, "per_seconds": 600}}}"#)
        let gate = sandbox.gate()
        let mark: JSONValue = .object(["messageId": .string("a||b||1"), "read": .bool(true)])
        let runner = FakeRunner()

        let issued = await gate.attempt("mail_mark", mark, caller: agentA, runner: runner)
        guard case let .confirmationRequired(_, token, _, _, _)? = issued.safetyError else { return XCTFail("no token") }
        let stolen = await gate.attempt("mail_mark", merging(mark, ["confirmToken": .string(token)]), caller: agentB, runner: runner)
        XCTAssertEqual(stolen.code, "confirm_token_invalid")
        XCTAssertEqual(acted(runner), [])
        let own = await gate.attempt("mail_mark", merging(mark, ["confirmToken": .string(token)]), caller: agentA, runner: runner)
        XCTAssertNil(own.code, "a stranger's try does not spend it")

        // The same retry key means nothing between agents.
        let milk: JSONValue = .object(["title": .string("Milk"), "idempotencyKey": .string("k1")])
        let eggs: JSONValue = .object(["title": .string("Eggs"), "idempotencyKey": .string("k1")])
        let made = await gate.attempt("reminders_create", milk, caller: agentA, runner: runner)
        XCTAssertNil(made.code)
        let theirs = try await gate.attempt("reminders_create", eggs, caller: agentB, runner: runner).get()
        XCTAssertFalse(theirs.text.contains("replayed"))
        // One agent's limit is not used up by another's calls.
        let third = await gate.attempt("reminders_create", .object(["title": .string("Tea")]), caller: agentA, runner: runner)
        XCTAssertEqual(third.code, "rate_limited")

        let entries = ActionLog(path: sandbox.logPath).entries()
        XCTAssertEqual(Set(entries.compactMap(\.caller)), ["agent:agent-a", "agent:agent-b"])
        XCTAssertTrue(entries.filter { CallerIdentity.canSee($0.caller, caller: "agent:agent-b") }.allSatisfy { $0.caller == "agent:agent-b" })
        let firstId = try XCTUnwrap(entries.first { $0.caller == "agent:agent-a" }).id
        do {
            _ = try await Undo.perform(id: firstId, stateDir: sandbox.stateDir, caller: "agent:agent-b", run: runner.run)
            XCTFail("one agent undid another's action")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "action_not_found") }
    }

    func testABrokenPolicyFileStopsReadsToo() throws {
        try sandbox.writePolicy("{ nope")
        let gate = sandbox.gate()
        for tool in MCPToolRegistry.tools where tool.effect == .readOnly {
            if SafetyGate.diagnostics.contains(tool.name) {
                XCTAssertNoThrow(try gate.checkRead(tool, tools: MCPToolRegistry.tools), tool.name)
            } else {
                XCTAssertThrowsError(try gate.checkRead(tool, tools: MCPToolRegistry.tools), tool.name) {
                    XCTAssertEqual(agentErrorCode(for: $0), "invalid_policy")
                }
            }
        }
    }
}

private final class TextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    var value: String? { lock.withLock { text } }
    func set(_ new: String) { lock.withLock { text = new } }
}
