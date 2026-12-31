import Foundation
import GRDB

/// Who a text goes to, settled before anyone is asked about it: one existing
/// conversation, or one number or address with none yet.
struct TextRecipient: Equatable, Sendable {
    /// The conversation's id. Nil for a first message.
    let chat: String?
    /// The other person's number or address. Nil for a group.
    let handle: String?
    /// For a person to read: "Sam Rivera (+15551234567)".
    let name: String

    /// What a send is bound to, and what `--to` takes to mean exactly this one.
    var id: String { chat ?? handle ?? "" }

    /// Whether a chat in Messages' records is this one, or another with the same person.
    func isIn(chat guid: String, identifier: String?) -> Bool {
        guid == chat || (handle.map { ContactIndex.sameHandle($0, identifier ?? "") } ?? false)
    }
}

extension MessagesDatabase {
    /// Settles whom `typed` means: a name, number, address or id. Only among the
    /// conversations the caller may read, so a hidden one looks the same as none.
    /// A name must be the whole name, because a text cannot be taken back.
    func recipient(_ typed: String, excluded: Set<String>, visible: Set<String>?, contacts: () -> ContactIndex) throws -> TextRecipient {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPhone = ChatName.isPhone(typed)
        var ids: [String]
        // The number or address in an id, for a one-to-one chat that is not there.
        var handle: String?
        var known: ContactIndex?
        if isPhone {
            ids = try chats(withNumber: typed, sending: true, excluded: excluded, onlyExcluded: false, visible: visible)
            handle = typed
        } else if try ChatName.isId(typed) || hasChat(typed, excluded: excluded, onlyExcluded: false, visible: visible) {
            ids = try chatIds(typed, excluded: excluded, visible: visible)
            if !typed.contains(";+;"), let last = typed.components(separatedBy: ";").last, last.contains("@") || ChatName.isPhone(last) { handle = last }
        } else {
            let index = contacts()
            // Half of Contacts could hide that two people have this name.
            guard index.isComplete else { throw MessagesSendError.contactsUnread }
            known = index
            let named = try namedChats(excluded: excluded, visible: visible, contactIndex: index)
            let found = try ChatName.matches(typed, in: named, whole: true)
            ids = found.map(\.id)
            // Someone with this name and no conversation may be the one meant.
            if let first = found.first, index.isShared(typed) || (first.isGroup && index.hasName(typed)) {
                throw MessagesError.ambiguousName(typed, [first.described, "someone else in Contacts"])
            }
            guard !ids.isEmpty else {
                if let near = try ChatName.matches(typed, in: named).first { throw MessagesSendError.partOfName(typed, near.name) }
                throw MessagesError.nameNotFound(typed, contactsOff: index.isEmpty)
            }
        }
        // One person can have several chats: an iMessage and an SMS one, a number and an address.
        let found = try chats(ids).filter { chat in
            // Read as this contact's by its last ten digits, and really someone else's in another country.
            guard let known, let handle = chat.handle, let shown = known.displayName(for: handle) else { return true }
            return known.sendingName(for: handle) == shown
        }
        if let chat = found.first {
            if let other = found.first(where: { !Self.canBeOnePerson($0, chat) }) {
                throw MessagesError.ambiguousName(typed, [chat, other].map { $0.handle ?? $0.id })
            }
            return try TextRecipient(chat: chat.id, handle: chat.handle, name: describe(chat, known ?? contacts(), byName: known != nil))
        }
        guard let handle else { throw known == nil ? MessagesError.conversationNotFound(typed) : MessagesError.nameNotFound(typed, contactsOff: false) }
        guard visible == nil else { throw MessagesSendError.outsideLimits(typed) }
        let address = handle.contains("@") ? handle : handle.filter { $0.isNumber || $0 == "+" }
        // A short code, a masked number or two numbers in one are no one to write to first.
        // A national number that starts with 0 says nothing of its country.
        let isWhole = address.wholeMatch(of: /\+\d{10,15}|1?[1-9]\d{9}/) != nil && !handle.contains("*")
        guard handle.contains("@") || isWhole else { throw MessagesError.numberNotFound(typed) }
        return TextRecipient(chat: nil, handle: address, name: contacts().sendingName(for: address).map { "\($0) (\(address))" } ?? address)
    }

