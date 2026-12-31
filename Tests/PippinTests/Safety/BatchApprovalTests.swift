import Foundation
@testable import PippinLib
import XCTest

final class BatchApprovalTests: XCTestCase {
    private static func call(_ args: JSONValue, gate: SafetyGate, runner: FakeRunner, state: String? = nil) async throws -> JSONValue {
        var params: [String: JSONValue] = ["name": .string("batch"), "arguments": args,
                                           "_meta": .object(["io.modelcontextprotocol/protocolVersion": .string("2026-07-28"),
                                                             "io.modelcontextprotocol/clientCapabilities": .object(["elicitation": .object(["form": .object([:])])])])]
        if let state {
            params["requestState"] = .string(state)
            params["inputResponses"] = .object(["approval": .object(["action": .string("accept"), "content": .object(["decision": .string("allow_once")])])])
        }
        let rpc = JSONValue.object(["id": .string(UUID().uuidString), "method": .string("tools/call"), "params": .object(params)])
        let req = try JSONDecoder().decode(JSONRPCRequest.self, from: JSONEncoder().encode(rpc))
        let reply = await MCPDispatcher.handle(req, pippinPath: "", safety: gate, runner: runner.run)
        let result = try XCTUnwrap(reply?.result)
        if let text = result["content"]?.arrayValue?.first?["text"]?.stringValue {
            return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        }
        return result
    }

    func testInterruptedGroup() async throws {
        let box = SafetySandbox()
        defer { box.remove() }
        let gate = SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { box.clock.now })
        let runner = FakeRunner { argv in
            if !argv.contains("show") && argv.contains("a") { withUnsafeCurrentTask { $0?.cancel() } }
            return (#"{"status":"ok","data":{"title":"Synthetic","isRecurring":false}}"#, false)
        }
        let args = JSONValue.object(["calls": .array(["a", "b"].map { id in
            .object(["tool": .string("reminders_delete"), "arguments": .object(["id": .string(id), "confirm": .bool(true)])])
        })])
        let first = try await Self.call(args, gate: gate, runner: runner)
        let state = try XCTUnwrap(first["requestState"]?.stringValue)
        box.clock.advance(2)
        async let interrupted = Self.call(args, gate: gate, runner: runner, state: state)
        _ = try? await interrupted
        let fresh = try await Self.call(args, gate: gate, runner: runner)
        let next = try XCTUnwrap(fresh["requestState"]?.stringValue)
        XCTAssertEqual(runner.actingCalls.count, 1)
        box.clock.advance(2)
        _ = try? await Self.call(args, gate: gate, runner: runner, state: next)
        XCTAssertEqual(runner.actingCalls.count, 2)
        XCTAssertNotEqual(runner.actingCalls.first, runner.actingCalls.last)
    }

    private func message(_ result: JSONValue) throws -> String {
        try XCTUnwrap(result["inputRequests"]?["approval"]?["params"]?["message"]?.stringValue)
    }

    func testSingleAndRemainingMail() async throws {
        let recipients = (1 ... 26).map { "recipient-\($0)@example.com" }
        let subject = String(repeating: "Example ", count: 43) + "End"
        let mail = JSONValue.object(["tool": .string("mail_send"), "arguments": .object([
            "to": .array(recipients.map(JSONValue.string)), "cc": .array([.string("copy@example.com")]),
            "bcc": .array([.string("private@example.com")]), "subject": .string(subject), "body": .string("Fixture"), "confirm": .bool(true),
        ])])
        let reminder = JSONValue.object(["tool": .string("reminders_delete"), "arguments": .object(["id": .string("a"), "confirm": .bool(true)])])
        for resume in [false, true] {
            let box = SafetySandbox()
            defer { box.remove() }
            let gate = SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { box.clock.now })
            let runner = FakeRunner { argv in
                if argv.contains("delete") { withUnsafeCurrentTask { $0?.cancel() } }
                return (#"{"status":"ok","data":{"title":"Fixture","isRecurring":false}}"#, false)
            }
            let args = JSONValue.object(["calls": .array(resume ? [reminder, mail] : [mail])])
            var card = try await Self.call(args, gate: gate, runner: runner)
            if resume {
                box.clock.advance(2)
                card = try await Self.call(args, gate: gate, runner: runner, state: XCTUnwrap(card["requestState"]?.stringValue))
                let state = try XCTUnwrap(card["requestState"]?.stringValue)
                box.clock.advance(2)
                async let interrupted = Self.call(args, gate: gate, runner: runner, state: state)
                _ = try? await interrupted
                card = try await Self.call(args, gate: gate, runner: runner)
                XCTAssertEqual(runner.actingCalls.count, 1)
            }
            let text = try message(card)
            XCTAssertTrue(recipients.allSatisfy { text.contains($0) })
            XCTAssertTrue(text.contains("Cc: copy@example.com"))
            XCTAssertTrue(text.contains("Bcc: private@example.com"))
            XCTAssertTrue(text.contains(subject))
            XCTAssertFalse(text.contains("Full list:"))
        }
    }

