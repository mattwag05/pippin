import EventKit
import Foundation

/// Which accounts, mailboxes, calendars, lists and chats one caller may reach.
/// The owner sets it per agent (`pippin remote agent add` or `limit`); the
/// server hands it to every child it starts for that agent, and the code that
/// opens Mail, EventKit and the Messages database applies it. A nil field is
/// not limited, except chats: Messages is off for an agent until the owner turns
/// it on, for every chat or for the ones named.
struct AgentScope: Codable, Sendable, Hashable {
    /// `Account` or `Account/Mailbox`.
    var mail: [String]?
    /// Calendar names or ids.
    var calendars: [String]?
    /// Reminders list names or ids.
    var lists: [String]?
    /// Messages chat ids or handles, or `MessagesVisibility.everyChat`. Nil is none.
    var chats: [String]?
    /// Read tools by exact name. Write tools are granted separately.
    var readTools: [String]?
    /// Tool groups the agent has. Filled in from its grant, not set as a limit:
    /// a digest must not read an app the agent was not given.
    var apps: [String]?

    /// What a caller gets when its limits cannot be read.
    static let nothing = AgentScope(mail: [], calendars: [], lists: [], chats: [], readTools: [], apps: [])

    static let environmentKey = "PIPPIN_SCOPE"

    var environmentValue: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{unreadable"
    }

    /// The limits on this process; nil for the owner and for local clients.
    static func current(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> AgentScope? {
        if let value = environment[environmentKey] {
            return (try? JSONDecoder().decode(AgentScope.self, from: Data(value.utf8))) ?? nothing
        }
        // An agent's child is always given its limits, so none means something went wrong.
        return CallerIdentity.currentId(environment)?.hasPrefix("agent:") == true ? nothing : nil
    }

    /// Whether a tool group's reads differ for this caller, which rules out the
    /// server's in-process path (it runs with no caller's limits).
    func limits(app: String) -> Bool {
        if let apps, !apps.contains(app) { return true }
        // Mail shows names from Contacts, which the in-process path would not know to leave out.
        if let apps, app == "mail", !apps.contains("contacts") { return true }
        if apps != nil, !["mail", "calendar", "reminders", "contacts", "notes", "memos"].contains(app) { return true }
        return switch app {
        case "mail": mail != nil
        case "calendar": calendars != nil
        case "reminders": lists != nil
        case "messages": true
        default: mail != nil || calendars != nil || lists != nil
        }
    }

    /// Whether the person turned this app off for the agent app that started this
    /// server. It holds for tools that write into another app as well.
    static func requireApp(_ app: String, scope: AgentScope? = current(), caller: String? = CallerIdentity.currentId()) throws {
        guard caller == CallerIdentity.local.id, !allowsApp(app, scope: scope) else { return }
        throw AgentScopeError.appOff(app)
    }

    /// Whether the person left this app on for the agent app that started this
    /// server. Other callers have limits of their own.
    static func reaches(app: String, scope: AgentScope? = current(), caller: String? = CallerIdentity.currentId()) -> Bool {
        caller != CallerIdentity.local.id || allowsApp(app, scope: scope)
    }

    /// The same for what a command line reads: one that gathers from several apps
    /// may have run while one that is off now was still on.
    static func reaches(argv: [String], scope: AgentScope? = current(), caller: String? = CallerIdentity.currentId()) -> Bool {
        let named = argv.first { !$0.hasPrefix("-") }.flatMap(SetupApp.init(rawValue:))
        return (named.map { [$0] } ?? SetupApp.allCases).allSatisfy { reaches(app: $0.rawValue, scope: scope, caller: caller) }
    }

    /// Whether a tool that gathers from several apps may read this one for the current caller.
    static func allowsApp(_ app: String, scope: AgentScope? = current()) -> Bool {
        scope?.apps?.contains(app) ?? true
    }

    // MARK: Mail

    private var mailEntries: [(account: String, mailbox: String?)]? {
        mail?.map { entry in
            let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return (parts[0], parts.count == 2 && !parts[1].isEmpty ? parts[1] : nil)
        }
    }

    /// The accounts this caller may use, in the order the owner gave.
    var mailAccounts: [String] {
        var seen = Set<String>()
        return (mailEntries ?? []).map(\.account).filter { seen.insert($0).inserted }
    }

    /// The mailboxes of `account` this caller may read; nil for all of them.
    func mailboxes(of account: String) -> [String]? {
        guard let entries = mailEntries?.filter({ $0.account == account }) else { return nil }
        return entries.contains { $0.mailbox == nil } ? nil : entries.compactMap(\.mailbox)
    }

    func allowsAccount(_ account: String) -> Bool {
        mail == nil || mailAccounts.contains(account)
    }

    func allowsMail(account: String, mailbox: String) -> Bool {
        guard allowsAccount(account) else { return false }
        guard let named = mailboxes(of: account) else { return true }
        let wanted = MailEnvelopeIndex.mailboxNames(for: mailbox)
        return named.contains { !wanted.isDisjoint(with: MailEnvelopeIndex.mailboxNames(for: $0)) }
    }

    /// Whether a message id (`account||mailbox||number`) is within reach.
    func allowsMessage(_ compoundId: String) -> Bool {
        let parts = compoundId.components(separatedBy: "||")
        return parts.count == 3 && allowsMail(account: parts[0], mailbox: parts[1])
    }

    // MARK: Calendars and lists

    func allows(calendarTitle title: String, id: String, isReminders: Bool) -> Bool {
        guard let named = isReminders ? lists : calendars else { return true }
        return named.contains { $0 == id || $0.caseInsensitiveCompare(title) == .orderedSame }
    }
}

/// A read or write aimed outside what the owner allowed this agent. Names only
/// what the agent may use, never what else exists.
enum AgentScopeError: LocalizedError, RemediableError, Equatable {
    case account(String, allowed: [String])
    case mailbox(String, allowed: [String])
    case chooseAccount([String])
    case chooseMailbox([String])
    case chat(anyVisible: Bool)
    case eventStoreItem
    case appOff(String)
    case jobOfAppOff