    private struct Chat {
        let rowId: Int64
        let id: String
        let isGroup: Bool
        let title: String?
        let handle: String?
    }

    private func chatIds(_ typed: String, excluded: Set<String>, visible: Set<String>?) throws -> [String] {
        let found = try readWrapping { db in
            try Row.fetchAll(db, sql: "SELECT guid, chat_identifier FROM chat").filter { row in
                let (guid, identifier): (String, String?) = (row["guid"] ?? "", row["chat_identifier"])
                return Self.isExcluded(guid: guid, identifier: identifier, by: [typed]) && !Self.isExcluded(guid: guid, identifier: identifier, by: excluded)
                    && (visible.map { Self.isExcluded(guid: guid, identifier: identifier, by: $0) } ?? true)
            }.compactMap { $0["guid"] as String? }
        }
        // Its own id names one chat. A bare address can be in several.
        return found.contains(typed) ? [typed] : found
    }

    private static func canBeOnePerson(_ a: Chat, _ b: Chat) -> Bool {
        guard let x = a.handle, let y = b.handle, !x.contains("@"), !y.contains("@") else { return true }
        return ContactIndex.sameHandle(x, y) || Set(ContactIndex.phoneKeys(x)).isDisjoint(with: ContactIndex.phoneKeys(y))
    }

    /// The one last written in comes first.
    private func chats(_ ids: [String]) throws -> [Chat] {
        guard !ids.isEmpty else { return [] }
        return try readWrapping { db in
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            return try Row.fetchAll(db, sql: """
            SELECT c.ROWID, c.guid, c.chat_identifier, c.display_name, c.style FROM chat c WHERE c.guid IN (\(marks))
            ORDER BY (SELECT MAX(j.message_id) FROM chat_message_join j WHERE j.chat_id = c.ROWID) DESC, c.ROWID DESC
            """, arguments: StatementArguments(ids)).map { row in
                let isGroup = (row["style"] ?? 0) == Self.groupChatStyle
                return Chat(rowId: row["ROWID"] ?? 0, id: row["guid"] ?? "", isGroup: isGroup, title: row["display_name"], handle: isGroup ? nil : row["chat_identifier"])
            }
        }
    }

    private func describe(_ chat: Chat, _ contacts: ContactIndex, byName: Bool) throws -> String {
        let people = try readWrapping { db in
            try Self.fetchParticipants(db: db, chatRowIds: [chat.rowId], contactIndex: contacts)[chat.rowId] ?? []
        }
        guard chat.isGroup else {
            let handle = chat.handle ?? people.first?.handle ?? chat.id
            return (byName ? people.first?.displayName : contacts.sendingName(for: handle)).map { "\($0) (\(handle))" } ?? handle
        }
        let names = people.map { $0.displayName ?? $0.handle }
        let who = names.prefix(6).joined(separator: ", ") + (names.count > 6 ? " and \(names.count - 6) more" : "")
        let title = chat.title.flatMap { $0.isEmpty ? nil : "the group \"\($0)\"" } ?? "a group"
        return "\(title) (\(names.count) other \(names.count == 1 ? "person" : "people"): \(who))"
    }

