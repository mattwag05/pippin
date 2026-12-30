import EventKit
@testable import PippinLib
import XCTest

/// Tests for ArgumentParser `validate()` logic in CalendarCommand subcommands.
final class CalendarCommandTests: XCTestCase {
    // MARK: - Soft-timeout surfacing (pippin-mgg)

    func testTimedOutWarningsPresentWhenTimedOut() {
        let warnings = CalendarCommand.timedOutWarnings(true)
        XCTAssertEqual(warnings, [CalendarCommand.timedOutHint])
    }

    func testTimedOutWarningsNilWhenNotTimedOut() {
        XCTAssertNil(CalendarCommand.timedOutWarnings(false))
    }

    func testTimedOutHintIsActionable() {
        // The hint must name the 15s cap and a way to narrow the query, so an
        // agent/user knows the result is partial and how to get a complete one.
        XCTAssertTrue(CalendarCommand.timedOutHint.contains("15s"))
        XCTAssertTrue(CalendarCommand.timedOutHint.contains("partial results"))
    }

    // MARK: - Create: required flags

    func testCreateMissingTitleFails() {
        // --title is required (no default value)
        XCTAssertThrowsError(try CalendarCommand.Create.parse(["--start", "2026-03-07"]))
    }

    func testCreateMissingStartFails() {
        // --start is required
        XCTAssertThrowsError(try CalendarCommand.Create.parse(["--title", "Meeting"]))
    }

