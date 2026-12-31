import ArgumentParser
import Foundation

public struct MessagesCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "messages",
        abstract: "Read Apple Messages conversations and send (draft by default).",
        subcommands: [List.self, Search.self, Show.self, Send.self, Exclude.self, Visible.self]
    )

    public init() {}

    /// Why an agent sees few or no chats, so it asks the user rather than guess.
    static func visibilityWarning(_ visible: Set<String>?) -> String? {
        guard let visible else { return nil }
        return visible.isEmpty
            ? "The user has not let this agent read Messages conversations. To allow it, the user runs `\(MessagesVisibility.opensEveryChat())` in Terminal."
            : "Only the conversations the user named for this agent are included. To include every one, the user runs `\(MessagesVisibility.opensEveryChat())` in Terminal."
    }

    /// Build the Contacts reverse index for sender/participant name resolution,
    /// unless disabled. Best-effort: an empty index when Contacts isn't authorized
    /// (resolution silently no-ops). See ContactsBridge.contactIndex.
    static func contactIndex(disabled: Bool) -> ContactIndex {
        disabled ? ContactIndex() : ContactsBridge.contactIndex()
    }

    /// The same for a call with no such flags. (`ContactResolutionOptions` made
    /// without parsing a command line stops the process when it is read.)
    static func contactIndex(config: PippinConfig?) -> ContactIndex {
        contactIndex(disabled: !ContactResolutionOptions.shouldResolve(noContacts: false, contacts: false, config: config))
    }

    /// Build the contact index honoring the command's `--no-contacts` /
    /// `--contacts` flags and the `resolveContacts` default in the caller's
    /// already-loaded `config`.
    static func contactIndex(_ options: ContactResolutionOptions, config: PippinConfig?) -> ContactIndex {
        contactIndex(disabled: !options.shouldResolve(config: config))
    }

    // MARK: - List

    public struct List: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List recent conversations (most recent first)."
        )

        @Option(name: .long, help: "Only conversations with a message in the last N hours (defaults to messages.defaultWindowHours from config, otherwise 48).")
        public var sinceHours: Int?

        @Option(name: .long, help: "Most conversations (default: 50).")
        public var limit: Int = 50

        @OptionGroup public var contactResolution: ContactResolutionOptions

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            // Throws on an unparseable config: an unreadable exclude list must not read as empty.
            let config = try AIProviderFactory.loadConfigOrThrow()
            let messagesConfig = config?.messages
            let windowHours = sinceHours ?? messagesConfig?.defaultWindowHours ?? 48
            let since = Date().addingTimeInterval(-Double(windowHours) * 3600)
            let visible = MessagesVisibility.visible(config: config)
            let db = try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
            let excluded = try MessagesCommand.excluded(config, visible: visible, in: db)
            let (convs, excludedCount) = try db.listConversations(
                since: since,
                limit: limit,
                excluded: excluded,
                visible: visible,
                hideCodes: SignInCodes.hidden(config: config),
                contactIndex: MessagesCommand.contactIndex(contactResolution, config: config)
            )
            MessagesAuditLog.record(
                operation: "list",
                params: ["since_hours": "\(windowHours)", "limit": "\(limit)"],
                resultCount: convs.count
            )
            // Envelope v2: `data` is the bare conversations array (matching every
            // other module); the exclude-list signal moves to `warnings`.
            let warnings = [
                // The count changes when a hidden chat gets a message, so only the owner sees it.
                excludedCount > 0 && CallerIdentity.currentId() == nil ? "\(excludedCount) conversation(s) filtered by exclude list" : nil,
                MessagesCommand.visibilityWarning(visible),
            ].compactMap { $0 }
            return AgentResult(convs, warnings: warnings.isEmpty ? nil : warnings)
        }
    }

    // MARK: - Search

    public struct Search: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search message bodies by substring."
        )

        @Argument(help: "Search query (substring match).")
        public var query: String

        @Option(name: .long, help: "Only messages in the last N hours (default: 168 = 1 week).")
        public var sinceHours: Int = 168

        @Option(name: .long, help: "Maximum messages to return (default: 50).")
        public var limit: Int = 50

        @OptionGroup public var contactResolution: ContactResolutionOptions

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let since = Date().addingTimeInterval(-Double(sinceHours) * 3600)
            // Throws on an unparseable config: an unreadable exclude list must not read as empty.
            let config = try AIProviderFactory.loadConfigOrThrow()
            let visible = MessagesVisibility.visible(config: config)
            let db = try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
            let excluded = try MessagesCommand.excluded(config, visible: visible, in: db)
            let (matches, excludedCount, scanTruncated) = try db.searchMessages(
                query: query,
                since: since,
                limit: limit,
                excluded: excluded,
                visible: visible,
                countExcluded: CallerIdentity.currentId() == nil,
                hideCodes: SignInCodes.hidden(config: config),
                contactIndex: MessagesCommand.contactIndex(contactResolution, config: config)
            )
            let payload = MessagesSearchResult(
                matches: matches,
                excludedCount: excludedCount,
                query: query,
                scanTruncated: scanTruncated,
                scannedAttributedCap: MessagesDatabase.searchAttributedScanCap
            )
            MessagesAuditLog.record(
                operation: "search",
                params: ["query": query, "since_hours": "\(sinceHours)", "limit": "\(limit)"],
                resultCount: matches.count
            )
            return .emit(
                payload, timedOutHint: "", extraWarnings: MessagesCommand.visibilityWarning(visible).map { [$0] } ?? []
            )
        }
    }

    // MARK: - Show

    public struct Show: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Show the messages in one conversation."
        )

        @Argument(help: "Conversation id from `pippin messages list`, or the name of the person or group.")
        public var conversationId: String

        @Option(name: .long, help: "Maximum messages (default: 50).")
        public var limit: Int = 50

        @OptionGroup public var contactResolution: ContactResolutionOptions

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            // Throws on an unparseable config: an unreadable exclude list must not read as empty.
            let config = try AIProviderFactory.loadConfigOrThrow()
            let visible = MessagesVisibility.visible(config: config)
            let db = try MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())
            let excluded = try MessagesCommand.excluded(config, visible: visible, in: db)
            let (conv, messages, truncated) = try db.showConversation(
                conversationId: conversationId,
                limit: limit,
                excluded: excluded,
                visible: visible,
                hideCodes: SignInCodes.hidden(config: config),
                contactIndex: MessagesCommand.contactIndex(contactResolution, config: config)
            )
            let payload = MessagesShowResult(conversation: conv, messages: messages, truncated: truncated)
            MessagesAuditLog.record(
                operation: "show",
                params: ["conversation_id": conversationId, "limit": "\(limit)"],
                resultCount: messages.count
            )
            return .emit(payload, timedOutHint: "")
        }
    }

    // MARK: - Send

    public enum SendMode: String, Sendable {
        case draft
        case preview
        /// A person allowed this one, or typed it.
        case confirmed = "sent"
        case autonomous
    }

    public struct Send: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "send",
            abstract: "Send a text message with --confirm. Without it, only a draft is logged."
        )

        @Option(name: .long, help: "The person's or group's whole name, a phone number or email address, or a conversation id.")
        public var to: String

        @Option(name: .long, help: "Message body.")
        public var body: String

        @Flag(name: .long, help: "Do not actually send — just log the draft (default).")
        public var draft: Bool = false

        @Flag(name: .long, help: "Send it.")
        public var confirm: Bool = false

        @Flag(name: .long, help: "Show who would get it. Sends and logs nothing.")
        public var dryRun: Bool = false

        @Flag(name: .long, help: "Send without a person, from a script. Requires PIPPIN_AUTONOMOUS_MESSAGES=1 and allowlist.")
        public var autonomous: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            if [draft, confirm, dryRun, autonomous].filter({ $0 }).count > 1 {
                throw ValidationError("--draft, --confirm, --dry-run and --autonomous are mutually exclusive.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let (payload, warnings) = try MessagesCommand.performSend(
                to: to, body: body, mode: autonomous ? .autonomous : confirm ? .confirmed : dryRun ? .preview : .draft,
                sender: { recipient, body in
                    try MessagesSender.askForMessages()
                    return try MessagesSender.sendAndCheck(to: recipient, body: body, database: MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath()))
                }
            )
            return .emit(payload, timedOutHint: "", extraWarnings: warnings)
        }
    }

    /// Triple gate for a real send: the flag (the caller's `mode`), the
    /// environment variable and the allowlist.
    static func gateAutonomous(recipient: String) throws {
        let envOK = ProcessInfo.processInfo.environment["PIPPIN_AUTONOMOUS_MESSAGES"] == "1"
        guard envOK else { throw MessagesSendError.autonomousNotAuthorized }
        let allow = try AIProviderFactory.loadConfigOrThrow()?.messages?.autonomousAllowlist ?? []
        guard allow.contains(recipient) else {
            throw MessagesSendError.recipientNotAllowed(recipient)
        }
    }

    /// One send with its audit trail. Every path writes a line: `refused` (gate
    /// or guardrail), `draft`, or `attempt` followed by `success`, `failed` or
    /// `outcome_unknown`. The attempt line is written first and must succeed, so
    /// a message can never go out with no record of it.
    ///
    /// `sender` has no default: a test cannot reach Messages by leaving it out.
    static func performSend(
        to: String,
        body: String,
        mode: SendMode,
        gate: (String) throws -> Void = MessagesCommand.gateAutonomous,
        resolve: (String) throws -> TextRecipient = { try MessagesCommand.recipient($0) },
        sender: (_ to: TextRecipient, _ body: String) throws -> MessagesSender.SendResult
    ) throws -> (payload: MessagesSendResult, warnings: [String]) {
        let bodyHash = body.sha256Hex

        func entry(_ outcome: String, sent: Bool?, error: Error? = nil, overrides: [String]? = nil) throws {
            var params = ["mode": mode.rawValue]
            if let error { params["error"] = agentErrorCode(for: error) }
            try MessagesAuditLog.recordOrThrow(
                operation: "send", params: params, recipient: to, bodyHash: bodyHash,
                sent: sent, outcome: outcome, overrides: overrides
            )
        }

        if mode == .autonomous {
            do {
                try gate(to)
            } catch {
                try? entry("refused", sent: false, error: error)
                throw error
            }
        }

        let phi = PHIFilter.scan(body)
        if !phi.isClean {
            let error = MessagesSendError.phiFiltered(phi.flagged)
            try? entry("refused", sent: false, error: error, overrides: phi.flagged)
            throw error
        }

        if mode == .draft {
            try? entry("draft", sent: false)
            return (MessagesSendResult(
                recipient: to,
                delivered: false,
                mode: mode.rawValue,
                detail: "draft — no delivery attempted",
                bodyHash: bodyHash
            ), [])
        }

        // Settled before the attempt is logged: a name that fits nobody is no attempt.
        let recipient = try resolve(to)
        if mode == .preview {
            return (MessagesSendResult(
                recipient: recipient.id, recipientName: recipient.name, newConversation: recipient.chat == nil,
                delivered: false, mode: mode.rawValue, detail: "a preview: nothing was sent", bodyHash: bodyHash
            ), [])
        }

        do {
            try entry("attempt", sent: nil)
        } catch {
            throw MessagesSendError.auditLogUnavailable(
                path: MessagesAuditLog.defaultPath(), detail: error.localizedDescription
            )
        }
        let result: MessagesSender.SendResult
        do {
            result = try sender(recipient, body)
        } catch {
            if case MessagesSendError.timeout = error {
                // May have been delivered: `sent` is left out, not false.
                try? entry("outcome_unknown", sent: nil, error: error)
            } else {
                try? entry("failed", sent: false, error: error)
            }
            throw error
        }
        // The message is out; a failed outcome line cannot undo that, so say so.
        var warnings: [String] = []
        do {
            // Not said to be sent yet is not the same as not sent.
            try entry("success", sent: result.delivered ? true : nil)
        } catch {
            warnings.append(
                "The message was \(result.delivered ? "sent" : "handed to Messages"), but its outcome could not be written to the audit log at \(MessagesAuditLog.defaultPath()). The log shows only the attempt."
            )
        }
        return (MessagesSendResult(
            recipient: recipient.id,
            recipientName: recipient.name,
            newConversation: recipient.chat == nil,
            delivered: result.delivered,
            mode: mode.rawValue,
            detail: result.detail,
            bodyHash: bodyHash
        ), warnings)
    }

    // MARK: - Exclude

    public struct Exclude: AsyncParsableCommand {
        public static let configuration = CommandConfiguration(
            commandName: "exclude",
            abstract: "Manage the exclude list (threads hidden from every read).",
            subcommands: [ExcludeList.self, ExcludeAdd.self, ExcludeRemove.self]
        )

        public init() {}
    }

    public struct ExcludeList: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "Show the current exclude list."
        )

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let config = try AIProviderFactory.loadConfigOrThrow()
            let threads = config?.messages?.excludedThreads ?? []
            guard !threads.isEmpty, let db = try? MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath()), let hidden = try? MessagesCommand.hidden(config, in: db)
            else { return try emitExclude(action: "list", threads: threads) }
            // Names are for the owner. An agent is not told who a hidden chat is with, only that an entry hides nothing.
            guard CallerIdentity.currentId() == nil else {
                let unclear = MessagesVisibility.visible(config: config) == nil ? hidden.unclear : []
                return try emitExclude(action: "list", threads: threads, hidden: hidden, warnings: unclear.map { MessagesError.hiddenEntryUnclear($0).localizedDescription })
            }
            let names = try? db.namedChats(excluded: hidden.all, onlyExcluded: true, visible: nil, contactIndex: MessagesCommand.contactIndex(config: config))
                .map { MessagesNamedConversation(id: $0.id, name: $0.name) }
            let byId = Dictionary((names ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            return try emitExclude(action: "list", threads: threads, conversations: names?.isEmpty == false ? names : nil, warnings: hidden.notes(names: byId))
        }
    }

    public struct ExcludeAdd: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "add",
            abstract: "Hide a conversation from every read."
        )

        @Argument(help: "Name of the person or group, a phone number or email address, or an id from `pippin messages list`.")
        public var thread: String

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let chosen = try MessagesCommand.choose(thread, for: .hide)
            let threads = try MessagesCommand.mutateExclude { chosen.added(to: $0) }
            return try emitExclude(action: "add", threads: threads, conversations: chosen.conversations, notCovered: chosen.notCovered)
        }
    }

    public struct ExcludeRemove: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "remove",
            abstract: "Take a conversation off the exclude list."
        )

        @Argument(help: "Whole name of the person or group, or an id from `pippin messages exclude list`.")
        public var thread: String

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let chosen = try MessagesCommand.choose(thread, for: .unhide)
            // An agent held to some chats has no say over the others, and is told only that it knows no such one.
            if let visible = try MessagesVisibility.visible(config: AIProviderFactory.loadConfigOrThrow()),
               !chosen.entries.contains(where: { MessagesVisibility.overlaps($0, visible) }) {
                throw MessagesError.nameNotFound(thread, contactsOff: false)
            }
            // An id comes off without Messages being open.
            let config = try AIProviderFactory.loadConfigOrThrow()
            let hidden = (try? MessagesCommand.hidden(config, in: MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath()))) ?? HiddenChats(entries: [])
            var changed = false
            let threads = try MessagesCommand.mutateExclude { current in
                do {
                    let kept = try hidden.removing(chosen, from: current, typed: thread)
                    changed = kept != current
                    return kept
                } catch where try MessagesVisibility.visible(config: config) != nil {
                    // Its entry names others, of whom this agent is not told.
                    throw MessagesError.nameNotFound(thread, contactsOff: false)
                }
            }
            var warnings = changed ? [] : ["Nothing changed: it was not on the exclude list."]
            // What the entry hid can still be hidden by another one, which only the owner is told.
            if changed, CallerIdentity.currentId() == nil, let old = hidden.entries.first(where: { $0.typed == thread }),
               let left = try? MessagesCommand.hidden(threads, config, in: MessagesDatabase(dbPath: MessagesDatabase.defaultDBPath())) {
                let still = left.entries.filter { !Set($0.chats).isDisjoint(with: old.chats) }.map { "\"\($0.typed)\"" }
                if !still.isEmpty { warnings.append("Some of it is still hidden, by \(still.prefix(5).joined(separator: ", ")).") }
            }
            return try emitExclude(action: "remove", threads: threads, conversations: chosen.conversations, warnings: warnings)
        }
    }

    // MARK: - Visible

    public struct Visible: AsyncParsableCommand {
        public static let configuration = CommandConfiguration(
            commandName: "visible",
            abstract: "Hold agents to some conversations, or let them read every one again.",
            discussion: """
            Claude and other apps on this Mac read every conversation that is not on the exclude
            list. To hide one, use `pippin messages exclude add "Sam Rivera"`. To allow only a few, name
            them with `visible add`. A client signed in remotely reads none until you use `all --remote`
            or `add`. An agent with its own token has its own list: `pippin remote agent limit <name>
            --chat <id or all>`. Your own commands in Terminal always see every conversation not on
            the exclude list.
            """,
            subcommands: [VisibleList.self, VisibleAll.self, VisibleAdd.self, VisibleRemove.self]
        )

        public init() {}
    }

    public struct VisibleList: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "list", abstract: "Show which conversations agents on this Mac may read."
        )

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            try MessagesCommand.visible(action: "list", AIProviderFactory.loadConfigOrThrow()?.messages?.visibleToAgents)
        }
    }

    public struct VisibleAll: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "all", abstract: "Let agents read every conversation that is not on the exclude list."
        )

        @Flag(name: .long, help: "Also for clients that signed in to this Mac from elsewhere.")
        public var remote = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let remote = remote
            let stored = try MessagesCommand.mutateVisible { _ in remote ? [MessagesVisibility.everyChat] : nil }
            return MessagesCommand.visible(action: "all", stored)
        }
    }

    public struct VisibleAdd: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "add", abstract: "Name a conversation agents may read. They then read only the ones you named."
        )

        @Argument(help: "Name of the person or group, a phone number or email address, or an id from `pippin messages list`.")
        public var thread: String

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            if MessagesVisibility.entries([thread]) == [MessagesVisibility.everyChat] {
                return try MessagesCommand.visible(action: "add", MessagesCommand.mutateVisible { _ in nil })
            }
            let chosen = try MessagesCommand.choose(thread, for: .allow)
            let named = try MessagesCommand.mutateVisible { current in
                // Naming one ends "every conversation".
                chosen.added(to: (current ?? []).filter { $0 != MessagesVisibility.everyChat })
            }
            return MessagesCommand.visible(action: "add", named, conversations: chosen.conversations, notCovered: chosen.notCovered)
        }
    }

    public struct VisibleRemove: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "remove", abstract: "Take a conversation off the ones you named for agents."
        )

        @Argument(help: "The entry as `pippin messages visible list` shows it, or the name of the person or group.")
        public var thread: String

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            var chosen: ChosenChats?
            var changed = false
            let named = try MessagesCommand.mutateVisible { current in
                guard let current, !current.contains(MessagesVisibility.everyChat) else {
                    throw ValidationError("Agents read every conversation, so there is no list to take one off. To hide this one, run `pippin messages exclude add \"\(thread)\"`.")
                }
                let found = try current.contains(thread) ? ChosenChats(entries: [thread]) : MessagesCommand.choose(thread, for: .disallow)
                chosen = found
                let kept = found.removed(from: current, typed: thread)
                changed = kept.count < current.count
                return kept
            }
            return MessagesCommand.visible(
                action: "remove", named, conversations: chosen?.conversations, warnings: changed ? [] : ["Nothing changed: it was not one of those you named."]
            )
        }
    }

    // MARK: - Helpers

    /// Only the owner decides what agents see, so an agent's own call is refused.
    static func mutateVisible(_ mutate: ([String]?) throws -> [String]?) throws -> [String]? {
        guard CallerIdentity.currentId() == nil else { throw AgentScopeError.chat(anyVisible: false) }
        return try AIProviderFactory.updateConfig { config in
            var messages = config.messages ?? PippinConfig.MessagesConfig()
            let named = try mutate(messages.visibleToAgents)
            messages.visibleToAgents = named
            config.messages = messages
            return named
        }
    }

    /// The answer of every `visible` command.
    static func visible(
        action: String, _ stored: [String]?, conversations: [MessagesNamedConversation]? = nil, notCovered: [MessagesNamedConversation]? = nil,
        warnings: [String] = []
    ) -> AgentResult {
        var warnings = warnings
        if stored?.contains(MessagesVisibility.everyChat) == true {
            warnings.append("Clients that signed in to this Mac from elsewhere can read every conversation too. `pippin messages visible all` without --remote ends that.")
        }
        return AgentResult(
            MessagesVisibleResult(action: action, visibleToAgents: stored, conversations: conversations, notCovered: notCovered),
            warnings: warnings.isEmpty ? nil : warnings
        )
    }

    static func mutateExclude(_ mutate: ([String]) throws -> [String]) throws -> [String] {
        try AIProviderFactory.updateConfig { config in
            var messages = config.messages ?? PippinConfig.MessagesConfig()
            messages.excludedThreads = try mutate(messages.excludedThreads ?? [])
            config.messages = messages
            return messages.excludedThreads ?? []
        }
    }
}

private func emitExclude(
    action: String, threads: [String], conversations: [MessagesNamedConversation]? = nil, notCovered: [MessagesNamedConversation]? = nil,
    hidden: HiddenChats = HiddenChats(entries: []), warnings: [String] = []
) throws -> AgentResult {
    // An agent held to some chats is not told of others the owner hid.
    let visible = try MessagesVisibility.visible(config: AIProviderFactory.loadConfigOrThrow())
    // Nor whom an old entry means: it gets the id of its own chat, not the name or number that was typed.
    let threads = visible.map { visible in
        threads.flatMap { thread in
            MessagesVisibility.overlaps(thread, visible) ? [thread]
                : hidden.entries.filter { $0.typed == thread }.flatMap(\.chats).filter { MessagesVisibility.overlaps($0, visible) }
        }
    } ?? threads
    return .emit(MessagesExcludeResult(action: action, threads: threads, conversations: conversations, notCovered: notCovered), timedOutHint: "", extraWarnings: warnings)
}
