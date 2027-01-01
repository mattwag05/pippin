import Foundation

/// One registered MCP tool, generated from an `MCPToolSpec` and the
/// ArgumentParser definition of the command it runs (see ToolSpec.swift).
struct MCPTool {
    /// What a call can change. Drives the `tools/list` annotations and what a
    /// timeout means: a read can be retried, a mutation may already have happened.
    enum Effect: Equatable {
        case readOnly
        /// `verifyWith` names a read-only tool that takes no required arguments
        /// and shows whether the change landed.
        case mutating(verifyWith: String?)
    }

    let name: String
    /// Nil means unclassified, which the dispatcher treats as mutating.
    /// `ToolRegistryTests` fails on a registered tool that leaves it nil.
    let effect: Effect?
    let description: String
    let inputSchema: JSONValue
    /// Given the MCP `arguments` object (or nil), return the argv passed to the child
    /// `pippin` process. Always includes `--format agent` so stdout is compact JSON.
    /// Runs for every call — including in-process tools — so argument errors surface
    /// identically on both dispatch paths.
    let buildArgs: @Sendable (JSONValue?) throws -> [String]
    /// Optional in-process handler (see `MCPInProcessTools`), given the `buildArgs`
    /// argv. When non-nil the dispatcher calls this instead of spawning a child;
    /// the returned string must be the envelope the child would print.
    let inProcess: (@Sendable ([String]) async throws -> String)?

    init(
        name: String,
        effect: Effect? = nil,
        description: String,
        inputSchema: JSONValue,
        buildArgs: @escaping @Sendable (JSONValue?) throws -> [String],
        inProcess: (@Sendable ([String]) async throws -> String)? = nil
    ) {
        self.name = name
        self.effect = effect
        self.description = description
        self.inputSchema = inputSchema
        self.buildArgs = buildArgs
        self.inProcess = inProcess
    }

    /// For people, in a client's list of tools: "Mail: apply rules".
    var title: String {
        let words = name.split(separator: "_").map(String.init)
        let app = words[0].prefix(1).uppercased() + words[0].dropFirst()
        return words.count == 1 ? app : app + ": " + words.dropFirst().joined(separator: " ")
    }

    var descriptor: MCPToolDescriptor { descriptor(asksForToken: true) }

    func descriptor(asksForToken: Bool, takesKey: Bool = true) -> MCPToolDescriptor {
        let readOnly = effect == .readOnly
        // Every tool that is not read-only passes through `SafetyGate`, which
        // accepts confirmToken and idempotencyKey for all of them.
        let advertised = name == "batch" ? BatchCalls.schema(inputSchema) : inputSchema
        return MCPToolDescriptor(
            name: name, description: description,
            inputSchema: readOnly ? inputSchema : SafetyGate.withReservedArguments(advertised, token: asksForToken, key: takesKey),
            annotations: .init(title: title, readOnlyHint: readOnly, destructiveHint: name == "job_run" || name.hasSuffix("_delete") || name.hasSuffix("_edit") ||
                ["mail_move", "mail_apply_rules", "batch", "undo", "messages_exclude_remove"].contains(name),
                openWorldHint: SafetyPolicy.sendTools.contains(name))
        )
    }
}

/// Errors raised while translating MCP arguments into a child process argv.
enum MCPToolArgError: LocalizedError, RemediableError {
    case missingRequired(String)
    case wrongType(field: String, expected: String)

    var errorDescription: String? {
        switch self {
        case let .missingRequired(name): return "Missing required argument: \(name)"
        case let .wrongType(field, expected): return "Argument '\(field)' must be \(expected)"
        }
    }

    var agentCode: String {
        switch self {
        case .missingRequired: return "missing_required"
        case .wrongType: return "invalid_argument"
        }
    }

    var nextStep: NextStep { .none }
}

enum ArgHelpers {
    static func string(_ args: JSONValue?, _ key: String) -> String? {
        args?[key]?.stringValue
    }

    /// A value passed as a bare positional (an id). These sit before the
    /// options, where a `--` separator cannot go, so one that starts with "-"
    /// would be parsed as a flag: an id of `--version` used to return the
    /// version text as a successful result. No real id starts with "-".
    static func notFlagLike(_ value: String, _ key: String) throws -> String {
        guard !value.hasPrefix("-") else {
            throw MCPToolArgError.wrongType(field: key, expected: "a value that does not start with '-'")
        }
        return value
    }

    static func int(_ args: JSONValue?, _ key: String) -> Int64? {
        args?[key]?.intValue
    }

    static func bool(_ args: JSONValue?, _ key: String) -> Bool? {
        args?[key]?.boolValue
    }

    static func stringArray(_ args: JSONValue?, _ key: String) -> [String]? {
        // A bare string is a one-item list, so a client written before an option became repeatable still works.
        if let single = args?[key]?.stringValue { return [single] }
        guard let items = args?[key]?.arrayValue else { return nil }
        let strings = items.compactMap(\.stringValue)
        return strings.isEmpty ? nil : strings
    }

    static func double(_ args: JSONValue?, _ key: String) -> Double? {
        args?[key]?.doubleValue
    }

    static func flagIfTrue(_ args: JSONValue?, _ key: String, flagName: String) -> [String] {
        bool(args, key) == true ? [flagName] : []
    }

    /// Outbound-send gate: an agent must see a preview and re-call with
    /// `confirm: true` to actually deliver mail.
    static func dryRunUnlessConfirmed(_ args: JSONValue?) -> [String] {
        bool(args, "confirm") == true ? ["--confirm"] : ["--dry-run"]
    }

    /// Destructive-delete gate: resolve `--force` from an explicit `confirm: true`,
    /// or throw before the child is ever spawned, so the error names the argument
    /// to add rather than the CLI flag.
    static func forceFromConfirm(_ args: JSONValue?) throws -> [String] {
        guard bool(args, "confirm") == true else {
            throw MCPToolArgError.missingRequired("confirm (must be true — deletion cannot be undone)")
        }
        return ["--force"]
    }

