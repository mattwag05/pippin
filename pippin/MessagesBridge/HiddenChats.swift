import Foundation
import GRDB

/// The exclude list read as the chats it was meant to hide.
///
/// Up to 3.1 `messages exclude add` saved whatever was typed, and `(555) 123-4567` or
/// a name hid nothing. Those entries are still in people's config files, so each one
/// is matched here against the chats on this Mac, and covers every chat it could
/// mean. Never use this to decide what an agent may see: there a guess must open nothing.
struct HiddenChats {
    /// Someone in Contacts, for finding their chats.
    struct Person {
        let name: String
        /// Numbers and addresses as Contacts has them.
        let handles: [String]
        private let readings: [HiddenEntry]

        init(name: String, handles: [String]) {
            (self.name, self.handles, readings) = (name, handles, handles.map(HiddenEntry.init))
        }

        func has(_ handle: ChatHandle) -> Bool { readings.contains { $0.names(handle) } }

        /// The ones no chat in `there` is with.
        fileprivate func others(than there: [ChatHandle]) -> [String] {
            zip(handles, readings).filter { _, reading in !there.contains(where: reading.names) }.map(\.0)
        }
    }

    struct Entry {
        /// As the config file has it.
        let typed: String
        /// Ids of the chats it hides.
        fileprivate(set) var chats: [String] = []
        /// It hides more than one person or group, or goes by part of a name.
        fileprivate(set) var isGuess = false
        /// Whether it can be told what it hides. False when any of it fits nobody.
        fileprivate(set) var isClear = true
        fileprivate let reading: HiddenEntry
        fileprivate var people: [Person] = []
        /// Its chats by whom they are with.
        fileprivate var who: Set<String> = []
        /// It is one name, or an id, and nothing in it is left over.
        fileprivate var isSettled = false

        fileprivate func covers(_ handle: ChatHandle) -> Bool {
            reading.names(handle) || people.contains { $0.has(handle) }
        }
    }

    let entries: [Entry]

    /// The entries as typed, and the id of every chat they hide: what `excluded` takes.
    var all: Set<String> { Set(entries.map(\.typed)).union(entries.flatMap(\.chats)) }

    /// The same without the entries that only may mean a chat. The owner can hide one of
    /// those by its whole name or number, so that it stays hidden when the entry goes.
    var sure: Set<String> { Set(entries.map(\.typed)).union(entries.filter { $0.isClear && !$0.isGuess }.flatMap(\.chats)) }

    var unclear: [String] { entries.filter { !$0.isClear }.map(\.typed) }

    /// Whether the one-to-one chat with this number or address may be one the owner
    /// hid, also when there is no such chat yet. True when nobody can tell.
    func mayHide(_ handle: String) -> Bool {
        let handle = ChatHandle(handle)
        return entries.contains { !$0.isClear || $0.covers(handle) }
    }

    /// `list` with the chosen chats taken off, so that those show again and no others
    /// do. What else an old entry stands for stays on, by id, number or name.
    func removing(_ chosen: MessagesCommand.ChosenChats, from list: [String], typed: String) throws -> [String] {
        // The owner named one old entry, and means that one.
        if let entry = entries.first(where: { $0.typed == typed }), !entry.chats.allSatisfy({ MessagesVisibility.overlaps($0, [typed]) }) {
            return list.filter { $0 != typed }
        }
        let shown = Set(chosen.entries + [typed])
        var result: [String] = []
        for item in chosen.removed(from: list, typed: typed) {
            guard let entry = entries.first(where: { $0.typed == item }), entry.chats.contains(where: { MessagesVisibility.overlaps($0, shown) }) else {
                result.append(item)
                continue
            }
            guard entry.isClear else { throw MessagesError.hiddenEntryUnclear(item) }
            let there = (shown + entry.chats).map { ChatHandle($0.components(separatedBy: ";").last ?? $0) }
            result += entry.chats.filter { !MessagesVisibility.overlaps($0, shown) }
            result += entry.reading.ids.filter { !MessagesVisibility.overlaps($0, shown.union(entry.chats)) }
            result += (entry.reading.numbers + entry.reading.addresses).filter { !there.contains(where: HiddenEntry($0).names) }
            // By number, since the name may be the one that is to be shown.
            result += entry.people.filter { person in !there.contains(where: person.has) }.flatMap(\.handles)
        }
        var seen: Set<String> = []
        return result.filter { seen.insert($0).inserted }
    }

