@testable import PippinLib
import XCTest

/// pippin-v7nt: the on-device model copied the prompt's example repeat
/// ("weekly on mon,wed until 2026-06-30") into "every Monday" asks.
final class SmartCreateCleanupTests: XCTestCase {
    private let start = parseCalendarDate("2027-01-04 09:00")!

    private func rule(_ value: String?, _ description: String) -> String? {
        SmartCreateCleanup.repeatRule(value, description: description, start: start)
    }

    func testTheLiveTestCaseKeepsOnlyWhatWasSaid() {
        let said = "standup every Monday at 9am starting January 4 2027"
        XCTAssertEqual(rule("weekly on mon,wed until 2026-06-30", said), "weekly on mon")
        XCTAssertEqual(rule("weekly on mon,wed until 2026-12-31", said), "weekly on mon")
    }

    func testStatedPartsAreKept() {
        XCTAssertEqual(rule("weekly on mon,wed until 2027-06-30", "standup Mondays and Wednesdays at 9 until the end of June"),
                       "weekly on mon,wed until 2027-06-30")
        XCTAssertEqual(rule("weekly on tue,thu for 8 times", "yoga tue and thurs at 6pm, 8 classes"), "weekly on tue,thu for 8 times")
        XCTAssertEqual(rule("every 2 weeks on sat for 6 times", "piano every other Saturday, six lessons"),
                       "every 2 weeks on sat for 6 times")
        XCTAssertEqual(rule("daily", "walk the dog daily at 7"), "daily")
    }

    func testUnsaidOrImpossibleEndsAreDropped() {
        XCTAssertEqual(rule("weekly for 4 times", "team lunch every Friday"), "weekly", "no count was said")
        XCTAssertEqual(rule("weekly until 2026-12-01", "gym every week until December"), "weekly", "ends before the start")
        XCTAssertEqual(rule("weekly on fri until 2027-03-01", "team lunch every Friday"), "weekly on fri", "no end word")
    }

    func testAllUnsaidDaysLeaveThePlainFrequency() {
        XCTAssertEqual(rule("weekly on mon,wed", "weekly review with Sam"), "weekly")
        XCTAssertNotNil(ReminderFields.recurrence(rule("weekly on mon,wed", "weekly review with Sam") ?? "", allowsCount: true))
    }

    /// After the prompt fix the on-device model answered "every mon" (Dec 20 live run).
    func testModelPhrasingsBecomeTheGrammar() {
        let said = "standup every Monday and Wednesday at 9am"
        XCTAssertEqual(rule("every mon", said), "weekly on mon")
        XCTAssertEqual(rule("every wednesday and monday", said), "weekly on mon,wed")
        XCTAssertEqual(rule("every day", "stretch every day"), "daily")
        XCTAssertEqual(rule("every weekday", "standup every weekday"), "weekdays")
        XCTAssertEqual(rule("every 2 weeks", "every other week"), "every 2 weeks")
        for phrasing in ["every mon", "every wednesday and monday", "every day", "every weekday"] {
            XCTAssertNotNil(ReminderFields.recurrence(rule(phrasing, said) ?? "", allowsCount: true), phrasing)
        }
    }

    /// Dec 20 live run with the first prompt fix: "every Tuesday and Thursday
    /// ... for 8 weeks" came back as "every 2 weeks on tue,thu for 8 times".
    func testUnsaidIntervalsAndSpansAreCorrected() {
        XCTAssertEqual(rule("every 2 weeks on tue,thu for 8 times", "yoga every Tuesday and Thursday at 6pm for 8 weeks starting January 5 2027"),
                       "weekly on tue,thu until 2027-02-28")
        XCTAssertEqual(rule("weekdays", "yoga every Tuesday and Thursday at 6pm for 8 weeks"), "weekly on tue,thu until 2027-02-28",
                       "the second live answer to the same ask")
        XCTAssertEqual(rule("weekdays", "standup every weekday"), "weekdays")
        XCTAssertEqual(rule("weekly", "gym every week starting in 2 weeks"), "weekly", "not a 'for N weeks' span")
        XCTAssertEqual(rule("biweekly on fri", "lunch every Friday"), "weekly on fri")
        XCTAssertEqual(rule("biweekly on fri", "lunch every other Friday"), "biweekly on fri")
        XCTAssertEqual(rule("every 3 days", "water the plants every 3 days"), "every 3 days")
        XCTAssertEqual(rule("monthly for 6 times", "book club monthly, six meetings"), "monthly for 6 times")
    }

    func testSpelledOutNullsBecomeNil() {
        XCTAssertNil(rule("null", "coffee tomorrow"))
        XCTAssertNil(SmartCreateCleanup.text("null"))
        XCTAssertNil(SmartCreateCleanup.text(" None "))
        XCTAssertNil(SmartCreateCleanup.text("unknown"), "seen as a location in the Dec 20 live run")
        XCTAssertNil(SmartCreateCleanup.text(""))
        XCTAssertEqual(SmartCreateCleanup.text(" Room 4 "), "Room 4")
    }

    func testALocationTheDescriptionNeverMentionsIsDropped() {
        XCTAssertNil(SmartCreateCleanup.location("Studio A", description: "standup every Monday at 9am"))
        XCTAssertEqual(SmartCreateCleanup.location("Blue Bottle Coffee", description: "coffee with Alice at blue bottle"),
                       "Blue Bottle Coffee")
        XCTAssertNil(SmartCreateCleanup.location("unknown", description: "lunch somewhere unknown"))
    }

    func testNotesThatOnlyRestateTheRepeatAreDropped() {
        XCTAssertNil(SmartCreateCleanup.notes("every Monday", repeats: true))
        XCTAssertNil(SmartCreateCleanup.notes("Mondays at 9am", repeats: true))
        XCTAssertEqual(SmartCreateCleanup.notes("bring the slides", repeats: true), "bring the slides")
        XCTAssertEqual(SmartCreateCleanup.notes("every Monday", repeats: false), "every Monday",
                       "a one-off event keeps its notes as given")
    }

    func testThePromptNoLongerOffersTheCopiedExample() {
        let prompt = BuiltInTemplates.smartCreateCalendar.content
        XCTAssertFalse(prompt.contains("weekly on mon,wed until 2026-06-30"))
        XCTAssertTrue(prompt.contains("Never copy them from the examples"))
    }
}
