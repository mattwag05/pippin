import Foundation

/// Which calls need the owner's own yes, and what the owner is shown.
///
/// Decided from the argv that will run, not from what the caller said, so
/// `batch` and `job_run` entries are judged by the same rule as direct calls.
enum ProtectedAction {
    /// What the call does, completing "<caller> wants to ...". Nil when it
    /// needs no approval.
    static func action(tool: String, argv: [String]) -> String? {
        let options = argv.prefix { $0 != "--" }
        switch tool {
        case "mail_send": return "send an email"
        case "mail_reply": return "send an email reply"
        case "mail_forward": return "forward an email"
        case "messages_send": return "send a text message"
        case "mail_apply_rules":
            return options.contains("--live") ? "move or mark a batch of emails" : nil
        case "mail_move":
            return discards(value(of: "--to", in: argv) ?? "") ? "move an email to the trash or junk" : nil
        case "notes_edit":
            return options.contains("--force") ? "rewrite a note and permanently delete its attachments" : nil
        case "messages_exclude_remove": return "let agents read a conversation you had hidden"
        case "calendar_delete": return "delete a calendar event"
        case "reminders_delete": return "delete a reminder"
        case "contacts_delete": return "delete a contact"
        case "notes_delete": return "delete a note"
        case "memos_delete": return "delete a voice recording"
        default:
            // A delete tool added later is protected before anyone writes a line for it.
            return tool.hasSuffix("_delete") ? "delete an item" : nil
        }
    }

    /// Tools whose every acting call is protected, for `policy show`.
    static func isAlwaysProtected(_ tool: String) -> Bool {
        action(tool: tool, argv: []) != nil
    }

    /// The value of `--name value` or `--name=value`, the last one given.
    static func value(of flag: String, in argv: [String]) -> String? {
        var found: String?
        for (index, token) in argv.enumerated() {
            if token == "--" { break }
            if token.hasPrefix(flag + "=") { found = String(token.dropFirst(flag.count + 1)) }
            if token == flag, index + 1 < argv.count { found = argv[index + 1] }
        }
        return found
    }

    /// A mailbox whose mail is deleted later or hidden from view. Matches the
    /// last path component, so `[Gmail]/Trash` counts. Mail localises these
    /// names; the common ones are listed, and undo still covers the rest.
    static func discards(_ mailbox: String) -> Bool {
        let last = mailbox.split(separator: "/").last.map(String.init) ?? mailbox
        let name = last.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
        return [
            "trash", "bin", "deleted", "deleted messages", "deleted items", "junk", "junk e-mail", "junk email", "spam",
            "papierkorb", "corbeille", "papelera", "cestino", "lixeira", "prullenbak",
        ].contains(name)
    }

    // MARK: - What the owner sees

    /// Argv of the read that shows the item a call would change.
    static func lookup(tool: String, args: JSONValue) -> [String]? {
        let agent = ["--format", "agent"]
        func id(_ key: String = "id") -> String? {
            args[key]?.stringValue.flatMap { $0.hasPrefix("-") ? nil : $0 }
        }
        switch tool {
        case "calendar_delete", "calendar_edit":
            guard let id = id() else { return nil }
            let occurrence = args["occurrence"]?.stringValue.map { ["--occurrence=\($0)"] } ?? []
            return ["calendar", "show", id] + agent + occurrence
        case "reminders_delete": return id().map { ["reminders", "show", $0] + agent }
        case "contacts_delete", "contacts_edit": return id("identifier").map { ["contacts", "show", $0] + agent }
        case "notes_delete", "notes_edit": return id().map { ["notes", "show", $0] + agent }
        case "memos_delete": return id().map { ["memos", "info", $0] + agent }
        case "memos_export": return id().map { ["memos", "info", $0] + agent }
        default: return nil
        }
    }

    /// Whether an edit reaches other people: a calendar event with invitees
    /// tells them about every change.
    static func reachesOthers(tool: String, target: JSONValue?) -> Bool {
        tool == "calendar_edit" && !(target?["attendees"]?.arrayValue ?? []).isEmpty
    }

