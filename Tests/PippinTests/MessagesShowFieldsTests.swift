@testable import PippinLib
import XCTest

/// `messages show --fields` must project the rows under `messages`, not the
/// result wrapper's own keys (pippin-ic1c). Before the fix the wrapper
/// `{conversation, messages, truncated}` was projected as a plain object, so
/// `--fields date,text` matched nothing at the top level and `data` came back
/// as `{}` while a bogus "No row has field(s): date, text." warning fired.
final class MessagesShowFieldsTests: XCTestCase {
    private func render(fields: String) throws -> [String: Any] {
        let conversation = MessageConversation(
            id: "c1", service: "iMessage", displayName: "Synthetic Contact",
            participants: [
                MessageParticipant(handle: "+15550000100", service: "iMessage", displayName: nil),
                MessageParticipant(handle: "me", service: "iMessage", displayName: "Me"),
            ],
            isGroup: false, lastMessageAt: "2026-01-01T00:00:00Z", lastMessagePreview: "hi", unreadCount: 1
        )
        let items = [
            MessageItem(
                id: "m1", conversationId: "c1", date: "2026-01-01T00:00:00Z", text: "hello there",
                fromHandle: "+15550000100", fromDisplayName: nil, isFromMe: false, isRead: true, service: "iMessage"
            ),
            MessageItem(
                id: "m2", conversationId: "c1", date: "2026-01-02T00:00:00Z", text: "how are you",
                fromHandle: "me", fromDisplayName: "Me", isFromMe: true, isRead: true, service: "iMessage"
            ),
        ]
        let payload = MessagesShowResult(conversation: conversation, messages: items, truncated: false)
        var options = OutputOptions()
        options.fields = fields
        let json = try options.render(AgentResult(payload))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return try XCTUnwrap(envelope["data"] as? [String: Any])
            .merging(["_warnings": envelope["warnings"] ?? []]) { a, _ in a }
    }

    func testFieldsProjectMessageRowsAndKeepWrapperMetadata() throws {
        let data = try render(fields: "date,text")
        let messages = try XCTUnwrap(data["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2, "data must keep the message rows, not collapse to {}")
        XCTAssertEqual(Set(messages[0].keys), ["date", "text"], "rows must be projected to the requested fields")
        XCTAssertEqual(messages[0]["text"] as? String, "hello there")
        XCTAssertEqual(messages[1]["text"] as? String, "how are you")
        XCTAssertEqual(data["truncated"] as? Bool, false, "truncated sibling must survive projection")
        XCTAssertNotNil(data["conversation"], "conversation sibling must survive projection")
        XCTAssertEqual((data["_warnings"] as? [Any])?.count, 0, "valid fields must not warn")
    }

    func testUnknownFieldWarnsInsteadOfSilentlyEmpty() throws {
        let data = try render(fields: "date,sender")
        let messages = try XCTUnwrap(data["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2, "valid fields must still project the rows")
        XCTAssertEqual(Set(messages[0].keys), ["date"], "unknown `sender` is dropped from each row")
        let warnings = (data["_warnings"] as? [String]) ?? []
        XCTAssertTrue(
            warnings.joined(separator: " ").contains("sender"),
            "a bogus field must be named in warnings: \(warnings)"
        )
    }

    func testEmptyMessagesStillYieldConversationWrapper() throws {
        // Edge: a conversation with no matching rows must return the wrapper
        // (conversation + empty messages + truncated), never `{}`.
        let conversation = MessageConversation(
            id: "c1", service: "iMessage", displayName: "Empty",
            participants: [], isGroup: false, lastMessageAt: nil, lastMessagePreview: nil, unreadCount: 0
        )
        let payload = MessagesShowResult(conversation: conversation, messages: [], truncated: false)
        var options = OutputOptions()
        options.fields = "date,text"
        let json = try options.render(AgentResult(payload))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let data = try XCTUnwrap(envelope["data"] as? [String: Any])
        XCTAssertEqual((data["messages"] as? [[String: Any]])?.count, 0, "empty rows must stay [] with the wrapper intact")
        XCTAssertNotNil(data["conversation"], "conversation must survive an empty result")
    }
}