    /// What the owner should know about entries that are not plain ids. `names` gives
    /// the name of a chat by its id.
    func notes(names: [String: String]) -> [String] {
        entries.compactMap { entry in
            if !entry.isClear { return MessagesError.hiddenEntryUnclear(entry.typed).localizedDescription }
            guard entry.isGuess else { return nil }
            var shown: [String] = []
            for name in entry.chats.map({ names[$0] ?? $0 }) where !shown.contains(name) { shown.append(name) }
            let list = shown.prefix(5).joined(separator: ", ") + (shown.count > 5 ? " and \(shown.count - 5) more" : "")
            return shown.count == 1 ? "\"\(entry.typed)\" fits only in part. It hides \(list). If you meant someone else, hide them by their whole name or number."
                : "\"\(entry.typed)\" could mean more than one conversation, so all of these are hidden: \(list). To show one again, run `pippin messages exclude remove` with its id."
        }
    }
}

/// The number or address a chat is with, or the end of its id, read once for every entry.
struct ChatHandle: Hashable {
    let text: String
    fileprivate let address: String?
    fileprivate let phone: HiddenEntry.Phone?

    init(_ typed: String) {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        text = typed.lowercased()
        address = typed.contains("@") ? ContactIndex.normalizeEmail(typed) : nil
        phone = ChatName.isPhone(typed) ? HiddenEntry.Phone(typed) : nil
    }
}

/// What the text of an entry on the exclude list can stand for.
struct HiddenEntry {
    enum Fit: Int { case weak, part, whole }

    /// Ids of chats that stand among other words: "chat831 (family)".
    let ids: [String]
    /// Phone numbers as typed, and email addresses.
    let numbers: [String]
    let addresses: [String]
    private let phones: [Phone]
    /// The words to look up as a name; nil for an id or an address.
    let name: String?
    /// The part of an id that macOS keeps when it renames the rest, or what was typed.
    let id: String
    private let text: String
    private let isId: Bool
    /// It names a chat by itself, also one that is not there now.
    let isCertain: Bool
    /// The number has its country code, so a longer one that ends alike is someone else's.
    var isFull = false