    /// Fields of a looked-up item that identify it to a person.
    private static let identifying: [(key: String, label: String)] = [
        ("title", "Item"), ("fullName", "Contact"), ("who", "Conversation with"), ("startDate", "Starts"), ("dueDate", "Due"), ("calendarTitle", "Calendar"),
        ("listTitle", "List"), ("folder", "Folder"), ("createdAt", "Recorded"),
    ]
    /// Arguments with no meaning to a person, or shown elsewhere in the dialog.
    private static let hiddenArguments: Set = [
        "confirm", "dryRun", "body", "messageId", "expectMessageId", "id", "identifier",
    ]
    private static let labels = [
        "to": "To", "cc": "Cc", "bcc": "Bcc", "from": "From account", "subject": "Subject", "attach": "Attached file",
        "thread": "Conversation", "output": "Copied to", "addEmail": "Add email", "addPhone": "Add phone",
        "removeEmail": "Remove email", "removePhone": "Remove phone", "jobTitle": "Job title", "first": "First name",
        "last": "Last name", "phone": "Phones, replacing all", "email": "Emails, replacing all",
    ]
    private static let order = ["to", "cc", "bcc", "from", "subject", "attach"]

    /// Everything the owner is shown, built from the arguments that will run,
    /// the tool's own preview and a fresh read of the target.
    static func request(
        caller: CallerIdentity, tool: String, action: String, args: JSONValue, preview: JSONValue?, target: JSONValue?,
        restores: [String] = [], warnings: [String] = []
    ) -> ActionApprovalRequest {
        var facts: [ActionApprovalRequest.Fact] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            facts.append(.init(label: label, value: value))
        }
        for (key, label) in identifying { add(label, target?[key]?.stringValue) }
        if tool == "calendar_delete" || tool == "reminders_delete" {
            if let rule = target?["recurrence"]?.stringValue, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                add("Repeats", rule)
            } else if target?["isRecurring"]?.boolValue == true {
                add("Repeats", "Yes")
            } else if target?["isRecurring"]?.boolValue != false || target?["recurrence"] != nil {
                add("Repeats", "Unknown")
            }
        }
        if let attendees = target?["attendees"]?.arrayValue, !attendees.isEmpty {
            add("Other people invited", "\(attendees.count)")
        }
        // A reply's recipient and subject come from the original, so they are in the preview, not the arguments.
        let details = preview?["details"]
        if args["to"] == nil {
            add("To", details?["to"]?.stringValue)
            for item in details?["to"]?.arrayValue ?? [] { add("To", item.stringValue) }
        }
        for (key, label) in [("cc", "Cc"), ("bcc", "Bcc")] where args[key] == nil {
            add(label, details?[key]?.stringValue)
            for item in details?[key]?.arrayValue ?? [] { add(label, item.stringValue) }
        }
        if args["subject"] == nil { add("Subject", details?["subject"]?.stringValue) }
        if args["from"] == nil { add("From account", details?["fromAccount"]?.stringValue) }
        add("Email from", details?["sender"]?.stringValue)
        add("Files from the original", details?["forwardedAttachments"]?.stringValue)
        // A name or number says less than who Pippin found for it.
        if tool == "messages_send" {
            add("To", preview?["recipient_name"]?.stringValue)
            if preview?["new_conversation"]?.boolValue == true { add("First message", "You have no conversation with this number or address yet") }
        }
        if tool == "mail_apply_rules" { facts += ruleFacts(preview) }

        if case let .object(dict) = args {
            let hidden = tool == "messages_send" && preview?["recipient_name"] != nil ? hiddenArguments.union(["to"]) : hiddenArguments
            let keys = (order.filter { dict[$0] != nil } + dict.keys.filter { !order.contains($0) }.sorted()).filter { !hidden.contains($0) }
            for key in keys {
                let values: [String] = switch dict[key] {
                case let .array(items)?: items.map { $0.stringValue ?? ArgRedactor.canonicalJSON($0) }
                case let .string(text)?: [text]
                case let value?: [ArgRedactor.canonicalJSON(value)]
                case nil: []
                }
                for value in values {
                    add(labels[key] ?? key, key == "attach" ? describeFile(value) : value)
                }
            }
        }
        for option in restores { add("Puts back", option) }
        for warning in warnings { add("Warning", warning) }
        for address in lookalikes(args: args, details: details) {
            add("Warning", "\(address) contains letters from another alphabet that can imitate a normal address")
        }
        return ActionApprovalRequest(
            caller: caller, tool: tool, action: action, facts: facts, body: args["body"]?.stringValue
        )
    }

    /// Changes when what the owner saw changes: the item was edited, a
    /// different file sits at an attached path, the rules plan differs.
    static func fingerprint(args: JSONValue, preview: JSONValue?, target: JSONValue?) -> String {
        let files = zip(attached(args), fileHashes(attached(args))).map { "\($0):\($1)" }
        return ArgRedactor.canonicalJSON(.object([
            "preview": settled(preview) ?? .null, "target": target ?? .null, "files": .array(files.map(JSONValue.string)),
        ])).sha256Hex
    }

    /// A first text to someone makes the conversation, so a second one in the same
    /// batch finds it there. It still goes to the person the owner saw.
    private static func settled(_ preview: JSONValue?) -> JSONValue? {
        guard case var .object(fields)? = preview, fields.removeValue(forKey: "new_conversation") != nil, let recipient = fields["recipient"]?.stringValue
        else { return preview }
        guard !recipient.contains(";+;"), let handle = recipient.components(separatedBy: ";").last else { return .object(fields) }
        // Messages writes the number or address its own way: (555) 010-0001 becomes +15550100001.
        func plain(_ handle: String) -> String {
            let digits = handle.filter(\.isNumber)
            return handle.contains("@") ? ContactIndex.normalizeEmail(handle) : digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
        }
        fields["recipient"] = .string(plain(handle))
        if let name = fields["recipient_name"]?.stringValue {
            fields["recipient_name"] = .string(name == handle ? "" : name.replacingOccurrences(of: " (\(handle))", with: ""))
        }
        return .object(fields)
    }

    /// The name beside a number comes from Contacts, which agents may write in.
    static func contactWarning(_ preview: JSONValue?, log: ActionLog) -> [String] {
        guard let recipient = preview?["recipient"]?.stringValue, !recipient.contains(";+;"), let handle = recipient.components(separatedBy: ";").last else { return [] }
        let written = log.entries().contains { entry in
            guard ["contacts_create", "contacts_edit"].contains(entry.tool), entry.outcome == "success" else { return false }
            return ["phone", "email", "addPhone", "addEmail"].flatMap { key in entry.args?[key]?.arrayValue ?? [entry.args?[key] ?? .null] }
                .compactMap(\.stringValue).contains { ContactIndex.sameHandle($0, handle) }
        }
        return written ? ["An agent wrote this number or address into your Contacts, so check it before you go by the name"] : []
    }

    static func attached(_ args: JSONValue) -> [String] {
        if let path = args["attach"]?.stringValue { return [path] }
        return (args["attach"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    static func fileHashes(_ paths: [String]) -> [String] {
        paths.map { FileManager.default.contents(atPath: $0).map { $0.sha256Hex } ?? "unreadable" }
    }

    private static func describeFile(_ path: String) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? nil
        return path + (size.map { " (\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)))" } ?? " (file not readable)")
    }

    private static func ruleFacts(_ plan: JSONValue?) -> [ActionApprovalRequest.Fact] {
        guard let plan else { return [] }
        var facts = [ActionApprovalRequest.Fact(label: "Emails affected", value: "\(plan["planned"]?.intValue ?? 0)")]
        var destinations: [String: Int] = [:]
        for group in plan["bySender"]?.arrayValue ?? [] {
            for action in group["actions"]?.arrayValue ?? [] {
                let to = action["moveTo"]?.stringValue.map { "moved to \($0)" } ?? "marked only"
                destinations[to, default: 0] += 1
            }
        }
        for (what, count) in destinations.sorted(by: { $0.key < $1.key }) {
            facts.append(.init(label: "Of those", value: "\(count) \(what)"))
        }
        for group in (plan["bySender"]?.arrayValue ?? []).prefix(5) {
            guard let sender = group["sender"]?.stringValue, let count = group["count"]?.intValue else { continue }
            facts.append(.init(label: "Sender", value: "\(sender) (\(count))"))
        }
        return facts
    }

    private static func lookalikes(args: JSONValue, details: JSONValue?) -> [String] {
        var addresses = ["to", "cc", "bcc", "email", "addEmail"].flatMap { key -> [String] in
            if let one = args[key]?.stringValue { return [one] }
            return (args[key]?.arrayValue ?? []).compactMap(\.stringValue)
        }
        if let to = details?["to"]?.stringValue { addresses.append(to) }
        return addresses.filter { address in
            address.contains("xn--") || (address.contains("@") && address.unicodeScalars.contains { !$0.isASCII })
        }
    }
}