    func testRemainingRepeat() async throws {
        let box = SafetySandbox()
        defer { box.remove() }
        let gate = SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { box.clock.now })
        let runner = FakeRunner { argv in
            if argv.contains("delete") && argv.contains("ordinary") { withUnsafeCurrentTask { $0?.cancel() } }
            return argv.contains("ordinary") ? (#"{"status":"ok","data":{"isRecurring":false}}"#, false) :
                (#"{"status":"ok","data":{"isRecurring":true,"recurrence":"daily","title":"Fixture"}}"#, false)
        }
        let args = JSONValue.object(["calls": .array(["ordinary", "repeat"].map { id in
            .object(["tool": .string("reminders_delete"), "arguments": .object(["id": .string(id), "confirm": .bool(true)])])
        })])
        let first = try await Self.call(args, gate: gate, runner: runner)
        box.clock.advance(2)
        let individual = try await Self.call(args, gate: gate, runner: runner, state: XCTUnwrap(first["requestState"]?.stringValue))
        XCTAssertTrue(try message(individual).contains("Repeats: daily"))
        let state = try XCTUnwrap(individual["requestState"]?.stringValue)
        box.clock.advance(2)
        async let interrupted = Self.call(args, gate: gate, runner: runner, state: state)
        _ = try? await interrupted
        let remaining = try await Self.call(args, gate: gate, runner: runner)
        let text = try message(remaining)
        XCTAssertTrue(text.contains("Repeats: daily"))
        XCTAssertFalse(text.contains("ordinary"))
        XCTAssertEqual(runner.actingCalls.count, 1)
    }

    func testIndividualReviewBoundaries() async throws {
        let cases = [
            ("reminders_delete", #"{"isRecurring":true,"recurrence":"Weekly"}"#),
            ("reminders_delete", #"{"isRecurring":true}"#),
            ("reminders_delete", #"{"isRecurring":false,"recurrence":{}}"#),
            ("reminders_delete", #"{"title":"Missing"}"#),
            ("calendar_delete", #"{"isLocal":true}"#),
            ("calendar_delete", #"{"isLocal":false,"isRecurring":false}"#),
            ("calendar_delete", #"{"isLocal":true,"isRecurring":true}"#),
            ("calendar_delete", #"{"isLocal":true,"isRecurring":false,"attendees":[{}]}"#),
            ("calendar_delete", #"{"isLocal":true,"isRecurring":false,"title":"Span"}"#),
        ]
        for (tool, target) in cases {
            let box = SafetySandbox()
            defer { box.remove() }
            let gate = SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { box.clock.now })
            let runner = FakeRunner { argv in
                let item = argv.contains("ordinary") ? #"{"isRecurring":false}"# : target
                return (#"{"status":"ok","data":\#(item)}"#, false)
            }
            var fields: [String: JSONValue] = ["id": .string("special"), "confirm": .bool(true)]
            if target.contains("Span") { fields["span"] = .string("all") }
            let args = JSONValue.object(["calls": .array([
                .object(["tool": .string("reminders_delete"), "arguments": .object(["id": .string("ordinary"), "confirm": .bool(true)])]),
                .object(["tool": .string(tool), "arguments": .object(fields)]),
            ])])
            let card = try await Self.call(args, gate: gate, runner: runner)
            box.clock.advance(2)
            let next = try await Self.call(args, gate: gate, runner: runner, state: XCTUnwrap(card["requestState"]?.stringValue))
            XCTAssertNotNil(next["requestState"], target)
            XCTAssertTrue(runner.actingCalls.isEmpty, target)
            if target.contains("Weekly"), next["requestState"] != nil {
                XCTAssertTrue(try message(card).contains("Repeats: Weekly"))
                XCTAssertTrue(try message(next).contains("Repeats: Weekly"))
            }
        }
    }

    func testRoutineGroup() async throws {
        let box = SafetySandbox()
        defer { box.remove() }
        let gate = SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { box.clock.now })
        let runner = FakeRunner { _ in (#"{"status":"ok","data":{"title":"Fixture","isLocal":true,"isRecurring":false,"calendarId":"C"}}"#, false) }
        let args = JSONValue.object(["calls": .array((1 ... 50).map { i in
            .object(["tool": .string(i.isMultiple(of: 2) ? "calendar_delete" : "reminders_delete"), "arguments": .object(["id": .string("item-\(i)"), "confirm": .bool(true)])])
        })])
        let first = try await Self.call(args, gate: gate, runner: runner)
        box.clock.advance(2)
        let result = try await Self.call(args, gate: gate, runner: runner, state: XCTUnwrap(first["requestState"]?.stringValue))
        XCTAssertEqual(result["data"]?.arrayValue?.count, 50)
        XCTAssertEqual(runner.actingCalls.count, 50)
    }

    func testPermissionDetails() throws {
        let box = SafetySandbox()
        defer { box.remove() }
        let file = box.root + "/attachment.txt"
        let args = JSONValue.object(["attach": .array([.string(file)])])
        func permission() -> String {
            StandingApprovals.permission("mail_send", args: args, hashes: ProtectedAction.fileHashes([file]))
        }
        try Data("initial".utf8).write(to: URL(fileURLWithPath: file))
        let key = permission()
        try Data("changed".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertNotEqual(key, permission())
        let store = StandingApprovals(path: box.root + "/approvals.json")
        let date = Date()
        let row = StandingApprovals.Rule(caller: "agent:fixture", tool: "contacts_create", source: "terminal", createdAt: date, expiresAt: date + 600, argumentsHash: key, generation: "first")
        try store.update { $0.append(row) }
        func match(_ generation: String) -> StandingApprovals.Rule? {
            store.match(caller: row.caller, tool: row.tool, args: .object([:]), key: key, place: nil, preview: nil, forms: false, now: date, generation: generation)
        }
        XCTAssertNil(match("second"))
        let grant = try XCTUnwrap(match("first"))
        try store.claim(grant, now: date)
        XCTAssertThrowsError(try store.claim(grant, now: date))
        try Data("[".utf8).write(to: URL(fileURLWithPath: store.path))
        try store.clear()
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testReviewScope() throws {
        for (name, field) in [("calendar_delete", "calendarId"), ("reminders_delete", "listId"), ("notes_delete", "folderId")] {
            func place(_ id: String?) -> String? {
                var target: [String: JSONValue] = ["calendarTitle": .string("Home"), "listTitle": .string("Home"), "folder": .string("Home")]
                target[field] = id.map(JSONValue.string)
                return StandingApprovals.place(tool: name, args: .object([:]), target: .object(target))
            }
            XCTAssertNil(place(nil))
            XCTAssertNotEqual(place("1"), place("2"))
        }
        XCTAssertNil(try safetyTool("batch").inputSchema["oneOf"])
        var throttle = CallerThrottle(json: #"{"a":2,"b":"bad"}"#)
        XCTAssertNotNil(throttle.begin("agent:a", tool: "batch", now: Date(), cost: 3))
        XCTAssertNil(throttle.begin("agent:a", tool: "batch", now: Date(), cost: 2))
        XCTAssertNotNil(throttle.begin("agent:a", tool: "batch", now: Date()))
        XCTAssertTrue(throttle.begin("agent:b", tool: "batch", now: Date())?.localizedDescription.contains("PIPPIN_AGENT_RATES") == true)
    }

    // Rejects truncating a reviewed list or executing more or fewer writes.
    func testOneHundredReviewedCreates() async throws {
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let runner = FakeRunner()
        let gate = SafetyGate(policyPath: sandbox.policyPath, stateDir: sandbox.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { sandbox.clock.now })
        let args = JSONValue.object(["calls": .array((1 ... 100).map { i in
            .object(["tool": .string("contacts_create"), "arguments": .object(["first": .string("Fixture-\(i)")])])
        })])
        let card = try await Self.call(args, gate: gate, runner: runner)
        let state = try XCTUnwrap(card["requestState"]?.stringValue)
        let message = try XCTUnwrap(card["inputRequests"]?["approval"]?["params"]?["message"]?.stringValue)
        let path = try XCTUnwrap(message.components(separatedBy: "\n").dropFirst().first).replacingOccurrences(of: "Full list: ", with: "")
        XCTAssertTrue(path.hasPrefix(sandbox.stateDir + "/approvals/"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(text.contains("Fixture-100"))
        XCTAssertTrue(runner.actingCalls.isEmpty)
        sandbox.clock.advance(2)
        let result = try await Self.call(args, gate: gate, runner: runner, state: state)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(result["data"]?.arrayValue?.count, 100)
        XCTAssertEqual(runner.actingCalls.count, 100)
        let logged = sandbox.logLines().filter { $0.outcome == "success" }
        XCTAssertEqual(logged.count, 100)
        XCTAssertEqual(Set(logged.compactMap(\.batch)).count, 1)
    }

    // Rejects a lost success reply executing its effects again under fresh RPC IDs.
    func testConcurrentLostReply() async throws {
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let gate = SafetyGate(policyPath: sandbox.policyPath, stateDir: sandbox.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { sandbox.clock.now })
        let runner = FakeRunner()
        let args = JSONValue.object(["calls": .array([.object(["tool": .string("messages_exclude_remove"), "arguments": .object(["thread": .string("iMessage;-;synthetic")])])])])
        let card = try await Self.call(args, gate: gate, runner: runner)
        let state = try XCTUnwrap(card["requestState"]?.stringValue)
        XCTAssertTrue(runner.actingCalls.isEmpty)
        sandbox.clock.advance(2)
        let lost = try await Self.call(args, gate: gate, runner: runner, state: state)
        XCTAssertEqual(lost["data"]?.arrayValue?.first?["status"], .string("ok"))
        async let a = Self.call(args, gate: gate, runner: runner, state: state)
        async let b = Self.call(args, gate: gate, runner: runner, state: state)
        for reply in try await [a, b] {
            XCTAssertEqual(reply["error"]?["code"], .string("approval_state_invalid"))
            XCTAssertEqual(reply["error"]?["details"]?["status"], .string("duplicate"))
        }
        XCTAssertEqual(runner.actingCalls.count, 1)
    }

    // A changed target stops the remaining list.
    func testChangedTargetInsideBatch() async throws {
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let clock = sandbox.clock
        let gate = SafetyGate(policyPath: sandbox.policyPath, stateDir: sandbox.stateDir, whoIsHidden: { _ in "Sam Rivera" }, now: { clock.now })
        let original = clock.now
        let runner = FakeRunner { _ in
            let item = clock.now == original ? "Fictional meeting" : "Edited"
            return (#"{"status":"ok","data":{"title":"\#(item)"}}"#, false)
        }
        let args = JSONValue.object(["calls": .array([
            .object(["tool": .string("calendar_delete"), "arguments": .object(["id": .string("E1"), "confirm": .bool(true)])]),
            .object(["tool": .string("messages_exclude_add"), "arguments": .object(["thread": .string("iMessage;-;synthetic")])]),
        ])])
        let card = try await Self.call(args, gate: gate, runner: runner)
        let state = try XCTUnwrap(card["requestState"]?.stringValue)
        clock.advance(2)
        clock.advance(198)
        let separate = try await Self.call(args, gate: gate, runner: runner, state: state)
        let second = try XCTUnwrap(separate["requestState"]?.stringValue)
        XCTAssertTrue(runner.actingCalls.isEmpty)
        clock.advance(110)
        let reply = try await Self.call(args, gate: gate, runner: runner, state: second)
        XCTAssertEqual(reply["data"]?.arrayValue?.first?["error"]?["code"], .string("approval_target_changed"))
        XCTAssertEqual(reply["partial"], .bool(true))
        XCTAssertTrue(runner.actingCalls.isEmpty)
        let fresh = try await Self.call(args, gate: gate, runner: runner)
        XCTAssertNotNil(fresh["requestState"])
    }

    // Rejects restarting a partial batch from its first write.
    func testPartialProgress() async throws {
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let runner = FakeRunner { _ in
            sandbox.clock.advance(46)
            return (#"{"status":"ok","data":true}"#, false)
        }
        let args = JSONValue.object(["calls": .array(["a", "b"].map { .object(["tool": .string("messages_exclude_add"), "arguments": .object(["thread": .string("iMessage;-;\($0)")])]) })])
        let gate = sandbox.gate()
        let first = try await Self.call(args, gate: gate, runner: runner)
        XCTAssertEqual(first["partial"], .bool(true))
        let second = try await Self.call(args, gate: gate, runner: runner)
        XCTAssertEqual(second["data"]?.arrayValue?.count, 2)
        XCTAssertEqual(runner.actingCalls.count, 2)
        XCTAssertNotEqual(runner.actingCalls.first, runner.actingCalls.last)
    }

    // Rejects a saved card substituting for Terminal approval when forms are missing.
    func testSavedCardNeedsForms() async throws {
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let store = StandingApprovals(path: sandbox.root + "/rules.json")
        let tool = try safetyTool("contacts_create")
        let gate = SafetyGate(policyPath: sandbox.policyPath, stateDir: sandbox.stateDir, whoIsHidden: { _ in "Sam Rivera" }, standing: store, now: { sandbox.clock.now })
        let runner = FakeRunner()
        let args = JSONValue.object(["first": .string("Fixture")])
        let key = ApprovalContext.key(tool.name, args)
        var context = ApprovalContext(key: key, forms: true)
        do {
            _ = try await gate.run(tool: tool, arguments: args, tools: MCPToolRegistry.tools, context: context, runArgv: runner.run)
            XCTFail("Expected a card")
        } catch let card as InputRequired {
            sandbox.clock.advance(2)
            context.answer = try await gate.desk.consume(card.result["requestState"]?.stringValue,
                                                         .object(["action": .string("accept"), "content": .object(["decision": .string("allow_always")])]),
                                                         caller: "local", tool: tool.name, key: key)
        }
        _ = try await gate.run(tool: tool, arguments: args, tools: MCPToolRegistry.tools, context: context, runArgv: runner.run)
        XCTAssertEqual(try store.list().count, 1)
        let blocked = await gate.attempt(tool.name, args, runner: runner)
        XCTAssertEqual(blocked.code, "approval_unavailable")
        XCTAssertEqual(runner.actingCalls.count, 1)
        context.answer = nil
        _ = try await gate.run(tool: tool, arguments: args, tools: MCPToolRegistry.tools, context: context, runArgv: runner.run)
        XCTAssertEqual(sandbox.logLines().last?.approval, "allowed_always")
        XCTAssertEqual(runner.actingCalls.count, 2)
    }

    // Rejects broad unattended permission and checks revocation without restarting the gate.
    func testTerminalExactAction() async throws {
        CLIIntegrationTests.setUp()
        let path = try XCTUnwrap(CLIIntegrationTests.binaryURL).path
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let rules = sandbox.root + "/approvals.json"
        let env = ["HOME": sandbox.root, "CFFIXED_USER_HOME": sandbox.root, "PATH": "/usr/bin:/bin",
                   "PIPPIN_APPROVALS": rules, "PIPPIN_POLICY": sandbox.policyPath, "PIPPIN_CONFIG": sandbox.root + "/config.json",
                   "PIPPIN_REMOTE_AGENTS": sandbox.root + "/agents.json", "PIPPIN_STATE_DIR": sandbox.stateDir]
        let allow = ["approvals", "allow", "contacts_create", "--for", "local"]
        XCTAssertNotEqual(CLIIntegrationTests.runProcess(path, args: allow, env: env).exitCode, 0)
        let exact = allow + ["--arguments", #"{"first":"Synthetic"}"#]
        XCTAssertNotEqual(CLIIntegrationTests.runProcess(path, args: exact, env: env.merging(["PIPPIN_MCP": "1"]) { $1 }).exitCode, 0)
        let approved = CLIIntegrationTests.runProcess(path, args: exact, env: env)
        XCTAssertEqual(approved.exitCode, 0, approved.stderr)
        let gate = SafetyGate(policyPath: sandbox.policyPath, stateDir: sandbox.stateDir, whoIsHidden: { _ in "Sam Rivera" }, standing: StandingApprovals(path: rules))
        let runner = FakeRunner()
        let allowed = JSONValue.object(["first": .string("Synthetic")])
        let wrong = await gate.attempt("contacts_create", .object(["first": .string("Changed")]), runner: runner)
        XCTAssertEqual(wrong.code, "approval_unavailable")
        let keyed = JSONValue.object(["first": .string("Synthetic"), "idempotencyKey": .string("retry")])
        let ok = await gate.attempt("contacts_create", keyed, runner: runner)
        XCTAssertNil(ok.code)
        XCTAssertEqual(sandbox.logLines().last?.approval, "allowed_ahead")
        let again = await gate.attempt("contacts_create", allowed, runner: runner)
        XCTAssertEqual(again.code, "approval_unavailable")
        let replay = await gate.attempt("contacts_create", keyed, runner: runner)
        XCTAssertNil(replay.code)
        XCTAssertEqual(CLIIntegrationTests.runProcess(path, args: ["approvals", "revoke", "--all"], env: env).exitCode, 0)
        let revoked = await gate.attempt("contacts_create", allowed, runner: runner)
        XCTAssertEqual(revoked.code, "approval_unavailable")
        XCTAssertEqual(runner.actingCalls.count, 1)
    }

    // Rejects forwarding a capability to another recipient, caller or target.
    func testExactRecipientsAndPlaces() throws {
        let allowed = ["me@home.example", "@team.example"]
        func accepts(_ address: String, field: String = "to", file: Bool = false) -> Bool {
            var args: [String: JSONValue] = ["to": .array([.string("me@home.example")])]
            args[field] = .array([.string(address)])
            if file { args["attach"] = .array([.string("fiction.txt")]) }
            return StandingApprovals.recipients(.object(args), preview: nil, allowed: allowed, reply: false)
        }
        XCTAssertTrue(accepts("Ann <ann@TEAM.example>"))
        XCTAssertTrue(accepts("me@home.example", file: true))
        for value in ["x@else.example", "me@home.example.evil.example", "me@home.example, x@else.example", "\"me@home.example\" <x@else.example>", "x@sub.team.example"] {
            for field in ["to", "cc", "bcc"] { XCTAssertFalse(accepts(value, field: field)) }
        }
        XCTAssertFalse(accepts("x@team.example", file: true))
        XCTAssertFalse(StandingApprovals.recipients(.object([:]), preview: .object(["details": .object(["to": .string("x@else.example")])]), allowed: allowed, reply: true))
        let sandbox = SafetySandbox()
        defer { sandbox.remove() }
        let store = StandingApprovals(path: sandbox.root + "/rules.json")
        let date = sandbox.clock.now
        for name in ["calendar_delete", "reminders_delete", "notes_delete"] {
            try store.update { $0.append(.init(caller: "local", tool: name, place: "Home", source: "card", createdAt: date, expiresAt: date + 30 * 86400)) }
            func match(_ place: String, _ now: Date) -> Bool {
                store.match(caller: "local", tool: name, args: .object([:]), key: "", place: place, preview: nil, forms: true, now: now) != nil
            }
            XCTAssertTrue(match("Home", date))
            XCTAssertFalse(match("Work", date))
            XCTAssertFalse(match("Home", date + 30 * 86400))
        }
    }
}
