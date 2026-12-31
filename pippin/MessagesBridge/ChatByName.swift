import Foundation
import GRDB

/// A conversation and the name a person uses for it: a group's own name, or the
/// contact on the other side of a one-to-one chat.
public struct NamedChat: Sendable, Equatable {
    public let id: String
    public let name: String
    public let isGroup: Bool
    /// Contact names of the people in it.
    let people: [String]
    /// The number or address, when two contacts have this name.
    var handle: String?
    /// A group nobody named. `name` lists who is in it, to say back but not to look up.
    var unnamed = false

    /// Two chats with one person (iMessage and SMS, a number and an email
    /// address) are one conversation to whoever asks for it by name.
    var who: String { isGroup ? id : ChatName.folded(name) + "|" + (handle ?? "") }

    var described: String {
        isGroup ? "the group \(name)" : handle.map { "\(name) (\($0))" } ?? name
    }
}

/// Telling a name from an id, and matching one against the names on this Mac.
enum ChatName {
    /// Whether `typed` is a chat id (macOS masks digits of some with `*`), phone
    /// number or email address, which is used as it stands, and not a name to look up.
    static func isId(_ typed: String) -> Bool {
        typed.wholeMatch(of: /[^;]+;[-+];.+/) != nil || typed.wholeMatch(of: /[^\s@]+@[^\s@]+/) != nil
            || typed.hasPrefix("urn:") || typed.wholeMatch(of: /chat\d+/) != nil || isPhone(typed)
    }

    static func isPhone(_ typed: String) -> Bool {
        typed.wholeMatch(of: /\+?[\d\s().*\-]+/) != nil && typed.contains(where: \.isNumber)
    }

