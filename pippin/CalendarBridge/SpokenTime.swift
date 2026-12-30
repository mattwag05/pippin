import Foundation

/// The day, clock time and length a description states, worked out by Pippin's
/// own code. Small on-device models put "next Friday" on a Monday and
/// "January 14" in a past year (pippin-jda4), so their dates count only where
/// the words leave them open. Everything here is nil unless the words say it.
struct SpokenTime {
    /// Midnight of the stated day.
    let day: Date?
    /// "in 2 hours": an exact moment.
    let moment: Date?
    /// Minutes after midnight.
    let clock: Int?
    /// Minutes, from a range ("2 to 4pm"), "until 4pm" or "for 90 minutes".
    let length: Int?
    /// The words hint at a time this code does not read ("next week", "this
    /// evening", "the last Friday of May"): the model's answer stands.
    let isLoose: Bool

    private let onWeekdays: Bool
    private let now: Date
    private static let calendar = Calendar(identifier: .gregorian)

    init(_ description: String, now: Date) {
        self.now = now
        let text = description.lowercased().replacingOccurrences(of: "’", with: "'")
        let range = Self.range(text)
        let open = Self.withoutEnds(text)
        let clock = range?.start ?? (range == nil ? Self.firstClock(open) : nil)
        self.clock = clock
        moment = Self.moment(text, now: now)
        day = Self.day(open, now: now, clock: clock)
        length = range?.length ?? Self.until(text, from: clock) ?? Self.duration(text)
        isLoose = Self.match(#"\b(?:(?:week|month|year|quarter|weekend|end|morning|afternoon|evening|night|later|soon)s?|(?:"#
            + Self.ordinal + ") (?:of|day|week|working|business|" + Self.weekday + #")|(?<!we |you |i |they )"# + Self.month
            + #"|(?:the|on|by) \d{1,2}(?:st|nd|rd|th))\b|\b\d{1,2}(?:st|nd|rd|th)(?=\s*(?:$|[,.–-]|(?:at|of|from|to|by|for|noon|\d)))"#, text) != nil
        onWeekdays = Self.match(#"\bweekdays?\b"#, text) != nil
    }

    /// The start: the stated day and clock first, then the model's, then `fallback`.
    func start(model: Date?, fallback: Date) -> Date {
        if let moment { return moment }
        let modelClock = model.map(Self.minutes).flatMap { $0 == 0 ? nil : $0 }
        if let day { return Self.at(day, clock ?? modelClock ?? 9 * 60) }
        let guess = model ?? fallback
        if isLoose, guess >= Self.calendar.startOfDay(for: now) { return clock.map { Self.at(guess, $0) } ?? guess }
        guard clock != nil || guess < Self.calendar.startOfDay(for: now) else { return guess }
        return next(clock ?? modelClock ?? 9 * 60)
    }

    /// The end, when the words state one.
    func end(start: Date) -> Date? {
        length.map { start.addingTimeInterval(Double($0) * 60) }
    }

    /// The next time it is `clock`, on a working day if the words say so.
    private func next(_ clock: Int) -> Date {
        for ahead in 0 ... 7 {
            guard let day = Self.calendar.date(byAdding: .day, value: ahead, to: Self.calendar.startOfDay(for: now)) else { continue }
            let time = Self.at(day, clock)
            if time > now, !onWeekdays || !Self.calendar.isDateInWeekend(day) { return time }
        }
        return now
    }

    static func at(_ day: Date, _ clock: Int) -> Date {
        calendar.date(bySettingHour: clock / 60 % 24, minute: clock % 60, second: 0, of: day) ?? day
    }

    private static func minutes(_ date: Date) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    // MARK: - Patterns

    private static let months = ["jan(?:uary)?", "feb(?:ruary)?", "mar(?:ch)?", "apr(?:il)?", "may", "june?", "july?",
                                 "aug(?:ust)?", "sept?(?:ember)?", "oct(?:ober)?", "nov(?:ember)?", "dec(?:ember)?"]
    private static let weekdays = ["(?<!the )sun(?:days?)?", "mon(?:days?)?", "tue(?:s|sdays?)?", "wed(?:nesdays?)?",
                                   "thu(?:rs?|rsdays?)?", "fri(?:days?)?", "(?<!the )sat(?:urdays?)?"]
    private static let ordinal = "first|second|third|fourth|last|1st|2nd|3rd|4th"
    private static let clockWord = #"(?:noon|midnight|\d{1,2}(?::\d{2})?(?:\s?[ap]\.?m\b\.?)?)"#
    private static let month = "(?:" + months.joined(separator: "|") + ")"
    private static let weekday = "(?:" + weekdays.joined(separator: "|") + ")"
    private static let isoDay = #"(20\d\d)-(\d{2})-(\d{2})"#
    private static let monthDay = #"\b("# + month + #")\.? (\d{1,2})(?:st|nd|rd|th)?\b(?!:)(?:,? (20\d\d)\b)?"#
    private static let dayMonth = #"\b(\d{1,2})(?:st|nd|rd|th)? (?:of )?("# + month + #")\b\.?(?:,? (20\d\d)\b)?"#
    private static let numbers = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
                                  "eight": 8, "nine": 9, "ten": 10, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30]
    private static let number = #"(\d{1,3}|"# + numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"

    /// The groups of the first match; index 0 is the whole match.
    private static func match(_ pattern: String, _ text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0 ..< found.numberOfRanges).map { Range(found.range(at: $0), in: text).map { String(text[$0]) } }
    }

