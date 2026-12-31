import Contacts
import Foundation

/// An in-memory reverse index from a communication handle (phone number or email
/// address) to a contact's display name, so Messages/Mail output can tie a
/// sender to an Apple Contacts entry.
///
/// Built once per command — from `ContactIndexCache` when the address book is
/// unchanged, else from a single `CNContactStore` enumeration (handles in
/// one message/mail page typically number in the tens) — then queried O(1) per
/// handle. Phone numbers are normalized to digits because chat.db handles are
/// E.164-ish (`+15551234567`) while `CNPhoneNumber.stringValue` is free-form
/// (`(555) 123-4567`); matching on full-digits plus the last 10 bridges the
/// country-code difference without the false positives of shorter suffixes.
public struct ContactIndex: Sendable {
    private(set) var byPhone: [String: String] = [:]
    private(set) var byEmail: [String: String] = [:]
    /// Phone numbers as Contacts has them, digits and a leading +. `byPhone` also
    /// matches on the last ten digits, which is good enough to read by, not to send by.
    private(set) var written: [String: String] = [:]
    /// Names more than one contact has, as `ChatName.folded` writes them.
    private(set) var shared: Set<String> = []
    private var seen: Set<String> = []
    /// False when there was no time to read all of Contacts.
    var isComplete = true

    public init() {}

    /// Rebuild from cached final maps (already post-first-write-wins, with
    /// normalized keys) — direct population, no re-normalization. Used by
    /// `ContactIndexCache` on a history-token hit.
    /// `resuming` a scan needs the names it saw, to notice a second one.
    init(byPhone: [String: String], byEmail: [String: String], written: [String: String] = [:], shared: Set<String> = [], resuming: Bool = false) {
        self.byPhone = byPhone
        self.written = written
        self.byEmail = byEmail
        self.shared = shared
        if resuming { seen = Set((Array(byPhone.values) + Array(byEmail.values)).map(ChatName.folded)) }
    }

    /// Whether two contacts have this name, so that it says nothing of which one.
    func isShared(_ name: String) -> Bool {
        shared.contains(ChatName.folded(name))
    }

    /// Whether a contact has this whole name.
    func hasName(_ name: String) -> Bool {
        let wanted = ChatName.folded(name)
        return byPhone.values.contains { ChatName.folded($0) == wanted } || byEmail.values.contains { ChatName.folded($0) == wanted }
    }

    /// The name to put beside a number a text would go to. The last ten digits
    /// alone could be someone else's in another country.
    func sendingName(for handle: String) -> String? {
        if handle.contains("@") { return displayName(for: handle) }
        let names = written.filter { Self.sameHandle($0.key, handle) }.sorted { $0.key < $1.key }.map(\.value)
        // The one that reading shows, where several contacts have the number.
        return names.first { $0 == displayName(for: handle) } ?? names.first
    }

    /// `true` when nothing was indexed — callers can skip resolution entirely.
    public var isEmpty: Bool {
        byPhone.isEmpty && byEmail.isEmpty
    }

