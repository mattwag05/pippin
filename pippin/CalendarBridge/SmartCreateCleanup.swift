import Foundation

/// Checks what the model returned for `calendar smart-create` against the
/// words the person typed (pippin-v7nt). Small on-device models copy the
/// prompt's example, its weekdays and its end date, into unrelated asks, and
/// write JSON null as the string "null". Whatever the description does not
/// support is dropped here, so a copied part never reaches the calendar.
enum SmartCreateCleanup {
    /// The due date of a reminder, in the form `--due` takes. A date the words
    /// never state is dropped, and one with no clock time stays a plain day.
    static func due(_ value: String?, description: String, now: Date) -> String? {
        guard let value = text(value) else { return nil }
        let spoken = SpokenTime(description, now: now)
        guard spoken.day != nil || spoken.moment != nil || spoken.clock != nil || spoken.isLoose else { return nil }
        let model = parseCalendarDate(value)
        guard model != nil || spoken.day != nil || spoken.moment != nil || spoken.clock != nil else { return nil }
        let due = spoken.start(model: model, fallback: now)
        let modelHasClock = model.map { $0 != Calendar.current.startOfDay(for: $0) } ?? false
        return spoken.clock == nil && spoken.moment == nil && !modelHasClock ? formatEventDay(due) : localDateTime(due)
    }

    /// Whether the words name a first and a last day ("January 5 to 8").
    static func namesTwoDays(_ description: String) -> Bool {
        description.lowercased().firstMatch(of: /\d(st|nd|rd|th)?\s?(-|–|to|through|thru|until|till)\s?([a-z]+,? ){0,3}\d+(st|nd|rd|th|\b(?!:|\s?[ap]m))|day (to|through|thru|until|till) [a-z]+day/) != nil
    }

