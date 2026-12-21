@testable import PippinLib
import XCTest

/// Unknown names in message rows must be explicit `null`, not a missing key
/// (pippin-gprw). Synthesized Codable encoding drops nil optionals, so
/// `messages list --fields all` rows disagreed on their key set: a participant
/// with no contact match had no `display_name` key at all, and the same held
/// for a sender's `from_display_name` and a conversation's `display_name`.
final class MessagesNullableNamesTests: XCTestCase {
    private func object(_ value: some Encodable) throws -> [String: Any] {
        let data = try agentPayloadEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testParticipantWithUnknownNameKeepsDisplayNameKeyAsNull() throws {
        let row = try object(MessageParticipant(handle: "+155****0100", service: "iMessage", displayName: nil))
        XCTAssertEqual(Set(row.keys), ["handle", "service", "display_name"])
        XCTAssertTrue(row["display_name"] is NSNull, "unknown display_name must be null, got \(String(describing: row["display_name"]))")
    }

    func testParticipantWithKnownNameEncodesString() throws {
        let row = try object(MessageParticipant(handle: "me", service: "iMessage", displayName: "Synthetic Contact"))
        XCTAssertEqual(row["display_name"] as? String, "Synthetic Contact")
    }

    func testMessageItemWithUnknownSenderKeepsFromDisplayNameKeyAsNull() throws {
        let item = MessageItem(
            id: "m1", conversationId: "c1", date: "2026-01-01T00:00:00Z", text: "synthetic body",
            fromHandle: "+155****0100", fromDisplayName: nil, isFromMe: false, isRead: true, service: "iMessage"
        )
        let row = try object(item)
        XCTAssertTrue(row.keys.contains("from_display_name"), "from_display_name key must be present: \(row.keys.sorted())")
        XCTAssertTrue(row["from_display_name"] is NSNull, "unknown from_display_name must be null")
    }

    func testConversationWithUnknownNameKeepsDisplayNameKeyAsNull() throws {
        let conversation = MessageConversation(
            id: "c1", service: "iMessage", displayName: nil,
            participants: [
                MessageParticipant(handle: "+155****0100", service: "iMessage", displayName: nil),
                MessageParticipant(handle: "me", service: "iMessage", displayName: "Me"),
            ],
            isGroup: true, lastMessageAt: "2026-01-01T00:00:00Z", lastMessagePreview: "hi", unreadCount: 1
        )
        let row = try object(conversation)
        XCTAssertTrue(row.keys.contains("display_name"), "conversation display_name key must be present")
        XCTAssertTrue(row["display_name"] is NSNull, "unknown conversation display_name must be null")
        let participants = try XCTUnwrap(row["participants"] as? [[String: Any]])
        XCTAssertEqual(participants.count, 2)
        for (index, participant) in participants.enumerated() {
            XCTAssertTrue(participant.keys.contains("display_name"), "participant \(index) must carry display_name")
        }
        XCTAssertTrue(participants[0]["display_name"] is NSNull)
        XCTAssertEqual(participants[1]["display_name"] as? String, "Me")
    }

    func testMessagesListDefaultFieldsKeepNullDisplayName() throws {
        let conversation = MessageConversation(
            id: "c1", service: "iMessage", displayName: nil, participants: [],
            isGroup: false, lastMessageAt: "2026-01-01T00:00:00Z", lastMessagePreview: "hi", unreadCount: 0
        )
        var options = OutputOptions()
        options.fields = nil
        let json = try options.render(AgentResult([conversation]))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(envelope["data"] as? [[String: Any]])
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.keys.contains("display_name"), "default projection must keep display_name: \(row.keys.sorted())")
        XCTAssertTrue(row["display_name"] is NSNull, "default projection must keep display_name null")
    }
}
