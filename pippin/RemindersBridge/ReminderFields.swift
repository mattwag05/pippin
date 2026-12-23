import CoreLocation
import EventKit
import Foundation

/// The reminder fields beyond title/notes/priority/list, as the caller typed
/// them. `""` or `"none"` clears due, url, alerts, repeat and location.
public struct ReminderExtras: Sendable {
    public var due: String?
    public var url: String?
    public var alerts: [String] = []
    public var repeatRule: String?
    public var timeZone: String?
    public var location: String?
    public var latitude: Double?
    public var longitude: Double?
    public var radius: Double?
    public var proximity: String?

    public init(due: String? = nil) {
        self.due = due
    }
}

enum ReminderFields {
    static func clears(_ value: String) -> Bool {
        value.isEmpty || value.lowercased() == "none"
    }

    // MARK: Due date

    /// A bare YYYY-MM-DD is an all-day date (no hour). With `timeZone`, a time
    /// written without an offset is a wall-clock time in that zone.
    static func dueComponents(_ s: String, timeZone: TimeZone? = nil) -> DateComponents? {
        guard let date = parseCalendarDate(s) else { return nil }
        var calendar = Calendar.current
        if s.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil {
            return calendar.dateComponents([.year, .month, .day], from: date)
        }
        let hasOffset = ISO8601DateFormatter().date(from: s) != nil
        if let timeZone, hasOffset { calendar.timeZone = timeZone }
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.timeZone = timeZone
        return components
    }

    // MARK: Alerts

    /// `15m` / `2h` / `1d` before the due date (`0m` = at the due time), or a
    /// date and time.
    static func alarm(_ s: String) -> EKAlarm? {
        if let seconds = parseAlertDuration(s) { return EKAlarm(relativeOffset: -seconds) }
        guard s.contains(":"), let date = parseCalendarDate(s) else { return nil }
        return EKAlarm(absoluteDate: date)
    }

    static func formatAlarm(_ alarm: EKAlarm) -> String {
        if let date = alarm.absoluteDate { return formatEventDate(date) }
        let seconds = Int(abs(alarm.relativeOffset))
        let sign = alarm.relativeOffset > 0 ? "+" : ""
        if seconds > 0, seconds % 86400 == 0 { return "\(sign)\(seconds / 86400)d" }
        if seconds > 0, seconds % 3600 == 0 { return "\(sign)\(seconds / 3600)h" }
        return "\(sign)\(seconds / 60)m"
    }

    // MARK: Recurrence

    private static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private static let units: [(String, EKRecurrenceFrequency)] = [
        ("day", .daily), ("week", .weekly), ("month", .monthly), ("year", .yearly),
    ]