    var agentCode: String {
        switch self {
        case .account, .mailbox, .eventStoreItem, .appOff, .jobOfAppOff: "outside_agent_limits"
        case .chooseAccount: "account_required"
        case .chooseMailbox: "mailbox_required"
        case .chat: "conversation_not_visible"
        }
    }

    private static func names(_ allowed: [String]) -> String {
        allowed.isEmpty ? "none" : allowed.map { "\"\($0)\"" }.joined(separator: ", ")
    }

    var errorDescription: String? {
        switch self {
        case let .account(name, allowed):
            "The mail account \"\(name)\" is outside this agent's limits. Accounts it may use: \(Self.names(allowed))."
        case let .mailbox(name, allowed):
            "The mailbox \"\(name)\" is outside this agent's limits. Mailboxes it may use: \(Self.names(allowed))."
        case let .chooseAccount(allowed):
            "Name one mail account for this call. Accounts this agent may use: \(Self.names(allowed))."
        case let .chooseMailbox(allowed):
            "Name one mailbox for this call. Mailboxes this agent may use: \(Self.names(allowed))."
        case let .chat(anyVisible):
            anyVisible
                ? "That conversation is not one the user lets this agent read. \(MessagesVisibility.howToAllow())"
                : "The user has not let this agent read Messages conversations."
        case .eventStoreItem:
            "That calendar or list is outside this agent's limits."
        case let .appOff(app):
            "The user turned \(app) off for Pippin in this app's settings."
        case .jobOfAppOff:
            "That job's output may hold text from an app the user turned off for Pippin in this app's settings."
        }
    }

    var nextStep: NextStep {
        switch self {
        case .account, .mailbox, .chooseAccount, .chooseMailbox: .call(tool: "mail_mailboxes", argv: ["mail", "mailboxes"])
        case let .chat(anyVisible):
            anyVisible
                ? .call(tool: "messages_list", argv: ["messages", "list"])
                : .human(MessagesVisibility.howToAllow())
        case .eventStoreItem, .appOff, .jobOfAppOff: .none
        }
    }
}

/// EventKit as one agent may see it. Everything Pippin asks of Calendar and
/// Reminders goes through a store, so a calendar outside the agent's limits is
/// simply not there: it cannot be listed, searched, read by id or changed.
final class ScopedEventStore: EKEventStore {
    private let scope: AgentScope

    init(scope: AgentScope) {
        self.scope = scope
        super.init()
    }

    /// The store a command should use: scoped for a limited agent, else plain.
    static func make(_ scope: AgentScope? = AgentScope.current()) -> EKEventStore {
        guard let scope, scope.calendars != nil || scope.lists != nil else { return EKEventStore() }
        return ScopedEventStore(scope: scope)
    }

    private func allows(_ calendar: EKCalendar?, _ type: EKEntityType) -> Bool {
        guard let calendar else { return false }
        return scope.allows(calendarTitle: calendar.title, id: calendar.calendarIdentifier, isReminders: type == .reminder)
    }

    private func allows(_ item: EKCalendarItem) -> Bool {
        allows(item.calendar, item is EKReminder ? .reminder : .event)
    }

    override func calendars(for entityType: EKEntityType) -> [EKCalendar] {
        super.calendars(for: entityType).filter { allows($0, entityType) }
    }

    override func calendar(withIdentifier identifier: String) -> EKCalendar? {
        guard let found = super.calendar(withIdentifier: identifier) else { return nil }
        // Each event or reminder in it is checked again by its own type.
        let types: [EKEntityType] = [.event, .reminder]
        return types.contains { found.allowedEntityTypes.contains($0 == .event ? .event : .reminder) && allows(found, $0) } ? found : nil
    }

    override var defaultCalendarForNewEvents: EKCalendar? {
        super.defaultCalendarForNewEvents.flatMap { allows($0, .event) ? $0 : nil }
            ?? calendars(for: .event).first { $0.allowsContentModifications }
    }

