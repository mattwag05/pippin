import Foundation

struct StandingApprovals: Sendable {
    struct Rule: Codable, Sendable, Equatable {
        var id = UUID().uuidString
        let caller: String
        let tool: String
        var place: String?
        var to: [String]?
        let source: String
        let createdAt: Date
        var expiresAt: Date?
        var argumentsHash: String?
        var generation: String?
        var summary: String?

        enum CodingKeys: String, CodingKey {
            case id, caller, tool, place, to, source, generation, summary
            case createdAt = "created_at", expiresAt = "expires_at", argumentsHash = "arguments_hash"
        }
    }

    static let mail: Set<String> = ["mail_send", "mail_reply", "mail_forward"]
    let path: String
    init(path: String = SafetyPaths.approvalsPath()) { self.path = path }

    func list() throws -> [Rule] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let rules = try decoder.decode([Rule].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        for rule in rules {
            guard !rule.id.isEmpty, !rule.caller.isEmpty,
                  (rule.source == "terminal" && rule.argumentsHash?.count == 64) ||
                  (rule.source == "card" && rule.expiresAt != nil && rule.expiresAt! <= rule.createdAt + 30 * 86400)
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        return rules
    }

    func update(_ change: (inout [Rule]) -> Void) throws {
        try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
        try FileLock.hold(path + ".lock") {
            var rows = try list()
            change(&rows)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try PrivateFile.writeAtomically(encoder.encode(rows), to: path)
        }
    }

    func clear() throws {
        try PrivateFile.ensureDirectory((path as NSString).deletingLastPathComponent)
        try FileLock.hold(path + ".lock") { try PrivateFile.writeAtomically(Data("[]".utf8), to: path) }
    }

    func claim(_ rule: Rule, now: Date) throws {
        guard rule.source == "terminal" else { return }
        var claimed = false
        try update { rows in
            guard let index = rows.firstIndex(where: { $0 == rule && ($0.expiresAt ?? .distantPast) > now }) else { return }
            rows.remove(at: index)
            claimed = true
        }
        if !claimed { throw SafetyError.accessRevoked }
    }

    static func permission(_ tool: String, args: JSONValue, hashes: [String]) -> String {
        (ApprovalContext.key(tool, args) + hashes.joined()).sha256Hex
    }

    static func place(tool: String, args: JSONValue, target: JSONValue?) -> String? {
        switch tool {
        case "calendar_delete":
            guard (target?["attendees"]?.arrayValue ?? []).isEmpty else { return nil }
            return target?["calendarId"]?.stringValue
        case "reminders_delete": return target?["listId"]?.stringValue
        case "notes_delete": return target?["folderId"]?.stringValue
        case "mail_move":
            guard let id = args["messageId"]?.stringValue, id.contains("||"),
                  let to = args["to"]?.stringValue, ProtectedAction.discards(to) else { return nil }
            return id.components(separatedBy: "||").first
        case "contacts_create", "contacts_edit", "contacts_delete", "memos_delete": return "*"
        default: return nil
        }
    }

    static func address(_ value: String) -> String? {
        let pattern = #"^(?:[^<>,;@\r\n]+<([A-Za-z0-9._%+\-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})>|([A-Za-z0-9._%+\-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}))\z"#
        guard value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return value.components(separatedBy: "<").last?.replacingOccurrences(of: ">", with: "").lowercased()
    }

    static func recipients(_ args: JSONValue, preview: JSONValue?, allowed: [String], reply: Bool) -> Bool {
        let exact = !ProtectedAction.attached(args).isEmpty || preview?["details"]?["forwardedAttachments"] != nil
        let rules = allowed.map { $0.lowercased() }
        var found = false
        for key in ["to", "cc", "bcc"] {
            let shown = preview?["details"]?[key]
            if reply && key == "to" && shown == nil { return false }
            // Mail joins the validated To array for display. A reply also needs the resolved recipient.
            let rendered = args[key]?.arrayValue?.compactMap(\.stringValue).joined(separator: ", ")
            let previewField = rendered != nil && rendered == shown?.stringValue ? nil : shown
            for field in [args[key], previewField].compactMap({ $0 }) {
                let values = field.arrayValue ?? [field]
                for value in values {
                    guard let raw = value.stringValue, let bare = address(raw),
                          let at = bare.firstIndex(of: "@"),
                          rules.contains(bare) || (!exact && (rules.contains("any") || rules.contains(String(bare[at...]))))
                    else { return false }
                    if key == "to" { found = true }
                }
            }
        }
        return found
    }

    func match(caller: String, tool: String, args: JSONValue, key: String, place: String?, preview: JSONValue?, forms: Bool, now: Date, generation: String? = nil) -> Rule? {
        (try? list())?.first { rule in
            guard !caller.hasPrefix("agent:") || (generation != nil && generation == rule.generation), rule.caller == caller, rule.tool == tool, rule.createdAt <= now, rule.expiresAt.map({ now < $0 }) ?? true else { return false }
            if rule.source == "card" {
                guard forms, let place, !place.isEmpty else { return false }
                return place == "*" ? rule.place == nil : rule.place == place
            }
            guard rule.expiresAt != nil, rule.argumentsHash == key else { return false }
            return !Self.mail.contains(tool) || Self.recipients(args, preview: preview, allowed: rule.to ?? [], reply: tool == "mail_reply")
        }
    }
}
