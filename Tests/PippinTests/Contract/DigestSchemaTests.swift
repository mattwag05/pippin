import Foundation
@testable import PippinLib
import XCTest

/// Encoded digest payloads checked against the checked-in schema (pippin-dr6w).
/// Calendar alerts sit five levels down in a digest, deeper than in any other
/// tool, so each kind of alert is written out here instead of sampled.
final class DigestSchemaTests: XCTestCase {
    private static let calendarAlerts: [(name: String, alert: CalendarAlert)] = [
        ("before the start", CalendarAlert(type: "relative", offsetSeconds: -900, display: "15 minutes before")),
        ("at the start", CalendarAlert(type: "relative", offsetSeconds: 0, display: "at event time")),
        ("after the start", CalendarAlert(type: "relative", offsetSeconds: 600, display: "10 minutes after")),
        ("absolute", CalendarAlert(type: "absolute", date: "2030-01-02T08:00:00Z", display: "at 2030-01-02T08:00:00Z")),
        ("location", CalendarAlert(type: "location", proximity: "enter", display: "on arriving at Sample Place")),
    ]

    private static func event(alerts: [CalendarAlert]?, attendees: [Attendee]? = nil) -> CalendarEvent {
        CalendarEvent(
            id: "event-1", calendarId: "cal-1", calendarTitle: "Sample", title: "Sample event",
            startDate: "2030-01-02T09:00:00Z", endDate: "2030-01-02T10:00:00Z", isAllDay: false,
            attendees: attendees, alerts: alerts
        )
    }

    private static func reminder(alerts: [String]?) -> ReminderItem {
        ReminderItem(id: "rem-1", listId: "list-1", listTitle: "Sample", title: "Sample reminder", alerts: alerts)
    }

    private static func digest(
        today: [CalendarEvent] = [], upcoming: [CalendarEvent] = [],
        dueToday: [ReminderItem] = [], overdue: [ReminderItem] = [],
        accounts: [DigestPayload.AccountSummary] = []
    ) throws -> JSONValue {
        try SchemaGoldenTests.encoded(DigestPayload(
            generatedAt: "2030-01-02T07:00:00Z",
            mail: .init(totalUnread: 0, perAccount: accounts),
            calendar: .init(today: today, upcoming: upcoming),
            reminders: .init(dueToday: dueToday, overdue: overdue),
            notes: .init(recent: []),
            warnings: []
        ))
    }

    private func assertFits(_ value: JSONValue, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let errors = try JSONSchema.errors(value, SchemaFiles.load("tools/digest.output.schema.json"))
        XCTAssertTrue(errors.isEmpty, "\(label): \(errors.joined(separator: "; "))", file: file, line: line)
    }

    func testEveryKindOfCalendarAlertFits() throws {
        for (name, alert) in Self.calendarAlerts {
            let event = Self.event(alerts: [alert])
            try assertFits(Self.digest(today: [event]), "today, \(name)")
            try assertFits(Self.digest(upcoming: [event]), "upcoming, \(name)")
        }
        let all = Self.event(alerts: Self.calendarAlerts.map(\.alert))
        try assertFits(Self.digest(today: [all], upcoming: [all]), "every kind on one event")
    }

    func testEventWithoutAlertsFitsAndOmitsTheKey() throws {
        let value = try Self.digest(today: [Self.event(alerts: nil)], upcoming: [Self.event(alerts: nil)])
        for section in ["today", "upcoming"] {
            let event = try XCTUnwrap(value["calendar"]?[section]?.arrayValue?.first)
            XCTAssertNil(event["alerts"], section)
        }
        try assertFits(value, "no alerts key")
        try assertFits(Self.digest(today: [Self.event(alerts: [])], upcoming: [Self.event(alerts: [])]), "empty alerts")
    }

    // The other optional fields nested as deep as an alert's.

    func testAttendeeWithoutNameOrEmailFits() throws {
        let event = Self.event(alerts: nil, attendees: [
            Attendee(name: nil, email: "a@example.com", status: "accepted"),
            Attendee(name: "Sample Person", email: nil, status: "pending"),
        ])
        try assertFits(Self.digest(today: [event], upcoming: [event]), "attendees")
    }

    func testReminderLocationWithoutCoordinatesFits() throws {
        let reminder = ReminderItem(
            id: "rem-1", listId: "list-1", listTitle: "Sample", title: "Sample reminder",
            location: ReminderLocation(title: "Sample Place", latitude: nil, longitude: nil, radius: 100, on: "arrive")
        )
        try assertFits(Self.digest(dueToday: [reminder], overdue: [reminder]), "reminder location")
    }

    func testMailAttachmentThatWasNotSavedFits() throws {
        let message = MailMessage(
            id: "a||INBOX||1", account: "a@example.com", mailbox: "INBOX", subject: "Sample", from: "b@example.com",
            to: ["a@example.com"], date: "2030-01-02T06:00:00Z", read: false,
            attachments: [Attachment(name: "sample.pdf", mimeType: "application/pdf", size: 1)]
        )
        let account = DigestPayload.AccountSummary(account: "a@example.com", unread: 1, topMessages: [message])
        try assertFits(Self.digest(accounts: [account]), "mail attachment")
    }

    func testReminderAlertsStayStrings() throws {
        let reminder = Self.reminder(alerts: ["15 minutes before"])
        let value = try Self.digest(
            dueToday: [reminder, Self.reminder(alerts: nil)], overdue: [reminder, Self.reminder(alerts: nil)]
        )
        for section in ["dueToday", "overdue"] {
            let rows = try XCTUnwrap(value["reminders"]?[section]?.arrayValue)
            XCTAssertEqual(rows[0]["alerts"], .array([.string("15 minutes before")]), section)
            XCTAssertNil(rows[1]["alerts"], section)
        }
        try assertFits(value, "reminder alerts")
    }

    /// The schema still tells the two alert shapes apart.
    func testSchemaRefusesTheOtherAlertShape() throws {
        let schema = try SchemaFiles.load("tools/digest.output.schema.json")
        func alerts(_ section: String, _ rows: String) -> JSONValue? {
            schema["properties"]?[section]?["properties"]?[rows]?["items"]?["properties"]?["alerts"]
        }
        let object = try JSONValue.array([SchemaGoldenTests.encoded(Self.calendarAlerts[0].alert)])
        let string = JSONValue.array([.string("15 minutes before")])
        let noDisplay = JSONValue.array([.object(["type": .string("relative"), "offsetSeconds": .int(-900)])])
        for rows in ["today", "upcoming"] {
            let calendar = try XCTUnwrap(alerts("calendar", rows))
            XCTAssertEqual(JSONSchema.errors(object, calendar), [], rows)
            XCTAssertFalse(JSONSchema.errors(string, calendar).isEmpty, "calendar.\(rows) accepts a string alert")
            XCTAssertFalse(JSONSchema.errors(noDisplay, calendar).isEmpty, "calendar.\(rows) accepts an alert without display")
        }
        for rows in ["dueToday", "overdue"] {
            let reminders = try XCTUnwrap(alerts("reminders", rows))
            XCTAssertEqual(JSONSchema.errors(string, reminders), [], rows)
            XCTAssertFalse(JSONSchema.errors(object, reminders).isEmpty, "reminders.\(rows) accepts an object alert")
        }
    }
}
