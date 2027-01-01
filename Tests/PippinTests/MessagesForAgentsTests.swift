import GRDB
@testable import PippinLib
import XCTest

/// What an agent gets from the Messages commands, run for real against a
/// fixture chat.db and a temp config: every conversation without naming one,
/// never a hidden one, never a sign-in code.
final class MessagesForAgentsTests: XCTestCase {
    private var sandbox: MessagesCommandSandbox!
    private static let dm = "iMessage;-;+15551234567"
    private static let group = "iMessage;-;groupA"
    private static let bank = "SMS;-;72345"

    override func setUpWithError() throws {
        sandbox = try MessagesCommandSandbox()
        try DatabaseQueue(path: sandbox.dbPath).write { db in
            try db.execute(
                sql: """
                INSERT INTO chat (guid, chat_identifier, service_name) VALUES ('SMS;-;72345', '72345', 'SMS');
                INSERT INTO handle (id, service) VALUES ('72345', 'SMS');
                INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (3, 3);
                INSERT INTO message (guid, text, date, handle_id, service)
                    VALUES ('msg-code', 'Your Acme verification code is 482913', ?, 3, 'SMS');
                INSERT INTO chat_message_join (chat_id, message_id) VALUES (3, last_insert_rowid());
                """,
                arguments: [MessagesDatabase.appleNanos(from: Date(timeIntervalSince1970: 1_750_000_000))]
            )
        }
        act(as: .local)
    }

    override func tearDown() {
        unsetenv(CallerIdentity.environmentKey)
        unsetenv(AgentScope.environmentKey)
        sandbox.tearDown()
    }

    /// Nil is the owner in Terminal.
    private func act(as caller: CallerIdentity?) {
        unsetenv(CallerIdentity.environmentKey)
        unsetenv(AgentScope.environmentKey)
        for (key, value) in caller?.childEnvironment ?? [:] { setenv(key, value, 1) }
    }

    private func list() async throws -> (rows: [MessageConversation], warnings: [String]) {
        var command = try MessagesCommand.List.parse(["--since-hours", "1000000", "--no-contacts"])
        let result = try await command.execute()
        return try (XCTUnwrap(result.payload as? [MessageConversation]), result.warnings ?? [])
    }

    private func ids() async throws -> Set<String> {
        try await Set(list().rows.map(\.id))
    }

    private func search(_ query: String) async throws -> MessagesSearchResult {
        var command = try MessagesCommand.Search.parse([query, "--since-hours", "1000000", "--no-contacts"])
        let result = try await command.execute()
        return try XCTUnwrap(result.payload as? MessagesSearchResult)
    }

    private func show(_ id: String) async throws -> MessagesShowResult {
        var command = try MessagesCommand.Show.parse([id, "--no-contacts"])
        let result = try await command.execute()
        return try XCTUnwrap(result.payload as? MessagesShowResult)
    }

    private func assertRefused(_ id: String, _ code: String, line: UInt = #line) async {
        do {
            _ = try await show(id)
            XCTFail("\(id) was shown", line: line)
        } catch { XCTAssertEqual(agentErrorCode(for: error), code, line: line) }
    }

    // MARK: Which conversations

    func testAnAppOnThisMacReadsEveryConversationWithNoSetup() async throws {
        let answer = try await list()
        XCTAssertEqual(Set(answer.rows.map(\.id)), [Self.dm, Self.group, Self.bank])
        XCTAssertEqual(answer.warnings, [])
        let shown = try await show(Self.group)
        XCTAssertEqual(shown.messages.map(\.id), ["msg-3"])
        let found = try await search("lunch")
        XCTAssertEqual(found.matches.map(\.id), ["msg-3"])
    }