    /// Bind an option and its value as a single `--flag=value` token. The `=`
    /// form is load-bearing: a value supplied by an MCP client (e.g. a search
    /// body, or a note/reminder title starting with "-" like a markdown bullet)
    /// would otherwise be misparsed by ArgumentParser as a stray flag, failing
    /// the whole tool call. Process argv is not shell-split, so spaces/quotes in
    /// `value` are preserved verbatim.
    static func option(_ flagName: String, _ value: String) -> String {
        "\(flagName)=\(value)"
    }
}

// MARK: - Schema builder sugar

/// Type-safe helpers for composing JSON Schema as `JSONValue`.
enum Schema {
    static func object(
        properties: [String: JSONValue],
        required: [String] = []
    ) -> JSONValue {
        var dict: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            dict["required"] = .array(required.map { .string($0) })
        }
        // MCP clients ignore `additionalProperties` on most fields, but declaring it
        // false keeps schemas strict for clients that do validate.
        dict["additionalProperties"] = .bool(false)
        return .object(dict)
    }

    static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    static func boolean(_ description: String, default defaultValue: Bool? = nil) -> JSONValue {
        var dict: [String: JSONValue] = [
            "type": .string("boolean"),
            "description": .string(description),
        ]
        if let defaultValue {
            dict["default"] = .bool(defaultValue)
        }
        return .object(dict)
    }

    static let empty: JSONValue = object(properties: [:])
}

// MARK: - Special bindings

/// Said by every tool whose call waits for the owner's yes.
private let asksOwner = "Requires approval."

extension MCPProperty {
    /// `confirm` on a delete: refuses the call unless true, then passes `--force`.
    static func confirmGate(
        _ description: String,
        emit: @escaping @Sendable (JSONValue?) throws -> [String] = { try ArgHelpers.forceFromConfirm($0) }
    ) -> MCPProperty {
        .special("confirm", schema: Schema.boolean(description, default: false), required: true, emit: .custom(emit))
    }

    /// `confirm` on a send: `--confirm` when true, else a `--dry-run` preview.
    static let confirmSend = MCPProperty.arg(
        "confirm", "--confirm", "false returns a preview and sends nothing.",
        emit: .custom { ArgHelpers.dryRunUnlessConfirmed($0) }
    )

    /// The memo id positional of a command that also takes `--all`: one of
    /// the two is required.
    static func idOrAll(_ description: String) -> MCPProperty {
        .arg("id", .positional, description, emit: .custom { args in
            guard let id = ArgHelpers.string(args, "id") else {
                if ArgHelpers.bool(args, "all") == true { return [] }
                throw MCPToolArgError.missingRequired("id (or all=true)")
            }
            return try [ArgHelpers.notFlagLike(id, "id")]
        })
    }

    static let expectMessageId = MCPProperty.arg(
        "expectMessageId", "--expect-message-id",
        "The row's messageIdHeader (ask for it with fields). Nothing happens if the id now names another message."
    )
}

// MARK: - Registry

