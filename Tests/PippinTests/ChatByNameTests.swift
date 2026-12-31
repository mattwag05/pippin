import GRDB
@testable import PippinLib
import XCTest

/// Hiding, naming and reading a conversation by the name a person uses for it.
final class ChatByNameTests: XCTestCase {
    private var db: MessagesDatabase!
    private var queue: DatabaseQueue!
    private var contacts = ContactIndex()

    /// Sam has an iMessage and an SMS chat and an email chat, and is in a group.
    override func setUpWithError() throws {
        queue = try MessagesFixture.emptySchema()
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO chat (guid, chat_identifier, service_name, display_name, style) VALUES
                ('iMessage;-;+15550100001', '+15550100001', 'iMessage', NULL, 45),
                ('SMS;-;+15550100001', '+15550100001', 'SMS', NULL, 45),
                ('iMessage;-;sam@example.com', 'sam@example.com', 'iMessage', '', 45),
                ('iMessage;-;+15550100002', '+15550100002', 'iMessage', NULL, 45),
                ('iMessage;+;chat900', 'chat900', 'iMessage', 'Ski Trip', 43),
                ('iMessage;+;chat901', 'chat901', 'iMessage', 'Samba class', 43),
                ('iMessage;-;+15550100009', '+15550100009', 'iMessage', NULL, 45);
            INSERT INTO handle (id, service) VALUES
                ('+15550100001', 'iMessage'), ('sam@example.com', 'iMessage'), ('+15550100002', 'iMessage'), ('+15550100009', 'iMessage');
            INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1), (2, 1), (3, 2), (4, 3), (5, 1), (5, 3), (6, 3), (7, 4);
            """)
        }
        db = MessagesDatabase(dbQueue: queue)
        contacts.add(name: "Sam Rivera", phones: ["(555) 010-0001"], emails: ["sam@example.com"])
        contacts.add(name: "José Álvarez", phones: ["+1 555 010 0002"], emails: [])
    }

    private func choose(
        _ typed: String, among hidden: Bool = false, excluded: Set<String> = [], visible: Set<String>? = nil, byAgent: Bool = false,
        contacts: ContactIndex? = nil
    ) throws -> MessagesCommand.ChosenChats {
        try MessagesCommand.choose(
            typed, among: hidden, excluded: excluded, visible: visible, byAgent: byAgent,
            open: { self.db }, contacts: { contacts ?? self.contacts }
        )
    }

    private func assertFails(_ code: String, saying text: String, line: UInt = #line, _ body: () throws -> Any) {
        XCTAssertThrowsError(try body(), line: line) {
            XCTAssertEqual(agentErrorCode(for: $0), code, line: line)
            XCTAssertTrue(text.isEmpty || $0.localizedDescription.contains(text), $0.localizedDescription, line: line)
        }
    }

    private static let sam = ["iMessage;-;sam@example.com", "SMS;-;+15550100001", "iMessage;-;+15550100001"]

    func testAPersonsNameCoversEveryChatWithThem() throws {
        for typed in ["Sam Rivera", "sam rivera", "  SAM   Rivera "] {
            let chosen = try choose(typed)
            XCTAssertEqual(Set(chosen.entries), Set(Self.sam), typed)
            XCTAssertEqual(chosen.notCovered, [MessagesNamedConversation(id: "iMessage;+;chat900", name: "Ski Trip")])
        }
        XCTAssertEqual(try choose("rivera").entries.count, 3)
        XCTAssertEqual(try choose("jose alvarez").entries, ["iMessage;-;+15550100002"])
    }

    func testAGroupIsFoundByItsName() throws {
        let chosen = try choose("ski trip")
        XCTAssertEqual(chosen.entries, ["iMessage;+;chat900"])
        XCTAssertNil(chosen.notCovered)
    }

    func testTwoContactsWithOneNameAreTwoPeople() throws {
        contacts.add(name: "Sam  RIVERA", phones: ["555-010-0009"], emails: [])
        for hidden in [false, true] {
            assertFails("ambiguous_conversation", saying: "Sam  RIVERA (+15550100009)") {
                try choose("Sam Rivera", among: hidden, excluded: hidden ? ["+15550100001", "+15550100009"] : [])
            }
        }
        XCTAssertEqual(try choose("(555) 010-0009").entries, ["iMessage;-;+15550100009"])
        // The saved index knows it too.
        let cache = try ContactIndexCache(dbPath: NSTemporaryDirectory() + "pippin-names-\(UUID().uuidString).db")
        cache.store(contacts, token: Data([1]))
        let saved = try XCTUnwrap(cache.load(matching: Data([1])))
        assertFails("ambiguous_conversation", saying: "") { try choose("Sam Rivera", contacts: saved) }
        cache.store(contacts, token: Data([1]), resumeOffset: 2)
        XCTAssertEqual(cache.loadPartial(matching: Data([1]))?.index.shared, ["sam rivera"])
    }

    /// Letting an agent read more takes the whole name, and says which one it nearly was.
    func testPartOfANameLetsNobodyRead() throws {
        func open(_ typed: String) throws -> [String] {
            try MessagesCommand.choose(typed, among: false, whole: true, excluded: [], visible: nil, byAgent: false, open: { self.db }, contacts: { self.contacts }).entries
        }
        XCTAssertEqual(try open("jose alvarez"), ["iMessage;-;+15550100002"])
        assertFails("ambiguous_conversation", saying: "José Álvarez") { try open("alvarez") }
        assertFails("conversation_not_found", saying: "\"Alex\"") { try open("Alex") }
    }

    func testHidingTwiceSaysItIsHidden() throws {
        let again = try choose("ski trip", excluded: ["chat900"])
        XCTAssertEqual(again.entries, [])
        XCTAssertEqual(again.conversations?.map(\.name), ["Ski Trip"])
        XCTAssertEqual(try choose("(555) 010-0001", excluded: ["+15550100001"]).entries, [])
    }

    func testANameThatFitsTwoAsksWhich() {
        assertFails("ambiguous_conversation", saying: "Sam Rivera") { try choose("sam") }
        assertFails("ambiguous_conversation", saying: "the group Samba class") { try choose("sam") }
    }

    func testAnUnknownNameSaysWhyItMayBe() {
        assertFails("conversation_not_found", saying: "\"Alex\"") { try choose("Alex") }
        assertFails("conversation_not_found", saying: "not reading Contacts") { try choose("Sam Rivera", contacts: ContactIndex()) }
        assertFails("conversation_not_found", saying: "") { try choose("!!") }
    }

    func testAnIdIsUsedAsItStandsWithoutOpeningMessages() throws {
        for id in ["iMessage;-;+15550100001", "+15550199999", "sam@example.com", "chat900", "urn:biz:1234"] {
            let chosen = try MessagesCommand.choose(
                id, among: false, excluded: [], visible: nil, byAgent: false,
                open: { throw MessagesError.accessDenied("must not be opened") }, contacts: { self.contacts }
            )
            XCTAssertEqual(chosen.entries, [id])
        }
    }

    func testANumberTypedAsPeopleWriteItFindsItsChats() throws {
        for typed in ["(555) 010-0001", "555.010.0001", "1 555 010 0001"] {
            let chosen = try choose(typed)
            XCTAssertEqual(Set(chosen.entries), ["iMessage;-;+15550100001", "SMS;-;+15550100001"], typed)
        }
        // Saved as typed, it would hide nothing.
        assertFails("conversation_not_found", saying: "+15551234567") { try choose("(555) 010-7777") }
        assertFails("conversation_not_found", saying: "") { try choose("+1 555 010 0002 +1 555 010 0001") }
        assertFails("access_denied", saying: "") {
            try MessagesCommand.choose(
                "(555) 010-0001", among: false, excluded: [], visible: nil, byAgent: false,
                open: { throw MessagesError.accessDenied("no access") }, contacts: { self.contacts }
            )
        }
    }

    func testAnAgentLearnsNothingOfChatsItMayNotRead() throws {
        // Hidden, or outside the ones it was given: the answer an unknown name gets.
        assertFails("conversation_not_found", saying: "\"ski trip\"") { try choose("ski trip", excluded: ["chat900"], byAgent: true) }
        assertFails("conversation_not_found", saying: "\"ski trip\"") { try choose("ski trip", visible: ["+15550100001"], byAgent: true) }
        // Nor through a clash, or the list of groups a person is in.
        XCTAssertNil(try choose("sam", excluded: ["chat901", "chat900"], byAgent: true).notCovered)
        assertFails("conversation_not_found", saying: "") { try choose("(555) 010-0001", excluded: ["+15550100001"], byAgent: true) }
    }

    func testShowingAgainLooksOnlyAmongTheHidden() throws {
        let hidden: Set = ["+15550100001", "chat900"]
        let sam = try choose("sam", among: true, excluded: hidden)
        XCTAssertEqual(Set(sam.entries), ["iMessage;-;+15550100001", "SMS;-;+15550100001"])
        XCTAssertEqual(sam.removed(from: ["chat900", "+15550100001"], typed: "sam"), ["chat900"], "the entry was typed as a bare number")
        assertFails("conversation_not_found", saying: "José") { try choose("José Álvarez", among: true, excluded: hidden) }
    }

    /// The owner approves the name on the form, so half a name from an agent is not enough.
    func testAnAgentMustGiveTheWholeNameToShowAChatAgain() throws {
        assertFails("conversation_not_found", saying: "\"ski\"") { try choose("ski", among: true, excluded: ["chat900"], byAgent: true) }
        XCTAssertEqual(try choose("Ski Trip", among: true, excluded: ["chat900"], byAgent: true).entries, ["iMessage;+;chat900"])
    }

    /// However it is written on the list, and however it is typed.
    func testTakingAChatOffLeavesNoEntryThatStillCoversIt() throws {
        let list = ["iMessage;-;+15550100001", "SMS;-;+15550100001", "chat900", "Sam@Example.com"]
        for typed in ["+15550100001", "iMessage;-;+15550100001", "SMS;-;+15550100001", "(555) 010-0001"] {
            XCTAssertEqual(try choose(typed, among: true, excluded: Set(list)).removed(from: list, typed: typed), ["chat900", "Sam@Example.com"], typed)
        }
        XCTAssertEqual(try choose("Sam Rivera", among: true, excluded: Set(list)).removed(from: list, typed: "Sam Rivera"), ["chat900"])
        XCTAssertEqual(try choose("sam@example.com", among: true, excluded: Set(list)).removed(from: list, typed: "sam@example.com"), Array(list.prefix(3)))
        XCTAssertEqual(try choose("iMessage;+;chat900", among: true, excluded: Set(list)).removed(from: list, typed: "iMessage;+;chat900").count, 3)
    }

    /// A group's name can hold the signs an id has.
    func testOnlyTheShapeOfAnIdIsAnId() {
        for id in ["iMessage;-;+15550100001", "any;+;chat5", "+1555***2328", "sam@example.com", "chat900", "urn:biz:1", "555.010.0001"] {
            XCTAssertTrue(ChatName.isId(id), id)
        }
        for name in ["Dinner @ 7", "Mom; Dad", "* Family *", "chat night", "Sam Rivera", "5 Guys", "all"] { XCTAssertFalse(ChatName.isId(name), name) }
    }

    func testAnUnnamedGroupIsListedButNotLookedUp() throws {
        try queue.write { try $0.execute(sql: "UPDATE chat SET display_name = NULL WHERE guid = 'iMessage;+;chat900'") }
        XCTAssertEqual(try choose("Sam Rivera").notCovered?.map(\.id), ["iMessage;+;chat900"])
        XCTAssertEqual(try choose("Sam Rivera").notCovered?.first?.name.hasPrefix("a group with "), true)
        assertFails("conversation_not_found", saying: "") { try choose("a group with") }
    }

    func testReadingByName() throws {
        XCTAssertEqual(try db.showConversation(conversationId: "ski trip", contactIndex: contacts).conversation.id, "iMessage;+;chat900")
        XCTAssertEqual(try db.showConversation(conversationId: "José Álvarez", contactIndex: contacts).conversation.id, "iMessage;-;+15550100002")
        assertFails("ambiguous_conversation", saying: "SMS;-;+15550100001") { try db.showConversation(conversationId: "Sam Rivera", contactIndex: contacts) }
        // Hidden and unknown read the same.
        assertFails("conversation_not_found", saying: "\"ski trip\"") {
            try db.showConversation(conversationId: "ski trip", excluded: ["chat900"], contactIndex: contacts)
        }
        assertFails("conversation_not_visible", saying: "") {
            try db.showConversation(conversationId: "ski trip", visible: ["chat901"], contactIndex: contacts)
        }
    }

    func testTheCommandsTakeANameAndSayItBack() async throws {
        let sandbox = try MessagesCommandSandbox()
        defer {
            unsetenv(CallerIdentity.environmentKey)
            unsetenv(AgentScope.environmentKey)
            sandbox.tearDown()
        }
        func run(_ command: any AgentCommand) async throws -> MessagesExcludeResult {
            var command = command
            let result = try await command.execute()
            return try XCTUnwrap(result.payload as? MessagesExcludeResult)
        }
        // The developer's own contacts are not read.
        try sandbox.writeConfig(#"{"resolveContacts":false}"#)
        let group = MessagesNamedConversation(id: "iMessage;-;groupA", name: "Team Group")
        setenv(CallerIdentity.environmentKey, CallerIdentity.local.id, 1)
        let hid = try await run(MessagesCommand.ExcludeAdd.parse(["team group"]))
        XCTAssertEqual(hid.threads, [group.id])
        XCTAssertEqual(hid.conversations, [group])
        let agents = try await run(MessagesCommand.ExcludeList.parse([]))
        XCTAssertNil(agents.conversations, "an agent is not told who a hidden chat is with")
        XCTAssertEqual(MessagesCommand.whoIsHidden(group.id), "Team Group", "the owner's form says it")
        XCTAssertEqual(MessagesCommand.whoIsHidden("team group"), "Team Group")
        XCTAssertTrue(MessagesCommand.whoIsHidden("iMessage;-;nobody").contains("no name"))
        // Held to another chat, an agent is not told of this one and cannot show it.
        setenv(AgentScope.environmentKey, AgentScope(chats: ["+15551234567"]).environmentValue, 1)
        setenv(CallerIdentity.environmentKey, "agent:a", 1)
        let limited = try await run(MessagesCommand.ExcludeList.parse([]))
        XCTAssertEqual(limited.threads, [])
        var show = try MessagesCommand.ExcludeRemove.parse([group.id])
        do {
            _ = try await show.execute()
            XCTFail("shown")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "conversation_not_found") }
        unsetenv(AgentScope.environmentKey)
        unsetenv(CallerIdentity.environmentKey)
        let owners = try await run(MessagesCommand.ExcludeList.parse([]))
        XCTAssertEqual(owners.conversations, [group])
        // An agent's list may name a hidden chat. It must never come out empty, which reads as "no limit given".
        XCTAssertEqual(try MessagesCommand.chatEntries(["Team Group"]).entries, [group.id])
        setenv("PIPPIN_REMOTE_AGENTS", sandbox.dir + "/agents.json", 1)
        defer { unsetenv("PIPPIN_REMOTE_AGENTS") }
        var add = try RemoteCommand.Agent.Add.parse(["a", "--apps", "messages", "--chat", "Team Group", "--token-file", sandbox.dbPath + ".token"])
        _ = try await add.execute()
        XCTAssertEqual(try AgentTokenStore().summaries().first?.limits?.chats, [group.id])
        var visible = try MessagesCommand.VisibleAdd.parse(["Team Group"])
        _ = try await visible.execute()
        XCTAssertEqual(try AIProviderFactory.loadConfigOrThrow()?.messages?.visibleToAgents, [group.id])
        let shown = try await run(MessagesCommand.ExcludeRemove.parse(["team"]))
        XCTAssertEqual(shown.threads, [])
        XCTAssertEqual(shown.conversations, [group])
    }
}
