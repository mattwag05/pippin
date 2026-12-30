@testable import PippinLib
import XCTest

/// Lists print short ids; explicit fields and `all` keep the full ones, and
/// each short form leads back to the item it came from.
final class ShortIdTests: XCTestCase {
    private let calendarId = "6F1C9E52-1111-4222-8333-444455556666"

    private func render(_ rows: [some EssentialRow & Encodable], fields: String? = nil) throws -> [[String: Any]] {
        var options = OutputOptions()
        options.fields = fields
        let json = try JSONSerialization.jsonObject(with: Data(options.render(AgentResult(rows)).utf8)) as? [String: Any]
        return try XCTUnwrap(json?["data"] as? [[String: Any]])
    }

    func testAnEventIdKeepsFourCharactersOfItsCalendar() throws {
        let own = "ABCDEF01-2222-4333-8444-555566667777"
        let row: [String: Any] = ["id": calendarId + ":" + own, "calendarId": calendarId]
        let short = try XCTUnwrap(CalendarEvent.shortId(row))
        XCTAssertEqual(short, "6F1C:" + own)
        XCTAssertEqual(CalendarBridge.fullEventIds(short, calendarIds: ["0000AAAA", calendarId]), [calendarId + ":" + own])
        XCTAssertNil(CalendarEvent.shortId(["id": "elsewhere:1", "calendarId": calendarId]))
        XCTAssertEqual(CalendarBridge.fullEventIds(short, calendarIds: ["6F1C0000", calendarId]).count, 2, "both are tried")
        XCTAssertEqual(CalendarBridge.fullEventIds(own, calendarIds: [calendarId]), [])
    }

    func testANoteIdIsItsNumber() {
        let full = "x-coredata://9A7C1B40-0000-4000-8000-000000000000/ICNote/p1200"
        XCTAssertEqual(NoteInfo.shortId(["id": full]), "p1200")
        XCTAssertNil(NoteInfo.shortId(["id": "something else"]))
        let script = NotesBridge.buildDeleteScript(id: "p1200")
        XCTAssertTrue(script.contains("_notesWithId('p1200')"))
        XCTAssertTrue(script.contains(#"replace(/ICAccount\/p[0-9]+$/, 'ICNote/')"#), script)
        XCTAssertTrue(script.contains("id: _fullId"), "the answer names the full id")
    }

    func testAReminderAndAMemoIdAreShortenedOnlyInDefaultRows() throws {
        let memo = VoiceMemo(
            id: "ABCDEF01-2222-4333-8444-555566667777", title: "Idea", durationSeconds: 3, createdAt: Date(), filePath: "/tmp/a.m4a"
        )
        XCTAssertEqual(try render([memo])[0]["id"] as? String, "ABCDEF01-2222")
        XCTAssertEqual(try render([memo], fields: "id")[0]["id"] as? String, memo.id)
        XCTAssertEqual(try render([memo], fields: "all")[0]["id"] as? String, memo.id)
        XCTAssertNil(ReminderItem.shortId(["id": "not-a-uuid"]))
        XCTAssertGreaterThanOrEqual(13, IDPrefix.minimumMutatingLength)
    }
}