    private static func count(_ word: String?) -> Int? {
        word.flatMap { Int($0) ?? numbers[$0] }
    }

    /// "until June 3" and "through Friday" say when it ends, not when it starts.
    private static func withoutEnds(_ text: String) -> String {
        let date = [isoDay, monthDay, dayMonth, #"\b"# + weekday + #"\b"#, #"\btomorrow\b"#, #"\b"# + clockWord].joined(separator: "|")
        return text.replacingOccurrences(
            of: #"\b(?:until|till|til|through|thru|ending|ends)\b(?: on| at)?(?: the end of)? ?(?:"# + date + ")",
            with: " ", options: .regularExpression
        )
    }

    // MARK: - Clock times

    /// Minutes, and whether the word itself settles morning or afternoon.
    private static func clock(_ word: String) -> (minutes: Int, isExact: Bool)? {
        if word == "noon" { return (12 * 60, true) }
        if word == "midnight" { return (0, true) }
        guard let parts = match(#"^(\d{1,2})(?::(\d{2}))?(?:\s?([ap]))?"#, word), let hour = parts[1].flatMap({ Int($0) }) else { return nil }
        let minute = parts[2].flatMap { Int($0) } ?? 0
        guard hour < 24, minute < 60 else { return nil }
        if let half = parts[3] {
            guard (1 ... 12).contains(hour) else { return nil }
            return ((hour % 12 + (half == "p" ? 12 : 0)) * 60 + minute, true)
        }
        return (hour * 60 + minute, parts[2] != nil && (hour > 12 || word.hasPrefix("0")))
    }

    private static func firstClock(_ text: String) -> Int? {
        match(#"(?<![\d:/-])\b(?:noon|midnight|\d{1,2}(?::\d{2})?\s?[ap]\.?m\b|(?:0\d|1[3-9]|2[0-3]):[0-5]\d\b)"#, text)?[0]
            .flatMap { clock($0)?.minutes }
    }

    /// "9 to 11am", "noon - 4pm", "14:00-15:30", "from 3 to 4". The start is nil
    /// when nothing says morning or afternoon; the length still holds.
    private static func range(_ text: String) -> (start: Int?, length: Int)? {
        let pattern = #"(\bfrom |\bbetween )?(?<![\d:/-])\b("# + clockWord + #")\s?(?:-|–|—|\bto\b|\buntil\b|\btill\b|\btil\b|(?<=\s)and\b)\s?("# + clockWord + #")(?![\d/-])"#
        guard let found = match(pattern, text), let from = found[2].flatMap(clock), let to = found[3].flatMap(clock) else { return nil }
        let said = found[1] != nil
        guard from.isExact || to.isExact || said, said || !(found[0] ?? "").contains(" and ") else { return nil }
        let half = 12 * 60, whole = 24 * 60
        if from.isExact, to.isExact { return (from.minutes, (to.minutes - from.minutes + whole) % whole) }
        // The later or earlier half of the day that keeps the two closest.
        let gap = (to.minutes - from.minutes + whole) % half
        guard gap > 0 else { return nil }
        if from.isExact { return (from.minutes, gap) }
        return (to.isExact ? (to.minutes - gap + whole) % whole : nil, gap)
    }

    private static func until(_ text: String, from start: Int?) -> Int? {
        guard let start, let end = match(#"\b(?:until|till|til) ("# + clockWord + #")(?![\d/-])"#, text)?[1].flatMap(clock) else { return nil }
        let gap = (end.minutes - start + 48 * 60) % (end.isExact ? 24 * 60 : 12 * 60)
        return gap > 0 ? gap : nil
    }

    private static func duration(_ text: String) -> Int? {
        if match(#"(?<!\bin )\bhalf(?: an|-)? ?hour\b(?! before| after| from| early)"#, text) != nil { return 30 }
        let pattern = #"(?<!\bin )(?<!\bevery )(?<!\bhalf )(?<![\d.])\b(\d+\.\d+|"# + number.dropFirst()
            + #"[ -]?(hours?|hrs?|h|minutes?|mins?)\b( and a half)?(?:,? (?:and )?(\d{1,2})[ -]?(?:minutes?|mins?|m)\b)?(?! before| after| from| ahead| early| prior| late)"#
        guard let found = match(pattern, text), let amount = found[1].flatMap({ Double($0) ?? count($0).map(Double.init) }), amount > 0 else { return nil }
        guard found[2]?.hasPrefix("h") == true else { return Int(amount) }
        return Int((amount * 60).rounded()) + (found[3] == nil ? 0 : 30) + (found[4].flatMap { Int($0) } ?? 0)
    }

    private static func moment(_ text: String, now: Date) -> Date? {
        guard let found = match(#"\bin (?:about )?(half an|"# + number.dropFirst() + #" (hour|hr|minute|min)s?\b"#, text) else { return nil }
        let minutes = found[1] == "half an" ? 30 : (count(found[1]) ?? 0) * (found[2]?.hasPrefix("h") == true ? 60 : 1)
        return minutes > 0 ? now.addingTimeInterval(Double(minutes) * 60) : nil
    }

    // MARK: - Days

    private static func day(_ text: String, now: Date, clock: Int?) -> Date? {
        let today = calendar.startOfDay(for: now)
        func ahead(_ count: Int, _ unit: Calendar.Component = .day) -> Date? { calendar.date(byAdding: unit, value: count, to: today) }

        if let iso = match(isoDay, text) { return date(iso[1].flatMap { Int($0) }, iso[2].flatMap { Int($0) }, iso[3], today) }
        if let found = match(monthDay, text) { return date(found[3].flatMap { Int($0) }, monthNumber(found[1]), found[2], today) }
        if let found = match(dayMonth, text) { return date(found[3].flatMap { Int($0) }, monthNumber(found[2]), found[1], today) }
        if text.contains("day after tomorrow") { return ahead(2) }
        if match(#"\btomorrow\b(?!'s)"#, text) != nil { return ahead(1) }
        if match(#"\b(?:today|tonight)\b(?!'s)"#, text) != nil { return today }
        if let found = match(#"\b(?:in )?"# + number + #" (day|week|month)s? from (?:now|today)\b"#, text)
            ?? match(#"\bin "# + number + #" (day|week|month)s?\b"#, text), let count = count(found[1]) {
            return ahead(count, found[2] == "day" ? .day : found[2] == "week" ? .weekOfYear : .month)
        }
        if let found = match(#"\b(?:on|by|"# + weekday + #") the (\d{1,2})(?:st|nd|rd|th)\b(?! of\b)"#, text)?[1].flatMap({ Int($0) }) {
            for month in 0 ... 12 {
                guard let first = calendar.date(byAdding: .month, value: month, to: today) else { continue }
                var parts = calendar.dateComponents([.year, .month], from: first)
                parts.day = found
                if parts.isValidDate(in: calendar), let date = calendar.date(from: parts), date >= today { return date }
            }
        }
        // "Tomorrow's standup" names the day, unless another word does.
        return weekday(text, now: now, today: today, clock: clock)
            ?? (text.contains("tomorrow's") ? ahead(1) : nil)
            ?? (text.contains("today's") || text.contains("tonight's") ? today : nil)
            ?? weekday(text.replacingOccurrences(of: "day's ", with: "day "), now: now, today: today, clock: clock)
    }

    /// The nearest stated weekday: today only when its clock time is still
    /// ahead. "The first Monday of May" is left to the model.
    private static func weekday(_ text: String, now: Date, today: Date, clock: Int?) -> Date? {
        guard match(#"\b(?:"# + ordinal + ") " + weekday + #"\b.* of\b"#, text) == nil else { return nil }
        let current = calendar.component(.weekday, from: today) - 1
        let named = weekdays.indices.filter { match(#"\b"# + weekdays[$0] + #"\b(?!'s)"#, text) != nil }
        if text.contains("next week"), let first = named.min(by: { ($0 + 6) % 7 < ($1 + 6) % 7 }) {
            return calendar.date(byAdding: .day, value: 7 - (current + 6) % 7 + (first + 6) % 7, to: today)
        }
        let stillToday = clock.map { at(today, $0) > now } ?? false
        let isNext = match(#"\bnext "# + weekday + #"\b"#, text) != nil
        let distances = named.map { day -> Int in
            let distance = (day - current + 7) % 7
            return distance == 0 && (!stillToday || isNext) ? 7 : distance
        }
        guard let nearest = distances.min() else { return nil }
        let weekLater = match(#"\bweek from "# + weekday + #"\b"#, text) != nil ? 7 : 0
        return calendar.date(byAdding: .day, value: nearest + weekLater, to: today)
    }

    private static func monthNumber(_ name: String?) -> Int? {
        name.flatMap { name in months.firstIndex { match("^" + $0 + "$", name) != nil } }.map { $0 + 1 }
    }

    /// A real day; with no year, the next one that is not past.
    private static func date(_ year: Int?, _ month: Int?, _ dayText: String?, _ today: Date) -> Date? {
        guard let month, let day = dayText.flatMap({ Int($0) }) else { return nil }
        let first = calendar.component(.year, from: today)
        for candidate in year.map({ [$0] }) ?? Array(first ... first + 8) {
            let parts = DateComponents(year: candidate, month: month, day: day)
            guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { continue }
            if year != nil || date >= today { return date }
        }
        return nil
    }
}