    static func folded(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func words(_ name: String) -> [String] {
        folded(name).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The chats `typed` names: the whole name if any chat has it, else names in
    /// which every word typed starts a word ("sam" finds "Sam Rivera"). `whole`
    /// allows only the first. Never picks between two people or groups.
    static func matches(_ typed: String, in chats: [NamedChat], whole: Bool = false) throws -> [NamedChat] {
        let wanted = folded(typed)
        let chats = chats.filter { !$0.unnamed }
        guard !wanted.isEmpty else { return [] }
        var found = chats.filter { folded($0.name) == wanted }
        if found.isEmpty, !whole {
            let asked = words(typed)
            guard !asked.isEmpty else { return [] }
            found = chats.filter { chat in
                let has = words(chat.name)
                return asked.allSatisfy { word in has.contains { $0.hasPrefix(word) } }
            }
        }
        guard Set(found.map(\.who)).count <= 1 else {
            var names: [String] = []
            for chat in found {
                if !names.contains(chat.described) { names.append(chat.described) }
            }
            throw MessagesError.ambiguousName(typed, names)
        }
        return found
    }
}

extension MessagesDatabase {
    /// Every group, and every chat with someone in Contacts. `excluded` ones are left out, or
    /// with `onlyExcluded` they are the only ones; `visible` limits it to what an
    /// agent may read, so a refusal never tells of a chat outside that.
    func namedChats(
        excluded: Set<String>, onlyExcluded: Bool = false, visible: Set<String>?, contactIndex: ContactIndex
    ) throws -> [NamedChat] {
        try readWrapping { db in
            try Self.namedChats(db: db, excluded: excluded, onlyExcluded: onlyExcluded, visible: visible, contactIndex: contactIndex)
        }
    }

    static func namedChats(
        db: Database, excluded: Set<String>, onlyExcluded: Bool = false, visible: Set<String>?, contactIndex: ContactIndex
    ) throws -> [NamedChat] {
        let rows = try Row.fetchAll(db, sql: "SELECT ROWID, guid, chat_identifier, display_name, style FROM chat ORDER BY ROWID DESC")
            .filter { row in
                let (guid, identifier): (String, String?) = (row["guid"] ?? "", row["chat_identifier"])
                return isExcluded(guid: guid, identifier: identifier, by: excluded) == onlyExcluded
                    && (visible.map { isExcluded(guid: guid, identifier: identifier, by: $0) } ?? true)
            }
        let participants = try fetchParticipants(db: db, chatRowIds: rows.compactMap { $0["ROWID"] as Int64? }, contactIndex: contactIndex)
        return rows.compactMap { row in
            let people = participants[row["ROWID"] ?? 0] ?? []
            let isGroup = (row["style"] ?? 0) == groupChatStyle
            let given: String? = isGroup ? row["display_name"] : conversationDisplayName(explicit: row["display_name"], participants: people)
            let unnamed = given?.isEmpty ?? true
            guard isGroup || !unnamed else { return nil }
            let members = people.map { $0.displayName ?? $0.handle }
            let name = unnamed ? "a group with " + members.prefix(4).joined(separator: ", ") + (members.count > 4 ? " and \(members.count - 4) more" : "") : given ?? ""
            return NamedChat(
                id: row["guid"] ?? "", name: name, isGroup: isGroup, people: people.compactMap(\.displayName),
                handle: !isGroup && contactIndex.isShared(name) ? people.first?.handle : nil, unnamed: unnamed
            )
        }
    }

    /// Whether `id` is a chat's own id, of a form `ChatName.isId` does not know.
    func hasChat(_ id: String, excluded: Set<String>, onlyExcluded: Bool, visible: Set<String>?) throws -> Bool {
        try !chats(withId: id, excluded: excluded, onlyExcluded: onlyExcluded, visible: visible).isEmpty
    }

    func chats(withId id: String, excluded: Set<String>, onlyExcluded: Bool, visible: Set<String>?) throws -> [String] {
        try readWrapping { db in
            try Row.fetchAll(db, sql: "SELECT guid, chat_identifier FROM chat WHERE guid = ? OR chat_identifier = ?", arguments: [id, id]).filter { row in
                Self.isExcluded(guid: row["guid"] ?? "", identifier: row["chat_identifier"], by: excluded) == onlyExcluded
                    && (visible.map { Self.isExcluded(guid: row["guid"] ?? "", identifier: row["chat_identifier"], by: $0) } ?? true)
            }.compactMap { $0["guid"] }
        }
    }

    /// Ids of the one-to-one chats with a phone number, however it was typed. `sending`
    /// does not take a number that only ends alike.
    func chats(withNumber typed: String, sending: Bool = false, excluded: Set<String>, onlyExcluded: Bool, visible: Set<String>?) throws -> [String] {
        // No phone number is longer. Two of them typed as one must not match the second.
        guard typed.filter(\.isNumber).count <= 15 else { return [] }
        let wanted = Set(ContactIndex.phoneKeys(typed))
        return try readWrapping { db in
            try Row.fetchAll(db, sql: "SELECT guid, chat_identifier FROM chat WHERE style != ?", arguments: [Self.groupChatStyle])
                .filter { row in
                    let identifier: String = row["chat_identifier"] ?? ""
                    guard ChatName.isPhone(identifier), Self.isExcluded(guid: row["guid"] ?? "", identifier: identifier, by: excluded) == onlyExcluded,
                          visible.map({ Self.isExcluded(guid: row["guid"] ?? "", identifier: identifier, by: $0) }) ?? true
                    else { return false }
                    return sending ? ContactIndex.sameHandle(typed, identifier) : !wanted.isDisjoint(with: ContactIndex.phoneKeys(identifier))
                }
                .compactMap { $0["guid"] }
        }
    }
}

extension MessagesCommand {
    /// What a call that hides, shows or names a conversation settled on.
    struct ChosenChats {
        /// Entries for the exclude list or an agent's list.
        var entries: [String]
        /// The ones found by name, to say back.
        var named: [NamedChat] = []
        /// Groups the person is in.
        var notCovered: [MessagesNamedConversation]?

        var conversations: [MessagesNamedConversation]? {
            named.isEmpty ? nil : named.map { MessagesNamedConversation(id: $0.id, name: $0.name) }
        }

        func added(to list: [String]) -> [String] {
            list + entries.filter { !list.contains($0) }
        }

        /// `list` without what was typed, and without any other entry for the
        /// same chats, however it is written, which would leave them as they were.
        func removed(from list: [String], typed: String) -> [String] {
            list.filter { !MessagesVisibility.overlaps($0, Set(entries + [typed])) }
        }
    }

    /// Entries for `--chat` options, with what to tell the owner about them.
    static func chatEntries(_ typed: [String]) throws -> (entries: [String], warnings: [String]) {
        let chosen = try MessagesVisibility.entries(typed).map { $0 == MessagesVisibility.everyChat ? ChosenChats(entries: [$0]) : try choose($0, for: .allow) }
        let groups = chosen.flatMap { $0.notCovered ?? [] }.map(\.name)
        return (chosen.flatMap(\.entries), groups.isEmpty ? [] : [
            "A person's name covers one-to-one chats only. Name these groups too if you want them: \(groups.prefix(5).joined(separator: ", "))\(groups.count > 5 ? " and \(groups.count - 5) more" : "").",
        ])
    }

    /// Who a hidden chat is with, for the form that asks the owner to show it
    /// again. The agent that asked is not told.
    static func whoIsHidden(_ typed: String) -> String {
        // The server asks, and must not wait on Contacts for long.
        let found = ConcurrentSlot<String>()
        _ = runConcurrentlyWithBudget(budgetMs: 5000, [{ found.set(findWhoIsHidden(typed)) }])
        return found.get() ?? "Pippin could not look up the name in time. Check the id before you allow this."
    }

    private static func findWhoIsHidden(_ typed: String) -> String {
        let unknown = "Pippin knows no name for it. Check the id before you allow this."
        guard let config = try? AIProviderFactory.loadConfigOrThrow(), let db = try? MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
        else { return unknown }
        guard let hidden = try? hidden(config, in: db) else { return unknown }
        let (list, contacts) = (config.messages?.excludedThreads ?? [], contactIndex(config: config))
        guard let chosen = try? choose(typed, among: true, excluded: hidden.all, visible: nil, byAgent: true, open: { db }, contacts: { contacts }),
              let left = try? hidden.removing(chosen, from: list, typed: typed), let after = try? Self.hidden(left, config, in: db)
        else { return unknown }
        // Everything this would show, which can be more than one person for an entry as it was typed before 3.2.
        let opened = Set(hidden.entries.flatMap(\.chats)).subtracting(after.entries.flatMap(\.chats))
        let chats = (try? db.namedChats(excluded: hidden.all, onlyExcluded: true, visible: nil, contactIndex: contacts)) ?? []
        var names: [String] = []
        for id in hidden.entries.flatMap(\.chats) where opened.contains(id) {
            let chat = chats.first { $0.id == id }
            let name = chat.map { $0.isGroup ? $0.name : $0.described } ?? id.components(separatedBy: ";").last ?? id
            if !names.contains(name) { names.append(name) }
        }
        if after.unclear.count < hidden.unclear.count {
            names.append("Pippin cannot tell whom \"\(ApprovalCard.oneLine(typed, limit: 80))\" means. Without it, agents can read every conversation you did not hide another way")
        }
        return names.isEmpty ? unknown : names.joined(separator: ", ")
    }

    /// Turn what a person typed into ids. An id is passed on untouched, without
    /// opening Messages.
    static func choose(_ typed: String, for purpose: Purpose) throws -> ChosenChats {
        let config = try AIProviderFactory.loadConfigOrThrow()
        // The exclude list holds on top of what an agent is allowed, so a hidden chat is
        // found there like any other. Left out, its name would allow nothing without a word.
        let onlyShown = purpose == .hide || purpose == .unhide
        let listed = onlyShown ? config?.messages?.excludedThreads ?? [] : []
        // An id goes on the list without Messages being open, and nothing on it needs reading then.
        let excluded = listed.isEmpty || listed.contains(typed) || isPlainId(typed) ? Set(listed)
            : try {
                let hidden = try hidden(config, in: MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath()))
                // An agent is not told that a chat is hidden already.
                return purpose == .hide && CallerIdentity.currentId() == nil ? hidden.sure : hidden.all
            }()
        return try choose(
            typed, among: purpose == .unhide, whole: purpose == .allow,
            excluded: excluded, visible: MessagesVisibility.visible(config: config),
            byAgent: CallerIdentity.currentId() != nil,
            open: { try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath()) },
            contacts: { contactIndex(config: config) }
        )
    }

