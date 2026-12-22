import CoreGraphics
import EventKit
import Foundation

// MARK: - Calendar type mapping

func mapCalendarType(_ type: EKCalendarType) -> String {
    switch type {
    case .local: return "local"
    case .calDAV: return "calDAV"
    case .exchange: return "exchange"
    case .subscription: return "subscription"
    case .birthday: return "birthday"
    @unknown default: return "unknown"
    }
}

// MARK: - Color

/// Convert a CGColor to a "#RRGGBB" hex string.
func colorHex(_ cgColor: CGColor) -> String {
    guard
        let converted = cgColor.converted(
            to: CGColorSpaceCreateDeviceRGB(),
            intent: .defaultIntent,
            options: nil
        ),
        let components = converted.components,
        components.count >= 3
    else {
        return "#000000"
    }
    let r = Int((components[0] * 255).rounded().clamped(to: 0 ... 255))
    let g = Int((components[1] * 255).rounded().clamped(to: 0 ... 255))
    let b = Int((components[2] * 255).rounded().clamped(to: 0 ... 255))
    return String(format: "#%02X%02X%02X", r, g, b)
}

// MARK: - Date parsing

/// Parse an ISO 8601 datetime (with or without timezone) or YYYY-MM-DD into a Date.
///
/// Accepted formats:
/// - `2026-03-07T10:00:00Z`           — ISO 8601 with UTC
/// - `2026-03-07T10:00:00+05:00`      — ISO 8601 with offset
/// - `2026-03-07T10:00:00`            — ISO 8601, no timezone (treated as local)
/// - `2026-03-07T10:00`               — `T`-separated, minute precision (local)
/// - `2026-03-07 10:00:00`            — space-separated, with seconds (local)
/// - `2026-03-07 10:00`               — space-separated, minute precision (local)
/// - `2026-03-07`                     — date only, midnight in local timezone
///
/// The space-separated forms are sugar agents and humans reach for naturally
/// (`calendar create --start '2026-03-07 10:00'`); they denote the same local
/// instant as the strict `T`-separated ISO form (pippin-3gp). Strict ISO stays
/// canonical — it's tried first.
func parseCalendarDate(_ s: String) -> Date? {
    // ISO 8601 with timezone (canonical).
    if let date = ISO8601DateFormatter().date(from: s) { return date }

    // Timezone-less local-time forms, most-specific first so a string carrying
    // seconds isn't truncated by a coarser pattern's prefix match. Both `T` and
    // space separators, with optional seconds.
    let localFormatter = DateFormatter()
    localFormatter.locale = Locale(identifier: "en_US_POSIX")
    for pattern in [
        "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd", // date only — midnight in local timezone
    ] {
        localFormatter.dateFormat = pattern
        if let date = localFormatter.date(from: s) { return date }
    }
    return nil
}

/// Format a Date as ISO 8601 with timezone (e.g. "2026-03-07T10:00:00Z").
func formatEventDate(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
}