    /// `daily|weekly|biweekly|monthly|yearly|weekdays|weekends` or
    /// `every N days|weeks|months|years`; weekly forms take `on mon,thu`; any
    /// form takes `until YYYY-MM-DD`. Calendar events also take `for N times`
    /// (`allowsCount`). Returns nil rather than drop any part.
    static func recurrence(_ s: String, allowsCount: Bool = false) -> EKRecurrenceRule? {
        var text = s.lowercased().trimmingCharacters(in: .whitespaces)
        var end: EKRecurrenceEnd?
        if let match = text.firstMatch(of: /\ until (\d{4}-\d{2}-\d{2})$/) {
            guard let day = parseCalendarDate(String(match.output.1)),
                  let last = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: day)
            else { return nil }
            end = EKRecurrenceEnd(end: last)
            text.removeSubrange(match.range)
        } else if allowsCount, let match = text.firstMatch(of: /\ for (\d+) times?$/) {
            guard let count = Int(match.output.1), count > 0 else { return nil }
            end = EKRecurrenceEnd(occurrenceCount: count)
            text.removeSubrange(match.range)
        }
        var days: [Int] = []
        if let match = text.firstMatch(of: /\ on ([a-z,]+)$/) {
            let names = match.output.1.split(separator: ",").map(String.init)
            days = names.compactMap { dayNames.firstIndex(of: $0).map { $0 + 1 } }
            guard !days.isEmpty, days.count == names.count else { return nil }
            text.removeSubrange(match.range)
        }
        var frequency: EKRecurrenceFrequency
        var interval = 1
        switch text {
        case "daily": frequency = .daily
        case "weekly": frequency = .weekly
        case "biweekly": (frequency, interval) = (.weekly, 2)
        case "monthly": frequency = .monthly
        case "yearly": frequency = .yearly
        case "weekdays" where days.isEmpty: (frequency, days) = (.weekly, [2, 3, 4, 5, 6])
        case "weekends" where days.isEmpty: (frequency, days) = (.weekly, [1, 7])
        default:
            guard let match = text.wholeMatch(of: /every (\d+) (day|week|month|year)s?/),
                  let count = Int(match.output.1), count > 0,
                  let unit = units.first(where: { $0.0 == match.output.2 })
            else { return nil }
            (frequency, interval) = (unit.1, count)
        }
        guard days.isEmpty || frequency == .weekly else { return nil }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: interval,
            daysOfTheWeek: days.isEmpty ? nil : days.compactMap { EKWeekday(rawValue: $0).map { EKRecurrenceDayOfWeek($0) } },
            daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil,
            setPositions: nil, end: end
        )
    }

    /// The same grammar back, or `custom (...)` for a rule it cannot express.
    static func formatRecurrence(_ rule: EKRecurrenceRule) -> String {
        let unit = units.first { $0.1 == rule.frequency }?.0 ?? "?"
        let selectors: [[NSNumber]?] = [
            rule.daysOfTheMonth, rule.monthsOfTheYear, rule.weeksOfTheYear, rule.daysOfTheYear, rule.setPositions,
        ]
        let days = rule.daysOfTheWeek ?? []
        let occurrences = rule.recurrenceEnd?.occurrenceCount ?? 0
        guard selectors.allSatisfy({ ($0 ?? []).isEmpty }), days.allSatisfy({ $0.weekNumber == 0 }),
              days.isEmpty || rule.frequency == .weekly
        else { return "custom (\(unit), interval \(rule.interval))" }
        var text = rule.interval == 1 ? (unit == "day" ? "daily" : "\(unit)ly") : "every \(rule.interval) \(unit)s"
        if !days.isEmpty {
            text += " on " + days.map(\.dayOfTheWeek.rawValue).sorted().map { dayNames[$0 - 1] }.joined(separator: ",")
        }
        if let date = rule.recurrenceEnd?.endDate { text += " until \(formatEventDay(date))" }
        if occurrences > 0 { text += " for \(occurrences) time\(occurrences == 1 ? "" : "s")" }
        return text
    }

    // MARK: URL

    /// The Reminders app never shows `EKReminder.url`, so the link also goes on
    /// its own line in the notes. A replaced or cleared URL takes its line along.
    static func notes(_ notes: String?, replacingURL old: String?, with new: String?) -> String? {
        var lines = notes.map { $0.components(separatedBy: "\n") } ?? []
        if let old, old != new { lines.removeAll { $0 == old } }
        if let new, !lines.contains(where: { $0.contains(new) }) { lines.append(new) }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: Apply

    static func apply(_ extras: ReminderExtras, to reminder: EKReminder) throws {
        var zone: TimeZone?
        if let name = extras.timeZone {
            guard let found = TimeZone(identifier: name) else { throw invalid("unknown time zone '\(name)'") }
            zone = found
        }
        if let due = extras.due {
            if clears(due) {
                reminder.dueDateComponents = nil
                reminder.startDateComponents = nil
                reminder.alarms?.filter { $0.absoluteDate == nil && $0.structuredLocation == nil }
                    .forEach(reminder.removeAlarm)
            } else {
                guard let components = dueComponents(due, timeZone: zone) else { throw invalid("bad due date '\(due)'") }
                reminder.dueDateComponents = components
                if reminder.startDateComponents != nil { reminder.startDateComponents = components }
            }
        }
        if let zone {
            reminder.timeZone = zone
            reminder.dueDateComponents?.timeZone = zone
        }

        if let url = extras.url {
            let new = clears(url) ? nil : url
            var parsed: URL?
            if let new {
                guard let candidate = parseURLArgument(new) else { throw invalid("--url \(urlArgumentHint)") }
                parsed = candidate
            }
            reminder.notes = notes(reminder.notes, replacingURL: reminder.url?.absoluteString, with: new)
            reminder.url = parsed
        }

        if !extras.alerts.isEmpty {
            let wanted = extras.alerts.filter { !clears($0) }
            let alarms = try wanted.map { value in
                guard let alarm = alarm(value) else { throw invalid("bad alert '\(value)'") }
                guard alarm.absoluteDate != nil || reminder.dueDateComponents != nil else {
                    throw invalid("an alert '\(value)' before the due date needs --due")
                }
                return alarm
            }
            reminder.alarms?.filter { $0.structuredLocation == nil }.forEach(reminder.removeAlarm)
            alarms.forEach(reminder.addAlarm)
        }

        if let value = extras.repeatRule {
            if clears(value) {
                reminder.recurrenceRules?.forEach(reminder.removeRecurrenceRule)
            } else {
                guard let rule = recurrence(value) else { throw invalid("bad repeat rule '\(value)'") }
                reminder.recurrenceRules?.forEach(reminder.removeRecurrenceRule)
                reminder.addRecurrenceRule(rule)
            }
        }
        guard reminder.dueDateComponents != nil || reminder.recurrenceRules?.isEmpty != false else {
            throw invalid("a repeating reminder needs a due date (or pass --repeat none)")
        }

        if let name = extras.location {
            reminder.alarms?.filter { $0.structuredLocation != nil }.forEach(reminder.removeAlarm)
            if !clears(name) {
                guard let latitude = extras.latitude, let longitude = extras.longitude else {
                    throw invalid("--location needs --latitude and --longitude")
                }
                let place = EKStructuredLocation(title: name)
                place.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
                place.radius = extras.radius ?? 100
                let alarm = EKAlarm()
                alarm.structuredLocation = place
                alarm.proximity = extras.proximity == "leave" ? .leave : .enter
                reminder.addAlarm(alarm)
            }
        }
    }

    private static func invalid(_ message: String) -> RemindersBridgeError {
        .saveFailed(message)
    }
}