    init(_ typed: String) {
        let clean = Self.clean(typed.replacing(/[\r\n]+/, with: ", ")).trimmingCharacters(in: CharacterSet(charactersIn: "\"'`\u{201c}\u{201d}\u{2018}\u{2019} "))
        // An id by itself. After ;-; comes a number, which may have spaces in it.
        let chat = clean.wholeMatch(of: /[^;]*;([\-+]);(.+)/).flatMap { match in
            match.output.2.contains(match.output.1 == "+" ? /[\s,;&]/ : /(?i)[,;&]|\band\b/) ? nil : match
        }
        let text = chat.map { String($0.output.2) } ?? clean
        self.text = text
        id = text.lowercased()
        isFull = chat != nil && text.wholeMatch(of: /\+\d+/) != nil
        let isGroup = chat?.output.1 == "+" || text.wholeMatch(of: /(?i)chat\d+|urn:.+|[0-9a-f]{32}|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/) != nil
        isId = chat != nil || isGroup
        guard !isGroup, !text.isEmpty else {
            (ids, numbers, addresses, phones, name, isCertain) = ([], [], [], [], nil, true)
            return
        }
        let anId = /(?i)(?:\b[a-z]+;[\-+];)?\b(?:chat\d+|[0-9a-f]{32})\b|\b[a-z]+;\+;[^\s,;&"'<>()]+/
        ids = chat == nil ? text.matches(of: anId).map { String($0.output) } : []
        let others = ids.isEmpty ? text : text.replacing(anId, with: " ").replacing(/(?i)\b[a-z]+;-;/, with: " ")
        addresses = others.matches(of: /[^\s<>,;:"()]+@[^\s<>,;:"()]+/).map { $0.output.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".'")) }
        let (runs, rest) = Self.numbers(in: others.replacing(/[^\s<>,;:"()]+@[^\s<>,;:"()]+/, with: " "))
        let isNumber = ChatName.isPhone(text)
        // A sender of eight digits is itself, and not the end of someone's number.
        numbers = chat != nil && text.wholeMatch(of: /\d{1,8}/) != nil ? [] : runs.isEmpty && isNumber ? [text] : runs
        let words = rest.replacing(/(?i)\b(tel|sms|mailto|imessage)\b:?/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let found = !ids.isEmpty || !addresses.isEmpty || !runs.isEmpty
        name = chat != nil ? nil : !found || isNumber ? text : words.contains(where: \.isLetter) ? words : nil
        phones = numbers.map(Phone.init)
        let digits = phones.map(\.digits.count)
        // A year or half a number says too little when no chat has it. Short codes have five or six digits.
        isCertain = chat != nil || !ids.isEmpty || !addresses.isEmpty || digits.contains { $0 >= 9 } || (typed.contains("+") && digits.contains { $0 >= 8 }) || (isNumber && digits.contains { (5 ... 6).contains($0) })
    }

    /// Each one an entry lists: "555-010-0001, Sam Rivera and Alex Kim". Nil for one alone.
    var parts: [String]? {
        guard !isId else { return nil }
        // Inside an id, ; does not end anything.
        let lines = text.contains(/;[\-+];/) ? text.replacing(/(?i)[,&]|;(?=\s)|\band\b/, with: "\n") : text.replacing(/(?i)[,;&]|\band\b/, with: "\n")
        let parts = lines.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        return parts.count > 1 ? parts : nil
    }

    /// Copied from Contacts, a number has invisible marks around it.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format && $0.properties.generalCategory != .control }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The phone numbers in a text, whatever stands between their digits, and the text without them.
    private static func numbers(in text: String) -> (found: [String], rest: String) {
        var (found, rest, run, gap) = ([String](), "", "", 0)
        func end() {
            if Phone(run).digits.count >= Phone.enough {
                found.append(run)
                // Two numbers with a slash or a space between them.
                found += run.split { $0 == "/" || $0 == "|" || $0.isWhitespace }.map(String.init).filter { $0 != run && Phone($0).digits.count >= Phone.enough }
                rest += " "
            } else {
                rest += run
            }
            (run, gap) = ("", 0)
        }
        for character in text {
            let isDigit = character == "*" || Phone.digit(character) != nil
            if isDigit {
                run.append(character)
                gap = 0
            } else if run.isEmpty {
                if character == "+" || character == "(" { run.append(character) } else { rest.append(character) }
            } else if character.isLetter || ",;&\n".contains(character) || gap == 3 || (character == "+" && run.contains(where: \.isNumber)) {
                end()
                if character == "+" { run.append(character) } else { rest.append(character) }
            } else {
                run.append(character)
                gap += 1
            }
        }
        end()
        return (found, rest)
    }

    func names(_ handle: ChatHandle) -> Bool {
        guard !handle.text.isEmpty else { return false }
        if handle.text == id { return true }
        if let address = handle.address { return addresses.contains(address) }
        guard let phone = handle.phone else { return false }
        return phones.contains { $0.couldBe(phone, isFull: isFull) }
    }