    override func defaultCalendarForNewReminders() -> EKCalendar? {
        super.defaultCalendarForNewReminders().flatMap { allows($0, .reminder) ? $0 : nil }
            ?? calendars(for: .reminder).first { $0.allowsContentModifications }
    }

    override func calendarItem(withIdentifier identifier: String) -> EKCalendarItem? {
        super.calendarItem(withIdentifier: identifier).flatMap { allows($0) ? $0 : nil }
    }

    override func calendarItems(withExternalIdentifier externalIdentifier: String) -> [EKCalendarItem] {
        super.calendarItems(withExternalIdentifier: externalIdentifier).filter { allows($0) }
    }

    override func event(withIdentifier identifier: String) -> EKEvent? {
        super.event(withIdentifier: identifier).flatMap { allows($0) ? $0 : nil }
    }

    // A predicate built with no calendars means every calendar, so results are
    // filtered as well as the predicates.
    override func events(matching predicate: NSPredicate) -> [EKEvent] {
        super.events(matching: predicate).filter { allows($0) }
    }

    override func enumerateEvents(matching predicate: NSPredicate, using block: @escaping EKEventSearchCallback) {
        super.enumerateEvents(matching: predicate) { event, stop in
            if self.allows(event) { block(event, stop) }
        }
    }

    override func fetchReminders(matching predicate: NSPredicate, completion: @escaping ([EKReminder]?) -> Void) -> Any {
        super.fetchReminders(matching: predicate) { found in
            completion(found?.filter { self.allows($0) })
        }
    }

    override func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        guard allows(event) else { throw AgentScopeError.eventStoreItem }
        try super.save(event, span: span, commit: commit)
    }

    override func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        guard allows(event) else { throw AgentScopeError.eventStoreItem }
        try super.remove(event, span: span, commit: commit)
    }

    override func save(_ reminder: EKReminder, commit: Bool) throws {
        guard allows(reminder) else { throw AgentScopeError.eventStoreItem }
        try super.save(reminder, commit: commit)
    }

    override func remove(_ reminder: EKReminder, commit: Bool) throws {
        guard allows(reminder) else { throw AgentScopeError.eventStoreItem }
        try super.remove(reminder, commit: commit)
    }

    /// A new list or calendar would sit outside the limits the owner set.
    override func saveCalendar(_: EKCalendar, commit _: Bool) throws {
        throw AgentScopeError.eventStoreItem
    }

    override func removeCalendar(_: EKCalendar, commit _: Bool) throws {
        throw AgentScopeError.eventStoreItem
    }
}

/// Which Messages chats the current caller may see. The exclude list is
/// applied after this and hides a chat from everyone.
enum MessagesVisibility {
    /// In a list of chats: every one. Never the id of a real chat.
    static let everyChat = "*"

    /// Nil for no limit: the owner's own commands, and an agent the owner gave
    /// every chat. An app on this Mac has them all until the owner names some.
    /// A caller on another machine has none until the owner gives it some.
    static func visible(
        config: PippinConfig?, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<String>? {
        guard let caller = CallerIdentity.currentId(environment) else { return nil }
        let named: [String]
        // An app on this Mac goes by the owner's list even when some apps are off for it.
        if let scope = AgentScope.current(environment), caller != CallerIdentity.local.id {
            named = scope.chats ?? []
        } else {
            named = config?.messages?.visibleToAgents ?? (caller == CallerIdentity.local.id ? [everyChat] : [])
        }
        return named.contains(everyChat) ? nil : Set(named)
    }

    /// How the owner lets this caller read a chat: the one asked for first, since an agent passes this on.
    static func howToAllow(to caller: String? = CallerIdentity.currentId()) -> String {
        let (one, all, note) = if caller?.hasPrefix("agent:") == true {
            ("pippin remote agent limit <agent> --chat \"<person or group>\"", "--chat all", ", with a --chat for each one it may read")
        } else if caller == nil || caller == CallerIdentity.local.id {
            ("pippin messages visible add \"<person or group>\"", "pippin messages visible all", "")
        } else {
            ("pippin messages visible add \"<person or group>\"", "pippin messages visible all --remote", ", which holds the apps on the Mac to the named ones too")
        }
        return "To allow one conversation, the user runs `\(one)` in Terminal\(note). `\(all)` opens every conversation, so name it only if they want that."
    }

    /// Whether an entry stands for a chat that one of `others` stands for too, however each is written.
    static func overlaps(_ entry: String, _ others: Set<String>) -> Bool {
        func covers(_ one: String, _ other: String) -> Bool {
            MessagesDatabase.isExcluded(guid: one, identifier: one.components(separatedBy: ";").last, by: [other])
        }
        return others.contains { covers(entry, $0) || covers($0, entry) }
    }

    /// What the owner typed, with `all` for every chat.
    static func entries(_ typed: [String]) -> [String] {
        typed.map { $0.lowercased() == "all" ? everyChat : $0 }
    }
}
