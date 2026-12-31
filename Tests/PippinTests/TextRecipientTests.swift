import GRDB
@testable import PippinLib
import XCTest

/// Whom a text goes to. Made-up people in a database of our own; nothing here can send.
final class TextRecipientTests: XCTestCase {
    private var db: MessagesDatabase!
    private var contacts = ContactIndex()

    override func setUpWithError() throws {
        let queue = try MessagesFixture.emptySchema()
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO chat (guid, chat_identifier, service_name, display_name, style) VALUES
                ('any;-;+15550100001', '+15550100001', 'iMessage', NULL, 45),
                ('SMS;-;+15550100001', '+15550100001', 'SMS', NULL, 45),
                ('any;-;+15550100002', '+15550100002', 'iMessage', NULL, 45),
                ('any;+;chat900', 'chat900', 'iMessage', 'Ski Trip', 43),
                ('any;-;+15550100003', '+15550100003', 'iMessage', NULL, 45),
                ('any;-;pat@example.com', 'pat@example.com', 'iMessage', NULL, 45),
                ('any;-;+15550100005', '+15550100005', 'iMessage', NULL, 45);
            INSERT INTO handle (id, service) VALUES
                ('+15550100001', 'iMessage'), ('+15550100002', 'iMessage'), ('+15550100003', 'iMessage'), ('pat@example.com', 'iMessage'), ('+15550100005', 'iMessage');
            INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1), (2, 1), (3, 2), (4, 1), (4, 2), (5, 3), (6, 4), (7, 5);
            INSERT INTO message (guid, text, date) VALUES ('m1', 'a', 1), ('m2', 'b', 2), ('m3', 'c', 3);
            INSERT INTO chat_message_join (chat_id, message_id) VALUES (2, 1), (1, 3), (3, 2);
            """)
        }
        db = MessagesDatabase(dbQueue: queue)
        contacts.add(name: "Sam Rivera", phones: ["(555) 010-0001"], emails: [])
        contacts.add(name: "José Álvarez", phones: ["+1 555 010 0002"], emails: [])
        contacts.add(name: "Alex Kim", phones: ["+15550100003"], emails: [])
        contacts.add(name: "Alex Kim", phones: ["+15550100005"], emails: [])
        contacts.add(name: "Lee Park", phones: ["+15550100077"], emails: [])
    }

    private func find(_ typed: String, excluded: Set<String> = [], visible: Set<String>? = nil) throws -> TextRecipient {
        try db.recipient(typed, excluded: excluded, visible: visible, contacts: { self.contacts })
    }

    private func assertFails(_ code: String, _ typed: String, excluded: Set<String> = [], visible: Set<String>? = nil, line: UInt = #line) {
        XCTAssertThrowsError(try find(typed, excluded: excluded, visible: visible), line: line) {
            XCTAssertEqual(agentErrorCode(for: $0), code, "\($0)", line: line)
        }
    }

    func testANameANumberAndAnIdMeanTheChatLastWrittenIn() throws {
        for typed in ["Sam Rivera", " sam  rivera", "+15550100001", "(555) 010-0001"] {
            let sam = try find(typed)
            XCTAssertEqual(sam, TextRecipient(chat: "any;-;+15550100001", handle: "+15550100001", name: "Sam Rivera (+15550100001)"), typed)
            XCTAssertEqual(try find(sam.id), sam, "the id it is bound to means the same one")
        }
        XCTAssertEqual(try find("SMS;-;+15550100001").chat, "SMS;-;+15550100001", "an id is taken at its word")
        XCTAssertEqual(try find("PAT@example.com").chat, "any;-;pat@example.com")
    }

    func testAGroupIsNamedWithWhoIsInIt() throws {
        for typed in ["ski trip", "any;+;chat900", "chat900"] {
            let group = try find(typed)
            XCTAssertEqual(group.chat, "any;+;chat900")
            XCTAssertNil(group.handle, "nobody in it gets the text instead")
            XCTAssertEqual(group.name, "the group \"Ski Trip\" (2 other people: Sam Rivera, José Álvarez)")
        }
    }

    /// A text cannot be taken back, so nothing is guessed.
    func testPartOfANameOrTwoPeopleIsNotEnough() {
        assertFails("ambiguous_conversation", "Sam")
        assertFails("ambiguous_conversation", "Alex Kim")
        assertFails("conversation_not_found", "Nobody Here")
        assertFails("conversation_not_found", "Lee Park") // in Contacts, but no conversation
        assertFails("conversation_not_found", "any;+;chat999")
        // Two people have this name and only one of them a conversation.
        assertFails("ambiguous_conversation", "Alex Kim", excluded: ["+15550100005"])
        // Anyone can name a group after someone.
        contacts.add(name: "Ski Trip", phones: ["+15550100099"], emails: [])
        assertFails("ambiguous_conversation", "ski trip")
        contacts.isComplete = false
        assertFails("timeout", "Sam Rivera")
        XCTAssertNoThrow(try find("+15550100001"))
    }

    /// +33 6 12 34 56 78 and +1 361 234 5678 end in the same ten digits.
    func testANumberInAnotherCountryIsAnotherPerson() throws {
        for (a, b, same) in [("+33612345678", "+13612345678", false), ("3612345678", "+13612345678", true), ("3612345678", "+33612345678", false), ("+3612345678", "3612345678", false),
                             ("98765 43210", "+919876543210", true), ("(555) 010-0001", "+1 555 010 0001", true), ("15550100001", "+15550100001", true), ("", "", false),
                             ("Pat@Example.com", "pat@example.com", true), ("+15550100001", "pat@example.com", false)] {
            XCTAssertEqual(ContactIndex.sameHandle(a, b), same, "\(a) \(b)")
            XCTAssertEqual(ContactIndex.sameHandle(b, a), same, "\(b) \(a)")
        }
        let queue = try MessagesFixture.emptySchema()
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO chat (guid, chat_identifier, service_name, style) VALUES ('any;-;+13612345678', '+13612345678', 'iMessage', 45), ('any;-;+443612345678', '+443612345678', 'iMessage', 45);
            INSERT INTO handle (id, service) VALUES ('+13612345678', 'iMessage'), ('+443612345678', 'iMessage');
            INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1), (2, 2);
            """)
        }
        db = MessagesDatabase(dbQueue: queue)
        contacts.add(name: "Dana Fox", phones: ["+1 361 234 5678"], emails: [])
        XCTAssertEqual(try find("+33 6 12 34 56 78"), TextRecipient(chat: nil, handle: "+33612345678", name: "+33612345678"), "not Dana, and not Dana's chat")
        XCTAssertEqual(try find("+13612345678").name, "Dana Fox (+13612345678)")
        XCTAssertEqual(try find("Dana Fox").chat, "any;-;+13612345678", "the other number only ends like Dana's")
        // The other way round: a French contact, and a stranger here whose number ends the same.
        contacts = ContactIndex()
        contacts.add(name: "Pierre Roux", phones: ["+33 6 12 34 56 78"], emails: [])
        XCTAssertEqual(try find("+13612345678").name, "+13612345678")
        assertFails("conversation_not_found", "Pierre Roux")
        // Written with no country code, a number can be either, so nobody is picked.
        contacts = ContactIndex()
        contacts.add(name: "Kai Lund", phones: ["361 234 5678"], emails: [])
        assertFails("ambiguous_conversation", "Kai Lund")
    }

    /// The same person from two accounts, which Contacts did not link.
    func testTwoCardsForOnePersonAreOnePerson() throws {
        contacts.add(name: "Sam Rivera", phones: ["+1 555 010 0001"], emails: ["sam@example.com"])
        XCTAssertEqual(try find("Sam Rivera").chat, "any;-;+15550100001")
    }

    func testAFirstMessageNeedsAWholeNumberOrAnAddress() throws {
        XCTAssertEqual(try find("+1 (555) 010-0077"), TextRecipient(chat: nil, handle: "+15550100077", name: "Lee Park (+15550100077)"))
        XCTAssertEqual(try find("any;-;+15550100088"), TextRecipient(chat: nil, handle: "+15550100088", name: "+15550100088"))
        XCTAssertEqual(try find("new@example.com").handle, "new@example.com")
        for typed in ["911", "40404", "+1555010****", "+1555010000115550100002", "0033612345678", "06 12 34 56 78"] { assertFails("conversation_not_found", typed) }
    }

    /// An agent must not learn from here that a conversation is hidden.
    func testAHiddenChatLooksLikeNone() throws {
        for hidden in ["+15550100001", "any;-;+15550100001"] {
            let sam = try find("+15550100001", excluded: [hidden, "SMS;-;+15550100001"])
            XCTAssertEqual(sam, TextRecipient(chat: nil, handle: "+15550100001", name: "Sam Rivera (+15550100001)"), hidden)
        }
        assertFails("conversation_not_found", "Sam Rivera", excluded: ["+15550100001"])
        assertFails("conversation_not_found", "ski trip", excluded: ["chat900"])
        assertFails("conversation_not_found", "any;+;chat900", excluded: ["chat900"])
    }

    func testTheOwnersFormCanTellThatItIsHidden() throws {
        for entry in ["+15550100001", "any;-;+15550100001", "SMS;-;+15550100001"] {
            XCTAssertTrue(try db.hides("+15550100001", excluded: [entry]), entry)
            XCTAssertTrue(try db.hides("(555) 010-0001", excluded: [entry]), entry)
            XCTAssertFalse(try db.hides("+15550100002", excluded: [entry]), entry)
        }
        XCTAssertTrue(try db.hides("Pat@Example.com", excluded: ["pat@example.com"]))
        XCTAssertFalse(try db.hides("+15550100001", excluded: []))
        XCTAssertFalse(try db.hides("+15550100001", excluded: ["any;+;chat900"]), "a hidden group is not a hidden person")
    }

    func testAnAgentWithNamedChatsWritesOnlyInThose() throws {
        let sam: Set = ["any;-;+15550100001"]
        XCTAssertEqual(try find("Sam Rivera", visible: sam).chat, "any;-;+15550100001")
        for typed in ["+15550100002", "+15550100077", "new@example.com", "any;-;+15550100002"] {
            assertFails("recipient_not_allowed", typed, visible: sam)
        }
        assertFails("conversation_not_found", "José Álvarez", visible: sam)
        assertFails("recipient_not_allowed", "+15550100001", visible: [])
    }

    // MARK: - The command

    func testAPreviewSaysWhoAndLogsNoAttempt() throws {
        let sandbox = try MessagesCommandSandbox()
        defer { sandbox.tearDown() }
        let result = try MessagesCommand.performSend(to: "+15551234567", body: "hi", mode: .preview, resolve: { try MessagesDatabase(dbPath: sandbox.dbPath).recipient($0, excluded: [], visible: nil, contacts: { self.contacts }) }) { _, _ in
            XCTFail("a preview must not send")
            throw MessagesSendError.timeout
        }
        XCTAssertEqual(result.payload.recipient, "iMessage;-;+15551234567")
        XCTAssertEqual(result.payload.newConversation, false)
        XCTAssertFalse(result.payload.delivered)
        XCTAssertEqual(try sandbox.auditEntries().count, 0)
        XCTAssertThrowsError(try MessagesCommand.Send.parse(["--to", "x", "--body", "y", "--confirm", "--dry-run"]))
    }

    // MARK: - macOS's own question

    func testAWaitingQuestionSendsNothing() {
        let (notAsked, refused, closed) = (OSStatus(errAEEventWouldRequireUserConsent), OSStatus(errAEEventNotPermitted), OSStatus(procNotFound))
        for (before, after, code) in [(notAsked, notAsked, "waiting_for_user"), (notAsked, refused, "access_denied"), (refused, refused, "access_denied"),
                                      (closed, notAsked, "waiting_for_user"), (notAsked, noErr, nil), (closed, noErr, nil), (noErr, noErr, nil)] as [(OSStatus, OSStatus, String?)] {
            final class Seen: @unchecked Sendable { var asked = false; var opened = false }
            let seen = Seen()
            var got: String?
            do {
                try MessagesSender.askForMessages(patience: 1, refusal: { nil }, open: { seen.opened = true }, status: { ask in
                    if ask { seen.asked = true }
                    return seen.asked ? after : before
                })
            } catch { got = agentErrorCode(for: error) }
            XCTAssertEqual(got, code)
            XCTAssertEqual(seen.opened, before != noErr, "Messages opens only when macOS has to ask")
        }
    }
}
