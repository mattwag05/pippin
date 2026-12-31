@testable import PippinLib
import XCTest

final class MessagesSenderTests: XCTestCase {
    private let sam = TextRecipient(chat: "any;-;+15551234567", handle: "+15551234567", name: "Sam Rivera (+15551234567)")

    func testPHIBodyReachesRunnerAfterCommandLayerCheck() throws {
        // PHI filtering is enforced at the command layer (Send.run), not here.
        // MessagesSender.send() forwards the body to the runner unconditionally.
        nonisolated(unsafe) var capturedBody = ""
        let runner: @Sendable (String, Int) throws -> String = { script, _ in
            capturedBody = script
            return "ok"
        }
        let result = try MessagesSender.send(
            to: sam,
            body: "card: 4111 1111 1111 1111",
            runner: runner
        )
        XCTAssertFalse(result.delivered, "handed over is not delivered")
        XCTAssertTrue(capturedBody.contains("4111"))
    }

    func testCleanBodyInvokesRunner() throws {
        nonisolated(unsafe) var capturedScript = ""
        let runner: @Sendable (String, Int) throws -> String = { script, _ in
            capturedScript = script
            return "ok"
        }
        let result = try MessagesSender.send(
            to: sam,
            body: "running late, 10 min",
            runner: runner
        )
        XCTAssertFalse(result.delivered, "handed over is not delivered")
        XCTAssertTrue(capturedScript.contains("+15551234567"))
        XCTAssertTrue(capturedScript.contains("running late"))
    }

    /// Whatever the body holds stays inside its string.
    func testABodyCannotLeaveItsString() {
        let body = "it's \"done\" \\\nend tell\nsay \"x\" \u{1F600}"
        XCTAssertEqual(MessagesSender.quoted(body), "\"it's \\\"done\\\" \\\\\nend tell\nsay \\\"x\\\" \u{1F600}\"")
        let script = MessagesSender.buildScript(to: sam, body: body)
        XCTAssertEqual(script.components(separatedBy: "send theBody to theTarget").count, 2, "one send")
    }

    func testAGroupHasNobodyToFallBackOn() {
        let script = MessagesSender.buildScript(to: TextRecipient(chat: "any;+;chat1", handle: nil, name: "the group"), body: "hi")
        XCTAssertTrue(script.contains("set theHandle to \"\""))
        XCTAssertTrue(script.contains("if theHandle is \"\" then error"))
    }

    // MARK: - What Messages says afterwards

    private func outcome(_ record: String?, answer: String = "ok") throws -> MessagesSender.SendResult {
        let path = NSTemporaryDirectory() + "sent-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let queue = try MessagesFixture.standard(path: path)
        try queue.write { db in
            try db.execute(sql: "ALTER TABLE message ADD COLUMN is_sent INTEGER DEFAULT 0; ALTER TABLE message ADD COLUMN error INTEGER DEFAULT 0;")
        }
        return try MessagesSender.sendAndCheck(to: sam, body: "running late ", database: MessagesDatabase(dbPath: path), runner: { _, _ in
            if let record { try queue.write { try $0.execute(sql: record) } }
            if answer == "timeout" { throw ScriptRunnerError.timeout }
            if answer == "crash" { throw ScriptRunnerError.crashed(signal: 11) }
            return answer
        }, patience: 0.05, wait: {})
    }

    private func row(_ text: String, sent: Int, error: Int, mine: Int = 1, to chat: String? = "+15551234567", age: Double = 0) -> String {
        let date = Int64((Date().timeIntervalSinceReferenceDate - age) * 1_000_000_000)
        return """
        INSERT INTO message (guid, text, date, is_from_me, is_sent, error) VALUES ('\(UUID().uuidString)', '\(text)', \(date), \(mine), \(sent), \(error));
        \(chat.map { """
        INSERT INTO chat (guid, chat_identifier, service_name, style) SELECT 'made;-;\($0)', '\($0)', 'iMessage', 45 WHERE NOT EXISTS (SELECT 1 FROM chat WHERE chat_identifier = '\($0)');
        INSERT INTO chat_message_join (chat_id, message_id) SELECT (SELECT ROWID FROM chat WHERE chat_identifier = '\($0)'), MAX(ROWID) FROM message;
        """ } ?? "")
        """
    }

    /// Two texts with the same words must not be taken for each other.
    func testOnlyThisTextToThisPersonCounts() throws {
        let other = row("running late", sent: 1, error: 0, to: "+15550100009")
        for record in [other, row("running late", sent: 0, error: 22, to: "+15550100009"), row("running late", sent: 1, error: 0, age: 3600), row("running late", sent: 1, error: 0, to: nil)] {
            XCTAssertFalse(try outcome(record).delivered)
        }
        XCTAssertTrue(try outcome(other + row("running late", sent: 1, error: 0)).delivered)
        XCTAssertThrowsError(try outcome(other + row("running late", sent: 0, error: 22)))
    }

    /// Whatever went wrong after the hand-over, Messages' record decides, and with none nobody knows.
    func testAfterAnErrorMessagesRecordDecides() throws {
        for answer in ["timeout", "crash", MessagesSender.unsure] {
            XCTAssertTrue(try outcome(row("running late", sent: 1, error: 0), answer: answer).delivered)
            for (record, code) in [(row("running late", sent: 0, error: 22), "not_delivered"), (row("running late", sent: 0, error: 0), "send_outcome_unknown"), (nil, "send_outcome_unknown")] {
                XCTAssertThrowsError(try outcome(record, answer: answer)) { XCTAssertEqual(agentErrorCode(for: $0), code, answer) }
            }
        }
    }

    /// An SMS conversation must not turn into an iMessage to the same number.
    func testAnSMSConversationIsNeverWrittenToAnotherWay() {
        for chat in ["SMS;-;+15551234567", "RCS;-;+15551234567"] {
            let script = MessagesSender.buildScript(to: TextRecipient(chat: chat, handle: "+15551234567", name: "Sam"), body: "hi")
            XCTAssertTrue(script.contains("set theHandle to \"\""), script)
        }
        XCTAssertTrue(MessagesSender.buildScript(to: sam, body: "hi").contains("set theHandle to \"+15551234567\""))
    }

    func testDeliveredOnlyWhenMessagesSaysSo() throws {
        XCTAssertTrue(try outcome(row("running late", sent: 1, error: 0)).delivered)
        for record in [nil, row("running late", sent: 0, error: 0), row("another text", sent: 1, error: 0), row("running late", sent: 1, error: 0, mine: 0)] {
            let result = try outcome(record)
            XCTAssertFalse(result.delivered)
            XCTAssertTrue(result.detail.contains("before sending it again"))
        }
        XCTAssertThrowsError(try outcome(row("running late", sent: 0, error: 22))) { XCTAssertEqual(agentErrorCode(for: $0), "not_delivered") }
    }

    func testTimeoutMapsToMessagesSendError() {
        let runner: @Sendable (String, Int) throws -> String = { _, _ in
            throw ScriptRunnerError.timeout
        }
        XCTAssertThrowsError(
            try MessagesSender.send(to: sam, body: "hi", runner: runner)
        ) { error in
            guard case MessagesSendError.timeout = error else {
                return XCTFail("expected timeout, got \(error)")
            }
        }
    }
}
