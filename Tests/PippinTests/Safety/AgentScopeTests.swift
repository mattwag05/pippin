@testable import PippinLib
import XCTest

/// Limits by mail account, mailbox, calendar, list, chat and read tool.
final class AgentScopeTests: XCTestCase {
    private let limited = AgentScope(mail: ["Personal", "Work/INBOX"], calendars: ["Home"], lists: ["Groceries"], chats: nil, readTools: nil)

    override func tearDown() {
        unsetenv(AgentScope.environmentKey)
        unsetenv(CallerIdentity.environmentKey)
    }

    private func apply(_ scope: AgentScope) {
        setenv(AgentScope.environmentKey, scope.environmentValue, 1)
        setenv(CallerIdentity.environmentKey, "agent:agent-a", 1)
    }

    // MARK: Reading the limits

    func testLimitsSurviveTheTripToAChild() {
        let environment = CallerIdentity.agent("agent-a", scope: limited).childEnvironment
        XCTAssertEqual(AgentScope.current(environment), limited)
    }

    func testTheOwnerAndLocalClientsHaveNoLimits() {
        XCTAssertNil(AgentScope.current([:]))
        XCTAssertNil(AgentScope.current(CallerIdentity.local.childEnvironment))
    }

    func testAnAgentWithMissingOrDamagedLimitsReachesNothing() {
        XCTAssertEqual(AgentScope.current([CallerIdentity.environmentKey: "agent:agent-a"]), .nothing)
        XCTAssertEqual(AgentScope.current([AgentScope.environmentKey: "{not json"]), .nothing)
        XCTAssertFalse(AgentScope.nothing.allowsAccount("Personal"))
        XCTAssertFalse(AgentScope.nothing.allows(calendarTitle: "Home", id: "1", isReminders: false))
    }

    // MARK: Mail

    func testMailboxesAreHeldPerAccount() {
        XCTAssertTrue(limited.allowsMail(account: "Personal", mailbox: "Archive"))
        XCTAssertTrue(limited.allowsMail(account: "Work", mailbox: "Inbox"))
        XCTAssertFalse(limited.allowsMail(account: "Work", mailbox: "Sent Items"))
        XCTAssertFalse(limited.allowsMail(account: "Work Gmail", mailbox: "INBOX"))
        // Account names are exact, so a near match is another account.
        XCTAssertFalse(limited.allowsMail(account: "personal", mailbox: "INBOX"))
        // One mailbox under any name its provider gives it.
        XCTAssertTrue(AgentScope(mail: ["Work/Sent"]).allowsMail(account: "Work", mailbox: "Sent Items"))
    }

    func testAnAccountIsFilledInOrRefused() throws {
        XCTAssertEqual(try MailBridge.scopedAccount(nil, scope: AgentScope(mail: ["Personal"])), "Personal")
        XCTAssertNil(try MailBridge.scopedAccount(nil, scope: limited))
        XCTAssertEqual(try MailBridge.scopedAccount(nil, scope: nil), nil)
        XCTAssertThrowsError(try MailBridge.scopedAccount("Work Gmail", scope: limited)) {
            XCTAssertEqual(agentErrorCode(for: $0), "outside_agent_limits")
        }
        XCTAssertThrowsError(try MailBridge.scopedAccount("Work", mailboxes: ["Sent"], scope: limited))
        XCTAssertThrowsError(try MailBridge.scopedAccount(nil, scope: .nothing))
    }

    func testReadsThatCannotKeepToTheLimitsNeedOneAccountAndMailbox() {
        XCTAssertNoThrow(try MailBridge.requireScoped(account: nil, mailboxes: [], scope: nil))
        XCTAssertNoThrow(try MailBridge.requireScoped(account: "Personal", mailboxes: [], scope: limited))
        XCTAssertNoThrow(try MailBridge.requireScoped(account: "Work", mailboxes: ["INBOX"], scope: limited))
        for (account, mailboxes) in [(nil, ["INBOX"]), ("Work", []), ("Work", ["INBOX", "Sent"]), ("Other", ["INBOX"])] as [(String?, [String])] {
            XCTAssertThrowsError(try MailBridge.requireScoped(account: account, mailboxes: mailboxes, scope: limited))
        }
    }

    func testALimitedAgentNeverSendsFromMailsDefaultAccount() throws {
        XCTAssertNil(try MailBridge.scopedSender(nil, scope: nil))
        XCTAssertEqual(try MailBridge.scopedSender(nil, scope: AgentScope(mail: ["Personal"])), "Personal")
        XCTAssertEqual(try MailBridge.scopedSender(nil, original: "Work", scope: limited), "Work")
        XCTAssertThrowsError(try MailBridge.scopedSender(nil, scope: limited)) {
            XCTAssertEqual(agentErrorCode(for: $0), "account_required")
        }
        XCTAssertThrowsError(try MailBridge.scopedSender("Work Gmail", scope: limited))
    }