    /// How well `typed` fits a name. Part is by whole words, as "Rivera" for Sam Rivera
    /// or "Sam Rivera (work)"; "Mom" for Moms of Lakewood is weak.
    static func fit(_ typed: String, _ name: String) -> Fit? {
        let (typed, name) = (clean(typed), clean(name))
        guard !typed.isEmpty, !name.isEmpty else { return nil }
        if ChatName.folded(typed) == ChatName.folded(name) { return .whole }
        let (asked, has) = (ChatName.words(typed), ChatName.words(name))
        guard !asked.isEmpty, !has.isEmpty else { return nil }
        if Set(asked).isSubset(of: has) || (has.count > 1 && Set(has).isSubset(of: asked)) { return .part }
        return asked.allSatisfy { word in has.contains { $0.hasPrefix(word) } } ? .weak : nil
    }

    /// The people `name` may mean, and how sure that is. Nil when Contacts cannot be read.
    static func people(_ name: String, in contacts: (String) -> [HiddenChats.Person]?) -> [(person: HiddenChats.Person, fit: Fit)]? {
        guard !ChatName.isPhone(name), name.contains(where: { !$0.isNumber && !$0.isWhitespace && !($0.isASCII && $0.isPunctuation) }) else { return [] }
        guard let found = contacts(name) else { return nil }
        // Contacts also goes by nicknames, which it does not say.
        if !found.isEmpty {
            let isWords = !ChatName.words(name).isEmpty
            return found.compactMap { person in (fit(name, person.name) ?? (isWords ? .part : nil)).map { (person, $0) } }
        }
        // "Dr. Sam Rivera", "Sam Rivera (work)", "Sam Rivera and Alex Kim"
        var result: [(person: HiddenChats.Person, fit: Fit)] = []
        for segment in name.replacing(/(?i)[()\[\],;\/&|:"]|\s[-\u{2013}\u{2014}]\s|\band\b/, with: "\n").split(separator: "\n") {
            let words = segment.split(whereSeparator: \.isWhitespace).prefix(8)
            lengths: for length in stride(from: words.count, through: min(2, words.count), by: -1) where length > 0 {
                for start in 0 ... (words.count - length) {
                    let phrase = words.dropFirst(start).prefix(length).joined(separator: " ")
                    let people = (contacts(phrase) ?? []).filter { fit(phrase, $0.name) != .weak }
                    guard !people.isEmpty else { continue }
                    result += people.map { ($0, .part) }
                    break lengths
                }
            }
        }
        return result
    }

    /// A phone number down to its digits. macOS masks some with `*`, which fits any digit.
    struct Phone: Hashable {
        /// Fewer are a short code, which only fits itself.
        static let enough = 7
        let digits: [Character]
        /// Written with its country code.
        private let isWhole: Bool
        private let readings: [[Character]]

        static func digit(_ character: Character) -> Character? {
            character.wholeNumberValue.flatMap { (0 ... 9).contains($0) ? Character(String($0)) : nil }
        }

        init(_ typed: String) {
            func digits(_ text: String) -> [Character] { text.compactMap { $0 == "*" ? $0 : Self.digit($0) } }
            var all = digits(typed)
            isWhole = typed.contains("+")
            // Mexico and Argentina had one more digit after the country code, which some still write.
            if isWhole, all.count == 13, ["521", "549"].contains(String(all.prefix(3))) { all.remove(at: 2) }
            self.digits = all
            var readings = [all]
            // +44 (0)20 7946 0958 is +442079460958, and so is 020 7946 0958 or 011 44 20 7946 0958 without its first digits.
            // A copy's name: 555 010 0001 (2)
            if let copy = typed.firstRange(of: /\(\d{1,2}\)\s*$/) { readings.append(digits(String(typed[..<copy.lowerBound]))) }
            if typed.contains("(0)") { readings.append(digits(typed.replacingOccurrences(of: "(0)", with: ""))) }
            if isWhole {
                for index in 1 ... 4 where all.count > 10 && all[index] == "0" {
                    readings.append(Array(all[..<index] + all[(index + 1)...]))
                }
            } else {
                readings.append(Array(all.drop { $0 == "0" }))
                if all.starts(with: ["0", "1", "1"]) { readings.append(Array(all.dropFirst(3))) }
            }
            self.readings = readings
        }

        private static func fit(_ a: some Collection<Character>, _ b: some Collection<Character>) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0 == $1 || $0 == "*" || $1 == "*" }
        }