    func testCreateInvalidStartFails() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Test", "--start", "not-a-date",
        ]))
    }

    func testCreateInvalidEndFails() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Test", "--start", "2026-03-07T10:00:00", "--end", "invalid",
        ]))
    }

    func testCreateValidMinimalPasses() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Test", "--start", "2026-03-07",
        ]))
    }

    func testCreateValidISOStartPasses() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07T10:00:00",
        ]))
    }

    func testCreateValidISOWithEndPasses() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting",
            "--start", "2026-03-07T10:00:00",
            "--end", "2026-03-07T11:00:00",
        ]))
    }

    func testCreateAllDayFlagSetsToTrue() throws {
        let cmd = try CalendarCommand.Create.parse([
            "--title", "Holiday", "--start", "2026-03-07", "--all-day",
        ])
        XCTAssertTrue(cmd.allDay)
    }

    func testCreateDefaultsAllDayFalse() throws {
        let cmd = try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07",
        ])
        XCTAssertFalse(cmd.allDay)
    }

    func testCreateAcceptsOptionalFields() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting",
            "--start", "2026-03-07T10:00:00",
            "--end", "2026-03-07T11:00:00",
            "--location", "Room A",
            "--notes", "Bring notes",
            "--url", "https://example.com",
            "--format", "agent",
        ]))
    }

    // MARK: - URL validation (pippin-bw8f)

    func testCreateRejectsURLLikeText() {
        // `URL(string: "not a url")` percent-encodes the spaces and succeeds, so
        // EventKit stored "not%20a%20url" on a create that reported ok.
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--url", "not a url",
        ])) { error in
            XCTAssertTrue("\(error)".contains("--url"), "error should name --url: \(error)")
        }
    }

    func testCreateRejectsSchemelessURL() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--url", "example.com/event",
        ]))
    }

    func testCreateRejectsHttpURLWithoutHost() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--url", "https://",
        ]))
    }

    func testCreateAcceptsAbsoluteURLs() {
        // Any scheme with something after it passes: Pippin stores the string it
        // is given, so mailto:, tel: and app links are as legitimate as https:.
        for url in [
            "https://example.com/event",
            "http://localhost:8080/x",
            "mailto:person@example.com",
            "tel:+15555550100",
            "zoomus://zoom.us/join?confno=123",
        ] {
            XCTAssertNoThrow(
                try CalendarCommand.Create.parse([
                    "--title", "Meeting", "--start", "2026-03-07", "--url", url,
                ]),
                "should accept \(url)"
            )
        }
    }

    func testEditRejectsURLLikeText() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["some-event-id", "--url", "not a url"])) { error in
            XCTAssertTrue("\(error)".contains("--url"), "error should name --url: \(error)")
        }
    }

    func testEditAcceptsAbsoluteURL() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse([
            "some-event-id", "--url", "https://example.com/event",
        ]))
    }

    func testEditAcceptsNoneForURL() throws {
        let parsed = try CalendarCommand.Edit.parse(["some-event-id", "--url", "none"])
        XCTAssertEqual(parsed.url, "none")
        XCTAssertTrue(try ReminderFields.clears(XCTUnwrap(parsed.url)))
    }

    func testEditAcceptsNoneForLocationAndNotes() throws {
        let parsed = try CalendarCommand.Edit.parse([
            "some-event-id", "--location", "none", "--notes", "none",
        ])
        XCTAssertEqual(parsed.location, "none")
        XCTAssertEqual(parsed.notes, "none")
    }

    func testCreateAcceptsNoneForURL() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--url", "none",
        ]))
    }

    // MARK: - Delete: --force required

    func testDeleteWithoutForceFails() {
        XCTAssertThrowsError(try CalendarCommand.Delete.parse(["some-event-id"]))
    }

    func testDeleteWithForcePasses() {
        XCTAssertNoThrow(try CalendarCommand.Delete.parse(["some-event-id", "--force"]))
    }

    func testDeleteWithForceAndAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.Delete.parse([
            "some-event-id", "--force", "--format", "agent",
        ]))
    }

    // MARK: - Events: date validation

    func testEventsInvalidFromFails() {
        XCTAssertThrowsError(try CalendarCommand.Events.parse(["--from", "not-a-date"]))
    }

    func testEventsInvalidToFails() {
        XCTAssertThrowsError(try CalendarCommand.Events.parse(["--to", "not-a-date"]))
    }

    func testEventsValidFromToPasses() {
        XCTAssertNoThrow(try CalendarCommand.Events.parse([
            "--from", "2026-03-07", "--to", "2026-03-08",
        ]))
    }

    func testEventsValidISOFromTo() {
        XCTAssertNoThrow(try CalendarCommand.Events.parse([
            "--from", "2026-03-07T00:00:00", "--to", "2026-03-07T23:59:59",
        ]))
    }

    func testEventsDefaultLimit() throws {
        let cmd = try CalendarCommand.Events.parse([])
        XCTAssertEqual(cmd.limit, 50)
    }

    func testEventsCustomLimit() throws {
        let cmd = try CalendarCommand.Events.parse(["--limit", "10"])
        XCTAssertEqual(cmd.limit, 10)
    }

    func testEventsZeroLimitFails() {
        XCTAssertThrowsError(try CalendarCommand.Events.parse(["--limit", "0"]))
    }

    func testEventsNoArgsUsesDefaults() {
        XCTAssertNoThrow(try CalendarCommand.Events.parse([]))
    }

    // MARK: - Events pagination flags (pippin-gb3)

    func testEventsParsesPageSize() throws {
        let cmd = try CalendarCommand.Events.parse(["--page-size", "8"])
        XCTAssertEqual(cmd.pagination.pageSize, 8)
        XCTAssertTrue(cmd.pagination.isActive)
    }

    func testEventsParsesCursor() throws {
        let token = try Pagination.encode(Cursor(offset: 16, filterHash: "abcd1234"))
        let cmd = try CalendarCommand.Events.parse(["--cursor", token])
        XCTAssertEqual(cmd.pagination.cursor, token)
    }

    func testEventsPaginationInactiveByDefault() throws {
        let cmd = try CalendarCommand.Events.parse([])
        XCTAssertFalse(cmd.pagination.isActive)
    }

    // MARK: - Upcoming pagination flags (pippin-a9m)

    func testUpcomingParsesPageSize() throws {
        let cmd = try CalendarCommand.Upcoming.parse(["--page-size", "9"])
        XCTAssertEqual(cmd.pagination.pageSize, 9)
        XCTAssertTrue(cmd.pagination.isActive)
    }

    func testUpcomingParsesCursor() throws {
        let token = try Pagination.encode(Cursor(offset: 9, filterHash: "upcoming-hash"))
        let cmd = try CalendarCommand.Upcoming.parse(["--cursor", token])
        XCTAssertEqual(cmd.pagination.cursor, token)
    }

    func testUpcomingPaginationInactiveByDefault() throws {
        let cmd = try CalendarCommand.Upcoming.parse([])
        XCTAssertFalse(cmd.pagination.isActive)
    }

    func testUpcomingLimitZeroFails() {
        XCTAssertThrowsError(try CalendarCommand.Upcoming.parse(["--limit", "0"]))
    }

    // MARK: - Edit: argument validation

    func testEditRequiresId() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse([]))
    }

    func testEditIdOnlyPasses() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["event-id"]))
    }

    func testEditInvalidStartFails() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["event-id", "--start", "bad-date"]))
    }

    func testEditInvalidEndFails() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["event-id", "--end", "bad-date"]))
    }

    func testEditValidFieldsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse([
            "event-id",
            "--title", "Updated",
            "--start", "2026-03-07T10:00:00",
            "--end", "2026-03-07T11:00:00",
        ]))
    }

    // MARK: - Agenda: days validation

    func testAgendaZeroDaysFails() {
        XCTAssertThrowsError(try CalendarCommand.Agenda.parse(["--days", "0"]))
    }

    func testAgendaEightDaysFails() {
        XCTAssertThrowsError(try CalendarCommand.Agenda.parse(["--days", "8"]))
    }

    func testAgendaSevenDaysPasses() {
        XCTAssertNoThrow(try CalendarCommand.Agenda.parse(["--days", "7"]))
    }

    func testAgendaOneDayPasses() {
        XCTAssertNoThrow(try CalendarCommand.Agenda.parse(["--days", "1"]))
    }

    func testAgendaDefaultDays() throws {
        let cmd = try CalendarCommand.Agenda.parse([])
        XCTAssertEqual(cmd.days, 1)
    }

    func testAgendaNoArgsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Agenda.parse([]))
    }

    // MARK: - Output format

    func testEventsAcceptsAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.Events.parse(["--format", "agent"]))
    }

    func testListAcceptsAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.ListCalendars.parse(["--format", "agent"]))
    }

    func testShowRequiresId() {
        XCTAssertThrowsError(try CalendarCommand.Show.parse([]))
    }

    func testShowWithIdPasses() {
        XCTAssertNoThrow(try CalendarCommand.Show.parse(["some-event-id"]))
    }

    func testShowAcceptsAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.Show.parse(["event-id", "--format", "agent"]))
    }

    func testAgendaAcceptsAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.Agenda.parse(["--format", "agent"]))
    }

    // MARK: - Edit: --span flag

    func testEditSpanDefaultThis() throws {
        let cmd = try CalendarCommand.Edit.parse(["event-id"])
        XCTAssertEqual(cmd.span, "this")
    }

    func testEditSpanFuturePasses() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["event-id", "--span", "future"]))
    }

    func testEditSpanInvalidFails() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["event-id", "--span", "both"]))
    }

    // MARK: - Delete: --span flag

    func testDeleteSpanDefaultThis() throws {
        let cmd = try CalendarCommand.Delete.parse(["event-id", "--force"])
        XCTAssertEqual(cmd.span, "this")
    }

    func testDeleteSpanFuturePasses() {
        XCTAssertNoThrow(try CalendarCommand.Delete.parse(["event-id", "--force", "--span", "future"]))
    }

    // MARK: - Create: --alert flag

    func testCreateAlertValidPasses() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--alert", "15m",
        ]))
    }

    func testCreateAlertHoursPasses() {
        XCTAssertNoThrow(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--alert", "1h",
        ]))
    }

    func testCreateAlertInvalidFails() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--alert", "15x",
        ]))
    }

    // MARK: - Create: --alert is repeatable (pippin-v8xx)

    func testCreateAlertRepeatedParsesEveryValue() throws {
        let cmd = try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07",
            "--alert", "15m", "--alert", "1d",
        ])
        XCTAssertEqual(cmd.alert, ["15m", "1d"])
    }

    func testCreateAlertNonePasses() throws {
        let cmd = try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07", "--alert", "none",
        ])
        XCTAssertEqual(cmd.alert, ["none"])
    }

    func testCreateAlertOneInvalidAmongRepeatsFails() {
        XCTAssertThrowsError(try CalendarCommand.Create.parse([
            "--title", "Meeting", "--start", "2026-03-07",
            "--alert", "15m", "--alert", "15x",
        ]))
    }

    // MARK: - Edit: --alert flag

    func testEditAlertValidPasses() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["event-id", "--alert", "1h"]))
    }

    func testEditAlertInvalidFails() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["event-id", "--alert", "bad"]))
    }

    func testEditAlertRepeatedParsesEveryValue() throws {
        let cmd = try CalendarCommand.Edit.parse([
            "event-id", "--alert", "15m", "--alert", "90m", "--alert", "1d",
        ])
        XCTAssertEqual(cmd.alert, ["15m", "90m", "1d"])
    }

    func testEditAlertNonePasses() throws {
        let cmd = try CalendarCommand.Edit.parse(["event-id", "--alert", "none"])
        XCTAssertEqual(cmd.alert, ["none"])
    }

    // MARK: - Edit: --all-day / --no-all-day

    // MARK: - Repeat rules (pippin-1rm7)

    func testCreateRepeatIsValidated() {
        let base = ["--title", "T", "--start", "2027-01-04"]
        for rule in ["weekly on mon,wed", "every 2 weeks until 2027-06-01", "daily for 10 times", "none"] {
            XCTAssertNoThrow(try CalendarCommand.Create.parse(base + ["--repeat", rule]), rule)
        }
        for rule in ["hourly", "monthly on mon", "daily for 0 times"] {
            XCTAssertThrowsError(try CalendarCommand.Create.parse(base + ["--repeat", rule]), rule)
        }
    }

    func testSetRecurrenceReplacesClearsAndRefusesARuleThatEndsFirst() throws {
        let event = EKEvent(eventStore: EKEventStore())
        event.startDate = try XCTUnwrap(parseCalendarDate("2027-01-04 09:00"))
        try CalendarBridge.setRecurrence("daily until 2027-01-04", on: event)
        try CalendarBridge.setRecurrence("weekly on mon,wed for 4 times", on: event)
        XCTAssertEqual(event.recurrenceRules?.map(ReminderFields.formatRecurrence), ["weekly on mon,wed for 4 times"])
        XCTAssertThrowsError(try CalendarBridge.setRecurrence("daily until 2027-01-03", on: event))
        XCTAssertThrowsError(try CalendarBridge.setRecurrence("hourly", on: event))
        XCTAssertEqual(event.recurrenceRules?.count, 1, "a refused rule leaves the old one")
        try CalendarBridge.setRecurrence("none", on: event)
        XCTAssertEqual(event.recurrenceRules ?? [], [])
    }

    /// pippin-9t40: a new event already carries its calendar's default alert,
    /// so `--alert none` and `--alert 15m` on create must replace it.
    func testApplyAlertsReplacesTheCalendarDefault() {
        func withDefaultAlert() -> EKEvent {
            let event = EKEvent(eventStore: EKEventStore())
            event.addAlarm(EKAlarm(relativeOffset: -1800))
            return event
        }
        let cleared = withDefaultAlert()
        CalendarBridge.applyAlerts(parseAlertOffsets(["none"]), to: cleared)
        XCTAssertEqual(cleared.alarms ?? [], [])

        let replaced = withDefaultAlert()
        CalendarBridge.applyAlerts(parseAlertOffsets(["15m", "1h"]), to: replaced)
        // EventKit does not keep alarm order.
        XCTAssertEqual(replaced.alarms?.map(\.relativeOffset).sorted(), [-3600, -900])

        let untouched = withDefaultAlert()
        CalendarBridge.applyAlerts(parseAlertOffsets([]), to: untouched)
        XCTAssertEqual(untouched.alarms?.map(\.relativeOffset), [-1800], "no --alert leaves the default alone")
    }

    func testEditRepeatNeedsMoreThanOneOccurrence() {
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["id", "--repeat", "weekly"]))
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["id", "--repeat", "none", "--span", "all"]))
        XCTAssertNoThrow(try CalendarCommand.Edit.parse(["id", "--repeat", "weekly", "--span", "future", "--occurrence", "2027-01-04"]))
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["id", "--repeat", "weekly", "--occurrence", "2027-01-04"]))
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["id", "--repeat", "hourly"]))
    }

    func testEditAllDayFlagPasses() throws {
        let cmd = try CalendarCommand.Edit.parse(["event-id", "--all-day"])
        XCTAssertTrue(cmd.allDay)
        XCTAssertFalse(cmd.noAllDay)
    }

    func testEditNoAllDayFlagPasses() throws {
        let cmd = try CalendarCommand.Edit.parse(["event-id", "--no-all-day"])
        XCTAssertFalse(cmd.allDay)
        XCTAssertTrue(cmd.noAllDay)
    }

    func testEditAllDayAndNoAllDayFails() {
        XCTAssertThrowsError(try CalendarCommand.Edit.parse(["event-id", "--all-day", "--no-all-day"]))
    }

    func testEditNoAllDayFlagsDefaultFalse() throws {
        let cmd = try CalendarCommand.Edit.parse(["event-id"])
        XCTAssertFalse(cmd.allDay)
        XCTAssertFalse(cmd.noAllDay)
    }

    // MARK: - Events: --calendar-name

    func testEventsCalendarNamePasses() {
        XCTAssertNoThrow(try CalendarCommand.Events.parse(["--calendar-name", "Personal"]))
    }

    func testEventsCalendarAndCalendarNameFails() {
        XCTAssertThrowsError(try CalendarCommand.Events.parse([
            "--calendar", "cal-id", "--calendar-name", "Personal",
        ]))
    }

    // MARK: - Search subcommand

    func testSearchRequiresQuery() {
        XCTAssertThrowsError(try CalendarCommand.Search.parse([]))
    }

    func testSearchValidQueryPasses() {
        XCTAssertNoThrow(try CalendarCommand.Search.parse(["--query", "meeting"]))
    }

    func testSearchInvalidFromFails() {
        XCTAssertThrowsError(try CalendarCommand.Search.parse(["--query", "x", "--from", "bad-date"]))
    }

    func testSearchInvalidToFails() {
        XCTAssertThrowsError(try CalendarCommand.Search.parse(["--query", "x", "--to", "bad-date"]))
    }

    func testSearchZeroLimitFails() {
        XCTAssertThrowsError(try CalendarCommand.Search.parse(["--query", "x", "--limit", "0"]))
    }

    // pippin-yux: search now inherits --fields via OutputOptions.
    func testSearchAcceptsFields() throws {
        let cmd = try CalendarCommand.Search.parse(["--query", "x", "--fields", "id,title"])
        XCTAssertEqual(cmd.output.fields, "id,title")
    }

    func testSearchDefaultLimit() throws {
        let cmd = try CalendarCommand.Search.parse(["--query", "x"])
        XCTAssertEqual(cmd.limit, 50)
    }

    func testSearchWithCalendarName() {
        XCTAssertNoThrow(try CalendarCommand.Search.parse(["--query", "meeting", "--calendar-name", "Work"]))
    }

    func testSearchAgentFormat() {
        XCTAssertNoThrow(try CalendarCommand.Search.parse(["--query", "x", "--format", "agent"]))
    }

    func testSearchValidRangesPasses() {
        XCTAssertNoThrow(try CalendarCommand.Search.parse([
            "--query", "standup",
            "--from", "2026-01-01",
            "--to", "2026-12-31",
        ]))
    }

    // MARK: - Today subcommand

    func testTodayCommandName() {
        XCTAssertEqual(CalendarCommand.Today.configuration.commandName, "today")
    }

    func testTodayNoArgsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Today.parse([]))
    }

    func testTodayAgentFormatPasses() {
        XCTAssertNoThrow(try CalendarCommand.Today.parse(["--format", "agent"]))
    }

    func testTodayFieldsOptionPasses() throws {
        let cmd = try CalendarCommand.Today.parse(["--fields", "title,startDate"])
        XCTAssertEqual(cmd.output.fields, "title,startDate")
    }

    // MARK: - Remaining subcommand

    func testRemainingCommandName() {
        XCTAssertEqual(CalendarCommand.Remaining.configuration.commandName, "remaining")
    }

    func testRemainingNoArgsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Remaining.parse([]))
    }

    func testRemainingAgentFormatPasses() {
        XCTAssertNoThrow(try CalendarCommand.Remaining.parse(["--format", "agent"]))
    }

    func testRemainingFieldsOptionPasses() throws {
        let cmd = try CalendarCommand.Remaining.parse(["--fields", "title,endDate"])
        XCTAssertEqual(cmd.output.fields, "title,endDate")
    }

    // MARK: - Upcoming subcommand

    func testUpcomingCommandName() {
        XCTAssertEqual(CalendarCommand.Upcoming.configuration.commandName, "upcoming")
    }

    func testUpcomingNoArgsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Upcoming.parse([]))
    }

    func testUpcomingAgentFormatPasses() {
        XCTAssertNoThrow(try CalendarCommand.Upcoming.parse(["--format", "agent"]))
    }

    func testUpcomingFieldsOptionPasses() throws {
        let cmd = try CalendarCommand.Upcoming.parse(["--fields", "id,title,startDate"])
        XCTAssertEqual(cmd.output.fields, "id,title,startDate")
    }

    // MARK: - Conflicts subcommand

    func testConflictsCommandName() {
        XCTAssertEqual(CalendarCommand.Conflicts.configuration.commandName, "conflicts")
    }

    func testConflictsNoArgsPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse([]))
    }

    func testConflictsValidFromToPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse([
            "--from", "2026-03-07", "--to", "2026-03-08",
        ]))
    }

    func testConflictsInvalidFromFails() {
        XCTAssertThrowsError(try CalendarCommand.Conflicts.parse(["--from", "not-a-date"]))
    }

    func testConflictsInvalidToFails() {
        XCTAssertThrowsError(try CalendarCommand.Conflicts.parse(["--to", "not-a-date"]))
    }

    func testConflictsValidRangePasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse(["--range", "today"]))
    }

    func testConflictsInvalidRangeFails() {
        XCTAssertThrowsError(try CalendarCommand.Conflicts.parse(["--range", "yesterday"]))
    }

    func testConflictsAgentFormatPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse(["--format", "agent"]))
    }

    func testConflictsRangeWeekPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse(["--range", "week"]))
    }

    func testConflictsRangeMonthPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse(["--range", "month"]))
    }

    func testConflictsRangeTodayPlusPasses() {
        XCTAssertNoThrow(try CalendarCommand.Conflicts.parse(["--range", "today+3"]))
    }

    // MARK: - SmartCreate --allow-conflicts flag

    func testSmartCreateAllowConflictsDefaultFalse() throws {
        let cmd = try CalendarCommand.SmartCreate.parse(["coffee with Alice tomorrow at 3pm"])
        XCTAssertFalse(cmd.allowConflicts)
    }

    func testSmartCreateAllowConflictsFlagPasses() throws {
        let cmd = try CalendarCommand.SmartCreate.parse([
            "coffee with Alice tomorrow at 3pm", "--allow-conflicts",
        ])
        XCTAssertTrue(cmd.allowConflicts)
    }

    func testSmartCreateIsInCalendarSubcommands() {
        let names = CalendarCommand.configuration.subcommands.map { $0.configuration.commandName }
        XCTAssertTrue(names.contains("conflicts"))
        XCTAssertTrue(names.contains("smart-create"))
    }

    // MARK: - Calendar name matching (exact-first, substring fallback)

    private func cal(_ id: String, _ title: String) -> CalendarInfo {
        CalendarInfo(id: id, title: title, type: "calDAV", color: "#FFFFFF", account: "iCloud")
    }

    func testMatchCalendarsPrefersUniqueExactMatch() {
        // A calendar literally named "Family" must stay reachable when
        // "Family Calendar" also exists (substring matched both before).
        let matches = matchCalendars(named: "Family", in: [cal("1", "Family"), cal("2", "Family Calendar")])
        XCTAssertEqual(matches.map(\.id), ["1"])
    }

    func testMatchCalendarsExactMatchIsCaseInsensitive() {
        let matches = matchCalendars(named: "family", in: [cal("1", "Family"), cal("2", "Family Calendar")])
        XCTAssertEqual(matches.map(\.id), ["1"])
    }

    func testMatchCalendarsFallsBackToSubstring() {
        let matches = matchCalendars(named: "Fam", in: [cal("1", "Family"), cal("2", "Work")])
        XCTAssertEqual(matches.map(\.id), ["1"])
    }

    func testMatchCalendarsNoMatchReturnsEmpty() {
        XCTAssertTrue(matchCalendars(named: "ZZZNoSuch", in: [cal("1", "Family")]).isEmpty)
    }

    func testMatchCalendarsAmbiguousSubstringReturnsAll() {
        let matches = matchCalendars(named: "Cal", in: [cal("1", "Work Calendar"), cal("2", "Home Calendar")])
        XCTAssertEqual(matches.count, 2)
    }

    func testMatchCalendarsDuplicateExactNamesReturnsBoth() {
        // Two identically-named calendars (different accounts) are genuinely
        // ambiguous even with exact matching.
        let matches = matchCalendars(named: "Family", in: [cal("1", "Family"), cal("2", "Family")])
        XCTAssertEqual(matches.count, 2)
    }

    // MARK: - --calendar-name error exit classes (was calendar_name_error → 5)

    func testCalendarNameNoMatchClassifiesAsNotFound() {
        let error = CalendarBridgeError.calendarNotFound("ZZZNoSuch")
        XCTAssertEqual(agentErrorCode(for: error), "calendar_not_found")
        XCTAssertEqual(PippinExitCode.from(error), 3)
    }

    func testCalendarNameAmbiguousClassifiesAsUsage() {
        let error = CalendarNameResolutionError.invalidCalendarName("'Cal' matches multiple calendars")
        XCTAssertEqual(agentErrorCode(for: error), "invalid_calendar_name")
        XCTAssertEqual(PippinExitCode.from(error), 2)
    }

    // MARK: - --after/--before aliases for --from/--to (cross-module names)

    func testEventsAfterBeforeAliases() throws {
        let cmd = try CalendarCommand.Events.parse(["--after", "2026-01-01", "--before", "2026-02-01"])
        XCTAssertEqual(cmd.from, "2026-01-01")
        XCTAssertEqual(cmd.to, "2026-02-01")
    }

    func testEventsFromToStillAccepted() throws {
        let cmd = try CalendarCommand.Events.parse(["--from", "2026-01-01", "--to", "2026-02-01"])
        XCTAssertEqual(cmd.from, "2026-01-01")
        XCTAssertEqual(cmd.to, "2026-02-01")
    }

    func testSearchAfterBeforeAliases() throws {
        let cmd = try CalendarCommand.Search.parse(["x", "--after", "2026-01-01", "--before", "2026-02-01"])
        XCTAssertEqual(cmd.from, "2026-01-01")
        XCTAssertEqual(cmd.to, "2026-02-01")
    }

    func testConflictsAfterBeforeAliases() throws {
        let cmd = try CalendarCommand.Conflicts.parse(["--after", "2026-01-01", "--before", "2026-02-01"])
        XCTAssertEqual(cmd.from, "2026-01-01")
        XCTAssertEqual(cmd.to, "2026-02-01")
    }

    // MARK: - Search positional query

    func testSearchPositionalQueryPasses() throws {
        let cmd = try CalendarCommand.Search.parse(["deadline"])
        XCTAssertEqual(cmd.positionalQuery, "deadline")
        XCTAssertNil(cmd.query)
    }

    func testSearchQueryOptionStillAccepted() throws {
        let cmd = try CalendarCommand.Search.parse(["--query", "deadline"])
        XCTAssertEqual(cmd.query, "deadline")
        XCTAssertNil(cmd.positionalQuery)
    }

    func testSearchBothPositionalAndQueryFails() {
        XCTAssertThrowsError(try CalendarCommand.Search.parse(["deadline", "--query", "deadline"]))
    }
}