    /// Whether `choose` passes `typed` on as it stands.
    private static func isPlainId(_ typed: String) -> Bool {
        ChatName.isId(typed) && (!ChatName.isPhone(typed) || typed.wholeMatch(of: /\+\d+/) != nil)
    }

    /// What the call does with the chat, which decides where a name is looked up.
    enum Purpose {
        case hide, unhide
        /// Lets an agent read it, which takes the whole name.
        case allow
        case disallow
    }

    /// `hidden` looks only among the excluded ones. `whole` takes no part of a name.
    static func choose(
        _ typed: String, among hidden: Bool, whole: Bool = false, excluded: Set<String>, visible: Set<String>?, byAgent: Bool,
        open: () throws -> MessagesDatabase, contacts: () -> ContactIndex
    ) throws -> ChosenChats {
        if hidden, excluded.contains(typed) { return ChosenChats(entries: [typed]) }
        if ChatName.isId(typed) {
            // A number typed the way people write it must not end up as an entry that hides nothing.
            guard !isPlainId(typed), !excluded.contains(typed) else { return ChosenChats(entries: [typed]) }
            let db = try open()
            let found = try db.chats(withNumber: typed, excluded: excluded, onlyExcluded: hidden, visible: visible)
            guard found.isEmpty else { return ChosenChats(entries: found) }
            // Hidden already, which only the owner is told.
            if !hidden, !byAgent, try !db.chats(withNumber: typed, excluded: excluded, onlyExcluded: true, visible: visible).isEmpty {
                return ChosenChats(entries: [])
            }
            throw MessagesError.numberNotFound(typed)
        }
        let db = try open()
        // By its full id, which still says what it is when the chat is gone.
        let known = try db.chats(withId: typed, excluded: excluded, onlyExcluded: hidden, visible: visible)
        guard known.isEmpty else { return ChosenChats(entries: known) }
        let contacts = contacts()
        let chats = try db.namedChats(excluded: excluded, onlyExcluded: hidden, visible: visible, contactIndex: contacts)
        // The owner's yes covers what the approval form shows, so an agent must give the whole name there.
        let found = try ChatName.matches(typed, in: chats, whole: whole || (hidden && byAgent))
        guard let first = found.first else {
            if !byAgent, !hidden {
                if whole, let near = try ChatName.matches(typed, in: chats).first { throw MessagesError.partOfName(typed, near.name) }
                let already = try ChatName.matches(typed, in: db.namedChats(excluded: excluded, onlyExcluded: true, visible: visible, contactIndex: contacts), whole: true)
                if !already.isEmpty { return ChosenChats(entries: [], named: already) }
            }
            throw MessagesError.nameNotFound(typed, contactsOff: contacts.isEmpty)
        }
        var chosen = ChosenChats(entries: found.map(\.id), named: found)
        if !hidden, !first.isGroup {
            let groups = chats.filter { $0.isGroup && $0.people.contains(first.name) }
            if !groups.isEmpty { chosen.notCovered = groups.map { MessagesNamedConversation(id: $0.id, name: $0.name) } }
        }
        return chosen
    }
}