        /// `isFull` when this one is known to have its country code.
        func couldBe(_ other: Phone, isFull: Bool = false) -> Bool {
            let theirs = other.digits
            guard !theirs.isEmpty else { return false }
            if digits.count > 15, theirs.count >= Self.enough {
                // Two numbers typed as one. Hide them both.
                let end = theirs.suffix(10)
                return (0 ... digits.count - end.count).contains { Self.fit(digits[$0 ..< $0 + end.count], end) }
            }
            return readings.contains { mine in
                if Self.fit(mine, theirs) { return true }
                let short = min(mine.count, theirs.count)
                // Two whole numbers that only end alike are two people. Up to ten digits, the country code may be missing after the +.
                guard short >= Self.enough, !(isWhole && other.isWhole && (isFull || mine.count > 10)) else { return false }
                return Self.fit(mine.suffix(short), theirs.suffix(short)) || (short > 10 && Self.fit(mine.suffix(10), theirs.suffix(10)))
            }
        }
    }
}

extension MessagesDatabase {
    private struct HiddenRow {
        let id: String
        let identifier: String?
        let isGroup: Bool
        let title: String?
        /// What stands for it: its own identifier and the end of its id.
        let ends: Set<ChatHandle>
    }

    /// `list` read against the chats here. `contacts` finds people by name, and is asked
    /// only when an entry is one. It answers nil when Contacts cannot be read.
    func hidden(_ list: [String], contacts: (String) -> [HiddenChats.Person]?) throws -> HiddenChats {
        guard !list.isEmpty else { return HiddenChats(entries: []) }
        let rows = try readWrapping { db in
            try Row.fetchAll(db, sql: "SELECT guid, chat_identifier, display_name, style FROM chat").map { row in
                let (id, identifier): (String, String?) = (row["guid"] ?? "", row["chat_identifier"])
                return HiddenRow(
                    id: id, identifier: identifier, isGroup: (row["style"] ?? 0) == Self.groupChatStyle, title: row["display_name"],
                    ends: Set(Set([identifier, id.components(separatedBy: ";").last].compactMap { $0 }).map(ChatHandle.init))
                )
            }
        }
        return HiddenChats(entries: list.map { typed in
            var entry = Self.read(typed, rows: rows, contacts: contacts)
            // Not one name or number: each of those it lists must be told.
            guard !entry.isSettled, let parts = entry.reading.parts else { return entry }
            let read = parts.map { Self.read($0, rows: rows, contacts: contacts) }
            for part in read {
                entry.chats += part.chats.filter { !entry.chats.contains($0) }
                entry.people += part.people.filter { person in !entry.people.contains { $0.name == person.name && $0.handles == person.handles } }
                entry.who.formUnion(part.who)
            }
            entry.isClear = read.allSatisfy(\.isClear)
            entry.isGuess = entry.who.count > 1 || read.contains(where: \.isGuess)
            return entry
        })
    }