/// Format a Date as its LOCAL calendar day, "YYYY-MM-DD". All-day events (and
/// date-only reminder due dates) are days, not instants — serializing them as
/// UTC instants (e.g. "2026-07-23T04:00:00Z") gave consumers in positive-UTC-
/// offset timezones the wrong calendar day. `parseCalendarDate` round-trips
/// this form (midnight local).
func formatEventDay(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

// MARK: - Alert duration

/// Parse an alert duration string like "15m", "2h", "1d" into a TimeInterval (seconds).
/// Returns nil for unrecognized formats.
func parseAlertDuration(_ s: String) -> TimeInterval? {
    let pattern = /(\d+)(m|h|d)/
    guard let match = s.lowercased().wholeMatch(of: pattern) else { return nil }
    guard let value = Double(match.output.1) else { return nil }
    switch match.output.2 {
    case "m": return value * 60
    case "h": return value * 3600
    case "d": return value * 86400
    default: return nil
    }
}

/// Format an alert offset for display: positive seconds fire before the
/// event start, zero fires at the start, negative fires after.
func formatAlertOffset(_ seconds: TimeInterval) -> String {
    if seconds == 0 { return "at event time" }
    let direction = seconds < 0 ? "after" : "before"
    var rest = Int(abs(seconds))
    var parts: [String] = []
    for (unit, name) in [(86400, "day"), (3600, "hour"), (60, "minute"), (1, "second")] {
        let count = rest / unit
        if count > 0 {
            parts.append("\(count) \(name)\(count == 1 ? "" : "s")")
            rest -= count * unit
        }
    }
    return "\(parts.joined(separator: " ")) \(direction)"
}

/// Turn an event's alarms into the wire shape: one typed object per alarm,
/// relative, absolute date and location alarms all kept. Nil when there are
/// no alarms so the key is omitted.
func mapCalendarAlerts(_ alarms: [EKAlarm]?) -> [CalendarAlert]? {
    guard let alarms, !alarms.isEmpty else { return nil }
    return alarms.map { alarm in
        if let date = alarm.absoluteDate {
            return CalendarAlert(
                type: "absolute",
                date: formatEventDate(date),
                display: formatEventDate(date)
            )
        }
        if alarm.structuredLocation != nil {
            let proximity: String
            switch alarm.proximity {
            case .enter: proximity = "enter"
            case .leave: proximity = "leave"
            default: proximity = "none"
            }
            let place = alarm.structuredLocation?.title ?? "location"
            let verb = proximity == "leave" ? "on departure from" : "on arrival at"
            return CalendarAlert(
                type: "location",
                offsetSeconds: alarm.relativeOffset != 0 ? Int(alarm.relativeOffset) : nil,
                proximity: proximity,
                display: "\(verb) \(place)"
            )
        }
        return CalendarAlert(
            type: "relative",
            offsetSeconds: Int(alarm.relativeOffset),
            display: formatAlertOffset(-alarm.relativeOffset)
        )
    }
}

/// True for an alert value that asks to remove every alert: `none` or empty.
func clearsAlerts(_ s: String) -> Bool {
    let trimmed = s.trimmingCharacters(in: .whitespaces).lowercased()
    return trimmed == "none" || trimmed.isEmpty
}

/// Turn repeated `--alert` values into alarm offsets.
///
/// - `nil` means no `--alert` was given: leave the event's alerts alone.
/// - `[]` means the caller asked to clear them (`--alert none`).
/// - Otherwise each value is seconds before the event, in the order given
///   (`0m` fires at the event time).
///
/// An invalid value parses to nil and is dropped; `validate()` rejects it
/// before this runs, so the drop only affects programmatic callers.
func parseAlertOffsets(_ values: [String]) -> [TimeInterval]? {
    guard !values.isEmpty else { return nil }
    return values.filter { !clearsAlerts($0) }.compactMap(parseAlertDuration)
}

// MARK: - Date range shorthands

/// Parse a date range shorthand into (start: Date, end: Date).
/// Supported formats:
///   "today"      — start of today to end of today (midnight of tomorrow)
///   "today+N"    — start of today to end of day N days from today (e.g. "today+3")
///   "week"       — start of current week (Sunday/Monday) to end of week
///   "month"      — start of current month to end of current month
/// Returns nil for unrecognized formats.
func parseRange(_ s: String) -> (start: Date, end: Date)? {
    // Upper bound for the "today+N" shorthand. Guards against arithmetic
    // overflow (`n + 1` traps at Int.max) and `Calendar.date(byAdding:)`
    // returning nil for values beyond its representable range — both of which
    // would crash the process on attacker/typo input like "today+<huge>".
    let maxRangeDays = 3660 // ~10 years; well past any practical agenda window
    let cal = Calendar.current
    let now = Date()
    let today = cal.startOfDay(for: now)
    guard let tomorrow = cal.date(byAdding: .day, value: 1, to: today) else { return nil }

    let lower = s.lowercased()
    switch lower {
    case "today":
        return (today, tomorrow)
    case "week":
        guard let weekStart = cal.date(from: cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)),
              let weekEnd = cal.date(byAdding: .weekOfYear, value: 1, to: weekStart) else { return nil }
        return (weekStart, weekEnd)
    case "month":
        guard let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)),
              let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) else { return nil }
        return (monthStart, monthEnd)
    default:
        // "today+N"
        if lower.hasPrefix("today+"), let n = Int(s.dropFirst(6)), n > 0, n <= maxRangeDays {
            guard let rangeEnd = cal.date(byAdding: .day, value: n + 1, to: today) else { return nil }
            return (today, rangeEnd)
        }
        return nil
    }
}

// MARK: - Comparable clamping helper

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