/// Source of truth for the MCP tool surface. Adding a new tool is one spec;
/// its schema and argv come from the CLI command it names.
enum MCPToolRegistry {
    /// Each tool reads its command's definition, which takes a moment, so a few
    /// are read side by side. More at once would only wait for each other.
    static let tools: [MCPTool] = {
        let specs = Self.specs
        let lanes = 4
        let lock = NSLock()
        nonisolated(unsafe) var built = [MCPTool?](repeating: nil, count: specs.count)
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            for index in stride(from: lane, to: specs.count, by: lanes) {
                let tool = MCPTool(addingListOptions(specs[index]))
                lock.withLock { built[index] = tool }
            }
        }
        return built.compactMap(\.self)
    }()

    /// List and search tools accept `--fields` at the CLI through the shared
    /// output options; these expose it, plus cursor paging where it exists.
    private static let projectableTools: Set = [
        "mail_list", "mail_search", "mail_activity", "calendar_events", "calendar_today",
        "calendar_remaining", "calendar_upcoming", "calendar_search", "reminders_list",
        "reminders_search", "contacts_search", "contacts_list", "notes_list", "notes_search",
        "messages_list", "messages_search", "memos_list",
    ]
    private static let pagedTools: Set = [
        "mail_list", "mail_search", "calendar_events", "calendar_upcoming", "reminders_list",
        "contacts_search", "notes_list", "memos_list",
    ]

    private static func addingListOptions(_ spec: MCPToolSpec) -> MCPToolSpec {
        guard projectableTools.contains(spec.name) else { return spec }
        var extra: [MCPProperty] = [
            .arg("fields", "--fields", "Row keys, comma-separated, or `all`."),
        ]
        if pagedTools.contains(spec.name) {
            extra += [
                .arg("cursor", "--cursor", "Opaque next_cursor from a previous response."),
                .arg("pageSize", "--page-size", "Rows per page when paginating.", as: .integer),
                .arg("page", "--page", "Page number, from 1.", as: .integer),
            ]
        }
        var spec = spec
        // Before `--format`, so a trailing `-- <positional>` stays last.
        spec.properties += extra.filter { option in !spec.properties.contains { $0.name == option.name } }
            .map { option in
                var option = option
                option.leading = true
                return option
            }
        return spec
    }

    private static let specs: [MCPToolSpec] = [
        // MARK: Mail

        MCPToolSpec("mail_accounts", .readOnly, "List configured Apple Mail accounts.", inProcess: MCPInProcessTools.executeMailRead),
        MCPToolSpec("mail_mailboxes", .readOnly, "List mailboxes, optionally filtered to one account.", inProcess: MCPInProcessTools.executeMailRead, properties: [
            .arg("account", "--account", "Mail account name."),
        ]),
        MCPToolSpec("mail_list", .readOnly, "List the newest messages in one mailbox (default INBOX). preview 200 often saves opening each message.", inProcess: MCPInProcessTools.executeMailRead, properties: [
            .arg("account", "--account", "Mail account name."),
            .arg("mailbox", "--mailbox"),
            .arg("unread", "--unread", "Only return unread messages."),
            .arg("limit", "--limit", "Most messages (default 20, up to 500).", as: .integer),
            .arg("page", "--page", "Page number (1-based).", as: .integer, default: .int(1)),
            .arg("preview", "--preview", "Characters of each body to show (200 is enough to scan).", as: .integer),
            .arg("after", "--after", "Only messages on/after YYYY-MM-DD."),
            .arg("before", "--before", "Only messages on/before YYYY-MM-DD."),
            .arg("fields", "--fields", "Only these fields, comma-separated (id,subject,from)."),
        ]),
        MCPToolSpec("mail_activity", .readOnly, "Recent mail across several mailboxes and accounts at once (INBOX and Sent by default).", properties: [
            .arg("account", "--account", "Mail account name."),
            .arg("mailboxes", "--mailboxes", "Mailboxes, comma-separated (default: INBOX,Sent)."),
            .arg("since", "--since"),
            .arg("limit", "--limit", "Most messages (default 50, up to 500).", as: .integer),
            // The CLI's own default is 200 (human use keeps snippets), so an
            // omitted MCP arg must pass --preview 0 explicitly.
            .arg(
                "preview", "--preview",
                "Characters of each body to show (default 0; more is slow, 30-40 s).",
                as: .integer, default: .int(0),
                emit: .custom { args in [ArgHelpers.option("--preview", String(ArgHelpers.int(args, "preview") ?? 0))] }
            ),
        ]),
        MCPToolSpec("mail_show", .readOnly, "Read one message by id, or several with messageIds.", properties: [
            .arg("messageIds", .positional, "Several message ids in one call; data is then an array in the same order.", emit: .none),
            // messageIds, messageId and subject are alternatives; one is required.
            .special("messageId", schema: Schema.string("Compound message ID from mail_list output."), emit: .custom { args in
                if let ids = ArgHelpers.stringArray(args, "messageIds") {
                    return try ids.map { try ArgHelpers.notFlagLike($0, "messageIds") }
                } else if let id = ArgHelpers.string(args, "messageId") {
                    return try [ArgHelpers.notFlagLike(id, "messageId")]
                } else if let subject = ArgHelpers.string(args, "subject") {
                    return [ArgHelpers.option("--subject", subject)]
                }
                throw MCPToolArgError.missingRequired("messageId, messageIds, or subject")
            }),
            .arg("subject", "--subject", "Instead of an id: the first message with this subject.", emit: .none),
            .arg("maxBody", "--max-body", "Most characters of each body (default 20000).", as: .integer),
            .arg("bodyOffset", "--body-offset", "Start the body at this character, to read on.", as: .integer),
            .arg("includeHtml", "--include-html", "Also return the HTML body (rarely needed)."),
        ]),
        MCPToolSpec("mail_verify", .readOnly, "Check whether a message really comes from its sender: its headers against the sender's earlier mail (SPF, DKIM, DMARC, route), with a verdict. Use on any suspicious message.", properties: [
            .arg("messageId", .positional, "Message id from a list."),
        ]),
        MCPToolSpec("mail_attachments", .mutating(verifyWith: nil), "Download a message's attachments; savedPath is where each file is.", properties: [
            .arg("messageId", .positional, "Message id from a list."),
            .arg("saveDir", "--save-dir", "Folder to save into (default: pippin's cache).", emit: .custom { args in
                ArgHelpers.string(args, "saveDir").map { [ArgHelpers.option("--save-dir", $0)] } ?? ["--save-to-cache"]
            }),
            .expectMessageId,
        ]),
        MCPToolSpec("mail_search", .readOnly, "Search mail by subject or sender; body true also searches the text (slower).", inProcess: MCPInProcessTools.executeMailRead, properties: [
            .arg("query", .trailing, "Search query (case-insensitive)."),
            .arg("account", "--account", "Restrict to a single account."),
            .arg("mailbox", "--mailbox", "Restrict to a single mailbox."),
            .arg("body", "--body", "Search bodies too (slower)."),
            .arg("after", "--after", "Only messages on/after YYYY-MM-DD."),
            .arg("before", "--before", "Only messages on/before YYYY-MM-DD."),
            .arg("to", "--to", "Filter by recipient email."),
            .arg("from", "--from", "Filter by sender email/name substring."),
            .arg("limit", "--limit", "Maximum results (default: 10; capped at 500).", as: .integer),
            .arg("preview", "--preview", "Characters of each body to show (slower).", as: .integer),
            .arg("semantic", "--semantic", "Search by meaning (needs `pippin mail index` first)."),
            .arg("fields", "--fields", "Only these fields, comma-separated (id,subject,from)."),
        ]),
        MCPToolSpec("mail_mark", .mutating(verifyWith: "mail_list"), "Mark a message read or unread.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
            // `mail mark` validate() rejects both-or-neither, so emit exactly one.
            .special("read", schema: Schema.boolean("true: read; false: unread."), required: true, emit: .custom { args in
                guard let read = ArgHelpers.bool(args, "read") else { throw MCPToolArgError.missingRequired("read") }
                return [read ? "--read" : "--unread"]
            }),
            .arg("dryRun", "--dry-run", "Report only; change nothing."),
            .expectMessageId,
        ]),
        MCPToolSpec("mail_move", .mutating(verifyWith: "mail_list"), "Move a message to another mailbox of its account: archive, trash or file it. Trash and junk require approval.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
            .arg("to", "--to", "Mailbox name exactly as mail_mailboxes gives it, e.g. [Gmail]/Trash."),
            .arg("dryRun", "--dry-run", "Report only; move nothing."),
            .expectMessageId,
        ]),
        MCPToolSpec("mail_send", .mutating(verifyWith: "mail_list"), "Send an email. \(asksOwner) confirm false only previews it.", properties: [
            .arg("to", "--to", "Recipient email addresses.", required: true),
            .arg("subject", "--subject"),
            .arg("body", "--body"),
            .arg("cc", "--cc", "CC recipients."),
            .arg("bcc", "--bcc", "BCC recipients."),
            .arg("from", "--from", "Account to send from (default: the primary one)."),
            .arg("attach", "--attach", "Absolute paths of files to attach."),
            .confirmSend,
        ]),
        MCPToolSpec("mail_reply", .mutating(verifyWith: "mail_list"), "Reply to a message. \(asksOwner) confirm false only previews it.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
            .arg("body", "--body"),
            .arg("to", "--to", "Recipients (default: the original sender)."),
            .arg("cc", "--cc", "CC recipients."),
            .arg("bcc", "--bcc", "BCC recipients."),
            .arg("from", "--from", "Sending account name (from mail_accounts)."),
            .arg("attach", "--attach", "Absolute paths of files to attach."),
            .confirmSend,
            .expectMessageId,
        ]),
        MCPToolSpec("mail_forward", .mutating(verifyWith: "mail_list"), "Forward a message with its attachments. \(asksOwner) confirm false only previews it.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
            .arg("to", "--to", "Recipient email addresses.", required: true),
            .arg("body", "--body", "Text above the forwarded message."),
            .arg("cc", "--cc", "CC recipients."),
            .arg("bcc", "--bcc", "BCC recipients."),
            .arg("from", "--from", "Sending account name (from mail_accounts)."),
            .arg("attach", "--attach", "Absolute paths of other files to attach."),
            .arg("noAttachments", "--no-attachments", "Leave out the attachments."),
            .confirmSend,
            .expectMessageId,
        ]),
        MCPToolSpec("mail_triage", .readOnly, "Sort a mailbox by priority with AI, from subjects and senders only.", properties: [
            .arg("account", "--account"),
            .arg("mailbox", "--mailbox"),
            .arg("limit", "--limit", "Maximum messages to triage (default: 20).", as: .integer),
            .arg("noRules", "--no-rules", "Send every message to the AI, not only those no rule settles."),
        ]),
        MCPToolSpec("mail_apply_rules", .mutating(verifyWith: "mail_list"), "Apply the user's triage rules file (move, mark) to a mailbox. Returns only the plan unless confirm is true, then requires approval.", properties: [
            .arg("account", "--account"),
            .arg("mailbox", "--mailbox"),
            .arg("scanLimit", "--scan-limit", as: .integer),
            .arg("maxActions", "--max-actions", "Most messages to act on (default: 200), oldest first.", as: .integer),
            .arg("minAgeDays", "--min-age-days", as: .integer),
            .arg("skipUnread", "--skip-unread"),
            // This CLI is preview-by-default and takes an opt-in `--live`.
            .arg("confirm", "--live", "true moves and marks; otherwise only the plan is returned."),
        ]),
        MCPToolSpec("mail_sanitize", .readOnly, "Scan a message for text that tries to instruct an AI.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
            .arg("aiAssisted", "--ai-assisted", "Also scan with AI."),
        ]),
        MCPToolSpec("mail_extract", .readOnly, "Extract dates, amounts, contacts and action items from one message with AI.", properties: [
            .arg("messageId", .positional, "Compound message ID from mail_list output."),
        ]),

        // MARK: Calendar

        MCPToolSpec("calendar_list", .readOnly, "List calendars configured in Apple Calendar.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("type", "--type", "local, calDAV, exchange, subscription or birthday."),
        ]),
        MCPToolSpec("calendar_events", .readOnly, "List events from one date to another (default: today).", inProcess: MCPInProcessTools.execute, properties: [
            .arg("from", "--from", "Start date (YYYY-MM-DD or ISO 8601)."),
            .arg("to", "--to", "End date (YYYY-MM-DD or ISO 8601)."),
            .arg("calendar", "--calendar", "Calendar ID or exact name to filter by."),
            .arg("calendarName", "--calendar-name", "Only this calendar, by name."),
            .arg("range", "--range", "Shorthand range: today, today+N, week, month."),
            .arg("limit", "--limit", "Max events (default: 50).", as: .integer),
        ]),
        MCPToolSpec("calendar_today", .readOnly, "List events scheduled for today.", inProcess: MCPInProcessTools.execute),
        MCPToolSpec("calendar_remaining", .readOnly, "List events from now until end of today.", inProcess: MCPInProcessTools.execute),
        MCPToolSpec("calendar_upcoming", .readOnly, "List events for the next 7 days.", inProcess: MCPInProcessTools.execute),
        MCPToolSpec("calendar_search", .readOnly, "Search calendar events by text across a date range.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("query", "--query", "Text in the title, notes or location.", required: true),
            .arg("from", "--from", "Start date (default: 6 months ago)."),
            .arg("to", "--to", "End date (default: 6 months from now)."),
            .arg("calendarName", "--calendar-name", "Filter by calendar name."),
            .arg("limit", "--limit", "Max results (default: 50).", as: .integer),
        ]),
        MCPToolSpec("calendar_create", .mutating(verifyWith: "calendar_upcoming"), "Create a new calendar event.", properties: [
            .arg("title", "--title", "Event title."),
            .arg("start", "--start", "Start date/time (YYYY-MM-DD or ISO 8601)."),
            .arg("end", "--end"),
            .arg("calendar", "--calendar", "Calendar ID or exact name to create in."),
            .arg("location", "--location"),
            .arg("notes", "--notes"),
            .arg("url", "--url"),
            .arg("allDay", "--all-day", "Create as all-day event."),
            .arg("alert", "--alert", "Alerts before the event: 15m, 1h, 2d; none sets none."),
            .arg("repeat", "--repeat"),
        ]),
        MCPToolSpec("calendar_show", .readOnly, "Show one event in full.", properties: [
            .arg("id", .positional, "Event ID."),
            .arg("occurrence", "--occurrence", "Which date of a repeating event: its startDate."),
        ]),
        MCPToolSpec("calendar_edit", .mutating(verifyWith: "calendar_upcoming"), "Edit an existing calendar event. Only the fields you pass are changed.", properties: [
            .arg("id", .positional, "Event id."),
            .arg("title", "--title", "New event title."),
            .arg("start", "--start"),
            .arg("end", "--end"),
            .arg("calendar", "--calendar", "Move to this calendar (ID or exact name)."),
            .arg("location", "--location", "New location; 'none' clears it."),
            .arg("notes", "--notes", "New notes; 'none' clears them."),
            .arg("url", "--url", "New URL; 'none' clears it."),
            .arg("alert", "--alert", "15m, 1h, 2d; replaces every alert; none clears them."),
            .arg("repeat", "--repeat"),
            .arg("span", "--span", "Of a repeating event: this date (default), this and future ones, or all."),
            .arg("occurrence", "--occurrence", "Which date of a repeating event: its startDate. Required unless span is all."),
            .arg("allDay", "--all-day", "Convert to an all-day event."),
            .arg("noAllDay", "--no-all-day", "Convert away from an all-day event."),
        ]),
        MCPToolSpec("calendar_delete", .mutating(verifyWith: "calendar_upcoming"), "Delete a calendar event for good. \(asksOwner)", properties: [
            .arg("id", .positional, "Event id."),
            .confirmGate("Must be true. Deletion cannot be undone."),
            .arg("span", "--span", "Of a repeating event: this date (default), this and future ones, or all."),
            .arg("occurrence", "--occurrence", "Which date of a repeating event: its startDate. Required unless span is all."),
        ]),
        MCPToolSpec("calendar_smart_create", .mutating(verifyWith: "calendar_upcoming"), "Create an event from a sentence with AI. Refused on a clash unless allowConflicts is true.", properties: [
            .arg("description", .trailing, "E.g. lunch with Sam next Tuesday at noon."),
            .arg("calendar", "--calendar", "Target calendar name (resolved for you)."),
            .arg("dryRun", "--dry-run", "Show the parsed event without creating it."),
            .arg("allowConflicts", "--allow-conflicts", "Create even if it overlaps an existing event."),
        ]),
        MCPToolSpec("calendar_agenda", .readOnly, "AI briefing of upcoming events.", properties: [
            .arg("days", "--days", "Days to cover, 1-7 (default: 1).", as: .integer),
        ]),
        MCPToolSpec("calendar_conflicts", .readOnly, "Find overlapping events. Use before scheduling.", properties: [
            .arg("from", "--from", "Window start (default: start of today)."),
            .arg("to", "--to", "Window end (default: end of today)."),
            .arg("range", "--range", "Instead of from and to: today, today+N, week or month."),
        ]),

        // MARK: Reminders

        MCPToolSpec("reminders_lists", .readOnly, "List all Apple Reminders lists.", inProcess: MCPInProcessTools.execute),
        MCPToolSpec("reminders_lists_create", .mutating(verifyWith: "reminders_lists"), "Create a reminder list, or return the one with this name.", properties: [
            .arg("name", .trailing),
            .arg("dryRun", "--dry-run"),
        ]),
        MCPToolSpec("reminders_list", .readOnly, "List reminders, defaulting to incomplete items.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("list", "--list", "Reminder list ID or exact name."),
            .arg("completed", "--completed", "Include completed reminders."),
            .arg("dueBefore", "--due-before", "Due before date (YYYY-MM-DD or ISO 8601)."),
            .arg("dueAfter", "--due-after", "Due after date (YYYY-MM-DD or ISO 8601)."),
            .arg("createdAfter", "--created-after", "Created on or after this date (YYYY-MM-DD)."),
            .arg("modifiedAfter", "--modified-after", "Changed on or after this date (YYYY-MM-DD)."),
            .arg("priority", "--priority", "Filter by priority: high, medium, low, none."),
            .arg("limit", "--limit", "Max reminders (default: 50).", as: .integer),
        ]),
        MCPToolSpec("reminders_show", .readOnly, "Show full details for a single reminder by ID.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("id", .positional, "Reminder ID or prefix."),
        ]),
        MCPToolSpec("reminders_search", .readOnly, "Search reminders by title/notes text.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("query", .trailing, "Search query."),
            .arg("list", "--list", "Restrict to one list, by ID or exact name."),
            .arg("completed", "--completed", "Search completed reminders instead."),
            .arg("limit", "--limit", "Max results (default: 50).", as: .integer),
        ]),
        MCPToolSpec("reminders_create", .mutating(verifyWith: "reminders_list"), "Create a new reminder.", properties: [
            .arg("title", .trailing),
            .arg("list", "--list", "List, by id or exact name."),
            .arg("due", "--due", "YYYY-MM-DD (all day) or YYYY-MM-DD HH:MM."),
            .arg("priority", "--priority", "Priority: high, medium, low, none."),
            .arg("notes", "--notes"),
            .arg("url", "--url"),
            .arg("alert", "--alert"),
            .arg("repeat", "--repeat"),
            .arg("timezone", "--timezone"),
            .arg("location", "--location"),
            .arg("latitude", "--latitude", as: .number),
            .arg("longitude", "--longitude", as: .number),
            .arg("radius", "--radius", as: .number),
            .arg("on", "--on"),
        ]),
        MCPToolSpec("reminders_complete", .mutating(verifyWith: "reminders_list"), "Mark a reminder as completed.", properties: [
            .arg("id", .positional, "Reminder ID or prefix."),
        ]),
        MCPToolSpec("reminders_edit", .mutating(verifyWith: "reminders_list"), "Edit an existing reminder. Only the fields you pass are changed.", properties: [
            .arg("id", .positional, "Reminder id."),
            .arg("title", "--title"),
            .arg("due", "--due", "YYYY-MM-DD (all day) or YYYY-MM-DD HH:MM; none clears it."),
            .arg("priority", "--priority", "New priority: high, medium, low, or none."),
            .arg("notes", "--notes"),
            .arg("url", "--url"),
            .arg("appendNotes", "--append-notes"),
            .arg("alert", "--alert"),
            .arg("repeat", "--repeat"),
            .arg("timezone", "--timezone"),
            .arg("location", "--location"),
            .arg("latitude", "--latitude", as: .number),
            .arg("longitude", "--longitude", as: .number),
            .arg("radius", "--radius", as: .number),
            .arg("on", "--on"),
            .arg("list", "--list", "Move to this list (ID or exact name)."),
        ]),
        MCPToolSpec("reminders_delete", .mutating(verifyWith: "reminders_list"), "Delete a reminder for good. \(asksOwner) To tick one off, use reminders_complete.", properties: [
            .arg("id", .positional, "Reminder id."),
            .confirmGate("Must be true. Deletion cannot be undone."),
        ]),
        MCPToolSpec("reminders_smart_create", .mutating(verifyWith: "reminders_list"), "Create a reminder from a sentence with AI.", properties: [
            .arg("description", .trailing, "E.g. call the dentist Friday at 9am."),
            .arg("list", "--list", "Target list name (resolved for you)."),
            .arg("dryRun", "--dry-run", "Show the parsed reminder without creating it."),
        ]),

        // MARK: Contacts

        MCPToolSpec("contacts_search", .readOnly, "Search contacts by name (default), email, or phone.", inProcess: MCPInProcessTools.execute, properties: [
            // --phone carries the query as its value (it rejects a positional
            // query); email and plain name search take the positional.
            .arg("query", .trailing, "A name, an email or a phone number.", required: true, emit: .custom { args in
                guard let query = ArgHelpers.string(args, "query") else { throw MCPToolArgError.missingRequired("query") }
                if ArgHelpers.bool(args, "phone") == true { return ["--phone", query] }
                return ArgHelpers.flagIfTrue(args, "email", flagName: "--email") + ["--", query]
            }),
            .arg("fields", "--fields", "Only these fields, comma-separated (id,fullName,emails)."),
            .special("phone", schema: Schema.boolean("The query is a phone number.", default: false), emit: .none),
            .arg("email", "--email", "Treat the query as an email address.", emit: .none),
        ]),
        MCPToolSpec("contacts_show", .readOnly, "Show full contact details by identifier.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("identifier", .positional, "Contact identifier."),
        ]),
        MCPToolSpec("contacts_list", .readOnly, "List all contacts. Use contacts_search when you know the name.", properties: [
            .arg("group", "--group", "Only this contact group, by name."),
        ]),
        MCPToolSpec("contacts_groups", .readOnly, "List contact groups. Read-only."),
        MCPToolSpec("contacts_create", .mutating(verifyWith: "contacts_list"), "Create a contact; give at least a name or an email.", properties: [
            .arg("first", "--first", "First name."),
            .arg("last", "--last", "Last name."),
            .arg("email", "--email"),
            .arg("phone", "--phone"),
            .arg("organization", "--organization", "Organization."),
            .arg("jobTitle", "--job-title"),
        ]),
        MCPToolSpec("contacts_edit", .mutating(verifyWith: "contacts_list"), "Edit a contact; only the fields you pass change. phone and email replace the whole list: use addPhone, removePhone, addEmail or removeEmail to change one.", properties: [
            .arg("identifier", .positional, "Contact id."),
            .arg("first", "--first", "New first name."),
            .arg("last", "--last", "New last name."),
            .arg("email", "--email", "Replaces EVERY email. ADDRESS or LABEL:ADDRESS; none clears them."),
            .arg("addEmail", "--add-email", "Emails to add: ADDRESS or LABEL:ADDRESS (home, work)."),
            .arg("removeEmail", "--remove-email", "Emails to remove, keeping the others."),
            .arg("phone", "--phone", "Replaces EVERY phone. NUMBER or LABEL:NUMBER; none clears them."),
            .arg("addPhone", "--add-phone", "Phones to add: NUMBER or LABEL:NUMBER (mobile, home, work)."),
            .arg("removePhone", "--remove-phone", "Phones to remove, keeping the others."),
            .arg("organization", "--organization", "New organization."),
            .arg("jobTitle", "--job-title"),
        ]),
        MCPToolSpec("contacts_delete", .mutating(verifyWith: "contacts_list"), "Delete a contact for good. \(asksOwner)", properties: [
            .arg("identifier", .positional, "Contact id."),
            .confirmGate("Must be true. Deletion cannot be undone."),
        ]),

        // MARK: Notes

        MCPToolSpec("notes_list", .readOnly, "List notes, last changed first.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("folder", "--folder"),
            .arg("account", "--account"),
            .arg("limit", "--limit", "Max notes (default: 50).", as: .integer),
        ]),
        MCPToolSpec("notes_search", .readOnly, "Search notes by title or body content.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("query", .trailing),
            .arg("folder", "--folder"),
            .arg("account", "--account"),
            .arg("limit", "--limit", "Max results (default: 50).", as: .integer),
        ]),
        MCPToolSpec("notes_show", .readOnly, "Read one note.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("id", .positional, "Note ID from notes_list."),
        ]),
        MCPToolSpec("notes_folders", .readOnly, "List all Apple Notes folders.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("account", "--account"),
        ]),
        MCPToolSpec("notes_folders_create", .mutating(verifyWith: "notes_folders"), "Create a notes folder, or return the one with this name.", properties: [
            .arg("name", .trailing),
            .arg("folder", "--folder"),
            .arg("dryRun", "--dry-run"),
        ]),
        MCPToolSpec("notes_create", .mutating(verifyWith: "notes_list"), "Create a note.", properties: [
            .arg("title", .trailing),
            .arg("body", "--body", "Plain text unless html is true."),
            .arg("folder", "--folder"),
            .arg("account", "--account"),
            .arg("html", "--html", "body is HTML."),
        ]),
        MCPToolSpec("notes_edit", .mutating(verifyWith: "notes_list"), "Edit a note's title or body. body REPLACES the whole text unless append is true. Refused when it would delete images or files.", properties: [
            .arg("id", .trailing, "Note ID from notes_list."),
            .arg("title", "--title", "New title, which is the note's first line."),
            .arg("body", "--body", "New body; plain text unless html is true."),
            .arg("append", "--append", "Append body instead of replacing."),
            .arg("html", "--html", "body is HTML."),
            .arg("dryRun", "--dry-run", "Show the lengths before and after; write nothing."),
            .arg("force", "--force", "Write the body even though it deletes the note's images and files for good. Only if the user agreed."),
        ]),
        MCPToolSpec("notes_delete", .mutating(verifyWith: "notes_list"), "Move a note to Recently Deleted, kept for 30 days. \(asksOwner)", properties: [
            .arg("id", .positional, "Note ID from notes_list / notes_search."),
            .confirmGate("Must be true."),
        ]),

        // MARK: Messages (read-only)

        MCPToolSpec("messages_list", .readOnly, "List recent conversations in Messages, newest first.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("sinceHours", "--since-hours", "Active in the last N hours (default: 48).", as: .integer, default: .int(48)),
            .arg("limit", "--limit", as: .integer),
        ]),
        MCPToolSpec("messages_search", .readOnly, "Search the text of messages.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("query", .trailing, "Search substring."),
            .arg("sinceHours", "--since-hours", "Restrict to last N hours.", as: .integer),
            .arg("limit", "--limit", "Maximum messages (default: 50).", as: .integer),
        ]),
        MCPToolSpec("messages_show", .readOnly, "Read one conversation.", inProcess: MCPInProcessTools.execute, properties: [
            .arg("conversationId", .positional, "Conversation id from messages_list, or the person's or group's name."),
            .arg("limit", "--limit", as: .integer),
        ]),
        MCPToolSpec("messages_send", .mutating(verifyWith: "messages_list"), "Send a text message. \(asksOwner) confirm false only previews it.", properties: [
            .arg("to", "--to", "The person's or group's whole name, a phone number or email address, or a conversation id."),
            .arg("body", "--body"),
            .confirmSend,
        ]),
        MCPToolSpec("messages_exclude_list", .readOnly, "List the conversations hidden from agents."),
        MCPToolSpec("messages_exclude_add", .mutating(verifyWith: "messages_exclude_list"), "Hide a conversation from agents.", properties: [
            .arg("thread", .positional, "The person's or group's name, or an id from messages_list."),
        ]),
        MCPToolSpec("messages_exclude_remove", .mutating(verifyWith: "messages_exclude_list"), "Let agents see a hidden conversation again. \(asksOwner)", properties: [
            .arg("thread", .positional, "The person's or group's whole name, or an id from messages_exclude_list."),
        ]),

        // MARK: Memos

        MCPToolSpec("memos_list", .readOnly, "List Voice Memos recordings (most recent first).", properties: [
            .arg("since", "--since", "Only recordings on or after YYYY-MM-DD."),
            .arg("limit", "--limit", "Maximum number of results (default: 20).", as: .integer),
        ]),
        MCPToolSpec("memos_info", .readOnly, "Show one voice memo in full.", properties: [
            .arg("id", .positional, "Memo UUID from memos_list output."),
        ]),
        MCPToolSpec("memos_export", .mutating(verifyWith: nil), "Copy voice memos to a folder, with transcripts if asked.", properties: [
            .idOrAll("Memo UUID (omit with all=true)."),
            .arg("all", "--all"),
            .arg("output", "--output", "Folder (default: Downloads)."),
            .arg("transcribe", "--transcribe", "Transcribe audio and write sidecar."),
            .arg("sidecarFormat", "--sidecar-format", "Transcript format."),
            .arg("forceTranscribe", "--force-transcribe", "Bypass transcript cache."),
            .arg("jobs", "--jobs", as: .integer),
        ]),
        MCPToolSpec("memos_transcribe", .mutating(verifyWith: nil), "Transcribe voice memos to text.", properties: [
            .idOrAll("Memo UUID (omit with all=true)."),
            .arg("all", "--all"),
            .arg("output", "--output", "Folder to write .txt files to."),
            .arg("force", "--force"),
            .arg("jobs", "--jobs", as: .integer),
        ]),
        MCPToolSpec("memos_capture_to_reminders", .mutating(verifyWith: "reminders_list"), "Turn the action items in a voice memo into reminders, with AI. dryRun true only shows them.", lead: ["--to-reminders"], properties: [
            .arg("memo", "--memo"),
            .arg("list", "--list"),
            .arg("dryRun", "--dry-run"),
        ]),
        MCPToolSpec("memos_summarize", .mutating(verifyWith: nil), "Summarize a Voice Memos recording using the configured AI provider.", properties: [
            .idOrAll("Memo UUID (omit with all=true)."),
            .arg("all", "--all", "Summarize every recording."),
            .arg("template", "--template", "Template name (e.g. meeting-notes, summary, action-items)."),
            .arg("prompt", "--prompt", "Free-form prompt (overrides template)."),
            .arg("since", "--since", "With all: on or after YYYY-MM-DD."),
            .arg("output", "--output", "Folder to write files to."),
            .arg("jobs", "--jobs", as: .integer),
        ]),
        MCPToolSpec("memos_delete", .mutating(verifyWith: "memos_list"), "Move a voice memo to Recently Deleted. \(asksOwner) Refused while the Voice Memos app is open.", properties: [
            .arg("id", .positional, "Memo id."),
            // dryRun skips the gate: it changes nothing.
            .confirmGate("Must be true to delete.") { args in
                try ArgHelpers.bool(args, "dryRun") == true ? ["--dry-run"] : ArgHelpers.forceFromConfirm(args)
            },
            .arg("dryRun", "--dry-run", "Name the recording; change nothing.", emit: .none),
        ]),

        // MARK: Digest, actions, system

        MCPToolSpec("digest", .readOnly, "The day at a glance: unread mail, today's events, due reminders and recent notes. Start here for a question about the whole day.", properties: [
            .arg("mailLimit", "--mail-limit", as: .integer),
            .arg("notesLimit", "--notes-limit", "Max recent notes (default: 5).", as: .integer),
            .arg("calendarDays", "--calendar-days", "Days of events after today (default: 7).", as: .integer),
            .arg("calendar", "--calendar", "Only these calendars, by name or id."),
            .arg("list", "--list", "Only these reminder lists, by name or id."),
            .arg("skip", "--skip", "Sections to leave out."),
        ]),
        MCPToolSpec("actions_extract", .mutating(verifyWith: "reminders_list"), "Find promises the user made in recent sent mail and notes, with AI. Slow; stops after 50 seconds with what it has.", properties: [
            .arg("days", "--days", "Days back to scan (1-90, default 7).", as: .integer),
            .arg("mail", "--mail"),
            .arg("notes", "--notes"),
            .arg("account", "--account"),
            .arg("limit", "--limit", "Max items to scan per source (default: 50).", as: .integer),
            .arg("min_confidence", "--min-confidence", "Least confidence, 0 to 1 (default: 0.5).", as: .number),
            .arg("list", "--list", "Reminder list for create."),
            .arg("create", "--create", "Also create the reminders."),
        ]),
        MCPToolSpec("status", .readOnly, "System dashboard: accounts, events, reminders, permissions."),
        MCPToolSpec("doctor", .readOnly, "Check pippin's system requirements and permissions."),
        MCPToolSpec("setup", .mutating(verifyWith: "doctor"), "Set up Pippin, or fix an app it cannot read. Without app, shows what is ready. With app, macOS asks the user on screen, or System Settings opens: say tell_user and steps. One app at a time, only those the user wants.", properties: [
            .arg("app", .positional, "The app to turn on."),
        ]),

        // MARK: Jobs (background pippin subprocesses)

        MCPToolSpec("job_run", .mutating(verifyWith: "job_list"), "Run a slow pippin command in the background, such as memos summarize; then job_wait or job_show. Only commands that are also tools; no batch or job run.", properties: [
            .arg("argv", .positional, "The pippin command, e.g. [\"memos\", \"summarize\", \"--all\"].", required: true, emit: .custom { args in
                guard let argvValue = args?["argv"], case let .array(items) = argvValue else {
                    throw MCPToolArgError.missingRequired("argv")
                }
                let argv: [String] = try items.map { item in
                    guard let s = item.stringValue else {
                        throw MCPToolArgError.wrongType(field: "argv[]", expected: "string")
                    }
                    return s
                }
                try MCPCommandPolicy.check(argv)
                return ["--"] + argv
            }),
        ]),
        MCPToolSpec("job_show", .readOnly, "Show a job's status and the end of its output.", properties: [
            .arg("id", .positional),
            .arg("tail", "--tail", "Bytes of output to show (default: 4096).", as: .integer),
        ]),
        MCPToolSpec("job_list", .readOnly, "List recent background jobs.", properties: [
            .arg("limit", "--limit", as: .integer),
            .arg("status", "--status", "Filter: running, done, error, killed."),
        ]),
        MCPToolSpec("job_wait", .readOnly, "Wait until a job has finished.", properties: [
            .arg("id", .positional),
            // Must end before the 60s child cap or the kill loses the job status.
            .arg("timeout", "--timeout", "Seconds to wait (default and most: 50).", as: .integer, default: .int(50), emit: .custom { args in
                [ArgHelpers.option("--timeout", String(min(ArgHelpers.int(args, "timeout") ?? 50, 50)))]
            }),
        ]),

        // MARK: Batch (parallel sub-command dispatch)

        MCPToolSpec("batch", .mutating(verifyWith: nil), "Use calls for 1 to 100 ordered tools with individual results and separate decisions for sensitive changes. Local clients can instead use parallel command entries.", properties: [
            // An array of objects, passed as one JSON string to --entries.
            .special("entries", schema: .object([
                "type": .string("array"),
                "description": .string("Entries {cmd, args}, each run as `pippin <cmd> [args]`."),
                "items": Schema.object(
                    properties: [
                        "cmd": Schema.string("Top-level pippin subcommand (e.g. mail, calendar, reminders)."),
                        "args": .object([
                            "type": .string("array"),
                            "description": .string("Argv tail passed to the sub-command (e.g. [\"list\", \"--account\", \"icloud\"])."),
                            "items": .object(["type": .string("string")]),
                        ]),
                    ],
                    required: ["cmd"]
                ),
            ]), required: true, leading: true, emit: .custom { args in
                guard let entriesValue = args?["entries"] else {
                    throw MCPToolArgError.missingRequired("entries")
                }
                let data = try JSONEncoder().encode(entriesValue)
                guard let json = String(data: data, encoding: .utf8) else {
                    throw MCPToolArgError.wrongType(field: "entries", expected: "JSON-encodable array")
                }
                return ["--entries", json]
            }),
            .arg("concurrency", "--concurrency", as: .integer),
        ]),

        // MARK: Safety (policy, action log, undo)

        MCPToolSpec("policy_show", .readOnly, "Show each tool's safety rule and rate limit. Only the user can change them."),
        MCPToolSpec("approvals_show", .readOnly, "Show what Pippin does for you without asking the user each time."),
        MCPToolSpec("approvals_change", .mutating(verifyWith: "approvals_show"), "When the user wants to see or change what Pippin asks about, open a window on their Mac. Only they can allow more. turnOff asks again from now on.", properties: [
            .arg("turnOff", "--turn-off", "Ask about this action again."),
        ]),
        MCPToolSpec("action_log", .readOnly, "List the changes this server made or refused, newest first, and whether each can be undone.", properties: [
            .arg("pageSize", "--page-size", "Rows per page when paginating.", as: .integer),
            .arg("page", "--page", "Page number, from 1.", as: .integer),
            .arg("limit", "--limit", as: .integer),
            .arg("since", "--since"),
            .arg("tool", "--tool", "Only actions of this tool, e.g. mail_send."),
            .arg("cursor", "--cursor", "Opaque next_cursor from a previous response."),
        ]),
        MCPToolSpec("undo", .mutating(verifyWith: "action_log"), "Undo one change by its id from action_log (moves, marks and edits, never sends or deletes).", properties: [
            .arg("id", .positional, "Action id from action_log."),
        ]),
    ]

    /// Look up a tool by name. Returns nil if unknown.
    static func tool(named name: String) -> MCPTool? {
        tools.first { $0.name == name }
    }
}