    /// Whether the owner hid the one-to-one chat with this number or address.
    func hides(_ handle: String, excluded: Set<String>) throws -> Bool {
        guard !excluded.isEmpty else { return false }
        func keys(_ handle: String) -> Set<String> {
            handle.contains("@") ? [ContactIndex.normalizeEmail(handle)] : Set(ContactIndex.phoneKeys(handle))
        }
        let hidden = try readWrapping { db in
            let rows = try Row.fetchAll(db, sql: "SELECT ROWID, guid, chat_identifier FROM chat WHERE style != ?", arguments: [Self.groupChatStyle])
                .filter { Self.isExcluded(guid: $0["guid"] ?? "", identifier: $0["chat_identifier"], by: excluded) }
            return try Self.fetchParticipants(db: db, chatRowIds: rows.compactMap { $0["ROWID"] }).values.flatMap { $0.map(\.handle) }
                + rows.compactMap { $0["chat_identifier"] as String? }
        }
        let written = excluded.compactMap { $0.contains(";+;") ? nil : $0.components(separatedBy: ";").last }
        return !(hidden + written).allSatisfy { keys($0).isDisjoint(with: keys(handle)) }
    }

    // MARK: - After a send

    func lastMessage() throws -> Int64 {
        try readWrapping { try Int64.fetchOne($0, sql: "SELECT MAX(ROWID) FROM message") ?? 0 }
    }

    enum SentState: Equatable {
        case sent, failed, waiting
        /// Messages has not written it down.
        case missing
    }

    /// What Messages made of the text it was handed after `rowId`. The same words to
    /// someone else, or sent before from another device, say nothing about this one.
    func state(of body: String, to recipient: TextRecipient, after rowId: Int64, since: Date) throws -> SentState {
        try readWrapping { db in
            let columns = try Set(db.columns(in: "message").map { $0.name.lowercased() })
            guard columns.isSuperset(of: ["is_sent", "error"]) else { return .missing }
            let wanted = body.trimmingCharacters(in: .whitespacesAndNewlines)
            let rows = try Row.fetchAll(db, sql: """
            SELECT m.text, m.attributedBody, m.is_sent, m.error, c.guid, c.chat_identifier FROM message m
            LEFT JOIN chat_message_join j ON j.message_id = m.ROWID LEFT JOIN chat c ON c.ROWID = j.chat_id
            WHERE m.ROWID > ? AND m.is_from_me = 1 AND m.date >= ? ORDER BY m.ROWID
            """, arguments: [rowId, Int64((since.timeIntervalSinceReferenceDate - 5) * 1_000_000_000)])
                .filter { Self.resolveBody(text: $0["text"], attributedBody: $0["attributedBody"])?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted }
            guard let row = rows.first(where: { row in (row["guid"] as String?).map { recipient.isIn(chat: $0, identifier: row["chat_identifier"]) } ?? false }) else {
                // Written down, and not yet put in a conversation.
                return rows.contains { ($0["guid"] as String?) == nil } ? .waiting : .missing
            }
            if (row["error"] ?? 0) != 0 { return .failed }
            return (row["is_sent"] ?? 0) == 1 ? .sent : .waiting
        }
    }
}

extension MessagesCommand {
    /// Whom a text would go to, for whoever is asking.
    static func recipient(_ typed: String) throws -> TextRecipient {
        let config = try AIProviderFactory.loadConfigOrThrow()
        let db = try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
        return try db.recipient(
            typed, excluded: hidden(config, in: db).all, visible: MessagesVisibility.visible(config: config),
            contacts: {
                // A large address book takes several turns, each going on where the last one stopped.
                var index = contactIndex(config: config)
                for _ in 0 ..< 4 where !index.isComplete { index = contactIndex(config: config) }
                return index
            }
        )
    }

    /// For the approval: whether the owner hid the chat with this number, address or id
    /// from agents, or an entry nobody can match may stand for it. True when Pippin cannot tell, so the owner is asked.
    static func isHidden(_ handle: String) -> Bool {
        do {
            let config = try AIProviderFactory.loadConfigOrThrow()
            guard config?.messages?.excludedThreads?.isEmpty == false else { return false }
            let db = try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
            let hidden = try hidden(config, in: db)
            return try hidden.mayHide(handle.components(separatedBy: ";").last ?? handle) || db.hides(handle, excluded: hidden.all)
        } catch {
            return true
        }
    }
}
