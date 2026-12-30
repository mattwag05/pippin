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

    // MARK: - pippin-jda4: the model's dates are not trusted

    private let today = parseCalendarDate("2026-12-24 10:00")! // a Thursday
    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func start(_ value: String, _ description: String) -> String {
        dayFormatter.string(from: SpokenTime(description, now: today).start(model: parseCalendarDate(value), fallback: today))
    }

    func testStartFallsOnTheStatedWeekday() {
        // "every Monday at 9am" came back as Sat 2026-12-26, six of six runs.
        XCTAssertEqual(start("2026-12-26T09:00:00", "every Monday at 9am"), "2026-12-28")
        XCTAssertEqual(start("2026-12-26T15:00:00", "every Tuesday and Thursday at 3pm"), "2026-12-24", "3pm today is still ahead")
        XCTAssertEqual(start("2026-12-26T09:00:00", "gym every Wednesday at 7am"), "2026-12-30")
    }

    func testNextFridayAndTomorrowAreWorkedOutFromToday() {
        // "standup next Friday at noon" came back as Mon Dec 28 or Tue Dec 29.
        XCTAssertEqual(start("2026-12-28T12:00:00", "standup next Friday at noon"), "2026-12-25")
        XCTAssertEqual(start("2026-12-30T12:00:00", "dentist next Friday at noon"), "2026-12-25")
        XCTAssertEqual(start("2026-12-26T15:00:00", "call mom tomorrow at 3pm"), "2026-12-25")
    }

    func testADateWithNoYearIsNeverInThePast() {
        // "call on January 14 at 3pm" came back as 2026-01-14, three of three.
        XCTAssertEqual(start("2026-01-14T15:00:00", "call on January 14 at 3pm"), "2027-01-14")
        XCTAssertEqual(start("2026-12-25T15:00:00", "call on December 25 at 3pm"), "2026-12-25")
        XCTAssertEqual(start("2026-01-14T15:00:00", "call on January 14 2027 at 3pm"), "2027-01-14")
    }

    func testTheClockTimeComesFromTheWords() {
        let nine = parseCalendarDate("2026-12-28 09:00")!
        XCTAssertEqual(start("2026-12-28T15:00:00", "standup every Monday at 9am"), dayFormatter.string(from: nine))
        XCTAssertEqual(moment("2026-12-28T09:00:00", "standup next Friday at noon"), "2026-12-25 12:00")
    }

    func testARepeatIsDroppedUnlessTheWordsStateOne() {
        XCTAssertNil(rule("daily", "standup next Friday at noon"), "invented daily repeat")
        XCTAssertNil(rule("weekly", "standup next Friday at noon"), "invented weekly repeat")
        XCTAssertNil(rule("daily", "dentist next Friday at noon"))
        XCTAssertNil(rule("monthly", "call on January 14 at 3pm"))
        XCTAssertEqual(rule("weekly on mon", "every Monday at 9am"), "weekly on mon")
        XCTAssertEqual(rule("weekly on tue,thu", "every Tuesday and Thursday at 3pm"), "weekly on tue,thu")
        XCTAssertEqual(rule("weekly", "standup Mondays at 9am"), "weekly")
        XCTAssertEqual(rule("monthly", "rent on the 1st of each month"), "monthly")
    }

    /// The start and, after "to", the end; `value` is what the model said.
    private func moment(_ value: String, _ description: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let spoken = SpokenTime(description, now: today)
        let start = spoken.start(model: parseCalendarDate(value), fallback: today)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let end = spoken.end(start: start).map { " to " + f.string(from: $0) } ?? ""
        return f.string(from: start) + end
    }

    /// Now is Thursday, December 24, 2026, 10:00. The model's answer is wrong
    /// in every row where the words settle the time.
    func testDaysAndTimesFromTheWords() {
        let copied = "2026-06-03T09:00:00"
        for (words, expected) in [
            ("standup next Friday at noon", "2026-12-25 12:00"),
            ("standup next Friday noon to 4pm", "2026-12-25 12:00 to 2026-12-25 16:00"),
            ("review Tuesday afternoon at 3pm", "2026-12-29 15:00"),
            ("lunch tomorrow 12-1pm", "2026-12-25 12:00 to 2026-12-25 13:00"),
            ("workshop Monday 11-2pm", "2026-12-28 11:00 to 2026-12-28 14:00"),
            ("shift Saturday 9am - 5pm", "2026-12-26 09:00 to 2026-12-26 17:00"),
            ("night shift Saturday 10pm to 6am", "2026-12-26 22:00 to 2026-12-27 06:00"),
            ("call on 2027-01-14 14:00-15:30", "2027-01-14 14:00 to 2027-01-14 15:30"),
            ("yoga Tuesday and Friday at 6pm", "2026-12-25 18:00"),
            ("dinner the day after tomorrow at 7:30 pm", "2026-12-26 19:30"),
            ("call Sam in 2 hours", "2026-12-24 12:00"),
            ("check the oven in half an hour", "2026-12-24 10:30"),
            ("dentist in 3 days at 8am", "2026-12-27 08:00"),
            ("follow-up in two weeks at 10 a.m.", "2027-01-07 10:00"),
            ("review of Monday's numbers tomorrow at 2pm", "2026-12-25 14:00"),
            ("review of Monday's numbers on Wednesday at 2pm", "2026-12-30 14:00"),
            ("standup every Monday at 9am until March 3", "2026-12-28 09:00"),
            ("standup every weekday at 9am", "2026-12-25 09:00"),
            ("walk the dog daily at 5pm", "2026-12-24 17:00"),
            ("lunch Thursday at 1pm", "2026-12-24 13:00"),
            ("breakfast Thursday at 8am", "2026-12-31 08:00"),
            ("sync Friday next week at 3pm", "2027-01-01 15:00"),
            ("massage a week from Friday at 3pm", "2027-01-01 15:00"),
            ("workshop Monday at 1pm for 90 minutes", "2026-12-28 13:00 to 2026-12-28 14:30"),
            ("workshop Monday at 1pm for two hours", "2026-12-28 13:00 to 2026-12-28 15:00"),
            ("30-minute call Monday at 1pm", "2026-12-28 13:00 to 2026-12-28 13:30"),
            ("party Saturday at 2pm at Lee's until 5pm", "2026-12-26 14:00 to 2026-12-26 17:00"),
            ("trip starts 3rd of February 2027 at 7am", "2027-02-03 07:00"),
            ("leap party on February 29 at 7pm", "2028-02-29 19:00"),
            ("we may 10x the budget, review Monday at 9am", "2026-12-28 09:00"),
            ("sit in the sun tomorrow at 1pm", "2026-12-25 13:00"),
            ("tomorrow's standup at 3pm", "2026-12-25 15:00"),
            ("Monday's meeting at 9am", "2026-12-28 09:00"),
            ("call on the 15th at 3pm", "2027-01-15 15:00"),
            ("pay rent by the 30th at 5pm", "2026-12-30 17:00"),
            ("flight on Friday at 9am for 1.5 hours", "2026-12-25 09:00 to 2026-12-25 10:30"),
            ("workshop on Friday at 9am for 1 hour 30 minutes", "2026-12-25 09:00 to 2026-12-25 10:30"),
            ("workshop on Friday at 9am for 2 hours and 15 minutes", "2026-12-25 09:00 to 2026-12-25 11:15"),
        ] {
            XCTAssertEqual(moment(copied, words), expected, words)
        }
    }

    func testTheModelsAnswerStandsWhereTheWordsLeaveItOpen() {
        XCTAssertEqual(moment("2026-12-28T15:00:00", "call Monday at 3"), "2026-12-28 15:00", "3 could be either half of the day")
        XCTAssertEqual(moment("2026-12-28T15:30:00", "call Monday at 3:30"), "2026-12-28 15:30")
        XCTAssertEqual(moment("2026-12-28T15:00:00", "call Monday from 3 to 4"), "2026-12-28 15:00 to 2026-12-28 16:00")
        XCTAssertEqual(moment("2027-01-04T09:00:00", "first Monday of January at 8am"), "2027-01-04 08:00")
        XCTAssertEqual(moment("2026-12-28T18:00:00", "dinner Monday evening"), "2026-12-28 18:00")
        XCTAssertEqual(moment("2027-10-14T15:00:00", "dentist in October at 3pm"), "2027-10-14 15:00")
    }

    func testDueDates() {
        func due(_ value: String?, _ words: String) -> String? { SmartCreateCleanup.due(value, description: words, now: today) }
        XCTAssertNil(due("2026-03-10T09:00:00", "buy milk"), "copied from the example")
        XCTAssertNil(due(nil, "buy milk tomorrow"))
        XCTAssertEqual(due("2026-12-25", "buy milk tomorrow"), "2026-12-25", "a plain day stays one")
        XCTAssertEqual(due("2026-12-25T00:00:00", "buy milk tomorrow"), "2026-12-25", "midnight is the model's way to say no time")
        XCTAssertEqual(due("2026-12-15T00:00:00", "call the bank on the 15th"), "2027-01-15")
        XCTAssertEqual(due("2026-03-10T09:00:00", "call the dentist next Tuesday at 9am"), "2026-12-29T09:00:00")
        XCTAssertEqual(due("2026-12-31T17:00:00", "send the report by the end of the month"), "2026-12-31T17:00:00")
        XCTAssertEqual(due("2026-12-24T09:00:00", "take the pie out in 45 minutes"), "2026-12-24T10:45:00")
        XCTAssertEqual(due("2026-12-24T18:00:00", "call Mom this evening"), "2026-12-24T18:00:00")
    }

    func testMadeUpPlacesAndFullDayNames() {
        XCTAssertNil(SmartCreateCleanup.location("The Studio", description: "standup with the team"))
        XCTAssertEqual(SmartCreateCleanup.location("The Studio", description: "recording at the studio"), "The Studio")
        XCTAssertEqual(rule("weekly on tuesday,thu", "yoga Tuesdays and Thursdays at 6pm"), "weekly on tue,thu")
        XCTAssertTrue(SmartCreateCleanup.namesTwoDays("conference Monday the 5th to Friday the 9th"))
        XCTAssertTrue(SmartCreateCleanup.namesTwoDays("trip January 5 to 8"))
        XCTAssertFalse(SmartCreateCleanup.namesTwoDays("lunch from 12 to 1pm"))
        XCTAssertFalse(SmartCreateCleanup.namesTwoDays("shift 9:00 to 17:00"))
    }

    func testAThursAbbreviationIsNotARepeat() {
        XCTAssertNil(rule("weekly", "dinner Thurs at 6pm"))
        XCTAssertEqual(rule("weekly on thu", "dinner Thursdays at 6pm"), "weekly on thu")
    }

    /// What reading the code by hand turned up in the last review.
    func testLastReviewsSentences() throws {
        let now = try XCTUnwrap(parseCalendarDate("2026-12-24T10:00:00")) // a Thursday
        func day(_ text: String) -> String? { SpokenTime(text, now: now).day.map(formatEventDay) }
        XCTAssertEqual(day("lunch next Friday the 15th"), "2027-01-15")
        XCTAssertEqual(day("lunch next Friday"), "2026-12-25")
        XCTAssertEqual(day("call the bank on the 15th at 3pm"), "2027-01-15")

        XCTAssertNil(SmartCreateCleanup.due("2026-12-25T09:00:00", description: "order 2nd pair of glasses", now: now))
        XCTAssertNotNil(SmartCreateCleanup.due("2027-01-15T09:00:00", description: "dentist 15th at 3pm", now: now))

        XCTAssertEqual(SmartCreateCleanup.grammar("every other tuesday"), "biweekly on tue")
        XCTAssertEqual(SmartCreateCleanup.grammar("every tuesday"), "weekly on tue")
        XCTAssertEqual(SmartCreateCleanup.repeatRule("every other tuesday", description: "yoga every other Tuesday at 6pm", start: now), "biweekly on tue")

        XCTAssertNil(SmartCreateCleanup.location("At Noon Cafe", description: "lunch at noon"))
        XCTAssertEqual(SmartCreateCleanup.location("Joe's Cafe", description: "lunch at noon at Joe's"), "Joe's Cafe")
    }
}
