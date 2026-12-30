import ArgumentParser
import Foundation

public struct NotesCommand: ParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "notes",
        abstract: "Interact with Apple Notes.",
        subcommands: [
            List.self, Show.self, Search.self,
            Folders.self, Create.self, Edit.self, Delete.self,
        ]
    )

    public init() {}

    /// Hint surfaced when a Notes JXA loop hits its 22s soft timeout.
    /// Mirrors `MailCommand.Search.timedOutHint`.
    static let timedOutHint = "Notes scan exceeded soft timeout, returning partial results — narrow with --folder or --limit for complete results"

    /// The row fields a list or search will actually emit, so the bridge can
    /// skip the reads behind the rest: the `--fields` list, the essential
    /// fields by default, or nil (everything) for `--fields all`.
    static func emittedFields(_ output: OutputOptions) -> Set<String>? {
        let requested = FieldProjection.parse(output.fields)
        if requested == [FieldProjection.all] { return nil }
        return Set(requested ?? NoteInfo.essentialFields)
    }

    // MARK: - List

    public struct List: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List notes. Defaults to 50 most recently modified."
        )

        @Option(name: .long, help: "Only this folder: name, path (Account/Folder/Sub) or id.")
        public var folder: String?

        @Option(name: .long, help: "Only this account, by name.")
        public var account: String?

        @Option(name: .long, help: "Maximum notes to return (default: 50). Ignored when --cursor or --page-size is set.")
        public var limit: Int = 50

        @OptionGroup public var pagination: PaginationOptions

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            guard limit > 0 else {
                throw ValidationError("--limit must be positive.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            if pagination.isActive {
                return try await runPaginated()
            }
            let fields = NotesCommand.emittedFields(output)
            let outcome = try await detachBlocking { [folder, account, limit] in
                try NotesBridge.listNotes(folder: folder, account: account, limit: limit, fields: fields)
            }
            let notes = outcome.results
            // The shared helper applies --fields projection and the structured
            // timedOut advisory (envelope warnings) instead of a hand-rolled branch.
            return .emit(notes, timedOut: outcome.timedOut, timedOutHint: NotesCommand.timedOutHint)
        }

        private func runPaginated() async throws -> AgentResult {
            let hash = Pagination.filterHash(["folder": folder, "account": account])
            let (offset, pageSize) = try Pagination.resolve(
                pagination, defaultPageSize: limit, filterHash: hash
            )
            // Native offset pushdown: the JXA list script skips the first
            // `offset` sorted notes and returns only `pageSize + 1` (the +1 is
            // the has-more sentinel). This lifts the old maxListLimit (500)
            // pagination ceiling — body fetches are bounded to the page window,
            // and the all-notes sort enumeration is bounded by the soft cap
            // (surfaced as timedOut), not by a fixed offset ceiling.
            let fields = NotesCommand.emittedFields(output)
            let anchor = Pagination.anchor(of: pagination)
            let outcome = try await detachBlocking { [folder, account] in
                try NotesBridge.listNotes(
                    folder: folder, account: account, limit: pageSize + 1, offset: offset, seekingAfter: anchor, fields: fields
                )
            }
            let page = try Pagination.pageFromPushdown(
                fetched: outcome.results, offset: offset, pageSize: pageSize, filterHash: hash,
                anchor: NotesBridge.pageAnchor
            )
            return .emitPage(page, timedOut: outcome.timedOut, timedOutHint: NotesCommand.timedOutHint)
        }
    }

    // MARK: - Show

    public struct Show: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Show full details of a note by ID."
        )

        @Argument(help: "Note ID (from `pippin notes list`).")
        public var id: String

        @Flag(name: .long, help: "Also return the note's HTML body, the form `notes edit --html` writes back.")
        public var html: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let note = try await detachBlocking { [id] in try NotesBridge.showNote(id: id) }
            // Exclude the large HTML body unless asked, include plainText instead.
            return AgentResult(NoteAgentView(note: note, includeHTML: html))
        }
    }

    // MARK: - Search

    public struct Search: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search notes by title or body content."
        )

        @Argument(help: "Search query.")
        public var query: String

        @Option(name: .long, help: "Only this folder: name, path (Account/Folder/Sub) or id.")
        public var folder: String?

        @Option(name: .long, help: "Only this account, by name.")
        public var account: String?

        @Option(name: .long, help: "Maximum results to return (default: 50).")
        public var limit: Int = 50

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            guard limit > 0 else {
                throw ValidationError("--limit must be positive.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let fields = NotesCommand.emittedFields(output)
            let outcome = try await detachBlocking { [query, folder, account, limit] in
                try NotesBridge.searchNotes(query: query, folder: folder, account: account, limit: limit, fields: fields)
            }
            let notes = outcome.results
            return .emit(notes, timedOut: outcome.timedOut, timedOutHint: NotesCommand.timedOutHint)
        }
    }

    // MARK: - Folders

    public struct Folders: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "folders",
            abstract: "List all Notes folders.",
            subcommands: [FoldersCreate.self]
        )

        @Option(name: .long, help: "Only this account, by name.")
        public var account: String?

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let outcome = try await detachBlocking { [account] in try NotesBridge.listFolders(account: account) }
            let folders = outcome.results
            return .emit(folders, timedOut: outcome.timedOut, timedOutHint: NotesCommand.timedOutHint)
        }
    }

    public struct FoldersCreate: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "create",
            abstract: "Create a Notes folder, or return the one that already has this name."
        )

        @Argument(help: "Folder name.")
        public var name: String

        @Option(name: .long, help: "Parent folder, by name, path (Account/Folder/Sub) or id. Default: the top level.")
        public var folder: String?

        @Flag(name: .long, help: "Report only; create nothing.")
        public var dryRun: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ValidationError("The folder name must not be empty.")
            }
            for value in [name, folder].compactMap({ $0 })
                where NotesBridge.recentlyDeletedFolderNames.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                throw ValidationError("'\(value)' is the folder Notes keeps deleted notes in.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let result = try await detachBlocking { [name, folder, dryRun] in
                try NotesBridge.createFolder(name: name, parent: folder, dryRun: dryRun)
            }
            return AgentResult(result)
        }
    }

    // MARK: - Create

    public struct Create: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "create",
            abstract: "Create a new note."
        )

        @Argument(help: "Note title.")
        public var title: String

        @Option(name: .long, help: "Folder: name, path (Account/Folder/Sub) or id.")
        public var folder: String?

        @Option(name: .long, help: "Account to create it in, by name.")
        public var account: String?

        @Option(name: .long, help: "Note body content. Plain text; newlines are converted to formatted HTML unless --html is passed.")
        public var body: String?

        @Flag(name: .long, help: "Treat --body as raw HTML (skip plain-text-to-HTML conversion).")
        public var html: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let result = try await detachBlocking { [title, body, folder, account, html] in
                try NotesBridge.createNote(title: title, body: body, folder: folder, account: account, html: html)
            }
            return AgentResult(result)
        }
    }

    // MARK: - Edit

    public struct Edit: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "edit",
            abstract: "Edit a note's title or body."
        )

        @Argument(help: "Note ID (from `pippin notes list`).")
        public var id: String

        @Option(name: .long, help: "New title. Becomes the note's first line, also when --body is given.")
        public var title: String?

        @Option(name: .long, help: "New body content (replaces existing, or appends if --append). Plain text; newlines are converted to formatted HTML unless --html is passed.")
        public var body: String?

        @Flag(name: .long, help: "Append body content instead of replacing.")
        public var append: Bool = false

        @Flag(name: .long, help: "Treat --body as raw HTML (skip plain-text-to-HTML conversion).")
        public var html: Bool = false

        @Flag(name: .long, help: "Report the note's title, current body length and resulting body length without writing.")
        public var dryRun: Bool = false

        @Flag(name: .long, help: "Write the body even though it deletes the note's images, files and drawings. Cannot be undone.")
        public var force: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            if title == nil, body == nil {
                throw ValidationError("At least one of --title or --body must be provided.")
            }
            if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ValidationError("--title must not be empty.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let result = try await detachBlocking { [id, title, body, append, html, dryRun, force] in
                try NotesBridge.editNote(id: id, title: title, body: body, append: append, html: html, dryRun: dryRun, force: force)
            }
            return AgentResult(result, warnings: Self.warnings(result))
        }

        static func warnings(_ result: NoteEditResult) -> [String]? {
            var warnings = result.titleLineUpdated == false
                ? ["Only the note's name changes; its first line keeps the old title. The note has attachments or a list, and rewriting its body could lose them. Change the first line in Notes, or a later body edit brings the old title back."]
                : []
            if let lost = result.attachmentsLost {
                warnings.append(result.dryRun
                    ? "This edit would delete the note's \(lost) attachment(s) (images, files, scans or drawings), so without --force it is refused."
                    : "The note's \(lost) attachment(s) (images, files, scans or drawings) were deleted by this edit.")
            }
            if result.listsFlattened == true {
                warnings.append("Notes rewrites the note's existing lists as plain bullets on an append: checklists \(result.dryRun ? "would lose" : "lost") their checkmarks and numbered lists their numbers.")
            }
            return warnings.isEmpty ? nil : warnings
        }
    }

    // MARK: - Delete

    public struct Delete: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "delete",
            abstract: "Move a note to Recently Deleted."
        )

        @Argument(help: "Note ID (from `pippin notes list`).")
        public var id: String

        @Flag(name: .long, help: "Required: confirm deletion.")
        public var force: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            guard force else {
                throw ValidationError("Pass --force to confirm deletion.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let result = try await detachBlocking { [id] in try NotesBridge.deleteNote(id: id) }
            return AgentResult(result)
        }
    }
}

// MARK: - Agent view helpers

/// Compact note view for `notes show`: excludes the large HTML body.
/// Internal (not private) so tests can assert the serialized shape.
struct NoteAgentView: Encodable {
    let id: String
    let title: String
    let plainText: String
    /// HTML body; only with `--html`.
    let body: String?
    let folder: String
    let account: String?
    let modifiedAt: String

    init(note: NoteInfo, includeHTML: Bool = false) {
        id = note.id
        title = note.title
        plainText = note.plainText
        body = includeHTML ? note.body : nil
        folder = note.folder
        account = note.account
        modifiedAt = note.modificationDate
    }
}
