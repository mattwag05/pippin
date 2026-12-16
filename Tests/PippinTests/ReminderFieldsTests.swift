import EventKit
@testable import PippinLib
import XCTest

final class ReminderFieldsTests: XCTestCase {
    func testDateOnlyDueIsAllDay() {
        let day = ReminderFields.dueComponents("2027-12-31")
        XCTAssertEqual(day?.day, 31)
        XCTAssertNil(day?.hour)
        XCTAssertEqual(ReminderFields.dueComponents("2027-12-31T00:00")?.hour, 0)
    }

    func testDueInTimeZone() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")
        XCTAssertEqual(ReminderFields.dueComponents("2027-01-01T09:00", timeZone: tokyo)?.hour, 9)
        XCTAssertEqual(ReminderFields.dueComponents("2027-01-01T09:00:00Z", timeZone: tokyo)?.hour, 18)
    }

    func testRecurrenceRoundTrips() {
        for text in [
            "daily", "weekly", "monthly", "yearly", "every 2 weeks", "every 6 months",
            "weekly on mon,thu", "monthly until 2027-06-01",
        ] {
            XCTAssertEqual(ReminderFields.recurrence(text).map(ReminderFields.formatRecurrence), text)
        }
        XCTAssertEqual(ReminderFields.recurrence("biweekly").map(ReminderFields.formatRecurrence), "every 2 weeks")
        XCTAssertEqual(
            ReminderFields.recurrence("weekdays").map(ReminderFields.formatRecurrence), "weekly on mon,tue,wed,thu,fri"
        )
    }

    func testUnsupportedRecurrenceIsRejected() {
        for text in ["hourly", "every 0 days", "monthly on mon", "weekly on mon,xyz", "weekly until soon"] {
            XCTAssertNil(ReminderFields.recurrence(text), text)
        }
    }

    func testCountEndsOnlyWhereAllowed() {
        for text in ["daily for 10 times", "every 2 weeks on mon,wed for 6 times", "yearly for 1 time"] {
            XCTAssertEqual(ReminderFields.recurrence(text, allowsCount: true).map(ReminderFields.formatRecurrence), text)
            XCTAssertNil(ReminderFields.recurrence(text), "a reminder rule takes no count: \(text)")
        }
        XCTAssertEqual(ReminderFields.recurrence("daily for 10 times", allowsCount: true)?.recurrenceEnd?.occurrenceCount, 10)
        for text in ["daily for 0 times", "daily for x times", "daily for 3 times until 2027-06-01", "daily until 2027-06-01 for 3 times"] {
            XCTAssertNil(ReminderFields.recurrence(text, allowsCount: true), text)
        }
    }

    func testAlertsRoundTrip() {
        for text in ["0m", "15m", "2h", "1d"] {
            XCTAssertEqual(ReminderFields.alarm(text).map(ReminderFields.formatAlarm), text)
        }
        XCTAssertNotNil(ReminderFields.alarm("2027-01-01T09:00")?.absoluteDate)
        XCTAssertNil(ReminderFields.alarm("2027-01-01"))
        XCTAssertNil(ReminderFields.alarm("soon"))
    }

    func testURLInNotes() {
        let url = "https://example.com/a"
        XCTAssertEqual(ReminderFields.notes(nil, replacingURL: nil, with: url), url)
        XCTAssertEqual(ReminderFields.notes("x", replacingURL: nil, with: url), "x\n" + url)
        XCTAssertEqual(ReminderFields.notes("x " + url, replacingURL: url, with: url), "x " + url)
        XCTAssertEqual(ReminderFields.notes("x\n" + url, replacingURL: url, with: "https://b.test"), "x\nhttps://b.test")
        XCTAssertNil(ReminderFields.notes(url, replacingURL: url, with: nil))
    }

    // MARK: - URL validation (pippin-bw8f)

    func testCreateRejectsURLLikeText() {
        XCTAssertThrowsError(try RemindersCommand.Create.parse(["t", "--url", "not a url"])) { error in
            XCTAssertTrue("\(error)".contains("--url"), "error should name --url: \(error)")
        }
    }

    func testEditRejectsSchemelessURL() {
        XCTAssertThrowsError(try RemindersCommand.Edit.parse(["id", "--url", "example.com/x"]))
    }

    func testEditAcceptsAbsoluteAndClearedURL() {
        XCTAssertNoThrow(try RemindersCommand.Edit.parse(["id", "--url", "https://example.com/x"]))
        XCTAssertNoThrow(try RemindersCommand.Edit.parse(["id", "--url", "none"]))
    }

    func testScheduleOptionValidation() {
        XCTAssertNoThrow(try RemindersCommand.Create.parse(["t", "--repeat", "weekly", "--alert", "1d", "--alert", "none"]))
        XCTAssertThrowsError(try RemindersCommand.Create.parse(["t", "--repeat", "hourly"]))
        XCTAssertThrowsError(try RemindersCommand.Create.parse(["t", "--latitude", "91"]))
        XCTAssertNoThrow(try RemindersCommand.Create.parse(["t", "--location", "x", "--latitude", "-1.5", "--longitude", "-122"]))
        XCTAssertThrowsError(try RemindersCommand.Create.parse(["t", "--location", "Home"]).schedule.extras(due: nil))
        XCTAssertThrowsError(try RemindersCommand.Create.parse(["t", "--latitude", "1"]).schedule.extras(due: nil))
        XCTAssertThrowsError(try RemindersCommand.Edit.parse(["id", "--notes", "a", "--append-notes", "b"]))
        XCTAssertNoThrow(try RemindersCommand.Edit.parse(["id", "--due", "none", "--url", ""]))
    }
}