    func testAConversationTheUserHidStaysHidden() async throws {
        // As 3.0 and 3.1 wrote it, with and without the list of named ones.
        for named in ["", #","visibleToAgents":["*"]"#, #","visibleToAgents":["\#(Self.group)","\#(Self.dm)"]"#] {
            try sandbox.writeConfig(#"{"messages":{"excludedThreads":["\#(Self.group)"]\#(named)}}"#)
            let seen = try await ids()
            XCTAssertFalse(seen.contains(Self.group), named)
            XCTAssertTrue(seen.contains(Self.dm), named)
            await assertRefused(Self.group, "conversation_excluded")
            await assertRefused("chat123", "conversation_excluded")
        }
    }

    func testAnAgentIsNotToldWhatAHiddenConversationSays() async throws {
        try sandbox.writeConfig(#"{"messages":{"excludedThreads":["\#(Self.group)"]}}"#)
        let agent = try await search("lunch")
        XCTAssertTrue(agent.matches.isEmpty)
        XCTAssertEqual(agent.excludedCount, 0)
        // Nor that it got a message just now, by a count that moves.
        let listed = try await list()
        XCTAssertEqual(listed.warnings, [])
        act(as: nil)
        let owner = try await search("lunch")
        XCTAssertEqual(owner.excludedCount, 1)
    }

    /// An agent passes the command on, so the one chat comes before every chat, which says what it does.
    func testTheWayToAllowAChatStartsWithThatOneChat() throws {
        for (caller, one, all) in [
            ("local", "pippin messages visible add \"", "`pippin messages visible all`"),
            ("agent:a", "pippin remote agent limit <agent> --chat \"", "`--chat all`"),
            ("client:c", "pippin messages visible add \"", "`pippin messages visible all --remote`"),
        ] {
            let text = MessagesVisibility.howToAllow(to: caller)
            let first = try XCTUnwrap(text.range(of: one), caller), last = try XCTUnwrap(text.range(of: all + " opens every conversation"), caller)
            XCTAssertLessThan(first.lowerBound, last.lowerBound, caller)
        }
        act(as: .local)
        let refusal = AgentScopeError.chat(anyVisible: true)
        XCTAssertTrue(refusal.localizedDescription.contains("pippin messages visible add"))
        XCTAssertEqual(AgentScopeError.chat(anyVisible: false).nextStep, .human(MessagesVisibility.howToAllow()))
    }

    func testNamedConversationsFromAnOlderVersionStayTheLimit() async throws {
        try sandbox.writeConfig(#"{"messages":{"visibleToAgents":["+15551234567"]}}"#)
        let named = try await list()
        XCTAssertEqual(named.rows.map(\.id), [Self.dm])
        XCTAssertTrue(named.warnings.contains { $0.contains("pippin messages visible add") })
        await assertRefused(Self.group, "conversation_not_visible")
        // The last one was taken off: none, not every one.
        try sandbox.writeConfig(#"{"messages":{"visibleToAgents":[]}}"#)
        let none = try await ids()
        XCTAssertEqual(none, [])
        act(as: nil)
        let owner = try await ids()
        XCTAssertEqual(owner.count, 3)
    }

    func testADamagedConfigShowsNoConversation() async throws {
        try sandbox.writeConfig(#"{"messages":{"excludedThreads":["\#(Self.group)"]"#)
        await assertRefused(Self.dm, "invalid_config")
    }

    func testARemoteCallerReadsNothingUntilTheOwnerTurnsMessagesOn() async throws {
        for caller in [CallerIdentity.agent("agent-a"), .agent("agent-a", scope: AgentScope(apps: ["messages"])), .oauth(grantId: "g", clientName: "c")] {
            act(as: caller)
            let seen = try await ids()
            XCTAssertEqual(seen, [], caller.id)
        }
        act(as: .agent("agent-a", scope: AgentScope(chats: [MessagesVisibility.everyChat])))
        let agent = try await ids()
        XCTAssertEqual(agent.count, 3)
        try sandbox.writeConfig(#"{"messages":{"excludedThreads":["\#(Self.group)"],"visibleToAgents":["*"]}}"#)
        let kept = try await ids()
        XCTAssertEqual(kept, [Self.dm, Self.bank], "the exclude list holds for remote agents too")
        act(as: .oauth(grantId: "g", clientName: "c"))
        let signedIn = try await ids()
        XCTAssertEqual(signedIn, [Self.dm, Self.bank])
    }

    // MARK: Sign-in codes

    func testAnAgentGetsNoSignInCodeFromAnyRead() async throws {
        let text = "Your Acme verification code is [code hidden]"
        let listed = try await list().rows.first { $0.id == Self.bank }
        XCTAssertEqual(listed?.lastMessagePreview, text)
        let shown = try await show(Self.bank)
        XCTAssertEqual(shown.messages.map(\.text), [text])
        XCTAssertEqual(shown.conversation.lastMessagePreview, text)
        let found = try await search("verification")
        XCTAssertEqual(found.matches.map(\.text), [text])
        // Nor by guessing it, a digit at a time.
        for guess in ["482913", "4829", "4"] {
            let guessed = try await search(guess)
            XCTAssertTrue(guessed.matches.isEmpty, guess)
        }
    }

    func testTheOwnerSeesCodesAndCanShowThemToAgents() async throws {
        act(as: nil)
        let owner = try await search("482913")
        XCTAssertEqual(owner.matches.map(\.id), ["msg-code"])
        act(as: .local)
        try sandbox.writeConfig(#"{"messages":{"showCodesToAgents":true}}"#)
        let agent = try await show(Self.bank)
        XCTAssertEqual(agent.messages.first?.text, "Your Acme verification code is 482913")
    }

    // MARK: The owner's commands

    private func visible(_ command: any AgentCommand) async throws -> MessagesVisibleResult {
        var command = command
        let result = try await command.execute()
        return try XCTUnwrap(result.payload as? MessagesVisibleResult)
    }

    func testTheOwnerNamesSomeAndGoesBackToAll() async throws {
        act(as: nil)
        func run(_ command: any AgentCommand, _ read: String, _ threads: [String], line: UInt = #line) async throws {
            let answer = try await visible(command)
            XCTAssertEqual(answer.agentsRead, read, line: line)
            XCTAssertEqual(answer.threads, threads, line: line)
        }
        try await run(MessagesCommand.VisibleList.parse([]), "all", [])
        do {
            _ = try await visible(MessagesCommand.VisibleRemove.parse([Self.dm]))
            XCTFail("nothing to take off")
        } catch { XCTAssertTrue("\(error)".contains("messages exclude add"), "\(error)") }
        try await run(MessagesCommand.VisibleAdd.parse([Self.dm]), "named", [Self.dm])
        try await run(MessagesCommand.VisibleAdd.parse([Self.dm]), "named", [Self.dm])
        try await run(MessagesCommand.VisibleRemove.parse([Self.dm]), "none", [])
        try await run(MessagesCommand.VisibleAll.parse([]), "all", [])
        try await run(MessagesCommand.VisibleAdd.parse([Self.group]), "named", [Self.group])
        try await run(MessagesCommand.VisibleAdd.parse(["all"]), "all", [])
        act(as: .local)
        let seen = try await ids()
        XCTAssertEqual(seen.count, 3)
        // Clients signed in from elsewhere have nothing by that, only by the word for them.
        let elsewhere = CallerIdentity.oauth(grantId: "g", clientName: "c")
        act(as: elsewhere)
        let closed = try await list()
        XCTAssertEqual(closed.rows.count, 0)
        XCTAssertTrue(closed.warnings.contains { $0.contains("visible all --remote") }, "\(closed.warnings)")
        act(as: nil)
        var open = try MessagesCommand.VisibleAll.parse(["--remote"])
        let said = try await open.execute()
        XCTAssertTrue(said.warnings?.first?.contains("from elsewhere") == true)
        act(as: elsewhere)
        let opened = try await ids()
        XCTAssertEqual(opened.count, 3)
        act(as: nil)
        try await run(MessagesCommand.VisibleAll.parse([]), "all", [])
        act(as: elsewhere)
        let again = try await ids()
        XCTAssertEqual(again, [])
    }

    func testAnAgentCannotTurnMessagesOnForItself() async throws {
        XCTAssertThrowsError(try MCPCommandPolicy.check(["messages", "visible", "all"]))
        for command: any AgentCommand in try [MessagesCommand.VisibleAll.parse([]), MessagesCommand.VisibleAdd.parse(["all"])] {
            do {
                _ = try await visible(command)
                XCTFail("an agent changed what it may read")
            } catch { XCTAssertEqual(agentErrorCode(for: error), "conversation_not_visible") }
        }
    }

    func testDoctorSaysWhatAgentsRead() {
        func reach(_ json: String) -> String {
            messagesReach { try JSONDecoder().decode(PippinConfig.self, from: Data(json.utf8)) }
        }
        XCTAssertEqual(messagesReach { nil }, "agents on this Mac read every conversation")
        XCTAssertEqual(reach(#"{"messages":{"excludedThreads":["a"]}}"#), "agents on this Mac read every conversation except 1 you hid")
        XCTAssertEqual(reach(#"{"messages":{"excludedThreads":["a","b"],"visibleToAgents":["c"]}}"#), "agents on this Mac read only the 1 you named except 2 you hid")
        XCTAssertEqual(reach(#"{"messages":{"visibleToAgents":[]}}"#), "agents on this Mac read no conversation")
        XCTAssertEqual(reach("{"), "agents read no conversation until the config file is fixed")
    }
}