    private static func read(_ typed: String, rows: [HiddenRow], contacts: (String) -> [HiddenChats.Person]?) -> HiddenChats.Entry {
        var reading = HiddenEntry(typed)
        var hidden = rows.filter { isExcluded(guid: $0.id, identifier: $0.identifier, by: [typed]) }
        let isExact = !hidden.isEmpty && reading.ids.isEmpty && reading.parts == nil
        // A number that is there as it was typed is that one.
        if isExact { reading.isFull = true }
        func add(_ more: [HiddenRow]) { hidden += more.filter { row in !hidden.contains { $0.id == row.id } } }
        add(rows.filter { row in row.isGroup ? row.ends.contains { $0.text == reading.id } : row.ends.contains(where: reading.names) })
        if !reading.ids.isEmpty { add(rows.filter { isExcluded(guid: $0.id, identifier: $0.identifier, by: Set(reading.ids)) }) }

        var entry = HiddenChats.Entry(typed: typed, reading: reading)
        entry.isClear = reading.isCertain || !hidden.isEmpty
        entry.isSettled = isExact
        if !isExact, let name = reading.name {
            let byNumber = hidden
            let found = HiddenEntry.people(name, in: contacts)
            // A card with no number or address says nothing of which chat was meant.
            var people = (found ?? []).filter { !$0.person.handles.isEmpty }
            // Beside a number, "Sam" is a label: that Sam's other chats, and not everyone called Sam.
            let labelled = people.filter { match in byNumber.contains { $0.ends.contains(where: match.person.has) } }
            people = !labelled.isEmpty ? labelled : byNumber.isEmpty ? people : people.filter { $0.fit != .weak }
            let groups = rows.filter(\.isGroup).compactMap { row in row.title.flatMap { HiddenEntry.fit(name, $0) }.map { (row: row, fit: $0) } }
                .filter { byNumber.isEmpty || $0.fit == .whole }
            let asked = Set(ChatName.words(name))
            // "Sam and Jean" is the group called that, and not Sam and Jean.
            if groups.contains(where: { $0.fit == .whole }) { people = people.filter { asked.isSubset(of: ChatName.words($0.person.name)) } }
            let theirs = people.map { match in (match.fit, rows.filter { row in !row.isGroup && row.ends.contains(where: match.person.has) }) }
            add(groups.map(\.row) + theirs.flatMap(\.1))
            entry.people = people.map(\.person)
            let fits = people.map(\.fit) + groups.map(\.fit)
            // Without Contacts, only a group's whole name is sure to be the one that was meant.
            entry.isClear = entry.isClear || fits.contains(.whole) || (found != nil && fits.contains(.part))
            entry.isGuess = byNumber.isEmpty && (groups.contains { $0.fit != .whole } || theirs.contains { $0.0 != .whole && !$0.1.isEmpty })
            entry.isSettled = byNumber.isEmpty && (fits.contains(.whole) || people.contains { $0.fit == .part && asked.isSubset(of: ChatName.words($0.person.name)) })
        }
        entry.chats = hidden.map(\.id)
        entry.who = Set(hidden.map { row in
            row.isGroup ? row.id : entry.people.first { row.ends.contains(where: $0.has) }.map { "\($0.name) \($0.handles)" } ?? person(row.identifier ?? row.id)
        })
        entry.isGuess = entry.isGuess || entry.who.count > 1
        return entry
    }

    /// One key for the iMessage and SMS chats with one number.
    private static func person(_ handle: String) -> String {
        let digits = handle.filter(\.isNumber)
        return handle.contains("@") || digits.isEmpty ? handle.lowercased() : !handle.contains("+") && digits.count == 10 ? "1" + digits : digits
    }
}

extension MessagesCommand {
    /// The exclude list, read against the chats in `db`.
    static func hidden(_ config: PippinConfig?, in db: MessagesDatabase) throws -> HiddenChats {
        try hidden(config?.messages?.excludedThreads ?? [], config, in: db)
    }

    static func hidden(_ list: [String], _ config: PippinConfig?, in db: MessagesDatabase) throws -> HiddenChats {
        try db.hidden(list) { name in
            // Nothing of it is shown to an agent, so it is read also for an app that has Contacts switched off.
            guard config?.resolveContacts != false, ContactsBridge.authorizationStatus() == .authorized else { return nil }
            return try? ContactsBridge.searchByName(name, fields: ["phones", "emails"]).map { HiddenChats.Person(name: $0.fullName, handles: ($0.phones + $0.emails).map(\.value)) }
        }
    }

    /// What a read leaves out. When an entry cannot be matched to anyone, an agent that
    /// may read every chat reads none: one of them could be the one the owner hid.
    static func excluded(_ config: PippinConfig?, visible: Set<String>?, in db: MessagesDatabase) throws -> Set<String> {
        let hidden = try hidden(config, in: db)
        if visible == nil, CallerIdentity.currentId() != nil, let typed = hidden.unclear.first { throw MessagesError.hiddenEntryUnclear(typed) }
        return hidden.all
    }
}