    /// Index one contact's handles under `name`. First write wins per key, so a
    /// later contact can't clobber an earlier exact match.
    public mutating func add(name: String, phones: [String], emails: [String]) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // Two cards with a number or address in common are one person.
        let same = phones.contains { Self.phoneKeys($0).contains { byPhone[$0].map(ChatName.folded) == ChatName.folded(name) } }
            || emails.contains { byEmail[Self.normalizeEmail($0)].map(ChatName.folded) == ChatName.folded(name) }
        if !phones.isEmpty || !emails.isEmpty, !seen.insert(ChatName.folded(name)).inserted, !same { shared.insert(ChatName.folded(name)) }
        for email in emails {
            let key = Self.normalizeEmail(email)
            if !key.isEmpty, byEmail[key] == nil { byEmail[key] = name }
        }
        for phone in phones {
            let number = phone.filter { $0.isNumber || $0 == "+" }
            if !number.isEmpty, written[number] == nil { written[number] = name }
            for key in Self.phoneKeys(phone) where byPhone[key] == nil {
                byPhone[key] = name
            }
        }
    }

    /// Resolve a handle (phone or email) to a contact display name, or nil.
    public func displayName(for handle: String) -> String? {
        let handle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if handle.contains("@") {
            let key = Self.normalizeEmail(handle)
            return key.isEmpty ? nil : byEmail[key]
        }
        let digits = handle.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        if let exact = byPhone[digits] { return exact }
        if digits.count > 10 { return byPhone[String(digits.suffix(10))] }
        return nil
    }

    // MARK: - Normalization (pure, testable)

    /// Lowercase, strip a `mailto:` prefix, and unwrap a `Name <addr>` header form
    /// down to the bare address.
    static func normalizeEmail(_ raw: String) -> String {
        var email = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if email.hasPrefix("mailto:") { email.removeFirst("mailto:".count) }
        if let open = email.firstIndex(of: "<"), let close = email.firstIndex(of: ">"), open < close {
            email = String(email[email.index(after: open) ..< close])
                .trimmingCharacters(in: .whitespaces)
        }
        return email
    }

    /// Whether two numbers or addresses are the same one, for sending. Unlike
    /// `phoneKeys`, two numbers that only end alike are not: +33 6 12 34 56 78
    /// and +1 361 234 5678 are two people.
    static func sameHandle(_ a: String, _ b: String) -> Bool {
        if a.contains("@") || b.contains("@") { return normalizeEmail(a) == normalizeEmail(b) }
        let (x, y) = (a.filter(\.isNumber), b.filter(\.isNumber))
        let (xIsWhole, yIsWhole) = (a.contains("+"), b.contains("+"))
        if x == y { return !x.isEmpty && (xIsWhole == yIsWhole || x.count != 10) }
        // One of them may be written without its country code.
        let (long, short, shortIsWhole) = x.count > y.count ? (x, y, yIsWhole) : (y, x, xIsWhole)
        guard short.count == 10, !shortIsWhole, long.count <= 13, long.hasSuffix(short) else { return false }
        return long.count > 11 || long.hasPrefix("1") || long.hasPrefix("7")
    }

    /// Digit-only keys for a phone number: the full digit string plus, when it has
    /// more than 10 digits, its last 10 (drops a leading country code).
    static func phoneKeys(_ raw: String) -> [String] {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty else { return [] }
        var keys = [digits]
        if digits.count > 10 { keys.append(String(digits.suffix(10))) }
        return keys
    }
}

public extension ContactsBridge {
    /// Build a `ContactIndex` from one `CNContactStore` enumeration. **Best
    /// effort:** returns an empty index (never throws, never prompts) when
    /// Contacts isn't already authorized, so sender enrichment silently no-ops
    /// rather than blocking or failing a Messages/Mail command. Enumeration is
    /// synchronous/blocking — call inside `detachBlocking`. Bounded by the soft
    /// timeout so a huge address book can't blow the command's budget.
    ///
    /// Persisted via `ContactIndexCache`: when the store's history token matches
    /// the cached one, the index is rebuilt from disk with no enumeration. A scan
    /// cut off by the deadline saves its progress and the next call resumes it,
    /// so an address book too big for one call still ends up cached. Any cache
    /// failure is a silent miss.
    static func contactIndex(
        softTimeoutMs: Int = SoftTimeout.defaultMs,
        cache: ContactIndexCache? = ContactIndexCache.shared
    ) -> ContactIndex {
        // Switched off for the app that started this server: its names stay out of Mail and Messages too.
        guard authorizationStatus() == .authorized, AgentScope.reaches(app: "contacts") else { return ContactIndex() }
        let store = CNContactStore()
        let token = store.currentHistoryToken
        if let token, let cached = cache?.load(matching: token) {
            return cached
        }
        let resumed = token.flatMap { cache?.loadPartial(matching: $0) }
        var index = resumed?.index ?? ContactIndex()
        let skip = resumed?.offset ?? 0
        var scanned = 0
        var timedOut = false
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        // Resuming by offset needs the same order on every run.
        request.sortOrder = .familyName
        let deadline = Date().addingTimeInterval(Double(SoftTimeout.clamp(softTimeoutMs)) / 1000.0)
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                if scanned < skip {
                    scanned += 1
                    return
                }
                if Date() >= deadline {
                    timedOut = true
                    stop.pointee = true
                    return
                }
                scanned += 1
                let name = CNContactFormatter.string(from: contact, style: .fullName)
                    ?? contact.organizationName
                index.add(
                    name: name,
                    phones: contact.phoneNumbers.map { $0.value.stringValue },
                    emails: contact.emailAddresses.map { $0.value as String }
                )
            }
        } catch {
            index.isComplete = false
            return index // possibly partial — return live results, never cache
        }
        persist(index, timedOut: timedOut, scanned: scanned, token: token, to: cache)
        index.isComplete = !timedOut
        return index
    }

    /// Write an enumerated index back to the cache: complete, or, after a soft
    /// timeout, marked incomplete with how far it got. No token, no write.
    static func persist(
        _ index: ContactIndex, timedOut: Bool, scanned: Int, token: Data?, to cache: ContactIndexCache?
    ) {
        guard let token else { return }
        cache?.store(index, token: token, resumeOffset: timedOut ? scanned : nil)
    }
}
