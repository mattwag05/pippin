import Foundation
@testable import PippinLib
import XCTest

/// The switches that end Pippin's question, and the window that asks it when the
/// agent's app cannot. The window here is a stand-in: no test opens one.
final class AlwaysAllowTests: XCTestCase {
    /// Stands in for the window: keeps every question and answers it.
    private final class FakeWindow: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [ApprovalWindow.Question] = []
        private var answers: [ActionDecision]
        private let delay: Duration

        init(_ answers: ActionDecision..., delay: Duration = .zero) {
            self.answers = answers
            self.delay = delay
        }

        var questions: [ApprovalWindow.Question] { lock.withLock { asked } }

        var ask: ApprovalWindow.Ask {
            { [self] question in
                let answer = lock.withLock {
                    asked.append(question)
                    return answers.count > 1 ? answers.removeFirst() : answers[0]
                }
                if delay > .zero { try? await Task.sleep(for: delay) }
                return answer
            }
        }
    }

    private var box = SafetySandbox()
    private let claude = CallerIdentity.local(startedBy: LocalApp(id: "com.example.claude", name: "Claude"))
    private let terminal = CallerIdentity.local(startedBy: LocalApp(id: "com.example.terminal", name: "Terminal"))

    override func setUp() { box = SafetySandbox() }
    override func tearDown() { box.remove() }

    private let send: JSONValue = .object(["to": .array([.string("a@example.com")]), "subject": .string("Lunch"), "body": .string("See you at noon")])
    private let remove: JSONValue = .object(["id": .string("N1"), "confirm": .bool(true)])

    private func gate(_ window: FakeWindow? = nil, hidden: Bool = false) -> SafetyGate {
        SafetyGate(policyPath: box.policyPath, stateDir: box.stateDir, whoIsHidden: { _ in "Sam Rivera" }, isHidden: { _ in hidden }, window: window?.ask,
                   standing: StandingApprovals(path: box.root + "/approvals.json"), outgoing: box.root + "/outgoing", now: { [clock = box.clock] in clock.now })
    }

    // MARK: - The window

    func testTheWindowAsksWhenTheAppCannotAndDoesWhatItIsTold() async throws {
        for (answer, code, ran) in [(ActionDecision.approved, nil, 1), (.approvedAlways, nil, 1), (.denied, "approval_denied", 0),
                                    (.timedOut, "approval_timed_out", 0), (.unavailable("this Mac's screen is locked"), "approval_unavailable", 0)] as [(ActionDecision, String?, Int)] {
            box.remove()
            box = SafetySandbox()
            let (window, runner) = (FakeWindow(answer), FakeRunner())
            let result = await gate(window).attempt("mail_send", send, caller: claude, runner: runner)
            XCTAssertEqual(result.code, code)
            XCTAssertEqual(runner.actingCalls.count, ran)
            let question = try XCTUnwrap(window.questions.first)
            XCTAssertEqual(question.title, "Claude wants to send an email")
            XCTAssertTrue(question.text.contains("To: a@example.com") && question.text.contains("|  See you at noon"), question.text)
            XCTAssertTrue(question.always?.hasPrefix("Always allow means Claude may send mail to anyone, files included, without asking,") == true)
        }
    }

    func testTheWindowIsOnlyAFallback() async throws {
        let (window, runner) = (FakeWindow(.approved), FakeRunner())
        let gate = gate(window)
        do {
            _ = try await gate.run(tool: safetyTool("mail_send"), arguments: send, tools: MCPToolRegistry.tools, caller: claude,
                                   context: ApprovalContext(key: "k", forms: true), runArgv: runner.run)
            XCTFail("acted")
        } catch is InputRequired {}
        XCTAssertTrue(window.questions.isEmpty, "an app that shows forms gets the form")
    }

    func testOneWindowAtATimeAndNoneWhenNobodyAnswers() async {
        let (window, runner) = (FakeWindow(.timedOut, delay: .milliseconds(300)), FakeRunner())
        let (gate, send, remove, claude) = (gate(window), send, remove, claude)
        async let first = gate.attempt("mail_send", send, caller: claude, runner: runner)
        try? await Task.sleep(for: .milliseconds(100))
        let second = await gate.attempt("notes_delete", remove, caller: claude, runner: runner)
        XCTAssertEqual(second.code, "approval_busy")
        _ = await first
        _ = await gate.attempt("notes_delete", remove, caller: claude, runner: runner)
        _ = await gate.attempt("notes_delete", remove, caller: claude, runner: runner)
        let paused = await gate.attempt("notes_delete", remove, caller: claude, runner: runner)
        XCTAssertEqual(paused.code, "approval_paused", "windows do not keep opening on an empty desk")
        XCTAssertEqual(window.questions.count, 3)
        XCTAssertEqual(runner.actingCalls, [])
    }

    func testAnswersThatAreNotAnAnswerAllowNothing() {
        XCTAssertEqual(ApprovalWindow.decision("once\n", status: 0), .approved)
        XCTAssertEqual(ApprovalWindow.decision("always", status: 0), .approvedAlways)
        XCTAssertEqual(ApprovalWindow.decision("deny", status: 0), .denied)
        XCTAssertEqual(ApprovalWindow.decision("busy", status: 0), .busy)
        XCTAssertEqual(ApprovalWindow.decision("timeout", status: 0), .timedOut)
        XCTAssertEqual(ApprovalWindow.decision("unavailable:x", status: 0), .unavailable("x"))
        for (text, status) in [("once", 1), ("", 0), ("yes", 0), ("once always", 0)] as [(String, Int32)] {
            guard case .unavailable = ApprovalWindow.decision(text, status: status) else { return XCTFail(text) }
        }
        XCTAssertNotNil(ApprovalWindow.screenIsAway(nil))
        XCTAssertNotNil(ApprovalWindow.screenIsAway(["kCGSSessionOnConsoleKey": false]))
        XCTAssertNotNil(ApprovalWindow.screenIsAway(["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true]))
        XCTAssertNil(ApprovalWindow.screenIsAway(["kCGSSessionOnConsoleKey": true]))
    }

    func testTheNoteSaysWhomItCovers() {
        let known = ApprovalWindow.note(.sendTexts, for: claude)
        XCTAssertTrue(known.contains("every agent in Claude."), known)
        XCTAssertTrue(ApprovalWindow.note(.sendTexts, for: .local).contains("cannot tell which app this is"))
        XCTAssertTrue(ApprovalWindow.note(.sendTexts, for: .agent("helper")).hasPrefix("Always allow means helper may send texts to anyone,"))
    }

    /// An agent on another computer answers its own form, so it could press Always there.
    func testAnAgentElsewhereCannotTurnOnItsOwnSwitch() async throws {
        var agent = CallerIdentity.agent("helper")
        agent.generation = "g"
        let (gate, runner, tool) = try (gate(), FakeRunner(), safetyTool("mail_send"))
        let context = ApprovalContext(key: ApprovalContext.key(tool.name, send), forms: true)
        do {
            _ = try await gate.run(tool: tool, arguments: send, tools: MCPToolRegistry.tools, caller: agent, context: context, runArgv: runner.run)
            XCTFail("acted")
        } catch let card as InputRequired {
            let choices = card.result["inputRequests"]?["approval"]?["params"]?["requestedSchema"]?["properties"]?["decision"]?["oneOf"]?.arrayValue
            XCTAssertEqual(choices?.compactMap { $0["const"]?.stringValue }, ["deny", "allow_once"])
            box.clock.advance(2)
            do {
                _ = try await gate.desk.consume(card.result["requestState"]?.stringValue, .object(["action": .string("accept"), "content": .object(["decision": .string("allow_always")])]),
                                                caller: agent.id, tool: tool.name, key: context.key)
                XCTFail("taken")
            } catch { XCTAssertEqual(agentErrorCode(for: error), "approval_not_confirmed") }
        }
        // The window is on the owner's screen, so there it can be offered.
        let window = FakeWindow(.approvedAlways)
        let result = await self.gate(window).attempt("mail_send", send, caller: agent, runner: runner)
        XCTAssertNil(result.code)
        XCTAssertEqual(try gate.always.rows().map(\.caller), ["agent:helper"])
    }

    func testAnUndoOfAnActionTheFileAlwaysAsksAboutAsks() async throws {
        try box.writePolicy(#"{"rules": {"calendar_edit": "approve"}}"#)
        let window = FakeWindow(.approved, .denied)
        let gate = gate(window)
        let runner = FakeRunner { _ in (#"{"v":4,"status":"ok","duration_ms":1,"data":{"id":"E1","title":"Old","attendees":[{"name":"Ann"}]}}"#, false) }
        try gate.always.set(.changeEventsWithGuests, on: true, for: claude)
        let edit = await gate.attempt("calendar_edit", .object(["id": .string("E1"), "title": .string("New")]), caller: claude, runner: runner)
        XCTAssertNil(edit.code)
        let id = try XCTUnwrap(box.logLines().last { $0.tool == "calendar_edit" }?.id)
        let undo = await gate.attempt("undo", .object(["id": .string(id)]), caller: claude, runner: runner)
        XCTAssertEqual(window.questions.count, 2, "\(undo)")
        XCTAssertEqual(undo.code, "approval_denied")
    }

    /// Also for a tool that asks only because the file says so.
    func testAnUndoOfAContactEditAsksWhereTheFileSaysSo() async throws {
        let window = FakeWindow(.denied)
        let gate = gate(window)
        let names = Looks()
        let runner = FakeRunner { argv in
            // The name before the edit, then the one it set.
            (#"{"v":4,"status":"ok","duration_ms":1,"data":{"id":"C1","identifier":"C1","givenName":"\#(argv.contains("show") && names.next() == 1 ? "Old" : "New")","familyName":"Fox"}}"#, false)
        }
        let edit = await gate.attempt("contacts_edit", .object(["identifier": .string("C1"), "first": .string("New")]), caller: claude, runner: runner)
        XCTAssertNil(edit.code)
        let line = try XCTUnwrap(box.logLines().last { $0.tool == "contacts_edit" })
        XCTAssertEqual(line.undo?.supported, true, "\(String(describing: line.undo))")
        try box.writePolicy(#"{"rules": {"contacts_edit": "approve"}}"#)
        let undo = await self.gate(window).attempt("undo", .object(["id": .string(line.id)]), caller: claude, runner: runner)
        XCTAssertEqual(undo.code, "approval_denied")
        XCTAssertEqual(window.questions.count, 1)
        XCTAssertNil(window.questions.first?.always)
    }

    /// An app that answers its form at once, or with an error, did not show it.
    func testAFormNobodySawGoesToTheWindow() async throws {
        let desk = gate(FakeWindow(.approved)).desk
        let request = ActionApprovalRequest(caller: claude, tool: "mail_send", action: "send an email", facts: [], body: nil)
        for (answer, after) in [(JSONValue.object(["action": .string("cancel")]), 0.2), (.object(["action": .string("decline")]), 0.2), (.object(["error": .object([:])]), 5)] {
            var state: String?
            do { _ = try await desk.ask(request, fingerprint: "f", context: ApprovalContext(key: "k", forms: true)) } catch let card as InputRequired { state = card.result["requestState"]?.stringValue }
            box.clock.advance(after)
            do {
                _ = try await desk.consume(state, answer, caller: "local", tool: "mail_send", key: "k")
                XCTFail("taken")
            } catch { XCTAssertTrue(error is FormNotShown, "\(error)") }
        }
        var state: String?
        do { _ = try await desk.ask(request, fingerprint: "f", context: ApprovalContext(key: "k", forms: true)) } catch let card as InputRequired { state = card.result["requestState"]?.stringValue }
        box.clock.advance(3)
        do {
            _ = try await desk.consume(state, .object(["action": .string("decline")]), caller: "local", tool: "mail_send", key: "k")
            XCTFail("taken")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "approval_denied", "a person who took their time") }
    }

    func testAWindowClosesWithItsClient() async {
        let (window, runner) = (FakeWindow(.approved, delay: .seconds(30)), FakeRunner())
        let (gate, send, claude) = (gate(window), send, claude)
        async let first = gate.attempt("mail_send", send, caller: claude, runner: runner)
        try? await Task.sleep(for: .milliseconds(200))
        await gate.desk.clientGone()
        let result = await first
        XCTAssertEqual(runner.actingCalls, [], "\(result)")
        let later = await gate.attempt("notes_delete", remove, caller: claude, runner: runner)
        XCTAssertNotNil(later.code)
        XCTAssertEqual(window.questions.count, 1, "and no other opens")
    }

    func testAnAppThatClosedItsPipeIsNotAskedInAWindow() async {
        let pipe = FormPipe()
        await pipe.close()
        do {
            _ = try await pipe.ask(.object([:]))
            XCTFail("answered")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "cancelled") }
    }

    func testTheSwitchesWindowIsNotForcedOnTheOwner() {
        let path = box.root + "/window"
        for _ in 1 ... 3 { SwitchWindow.closed(saved: false, path) }
        XCTAssertEqual(SwitchWindow.closings(path).count, SwitchWindow.patience.closings)
        XCTAssertEqual(SwitchWindow.closings(path, now: Date() + 601).count, 0)
        SwitchWindow.closed(saved: true, path)
        XCTAssertEqual(SwitchWindow.closings(path).count, 0)
    }

    // MARK: - What a switch covers

    func testAlwaysHoldsForThatActionAndAppUntilTurnedOff() async throws {
        let (window, runner) = (FakeWindow(.approvedAlways, .denied), FakeRunner())
        let gate = gate(window)
        let first = await gate.attempt("mail_send", send, caller: claude, runner: runner)
        XCTAssertNil(first.code)
        box.clock.advance(400 * 86400)
        // Another mail, long after, in a new server: no question.
        let other: JSONValue = .object(["messageId": .string("a||b||1"), "to": .array([.string("b@example.com")])])
        let quiet = await self.gate(window).attempt("mail_forward", other, caller: claude, runner: runner)
        XCTAssertNil(quiet.code)
        XCTAssertEqual(window.questions.count, 1)
        XCTAssertEqual(box.logLines().filter { $0.tool == "approvals_change" && $0.phase == "intent" }.map { $0.args?["switch"] }, [.string("send_mail")], "turning it on is in the log")
        XCTAssertEqual(box.logLines().last?.approval, "allowed_always")
        XCTAssertEqual(box.logLines().last?.rule, "approve", "and it is in the log")

        // Another action, another app, an app with no name and a remote agent are asked about.
        for (caller, tool, args) in [(claude, "notes_delete", remove), (terminal, "mail_send", send), (.local, "mail_send", send), (.agent("x"), "mail_send", send)] {
            let result = await self.gate(window).attempt(tool, args, caller: caller, runner: runner)
            XCTAssertEqual(result.code, "approval_denied", "\(caller.id) \(tool)")
        }
        XCTAssertEqual(runner.actingCalls.count, 2)
        try gate.always.set(.sendMail, on: false, for: claude)
        let asked = await self.gate(window).attempt("mail_send", send, caller: claude, runner: runner)
        XCTAssertEqual(asked.code, "approval_denied")
    }

    func testTheFormInTheAppOffersTheSame() async throws {
        let (gate, runner, tool) = try (gate(), FakeRunner(), safetyTool("mail_send"))
        var context = ApprovalContext(key: ApprovalContext.key(tool.name, send), forms: true)
        do {
            _ = try await gate.run(tool: tool, arguments: send, tools: MCPToolRegistry.tools, caller: claude, context: context, runArgv: runner.run)
            XCTFail("acted")
        } catch let card as InputRequired {
            let choices = card.result["inputRequests"]?["approval"]?["params"]?["requestedSchema"]?["properties"]?["decision"]?["oneOf"]?.arrayValue
            XCTAssertEqual(choices?.compactMap { $0["title"]?.stringValue }, ["Deny", "Allow once", "Always allow Claude to send mail to anyone, files included"])
            box.clock.advance(2)
            context.answer = try await gate.desk.consume(card.result["requestState"]?.stringValue,
                                                         .object(["action": .string("accept"), "content": .object(["decision": .string("allow_always")])]),
                                                         caller: "local", tool: tool.name, key: context.key)
        }
        _ = try await gate.run(tool: tool, arguments: send, tools: MCPToolRegistry.tools, caller: claude, context: context, runArgv: runner.run)
        // Holds with no form at all.
        let quiet = await gate.attempt("mail_send", send, caller: claude, runner: runner)
        XCTAssertNil(quiet.code)
        XCTAssertEqual(runner.actingCalls.count, 2)
    }

    /// The owner's file can still demand the question.
    func testThePolicyFileWinsOverASwitch() async throws {
        let (window, runner) = (FakeWindow(.denied), FakeRunner())
        let gate = gate(window)
        try gate.always.set(.sendMail, on: true, for: claude)
        for rules in [#"{"rules": {"mail_send": "approve"}}"#, #"{"rules": {"mail_*": "approve"}}"#] {
            try box.writePolicy(rules)
            let result = await self.gate(window).attempt("mail_send", send, caller: claude, runner: runner)
            XCTAssertEqual(result.code, "approval_denied")
            XCTAssertNil(try XCTUnwrap(window.questions.last).always, "it would not end the question")
        }
        try box.writePolicy(#"{"rules": {"mail_send": "deny"}}"#)
        let denied = await gate.attempt("mail_send", send, caller: claude, runner: runner)
        XCTAssertEqual(denied.code, "policy_denied")
        try box.writePolicy(#"{"rules": {"contacts_create": "approve"}}"#)
        let contact = await gate.attempt("contacts_create", .object(["first": .string("Ann")]), caller: claude, runner: runner)
        XCTAssertEqual(contact.code, "approval_denied", "the file brings back a question 3.2 dropped")
        XCTAssertEqual(runner.actingCalls, [])
    }

    func testEveryProtectedActionHasASwitchButShowingAHiddenChat() {
        for (tool, args) in ApprovalTests.protectedCalls {
            let kind = AlwaysAllow.Action.covering(tool: tool, target: nil)
            XCTAssertEqual(kind == nil, tool == "messages_exclude_remove", tool)
            _ = args
        }
        let guests = JSONValue.object(["attendees": .array([.object([:])])])
        XCTAssertEqual(AlwaysAllow.Action.covering(tool: "calendar_delete", target: guests), .changeEventsWithGuests)
        XCTAssertEqual(AlwaysAllow.Action.covering(tool: "calendar_edit", target: guests), .changeEventsWithGuests)
        XCTAssertEqual(AlwaysAllow.Action.covering(tool: "calendar_delete", target: .object([:])), .deleteEvents)
    }

    /// An agent's switch goes with its token.
    func testANewTokenStartsWithEverythingOff() throws {
        let store = AlwaysAllow(path: box.root + "/always.json")
        var agent = CallerIdentity.agent("helper")
        agent.generation = "first"
        try store.set(.deleteNotes, on: true, for: agent)
        XCTAssertTrue(store.isOn(.deleteNotes, for: agent))
        agent.generation = "second"
        XCTAssertFalse(store.isOn(.deleteNotes, for: agent))
        agent.generation = nil
        XCTAssertFalse(store.isOn(.deleteNotes, for: agent))
        try store.set(.deleteNotes, on: true, for: agent)
        XCTAssertFalse(store.isOn(.deleteNotes, for: agent), "no token, no switch")
    }

    func testRevokingAnAgentDropsItsSwitches() throws {
        let tokens = AgentTokenStore(path: box.root + "/agents.json")
        _ = try tokens.add(name: "helper", apps: nil, writeTools: [])
        _ = try tokens.add(name: "other", apps: nil, writeTools: [])
        let store = AlwaysAllow(beside: box.root + "/agents.json.approvals")
        for name in ["helper", "other"] {
            var agent = CallerIdentity.agent(name)
            agent.generation = try tokens.generation(name)
            try store.set(.deleteNotes, on: true, for: agent)
        }
        _ = try tokens.rotate(name: "helper")
        XCTAssertEqual(try store.rows().map(\.caller), ["agent:other"])
        try tokens.revoke(name: nil)
        XCTAssertEqual(try store.rows(), [])
    }

    func testASwitchTurnedOffMeanwhileStopsTheCall() async throws {
        let store = AlwaysAllow(path: box.root + "/always-allow.json")
        try store.set(.deleteNotes, on: true, for: claude)
        let claude = claude
        let looks = Looks()
        let runner = FakeRunner { argv in
            // On at the first look at the note, off at the one just before the delete.
            if argv.contains("show"), looks.next() == 2 { try store.set(.deleteNotes, on: false, for: claude) }
            return (#"{"v":4,"status":"ok","duration_ms":1,"data":{"id":"N1"}}"#, false)
        }
        let result = await gate().attempt("notes_delete", remove, caller: claude, runner: runner)
        XCTAssertEqual(result.code, "access_revoked")
        XCTAssertEqual(runner.actingCalls, [])
    }

    private final class Looks: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    func testABrokenFileMeansPippinAsks() async throws {
        let store = AlwaysAllow(path: box.root + "/always-allow.json")
        try store.set(.sendMail, on: true, for: claude)
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        for text in ["[", #"[{"action":"everything","caller":"local","name":"x","created_at":"2027-01-01T00:00:00Z"}]"#] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: store.path))
            let (window, runner) = (FakeWindow(.denied), FakeRunner())
            let result = await gate(window).attempt("mail_send", send, caller: claude, runner: runner)
            XCTAssertEqual(result.code, "approval_denied")
            XCTAssertThrowsError(try store.set(.sendMail, on: true, for: claude)) { XCTAssertEqual(agentErrorCode(for: $0), "switches_unavailable") }
        }
        try store.clear()
        XCTAssertEqual(try store.rows(), [])
    }

    // MARK: - Batches

    func testOneAlwaysAnswersTheRestOfItsKind() async throws {
        let window = FakeWindow(.approved, .approvedAlways, .denied)
        let runner = FakeRunner()
        let gate = gate(window)
        func batch(_ tools: [String]) -> JSONValue {
            .object(["calls": .array(tools.enumerated().map { index, tool in
                .object(["tool": .string(tool), "arguments": .object([tool.hasPrefix("contacts") ? "identifier" : "id": .string("I\(index)"), "confirm": .bool(true)])])
            })])
        }
        func run(_ args: JSONValue) async throws -> String {
            try await gate.runBatch(arguments: args, tools: MCPToolRegistry.tools, visible: MCPToolRegistry.tools, caller: claude,
                                    context: ApprovalContext(key: ApprovalContext.key("batch", args)), stillAuthorized: { true }, runArgv: runner.run)
        }
        _ = try await run(batch(["notes_delete", "notes_delete", "notes_delete"]))
        // The list, then the first note with Always allow; the other two need no question.
        XCTAssertEqual(window.questions.map { $0.always == nil }, [true, false])
        XCTAssertTrue(window.questions[0].text.contains("3. delete a note"))
        XCTAssertEqual(runner.actingCalls.count, 3)
        // Later batches of that kind run at once, and another kind still asks.
        _ = try await run(batch(["notes_delete", "notes_delete"]))
        XCTAssertEqual(window.questions.count, 2)
        do {
            _ = try await run(batch(["notes_delete", "contacts_delete"]))
            XCTFail("acted")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "approval_denied") }
        XCTAssertEqual(runner.actingCalls.count, 5)
    }

    // MARK: - Texts

    private func texts(_ name: String = "Sam Rivera (+15550100001)", recipient: String = "any;-;+15550100001", new: Bool = false) -> FakeRunner {
        FakeRunner { _ in (#"{"v":4,"status":"ok","duration_ms":1,"data":{"recipient":"\#(recipient)","recipient_name":"\#(name)","new_conversation":\#(new),"delivered":false,"mode":"preview","body_hash":"x"}}"#, false) }
    }

    func testATextGoesToTheOneTheOwnerSaw() async throws {
        let (window, runner) = (FakeWindow(.approved), texts())
        let result = await gate(window).attempt("messages_send", .object(["to": .string("Sam Rivera"), "body": .string("On my way")]), caller: claude, runner: runner)
        XCTAssertNil(result.code)
        let question = try XCTUnwrap(window.questions.first)
        XCTAssertEqual(question.title, "Claude wants to send a text message")
        XCTAssertTrue(question.text.hasPrefix("To: Sam Rivera (+15550100001)\n"), question.text)
        XCTAssertFalse(question.text.contains("First message"))
        XCTAssertEqual(runner.actingCalls, [["messages", "send", "--format", "agent", "--to=any;-;+15550100001", "--body=On my way", "--confirm"]])
    }

    func testATextToAHiddenChatAlwaysAsksAndOnlyTheOwnerIsToldWhy() async throws {
        let (window, runner) = (FakeWindow(.denied), texts(recipient: "+15550100001", new: true))
        let gate = gate(window, hidden: true)
        try gate.always.set(.sendTexts, on: true, for: claude)
        let result = await gate.attempt("messages_send", .object(["to": .string("+15550100001"), "body": .string("hi")]), caller: claude, runner: runner)
        XCTAssertEqual(result.code, "approval_denied")
        XCTAssertFalse("\(result)".contains("hid your"))
        let question = try XCTUnwrap(window.questions.first)
        XCTAssertTrue(question.text.contains("Warning: You hid your conversation"), question.text)
        XCTAssertNil(question.always)
        XCTAssertEqual(runner.actingCalls, [])
        // The same switch covers everyone else.
        let other = await self.gate(window).attempt("messages_send", .object(["to": .string("+15550100001"), "body": .string("hi")]), caller: claude, runner: runner)
        XCTAssertNil(other.code)
        XCTAssertEqual(window.questions.count, 1)
    }

    /// An entry on the exclude list that nobody can match could mean any conversation.
    func testATextToAChatThatMayBeHiddenAsksWhateverSwitchIsOn() async throws {
        let (window, runner) = (FakeWindow(.denied), texts())
        let gate = gate(window, hidden: true)
        try gate.always.set(.sendTexts, on: true, for: claude)
        let result = await gate.attempt("messages_send", .object(["to": .string("Sam Rivera"), "body": .string("hi")]), caller: claude, runner: runner)
        XCTAssertEqual(result.code, "approval_denied")
        XCTAssertTrue(try XCTUnwrap(window.questions.first).text.contains("could mean this one"))
        XCTAssertEqual(runner.actingCalls, [])
    }

    /// Agents may write in Contacts, so a name there is not proof.
    func testTheOwnerIsToldWhenAnAgentWroteTheContact() async throws {
        let (window, runner) = (FakeWindow(.denied), texts("Mom (+15550100001)"))
        let gate = gate(window)
        let text: JSONValue = .object(["to": .string("+15550100001"), "body": .string("hi")])
        _ = await gate.attempt("messages_send", text, caller: claude, runner: runner)
        XCTAssertFalse(try XCTUnwrap(window.questions.last).text.contains("Warning"))
        let added = await gate.attempt("contacts_create", .object(["first": .string("Mom"), "phone": .array([.string("(555) 010-0001")])]), caller: terminal, runner: runner)
        XCTAssertNil(added.code)
        box.clock.advance(120)
        _ = await self.gate(window).attempt("messages_send", text, caller: claude, runner: runner)
        XCTAssertTrue(try XCTUnwrap(window.questions.last).text.contains("Warning: An agent wrote this number"), window.questions.last?.text ?? "")
    }

    /// The first text makes the conversation the second one finds.
    func testTwoTextsToSomeoneNewInOneBatch() async throws {
        let window = FakeWindow(.approved)
        let sent = FakeRunner { argv in
            (#"{"v":4,"status":"ok","duration_ms":1,"data":{"recipient":"5550100001","recipient_name":"5550100001","new_conversation":true,"delivered":false,"mode":"preview","body_hash":"\#(argv.contains { $0.contains("one") } ? 1 : 2)"}}"#, false)
        }
        let after = FakeRunner { argv in
            let there = sent.actingCalls.isEmpty == false
            return (#"{"v":4,"status":"ok","duration_ms":1,"data":{"recipient":"\#(there ? "any;-;+15550100001" : "5550100001")","recipient_name":"\#(there ? "+15550100001" : "5550100001")","new_conversation":\#(!there),"delivered":false,"mode":"preview","body_hash":"\#(argv.contains { $0.contains("one") } ? 1 : 2)"}}"#, false)
        }
        let args: JSONValue = .object(["calls": .array(["one", "two"].map { .object(["tool": .string("messages_send"), "arguments": .object(["to": .string("(555) 010-0001"), "body": .string($0)])]) })])
        let claude = claude
        let text = try await gate(window).runBatch(arguments: args, tools: MCPToolRegistry.tools, visible: MCPToolRegistry.tools, caller: claude,
                                                   context: ApprovalContext(key: ApprovalContext.key("batch", args)), stillAuthorized: { true }, runArgv: { argv in
                                                       argv.contains("--confirm") ? try await sent.run(argv) : try await after.run(argv)
                                                   })
        XCTAssertEqual(sent.actingCalls.count, 2, text)
        XCTAssertFalse(text.contains("approval_target_changed"), text)
    }

    // MARK: - The window with the switches

    func testTheSwitchSheetSavesOnlyWhatWasChanged() throws {
        let store = AlwaysAllow(path: box.root + "/always.json")
        try store.set(.sendMail, on: true, for: claude)
        try store.set(.deleteNotes, on: true, for: terminal)
        let sheet = try SwitchSheet(path: store.path, rows: store.rows(), who: claude)
        XCTAssertEqual(sheet.groups.map(\.title), ["Without asking, Claude may:", "Without asking, Terminal may:"])
        XCTAssertEqual(sheet.groups[0].items.count, AlwaysAllow.Action.allCases.count)
        XCTAssertEqual(sheet.groups.flatMap(\.items).filter(\.on).map(\.label), ["Send mail to anyone, files included", "Delete notes"])
        // Meanwhile a question somewhere else turned another one on.
        try store.set(.deleteContacts, on: true, for: terminal)
        var ticks = sheet.groups.flatMap(\.items).map(\.on)
        ticks[0] = false
        ticks[AlwaysAllow.Action.allCases.firstIndex(of: .sendTexts)!] = true
        ticks[ticks.count - 1] = false
        try sheet.save(ticks)
        XCTAssertFalse(store.isOn(.sendMail, for: claude))
        XCTAssertTrue(store.isOn(.sendTexts, for: claude))
        XCTAssertFalse(store.isOn(.deleteNotes, for: terminal))
        XCTAssertTrue(store.isOn(.deleteContacts, for: terminal))
        XCTAssertEqual(try SwitchSheet(path: store.path, rows: store.rows(), who: nil).groups.map(\.items.count), [1, 1], "Terminal sees what is on")
        XCTAssertEqual(SwitchSheet(path: store.path, rows: [], who: nil).groups, [], "and with nothing on, the window says how to turn something on")
        let decoded = try JSONDecoder().decode(SwitchSheet.self, from: JSONEncoder().encode(sheet))
        XCTAssertEqual(decoded.groups.map(\.title), sheet.groups.map(\.title))
    }

    // MARK: - Which app

    func testTheOutermostAppAboveTheServerIsTheOneNamed() {
        let tree: [pid_t: (parent: pid_t, path: String)] = [
            50: (40, "/opt/homebrew/bin/pippin"), 40: (30, "/usr/local/bin/node"),
            30: (20, "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"),
            20: (1, "/Applications/Claude.app/Contents/MacOS/Claude"),
            80: (81, "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"),
            81: (82, "/bin/zsh"), 82: (1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            90: (1, "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"), 60: (1, "/usr/bin/agentd"), 70: (70, "/bin/sh"),
        ]
        func find(_ pid: pid_t) -> LocalApp? {
            LocalApp.find(above: pid, parent: { tree[$0]?.parent }, path: { tree[$0]?.path }, bundle: { LocalApp(id: "id:" + $0, name: "x") })
        }
        XCTAssertEqual(find(50)?.id, "id:/Applications/Claude.app")
        XCTAssertEqual(find(80)?.id, "id:/System/Applications/Utilities/Terminal.app", "not the app a script's language came with")
        XCTAssertNil(find(90), "a script nobody's app started")
        XCTAssertNil(find(60), "a background service is nobody Pippin can name")
        XCTAssertNil(find(70))
        XCTAssertNil(find(99))
        let app = LocalApp(id: "com.example.code", name: "Visual Studio Code")
        XCTAssertEqual(LocalApp(environmentValue: app.environmentValue), app)
        for bad in [nil, "", "noname"] { XCTAssertNil(LocalApp(environmentValue: bad)) }
        XCTAssertEqual(claude.childEnvironment[LocalApp.environmentKey], "com.example.claude Claude")
        XCTAssertEqual(CallerIdentity.local.childEnvironment[LocalApp.environmentKey], "", "never what this process was started with")
        XCTAssertEqual(CallerIdentity.current(claude.childEnvironment), claude)
        XCTAssertNil(CallerIdentity.current([:]))
    }
}