    func testAMessageIdOutsideTheLimitsIsRefusedBeforeMailIsAsked() throws {
        apply(limited)
        XCTAssertEqual(try MailBridge.parseCompoundId("Work||INBOX||12").messageId, "12")
        for id in ["Work Gmail||INBOX||12", "Work||Sent Items||12"] {
            XCTAssertThrowsError(try MailBridge.parseCompoundId(id)) { XCTAssertEqual(agentErrorCode(for: $0), "outside_agent_limits") }
            XCTAssertThrowsError(try MailBridge.readMessage(compoundId: id))
            XCTAssertThrowsError(try MailBridge.markMessage(compoundId: id, read: true))
            XCTAssertThrowsError(try MailBridge.moveMessage(compoundId: id, toMailbox: "INBOX"))
            XCTAssertThrowsError(try MailBridge.replyToMessage(compoundId: id, body: "x", dryRun: true))
            XCTAssertThrowsError(try MailBridge.forwardMessage(compoundId: id, to: ["a@example.com"], dryRun: true))
            XCTAssertThrowsError(try MailBridge.listAttachments(compoundId: id))
            XCTAssertThrowsError(try MailBridge.readRawSource(compoundId: id))
        }
        XCTAssertThrowsError(try MailBridge.moveMessage(compoundId: "Work||INBOX||12", toMailbox: "Sent"))
    }