    /// Local ISO 8601 without a zone, the form the prompt asks the model for.
    static func localDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }

    /// nil for an empty value or a spelled-out null ("null", "unknown").
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return placeholders.contains(trimmed.lowercased()) ? nil : trimmed
    }

    private static let placeholders: Set<String> = [
        "null", "none", "nil", "n/a", "unknown", "not specified", "not mentioned", "unspecified",
    ]

    /// A location none of whose words the description contains was made up
    /// (the Dec 20 live run returned "Studio A" for a plain standup).
    static func location(_ value: String?, description: String) -> String? {
        guard let location = text(value) else { return nil }
        let said = words(description).subtracting(["a", "an", "the", "at", "in", "on", "of", "to", "with", "and", "for", "noon", "midnight"]).subtracting(timingWords)
        return words(location).contains(where: said.contains) ? location : nil
    }

    /// Notes that only restate the timing ("every Monday", "at 9am") are
    /// dropped when the event repeats, since the repeat rule already holds it.
    static func notes(_ value: String?, repeats: Bool) -> String? {
        guard let notes = text(value) else { return nil }
        guard repeats else { return notes }
        let leftover = words(notes).subtracting(timingWords).filter { $0.wholeMatch(of: /\d+(am|pm)?/) == nil }
        return leftover.isEmpty ? nil : notes
    }

    /// The repeat rule with every part the description does not state removed:
    /// weekdays it never names, an end date before the start or with no
    /// end word in the description, a count whose number it never says.
    static func repeatRule(_ value: String?, description: String, start: Date) -> String? {
        guard var rule = text(value)?.lowercased() else { return nil }
        let said = words(description)
        // A repeat none of the words states was invented (pippin-jda4).
        guard statesRepeat(said) else { return nil }

        var end = ""
        if let match = rule.firstMatch(of: /\ (until (\d{4}-\d{2}-\d{2})|for (\d+) times?)$/) {
            end = String(match.output.1)
            rule.removeSubrange(match.range)
            if let day = match.output.2.flatMap({ parseCalendarDate(String($0)) }) {
                let calendar = Calendar.current
                let endsAfterStart = calendar.startOfDay(for: day) >= calendar.startOfDay(for: start)
                if !endsAfterStart || said.isDisjoint(with: endWords) { end = "" }
            } else if let count = match.output.3.flatMap({ Int($0) }) {
                let spoken = [String(count), numberWords[count]].compactMap { $0 }
                if said.isDisjoint(with: spoken) {
                    end = ""
                } else if let last = lastDay(ofSpan: description, start: start, count: count) {
                    // "for 8 weeks" is a span, not eight occurrences.
                    end = "until \(formatEventDay(last))"
                }
            }
        }

        rule = grammar(rule)
        // "every Tuesday and Thursday" once came back as "weekdays".
        let named = weekOrder.filter { !said.isDisjoint(with: dayWords[$0] ?? []) }
        if rule == "weekdays" || rule == "weekends", said.isDisjoint(with: ["weekday", "weekdays", "weekend", "weekends"]),
           !named.isEmpty {
            rule = "weekly on " + named.joined(separator: ",")
        }
        if end.isEmpty, let last = lastDay(ofSpan: description, start: start) {
            end = "until \(formatEventDay(last))"
        }
        // An interval the description never states was copied from somewhere.
        if let match = rule.firstMatch(of: /^every (\d+) (day|week|month|year)s?/), let interval = Int(match.output.1) {
            var spoken: Set<String> = [String(interval), numberWords[interval] ?? String(interval)]
            if interval == 2 { spoken.formUnion(["other", "alternate", "fortnight", "fortnightly", "biweekly"]) }
            if said.isDisjoint(with: spoken) { rule.replaceSubrange(match.range, with: plain[String(match.output.2)] ?? "weekly") }
        } else if rule.hasPrefix("biweekly"),
                  said.isDisjoint(with: ["biweekly", "other", "alternate", "fortnight", "fortnightly", "2", "two"]) {
            rule = "weekly" + rule.dropFirst("biweekly".count)
        }
        if let match = rule.firstMatch(of: /\ on ([a-z,]+)$/) {
            let kept = match.output.1.split(separator: ",").map(String.init)
                .map { day in dayWords.first { $0.value.contains(day) }?.key ?? day }
                .filter { !said.isDisjoint(with: dayWords[$0] ?? [$0]) }
            rule.replaceSubrange(match.range, with: kept.isEmpty ? "" : " on " + kept.joined(separator: ","))
        }
        return end.isEmpty ? rule : rule + " " + end
    }

    /// Phrases models write for a rule the grammar spells another way:
    /// "every mon", "every monday and wednesday", "every day", "every weekday".
    static func grammar(_ rule: String) -> String {
        let aliases = ["every day": "daily", "every week": "weekly", "every month": "monthly", "every year": "yearly",
                       "every weekday": "weekdays", "every weekend": "weekends", "every other week": "biweekly"]
        if let plain = aliases[rule] { return plain }
        guard let match = rule.wholeMatch(of: /every (other )?([a-z, ]+)/) else { return rule }
        let names = match.output.2.split { $0 == "," || $0 == " " }.map(String.init).filter { $0 != "and" }
        let days = names.compactMap { name in dayWords.first { $0.value.contains(name) }?.key }
        guard !days.isEmpty, days.count == names.count else { return rule }
        return (match.output.1 == nil ? "weekly on " : "biweekly on ") + weekOrder.filter(days.contains).joined(separator: ",")
    }

    /// The last day of "for N weeks" (days, months, years) counted from start;
    /// with `count`, only a span of that many units.
    private static func lastDay(ofSpan description: String, start: Date, count: Int? = nil) -> Date? {
        let lower = description.lowercased()
        let units: [(String, Calendar.Component)] = [("day", .day), ("week", .weekOfYear), ("month", .month), ("year", .year)]
        let counts = count.map { [$0] } ?? Array(1 ... 52)
        for value in counts {
            for number in [String(value), numberWords[value]].compactMap({ $0 }) {
                for (name, component) in units where lower.contains("for \(number) \(name)") {
                    guard let after = Calendar.current.date(byAdding: component, value: value, to: start) else { return nil }
                    return Calendar.current.date(byAdding: .day, value: -1, to: after)
                }
            }
        }
        return nil
    }

    /// "every", "daily", "Mondays": a word that says it happens more than once.
    private static func statesRepeat(_ said: Set<String>) -> Bool {
        !said.isDisjoint(with: ["every", "each", "daily", "weekly", "biweekly", "monthly", "yearly", "annual", "annually",
                                "weekdays", "weekends", "repeat", "repeats", "repeating", "recurring", "fortnightly",
                                "classes", "lessons", "sessions", "meetings", "times"])
            || said.contains { $0.hasSuffix("days") && dayWords.values.joined().contains($0) }
    }

    private static let weekOrder = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private static let plain = ["day": "daily", "week": "weekly", "month": "monthly", "year": "yearly"]

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static let dayWords: [String: Set<String>] = [
        "mon": ["mon", "monday", "mondays"],
        "tue": ["tue", "tues", "tuesday", "tuesdays"],
        "wed": ["wed", "wednesday", "wednesdays"],
        "thu": ["thu", "thur", "thurs", "thursday", "thursdays"],
        "fri": ["fri", "friday", "fridays"],
        "sat": ["sat", "saturday", "saturdays"],
        "sun": ["sun", "sunday", "sundays"],
    ]

    private static let endWords: Set<String> = ["until", "till", "til", "through", "thru", "end", "ends", "ending"]

    private static let numberWords: [Int: String] = [
        1: "one", 2: "two", 3: "three", 4: "four", 5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine", 10: "ten",
        11: "eleven", 12: "twelve", 13: "thirteen", 14: "fourteen", 15: "fifteen", 16: "sixteen", 17: "seventeen",
        18: "eighteen", 19: "nineteen", 20: "twenty",
    ]

    private static let timingWords: Set<String> = dayWords.values.reduce(into: Set<String>()) { $0.formUnion($1) }.union([
        "every", "each", "other", "on", "and", "at", "am", "pm", "a", "the", "from", "starting", "until", "till",
        "daily", "weekly", "biweekly", "monthly", "yearly", "annually", "day", "days", "week", "weeks",
        "month", "months", "year", "years", "weekday", "weekdays", "weekend", "weekends", "morning", "evening",
        "repeats", "repeating", "recurring",
    ])
}
