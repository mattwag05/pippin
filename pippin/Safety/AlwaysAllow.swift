import Foundation

/// The actions the owner has said Pippin need not ask about any more, one switch
/// for each action and each agent. Only a person turns one on: with Always allow
/// when Pippin asks, in the window the `approvals_change` tool opens, or in
/// Terminal for an agent on another computer. It stays on until someone turns
/// it off.
struct AlwaysAllow: Sendable {
    /// One switch. The names are part of the file and of the MCP tools.
    enum Action: String, Codable, CaseIterable, Sendable {
        case sendMail = "send_mail"
        case trashMail = "trash_mail"
        case runMailRules = "run_mail_rules"
        case sendTexts = "send_texts"
        case deleteEvents = "delete_events"
        case changeEventsWithGuests = "change_events_with_guests"
        case deleteReminders = "delete_reminders"
        case deleteContacts = "delete_contacts"
        case deleteNotes = "delete_notes"
        case overwriteNotes = "overwrite_notes"
        case deleteMemos = "delete_memos"

        /// Completes "Always allow <agent> to ...", and names the switch.
        var phrase: String {
            switch self {
            case .sendMail: "send mail to anyone, files included"
            case .trashMail: "move mail to the trash or junk"
            case .runMailRules: "move or mark many emails at once"
            case .sendTexts: "send texts to anyone"
            case .deleteEvents: "delete calendar events"
            case .changeEventsWithGuests: "change or delete events with guests"
            case .deleteReminders: "delete reminders"
            case .deleteContacts: "delete contacts"
            case .deleteNotes: "delete notes"
            case .overwriteNotes: "rewrite notes and delete what is attached to them"
            case .deleteMemos: "delete voice recordings"
            }
        }

        /// The switch that covers a protected call, or nil where Pippin asks every
        /// time. Showing a hidden conversation to agents is one of those: one switch
        /// for it would open every conversation the owner ever hid.
        static func covering(tool: String, target: JSONValue?) -> Action? {
            let guests = !(target?["attendees"]?.arrayValue ?? []).isEmpty
            switch tool {
            case "mail_send", "mail_reply", "mail_forward": return .sendMail
            case "mail_move": return .trashMail
            case "mail_apply_rules": return .runMailRules
            case "messages_send": return .sendTexts
            case "calendar_delete": return guests ? .changeEventsWithGuests : .deleteEvents
            case "calendar_edit": return guests ? .changeEventsWithGuests : nil
            case "reminders_delete": return .deleteReminders
            case "contacts_delete": return .deleteContacts
            case "notes_delete": return .deleteNotes
            case "notes_edit": return .overwriteNotes
            case "memos_delete": return .deleteMemos
            default: return nil
            }
        }
    }

    struct Row: Codable, Equatable, Sendable {
        let action: Action
        let caller: String
        /// The bundle id of the app on this Mac, where Pippin could tell.
        var app: String?
        /// What the owner calls that app or agent.
        let name: String
        /// The agent token it was given to. A new token starts with every switch off.
        var generation: String?
        let createdAt: Date

        enum CodingKeys: String, CodingKey {
            case action, caller, app, name, generation
            case createdAt = "created_at"
        }

        func belongs(to who: CallerIdentity) -> Bool {
            caller == who.id && app == who.app?.id && generation == who.generation
        }

        /// The same agent or app, whatever token it had.
        func isSame(_ other: Row) -> Bool {
            action == other.action && caller == other.caller && app == other.app
        }
    }

    let path: String
    /// Turning a switch is logged like any other change.
    let log: ActionLog

    init(path: String, log: ActionLog = ActionLog(path: ActionLog.defaultPath())) {
        self.path = path
        self.log = log
    }

    /// Beside the saved approvals, so one override moves both.
    init(beside approvals: String = SafetyPaths.approvalsPath(), log: ActionLog = ActionLog(path: ActionLog.defaultPath())) {
        self.init(path: (approvals as NSString).deletingLastPathComponent + "/always-allow.json", log: log)
    }

    private func record(_ before: [Row], _ after: [Row]) {
        for (rows, others, on) in [(before, after, false), (after, before, true)] {
            for row in rows where !others.contains(row) {
                let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
                let args = JSONValue.object(["switch": .string(row.action.rawValue), "on": .bool(on), "agent": .string(row.name)])
                let ts = ISO8601DateFormatter().string(from: Date())
                try? log.append(ActionLogLine(ts: ts, id: id, phase: "intent", tool: "approvals_change", args: args, caller: row.caller))
                try? log.append(ActionLogLine(ts: ts, id: id, phase: "outcome", tool: "approvals_change", outcome: "success", undo: .no("turn the switch back instead"), caller: row.caller))
            }
        }
    }

    func rows() throws -> [Row] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([Row].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            throw SafetyError.switchesUnavailable(path: path)
        }
    }

    /// Off when the file cannot be read: Pippin then asks.
    func isOn(_ action: Action, for who: CallerIdentity) -> Bool {
        // An agent's switch belongs to one token, so without that nothing matches.
        guard !who.id.hasPrefix("agent:") || who.generation != nil else { return false }
        return ((try? rows()) ?? []).contains { $0.action == action && $0.belongs(to: who) }
    }

    func update(_ change: (inout [Row]) -> Void) throws {
        do {
            try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
            try FileLock.hold(path + ".lock") {
                let before = try rows()
                var rows = before
                change(&rows)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try PrivateFile.writeAtomically(encoder.encode(rows), to: path)
                record(before, rows)
            }
        } catch let error as SafetyError {
            throw error
        } catch {
            throw SafetyError.switchesUnavailable(path: path)
        }
    }

    func set(_ action: Action, on: Bool, for who: CallerIdentity, now: Date = Date()) throws {
        let row = Row(action: action, caller: who.id, app: who.app?.id, name: SwitchSheet.name(who), generation: who.generation, createdAt: now)
        try update { rows in
            if on, rows.contains(where: { $0.action == action && $0.belongs(to: who) }) { return }
            rows.removeAll { $0.isSame(row) }
            if on { rows.append(row) }
        }
    }

    /// Works on a damaged file too, so there is always a way back to asking.
    func clear() throws {
        try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
        try FileLock.hold(path + ".lock") {
            let before = (try? rows()) ?? []
            try PrivateFile.writeAtomically(Data("[]".utf8), to: path)
            record(before, [])
        }
    }
}