    /// The scripts look for a message in every mailbox when the named one does
    /// not have it, which would let an allowed mailbox name open another one.
    func testTheFallbackSearchStaysInTheAllowedMailboxes() {
        XCTAssertTrue(MailBridge.jsFindMessageById(account: "Work").contains("var onlyMailboxes = null;"))
        apply(limited)
        XCTAssertTrue(MailBridge.jsFindMessageById(account: "Work").contains(#"var onlyMailboxes = ["inbox"];"#))
        XCTAssertTrue(MailBridge.jsFindMessageById(account: "Personal").contains("var onlyMailboxes = null;"))
    }

    // MARK: Calendars and lists

    func testCalendarsAndListsAreNamedByTitleOrId() {
        XCTAssertTrue(limited.allows(calendarTitle: "home", id: "x", isReminders: false))
        XCTAssertFalse(limited.allows(calendarTitle: "Work", id: "x", isReminders: false))
        XCTAssertFalse(limited.allows(calendarTitle: "Home", id: "x", isReminders: true))
        XCTAssertTrue(AgentScope(calendars: ["id-1"]).allows(calendarTitle: "Anything", id: "id-1", isReminders: false))
        XCTAssertTrue(AgentScope().allows(calendarTitle: "Anything", id: "x", isReminders: true))
    }

    func testOnlyALimitedAgentGetsTheScopedStore() {
        XCTAssertFalse(ScopedEventStore.make(nil) is ScopedEventStore)
        XCTAssertFalse(ScopedEventStore.make(AgentScope(mail: ["Personal"])) is ScopedEventStore)
        XCTAssertTrue(ScopedEventStore.make(limited) is ScopedEventStore)
        XCTAssertTrue(ScopedEventStore.make(.nothing) is ScopedEventStore)
    }

    // Rejects broader child scope or an unlisted output folder on any of these five tools.
    func testScopedMailAndAgendaTools() throws {
        let caller = CallerIdentity.agent("synthetic", scope: limited)
        for name in ["mail_attachments", "mail_triage", "mail_extract", "mail_sanitize", "calendar_agenda"] {
            let tool = try safetyTool(name)
            let scope = try XCTUnwrap(AgentScope.current(caller.childEnvironment))
            XCTAssertTrue(scope.limits(app: MCPDispatcher.app(of: tool)))
            XCTAssertNil(tool.inputSchema["properties"]?["provider"])
            if name == "calendar_agenda" {
                XCTAssertTrue(scope.allows(calendarTitle: "Home", id: "c", isReminders: false))
                XCTAssertFalse(scope.allows(calendarTitle: "Work", id: "d", isReminders: false))
            } else if name == "mail_triage" {
                XCTAssertNoThrow(try MailBridge.requireScoped(account: "Work", mailboxes: ["INBOX"], scope: scope))
                XCTAssertThrowsError(try MailBridge.requireScoped(account: "Work", mailboxes: ["Sent"], scope: scope))
            } else {
                let args = JSONValue.object(["messageId": .string("Work||Sent||12")])
                let argv = try tool.buildArgs(args)
                XCTAssertTrue(argv.contains("Work||Sent||12"))
                XCTAssertFalse(scope.allowsMessage("Work||Sent||12"))
                XCTAssertFalse(scope.allowsMessage("Other||INBOX||12"))
                XCTAssertTrue(scope.allowsMessage("Work||INBOX||12"))
            }
            if name == "mail_attachments" {
                XCTAssertThrowsError(try AgentFileAccess.saveFolder("/tmp/fictional", caller: caller.id, config: .init()))
            }
        }
    }

    // MARK: Tools

    func testAnAgentSeesOnlyTheReadToolsItWasGiven() {
        let names = MCPDispatcher.exposed(
            MCPToolRegistry.tools, apps: nil, readOnly: true, writeAllowlist: ["reminders_create"], readAllowlist: ["mail_list"]
        ).map(\.name)
        XCTAssertEqual(Set(names), ["mail_list", "reminders_create"])
    }

    func testAGrantNamesRealReadTools() {
        XCTAssertNoThrow(try AgentTokenStore.checkGrant(apps: nil, writeTools: [], readTools: ["mail_list"]))
        XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: nil, writeTools: [], readTools: ["mail_send"]))
        XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: nil, writeTools: [], readTools: ["mail_lst"]))
    }

    func testChangingLimitsKeepsTheTokenAndAppliesAtOnce() throws {
        let path = NSTemporaryDirectory() + "agent-scope-\(UUID().uuidString)/agents.json"
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let store = AgentTokenStore(path: path)
        let token = try store.add(name: "agent-a", apps: ["mail"], writeTools: [])
        XCTAssertEqual(try store.authorize(token: token).get().scope, AgentScope(apps: ["mail"]))
        try store.limit(name: "agent-a") { $0.scope = limited }
        var expected = limited
        expected.apps = ["mail"]
        XCTAssertEqual(try store.authorize(token: token).get().scope, expected)
        XCTAssertEqual(store.summaries().first?.limits, limited)
        XCTAssertThrowsError(try store.limit(name: "agent-b") { _ in })
    }

    func testLimitOptionsReplaceOnlyWhatTheyName() throws {
        let command = try RemoteCommand.Agent.Limit.parse(["agent-a", "--mail", "iCloud", "--mail", "Work/INBOX", "--chat", "+15550100"])
        let result = command.limits.applied(to: limited)
        XCTAssertEqual(result.mail, ["iCloud", "Work/INBOX"])
        XCTAssertEqual(result.calendars, ["Home"])
        XCTAssertEqual(result.chats, ["+15550100"])
        XCTAssertThrowsError(try RemoteCommand.Agent.Limit.parse(["agent-a"]))
        XCTAssertThrowsError(try RemoteCommand.Agent.Limit.parse(["agent-a", "--clear", "everything"]))
    }

    // MARK: Messages

    func testAppsOnThisMacReadEveryChatAndRemoteCallersNoneUntilTheOwnerSaysSo() {
        let config = try? JSONDecoder().decode(PippinConfig.self, from: Data(#"{"messages":{"visibleToAgents":["+15551234567"]}}"#.utf8))
        XCTAssertNil(MessagesVisibility.visible(config: nil, environment: [:]))
        XCTAssertNil(MessagesVisibility.visible(config: nil, environment: CallerIdentity.local.childEnvironment))
        XCTAssertNil(MessagesVisibility.visible(config: nil, environment: ["PIPPIN_MCP": "1"]))
        XCTAssertEqual(MessagesVisibility.visible(config: nil, environment: CallerIdentity.oauth(grantId: "g", clientName: "c").childEnvironment), [])
        XCTAssertEqual(MessagesVisibility.visible(config: config, environment: CallerIdentity.local.childEnvironment), ["+15551234567"])
        // The list for apps on this Mac says nothing about an agent with its own token.
        XCTAssertEqual(MessagesVisibility.visible(config: config, environment: CallerIdentity.agent("agent-a").childEnvironment), [])
        XCTAssertEqual(
            MessagesVisibility.visible(config: config, environment: CallerIdentity.agent("agent-a", scope: AgentScope(chats: ["a"])).childEnvironment), ["a"]
        )
        // Limits that cannot be read are no limits to trust.
        XCTAssertEqual(MessagesVisibility.visible(config: nil, environment: [CallerIdentity.environmentKey: "agent:agent-a"]), [])
    }

    func testNamingMessagesTurnsThemOnForANewAgent() throws {
        func scope(_ arguments: String...) throws -> AgentScope? {
            let command = try RemoteCommand.Agent.Add.parse(["agent-a", "--print-token"] + arguments)
            return RemoteCommand.Agent.Add.scope(apps: RemoteCommand.Agent.Add.list(command.apps), limits: command.limits)
        }
        XCTAssertEqual(try scope("--apps", "mail,messages")?.chats, [MessagesVisibility.everyChat])
        XCTAssertEqual(try scope("--apps", "messages", "--chat", "+15550100")?.chats, ["+15550100"])
        XCTAssertEqual(try scope("--chat", "ALL")?.chats, [MessagesVisibility.everyChat])
        // Every app without naming this one, or other apps: no conversation.
        XCTAssertNil(try scope())
        XCTAssertNil(try scope("--apps", "mail"))
        XCTAssertNil(try scope("--mail", "Work")?.chats)
    }

    func testAGrantFromAnOlderVersionGainsNoChat() throws {
        let path = NSTemporaryDirectory() + "agent-scope-\(UUID().uuidString)/agents.json"
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // As 3.1 wrote it for `remote agent add agent-a --apps messages`.
        try #"[{"apps":["messages"],"createdAt":"2026-12-30T00:00:00Z","expiresAt":"2099-01-01T00:00:00Z","name":"agent-a","tokenHash":"\#(RemoteGrantStore.hash("t"))","writeTools":[]}]"#
            .write(toFile: path, atomically: true, encoding: .utf8)
        let store = AgentTokenStore(path: path)
        let before = try store.authorize(token: "t").get()
        XCTAssertEqual(MessagesVisibility.visible(config: nil, environment: CallerIdentity.agent("agent-a", scope: before.scope).childEnvironment), [])
        let command = try RemoteCommand.Agent.Limit.parse(["agent-a", "--chat", "all"])
        try store.limit(name: "agent-a") { $0.scope = command.limits.applied(to: $0.scope ?? AgentScope()) }
        let after = try store.authorize(token: "t").get()
        XCTAssertNil(MessagesVisibility.visible(config: nil, environment: CallerIdentity.agent("agent-a", scope: after.scope).childEnvironment))
    }

    func testRemoteCallersNeverUseTheServersOwnMessagesReads() throws {
        let messages = try XCTUnwrap(MCPToolRegistry.tool(named: "messages_list"))
        let calendar = try XCTUnwrap(MCPToolRegistry.tool(named: "calendar_today"))
        XCTAssertFalse(MCPDispatcher.needsChild(messages, for: .local))
        XCTAssertTrue(MCPDispatcher.needsChild(messages, for: .oauth(grantId: "g", clientName: "c")))
        XCTAssertTrue(MCPDispatcher.needsChild(messages, for: .agent("agent-a")))
        XCTAssertFalse(MCPDispatcher.needsChild(calendar, for: .oauth(grantId: "g", clientName: "c")))
    }

    func testReadsKeepToTheVisibleChats() throws {
        let database = try MessagesDatabase(dbQueue: MessagesFixture.standard())
        let dm = "iMessage;-;+15551234567"
        XCTAssertEqual(try database.listConversations(visible: []).conversations.count, 0)
        XCTAssertEqual(try database.listConversations(visible: ["+15551234567"]).conversations.map(\.id), [dm])
        XCTAssertEqual(try database.listConversations(visible: ["+15551234567"]).excludedCount, 0, "hidden chats are not counted out loud")
        XCTAssertNoThrow(try database.showConversation(conversationId: dm, visible: [dm]))
        XCTAssertTrue(try database.searchMessages(query: "", visible: []).matches.isEmpty)
        XCTAssertTrue(try database.searchMessages(query: "", visible: [dm]).matches.allSatisfy { $0.conversationId == dm })
        // A hidden chat and one that does not exist answer the same.
        for id in ["iMessage;-;groupA", "iMessage;-;nobody"] {
            XCTAssertThrowsError(try database.showConversation(conversationId: id, visible: [dm])) {
                XCTAssertEqual(agentErrorCode(for: $0), "conversation_not_visible")
            }
        }
        // The exclude list still wins.
        XCTAssertThrowsError(try database.showConversation(conversationId: dm, excluded: [dm], visible: [dm]))
    }

    func testAnAgentCannotChangeWhatIsVisible() {
        setenv(CallerIdentity.environmentKey, "local", 1)
        XCTAssertThrowsError(try MessagesCommand.mutateVisible { ($0 ?? []) + ["x"] })
        XCTAssertThrowsError(try MCPCommandPolicy.check(["messages", "visible", "add", "x"]))
        XCTAssertThrowsError(try MCPCommandPolicy.check(["remote", "agent", "limit", "agent-a", "--clear", "mail"]))
    }
}
