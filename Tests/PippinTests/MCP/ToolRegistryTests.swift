import ArgumentParser
@testable import PippinLib
import XCTest

final class ToolRegistryTests: XCTestCase {
    func testRegistryHasExpectedTools() {
        // Should cover the morning-briefing consumer tools plus write-path tools.
        let names = Set(MCPToolRegistry.tools.map { $0.name })
        XCTAssertTrue(names.contains("mail_list"))
        XCTAssertTrue(names.contains("mail_accounts"))
        XCTAssertTrue(names.contains("mail_attachments"))
        XCTAssertTrue(names.contains("calendar_today"))
        XCTAssertTrue(names.contains("calendar_upcoming"))
        XCTAssertTrue(names.contains("reminders_list"))
        XCTAssertTrue(names.contains("reminders_create"))
        XCTAssertTrue(names.contains("status"))
        XCTAssertTrue(names.contains("doctor"))
    }

    func testToolNamesAreUniqueAndSnakeCase() {
        let names = MCPToolRegistry.tools.map { $0.name }
        XCTAssertEqual(names.count, Set(names).count, "Duplicate tool names in registry")

        let snakeCase = /^[a-z][a-z0-9_]*$/
        for name in names {
            XCTAssertNotNil(try? snakeCase.wholeMatch(in: name), "Tool name '\(name)' is not snake_case")
        }
    }

    func testInputSchemasAreEncodableJSONSchemaObjects() throws {
        let encoder = JSONEncoder()
        for tool in MCPToolRegistry.tools {
            let data = try encoder.encode(tool.inputSchema)
            let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertNotNil(decoded, "Schema for \(tool.name) does not encode to object")
            XCTAssertEqual(decoded?["type"] as? String, "object", "Schema for \(tool.name) missing type=object")
            XCTAssertNotNil(decoded?["properties"], "Schema for \(tool.name) missing properties")
        }
    }

    func testBuildArgsForMailListMapsAllFields() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_list"))
        let args: JSONValue = .object([
            "account": .string("iCloud"),
            "mailbox": .string("Work"),
            "unread": .bool(true),
            "limit": .int(5),
            "page": .int(2),
        ])
        let argv = try tool.buildArgs(args)
        XCTAssertEqual(argv.first, "mail")
        XCTAssertEqual(argv[1], "list")
        XCTAssertTrue(argv.contains("--format"))
        XCTAssertTrue(argv.contains("agent"))
        XCTAssertTrue(argv.contains("--account=iCloud"))
        XCTAssertTrue(argv.contains("--mailbox=Work"))
        XCTAssertTrue(argv.contains("--unread"))
        XCTAssertTrue(argv.contains("--limit=5"))
        XCTAssertTrue(argv.contains("--page=2"))
    }

    func testBuildArgsForMailListOmitsAbsentFields() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_list"))
        let argv = try tool.buildArgs(.object([:]))
        XCTAssertFalse(argv.contains("--account"))
        XCTAssertFalse(argv.contains("--mailbox"))
        XCTAssertFalse(argv.contains("--unread"))
        XCTAssertFalse(argv.contains("--limit"))
    }

    func testBuildArgsForMailSearchRequiresQuery() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_search"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:]))) { error in
            guard case MCPToolArgError.missingRequired("query") = error else {
                return XCTFail("Expected missingRequired(\"query\"), got \(error)")
            }
        }
    }

    func testBuildArgsForMailShowAcceptsEitherIdOrSubject() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_show"))
        let argvWithId = try tool.buildArgs(.object(["messageId": .string("acct||INBOX||42")]))
        XCTAssertTrue(argvWithId.contains("acct||INBOX||42"))

        let argvWithSubject = try tool.buildArgs(.object(["subject": .string("Hello")]))
        XCTAssertTrue(argvWithSubject.contains("--subject=Hello"))

        XCTAssertThrowsError(try tool.buildArgs(.object([:])))
    }

    func testBuildArgsForMailShowAcceptsMessageIdsArray() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_show"))
        let argv = try tool.buildArgs(.object([
            "messageIds": .array([.string("a||INBOX||1"), .string("a||INBOX||2")]),
        ]))
        XCTAssertTrue(argv.contains("a||INBOX||1"))
        XCTAssertTrue(argv.contains("a||INBOX||2"))
        // Array wins over a stray single messageId.
        let both = try tool.buildArgs(.object([
            "messageIds": .array([.string("a||INBOX||1"), .string("a||INBOX||2")]),
            "messageId": .string("a||INBOX||9"),
        ]))
        XCTAssertFalse(both.contains("a||INBOX||9"))
    }

    func testBuildArgsForMailShowEmptyMessageIdsFallsThrough() throws {
        // An empty array is treated as absent, not as "show nothing".
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_show"))
        let argv = try tool.buildArgs(.object([
            "messageIds": .array([]),
            "messageId": .string("a||INBOX||7"),
        ]))
        XCTAssertTrue(argv.contains("a||INBOX||7"))
    }

    func testBuildArgsForMailSearchPassesPreview() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_search"))
        let argv = try tool.buildArgs(.object([
            "query": .string("invoice"),
            "preview": .int(150),
        ]))
        XCTAssertTrue(argv.contains("--preview=150"))
    }

    func testMailSearchSchemaAndArgsRetainAllSupportedFilters() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_search"))
        guard case let .object(schema) = tool.inputSchema,
              case let .object(properties)? = schema["properties"] else {
            return XCTFail("mail_search schema must expose object properties")
        }
        let expected = Set(["query", "account", "mailbox", "body", "preview", "after", "before", "to", "from", "limit", "semantic", "fields", "cursor", "pageSize", "page"])
        XCTAssertEqual(Set(properties.keys), expected)

        let argv = try tool.buildArgs(.object([
            "query": .string("needle"),
            "account": .string("account"),
            "mailbox": .string("INBOX"),
            "body": .bool(true),
            "preview": .int(120),
            "after": .string("2026-01-01"),
            "before": .string("2026-01-31"),
            "to": .string("recipient@example.com"),
            "from": .string("sender@example.com"),
            "limit": .int(25),
            "semantic": .bool(true),
            "fields": .string("id,subject"),
        ]))
        for flag in ["--account=account", "--mailbox=INBOX", "--body", "--preview=120", "--after=2026-01-01", "--before=2026-01-31", "--to=recipient@example.com", "--from=sender@example.com", "--limit=25", "--semantic", "--fields=id,subject"] {
            XCTAssertTrue(argv.contains(flag), "Missing \(flag) in \(argv)")
        }
    }

    func testBuildArgsForMailActivityDefaultsPreviewZero() throws {
        // The CLI default is 200 (human use); the MCP surface must inject
        // --preview 0 when the arg is omitted so agent calls are metadata-only
        // (sub-second) unless snippets are explicitly requested.
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_activity"))
        let argv = try tool.buildArgs(.object([:]))
        XCTAssertTrue(argv.contains("--preview=0"), "\(argv)")
        let explicit = try tool.buildArgs(.object(["preview": .int(200)]))
        XCTAssertTrue(explicit.contains("--preview=200"), "\(explicit)")
        XCTAssertFalse(explicit.contains("--preview=0"))
    }

    func testBuildArgsForMailAttachmentsRequiresMessageId() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_attachments"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:]))) { error in
            guard case MCPToolArgError.missingRequired("messageId") = error else {
                return XCTFail("Expected missingRequired(\"messageId\"), got \(error)")
            }
        }
    }

    func testBuildArgsForMailAttachmentsDefaultsToSaveToCache() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_attachments"))
        let argv = try tool.buildArgs(.object(["messageId": .string("acct||INBOX||42")]))
        XCTAssertEqual(argv[0], "mail")
        XCTAssertEqual(argv[1], "attachments")
        XCTAssertTrue(argv.contains("acct||INBOX||42"))
        XCTAssertTrue(argv.contains("--save-to-cache"))
        XCTAssertFalse(argv.contains("--save-dir"))
    }

    func testBuildArgsForMailAttachmentsHonorsSaveDir() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_attachments"))
        let argv = try tool.buildArgs(.object([
            "messageId": .string("acct||INBOX||42"),
            "saveDir": .string("/tmp/out"),
        ]))
        XCTAssertTrue(argv.contains("--save-dir=/tmp/out"))
        XCTAssertFalse(argv.contains("--save-to-cache"))
    }

    func testBuildArgsForRemindersCreate() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "reminders_create"))
        let argv = try tool.buildArgs(.object([
            "title": .string("Buy milk"),
            "due": .string("2026-04-15"),
            "priority": .string("high"),
        ]))
        XCTAssertEqual(argv[0], "reminders")
        XCTAssertEqual(argv[1], "create")
        XCTAssertTrue(argv.contains("Buy milk"))
        XCTAssertTrue(argv.contains("--due=2026-04-15"))
        XCTAssertTrue(argv.contains("--priority=high"))
    }

    func testEmptySchemaToolsProduceSimpleArgv() throws {
        let status = try XCTUnwrap(MCPToolRegistry.tool(named: "status"))
        XCTAssertEqual(try status.buildArgs(nil), ["status", "--format", "agent"])

        let doctor = try XCTUnwrap(MCPToolRegistry.tool(named: "doctor"))
        XCTAssertEqual(try doctor.buildArgs(nil), ["doctor", "--format", "agent"])
    }

    func testAllArgvEndWithFormatAgent() {
        // Every tool must pass --format agent so stdout is compact JSON.
        for tool in MCPToolRegistry.tools {
            // Build with a permissive arg set so required-field tools don't throw.
            let args = sampleArgs(for: tool.name)
            guard let argv = try? tool.buildArgs(args) else {
                XCTFail("Could not build argv for \(tool.name)")
                continue
            }
            XCTAssertTrue(
                argv.contains("--format"),
                "\(tool.name) argv missing --format"
            )
            XCTAssertTrue(
                argv.contains("agent"),
                "\(tool.name) argv missing 'agent'"
            )
        }
    }

    /// Every tool's argv must actually parse as the CLI command it claims to be.
    /// Without this a typo'd subcommand name, a renamed flag, or a `validate()`
    /// precondition the tool fails to satisfy sails through the whole suite and
    /// only surfaces at runtime in an agent's face.
    ///
    /// The root `Pippin` command lives in the executable target and can't be
    /// imported here, so each argv is parsed against its command *group* — which
    /// is what actually owns the subcommand tree and every flag definition.
    func testAllArgvParseAsRealCLICommands() throws {
        let groups: [String: ParsableCommand.Type] = [
            "mail": MailCommand.self,
            "calendar": CalendarCommand.self,
            "reminders": RemindersCommand.self,
            "notes": NotesCommand.self,
            "contacts": ContactsCommand.self,
            "messages": MessagesCommand.self,
            "memos": MemosCommand.self,
            "actions": ActionsCommand.self,
            "job": JobCommand.self,
            "batch": BatchCommand.self,
            "digest": DigestCommand.self,
            "status": StatusCommand.self,
            "doctor": DoctorCommand.self,
            "setup": SetupCommand.self,
            "approvals": ApprovalsCommand.self,
            "policy": PolicyCommand.self,
            "log": LogCommand.self,
            "undo": UndoCommand.self,
        ]

        for tool in MCPToolRegistry.tools {
            let argv = try tool.buildArgs(sampleArgs(for: tool.name))
            guard let root = argv.first, let group = groups[root] else {
                XCTFail("\(tool.name) targets unknown top-level command '\(argv.first ?? "")' — add it to `groups`")
                continue
            }
            XCTAssertNoThrow(
                try group.parseAsRoot(Array(argv.dropFirst())),
                "\(tool.name) argv is not a valid pippin command: \(argv)"
            )
        }
    }

    /// `batch` and `job_run` resolve raw argv to a tool by this path (RC-03), so
    /// it has to be what the tool really runs.
    func testCommandPathIsThePrefixOfEveryToolsArgv() throws {
        for tool in MCPToolRegistry.tools {
            let argv = try tool.buildArgs(sampleArgs(for: tool.name))
            let path = MCPCommandPolicy.commandPath(for: tool.name)
            XCTAssertTrue(argv.starts(with: path), "\(tool.name): \(path) is not a prefix of \(argv)")
        }
    }

    /// RT-19: `notes_show {id: "--version"}` returned the version text as a
    /// success. Whatever a client sends as a value, no tool may hand the child
    /// a bare flag: it must be bound (`--flag=value`), sit behind `--`, or be refused.
    func testNoStringArgumentCanBecomeABareFlag() {
        func hostile(_ value: JSONValue, _ flag: String) -> JSONValue {
            switch value {
            case .string: return .string(flag)
            case let .array(items) where !items.contains(where: { $0.stringValue == nil }): return .array(items.map { _ in .string(flag) })
            case let .object(dict): return .object(dict.mapValues { hostile($0, flag) })
            default: return value
            }
        }
        for flag in ["--version", "--help", "-h"] {
            var reached = 0
            for tool in MCPToolRegistry.tools {
                guard let argv = try? tool.buildArgs(hostile(sampleArgs(for: tool.name), flag)) else { continue }
                reached += 1
                let beforeTerminator = argv.prefix { $0 != "--" }
                XCTAssertFalse(beforeTerminator.contains(flag), "\(tool.name) passes \(flag) as a flag: \(argv)")
            }
            XCTAssertGreaterThan(reached, 20, "the check must cover tools that still build")
        }
    }

    func testFlagLikeIdIsRefusedWithATypedError() throws {
        for (name, args) in [
            ("notes_show", JSONValue.object(["id": .string("--version")])),
            ("mail_show", .object(["messageIds": .array([.string("a||b||1"), .string("--help")])])),
            ("memos_transcribe", .object(["id": .string("-h")])),
        ] {
            let tool = try XCTUnwrap(MCPToolRegistry.tool(named: name))
            XCTAssertThrowsError(try tool.buildArgs(args), name) { error in
                XCTAssertEqual(agentErrorCode(for: error), "invalid_argument")
            }
        }
        // An ordinary id is untouched.
        let show = try XCTUnwrap(MCPToolRegistry.tool(named: "notes_show"))
        XCTAssertTrue(try show.buildArgs(.object(["id": .string("x-coredata://1/ICNote/p2")])).contains("x-coredata://1/ICNote/p2"))
    }

    /// One permissive superset of every required field any tool declares. `buildArgs`
    /// only reads the keys it cares about, so a single object satisfies the whole
    /// registry — no per-tool case to forget when a tool is added. Only genuinely
    /// conflicting shapes (the same key needing a different type in two tools) get
    /// their own case below.
    private func sampleArgs(for name: String) -> JSONValue {
        switch name {
        // `to` means three different things across the registry: a recipient
        // *array* for mail_send/reply/forward (the default below), a single
        // handle here, and a destination mailbox name for mail_move.
        case "messages_send":
            return .object(["to": .string("+15551234567"), "body": .string("hi")])
        case "mail_move":
            return .object(["messageId": .string("a||b||1"), "to": .string("Archive")])
        default:
            return .object([
                "query": .string("x"),
                "id": .string("abc-123"),
                "messageId": .string("a||b||1"),
                "conversationId": .string("iMessage;-;+15551234567"),
                "identifier": .string("123"),
                "thread": .string("iMessage;-;+15551234567"),
                "title": .string("X"),
                "name": .string("X"),
                "start": .string("2026-04-15"),
                "description": .string("lunch tomorrow at noon"),
                "subject": .string("Subject"),
                "body": .string("hi"),
                "to": .array([.string("someone@example.com")]),
                "read": .bool(true),
                "confirm": .bool(true),
                "output": .string("/tmp/out"),
                "argv": .array([.string("doctor")]),
                "entries": .array([.object(["cmd": .string("doctor")])]),
            ])
        }
    }

    // MARK: - Memos tools

    func testMemosToolsRegistered() {
        let names = Set(MCPToolRegistry.tools.map { $0.name })
        XCTAssertTrue(names.contains("memos_list"))
        XCTAssertTrue(names.contains("memos_info"))
        XCTAssertTrue(names.contains("memos_export"))
        XCTAssertTrue(names.contains("memos_transcribe"))
        XCTAssertTrue(names.contains("memos_summarize"))
        XCTAssertTrue(names.contains("memos_capture_to_reminders"))
    }

    func testMemosCaptureArgvShape() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "memos_capture_to_reminders"))
        let argv = try tool.buildArgs(.object([
            "memo": .string("abc123"),
            "list": .string("Work"),
            "dryRun": .bool(true),
        ]))
        XCTAssertEqual(Array(argv.prefix(3)), ["memos", "capture", "--to-reminders"])
        XCTAssertTrue(argv.contains("--memo=abc123"))
        XCTAssertTrue(argv.contains("--list=Work"))
        XCTAssertTrue(argv.contains("--dry-run"))
        XCTAssertTrue(argv.contains("--format"))
        XCTAssertTrue(argv.contains("agent"))
    }

    func testMemosCaptureDefaultsCommit() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "memos_capture_to_reminders"))
        let argv = try tool.buildArgs(nil)
        XCTAssertFalse(argv.contains("--dry-run"), "agent default should commit, not dry-run")
        XCTAssertEqual(Array(argv.prefix(3)), ["memos", "capture", "--to-reminders"])
    }

    func testMemosExportRequiresOutput() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "memos_export"))
        XCTAssertThrowsError(try tool.buildArgs(.object(["id": .string("x")]))) { error in
            guard case MCPToolArgError.missingRequired("output") = error else {
                return XCTFail("Expected missingRequired(\"output\"), got \(error)")
            }
        }
    }

    func testMemosTranscribeAcceptsEitherIdOrAll() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "memos_transcribe"))
        let withID = try tool.buildArgs(.object(["id": .string("abc-123")]))
        XCTAssertTrue(withID.contains("abc-123"))
        XCTAssertFalse(withID.contains("--all"))

        let withAll = try tool.buildArgs(.object(["all": .bool(true)]))
        XCTAssertTrue(withAll.contains("--all"))

        XCTAssertThrowsError(try tool.buildArgs(.object([:])))
    }

    // MARK: - Messages tools

    func testMessagesToolsRegistered() {
        let names = Set(MCPToolRegistry.tools.map { $0.name })
        XCTAssertTrue(names.contains("messages_list"))
        XCTAssertTrue(names.contains("messages_search"))
        XCTAssertTrue(names.contains("messages_show"))
        XCTAssertTrue(names.contains("messages_send"))
    }

    func testMessagesListArgvShape() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "messages_list"))
        let argv = try tool.buildArgs(.object([
            "sinceHours": .int(24),
            "limit": .int(10),
        ]))
        XCTAssertEqual(argv[0], "messages")
        XCTAssertEqual(argv[1], "list")
        XCTAssertTrue(argv.contains("--since-hours=24"))
        XCTAssertTrue(argv.contains("--limit=10"))
        XCTAssertTrue(argv.contains("--format"))
        XCTAssertTrue(argv.contains("agent"))
    }

    func testMessagesSearchRequiresQuery() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "messages_search"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:]))) { error in
            guard case MCPToolArgError.missingRequired("query") = error else {
                return XCTFail("Expected missingRequired(\"query\"), got \(error)")
            }
        }
    }

    func testMessagesShowRequiresConversationId() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "messages_show"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:]))) { error in
            guard case MCPToolArgError.missingRequired("conversationId") = error else {
                return XCTFail("Expected missingRequired(conversationId), got \(error)")
            }
        }
    }

    func testMessagesSendPreviewsUnlessConfirmed() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "messages_send"))
        let argv = try tool.buildArgs(.object([
            "to": .string("+15551234567"),
            "body": .string("hi there"),
        ]))
        XCTAssertEqual(argv[0], "messages")
        XCTAssertEqual(argv[1], "send")
        XCTAssertTrue(argv.contains("--dry-run") && !argv.contains("--confirm"), "without confirm it only previews")
        let sending = try tool.buildArgs(.object(["to": .string("+15551234567"), "body": .string("hi there"), "confirm": .bool(true)]))
        XCTAssertTrue(sending.contains("--confirm") && !sending.contains("--dry-run"))
        XCTAssertFalse(argv.contains("--autonomous"), "MCP tool must never pass --autonomous")
        XCTAssertTrue(argv.contains("--to=+15551234567"))
        XCTAssertTrue(argv.contains("--body=hi there"))

        XCTAssertThrowsError(try tool.buildArgs(.object(["to": .string("+1555")]))) { error in
            guard case MCPToolArgError.missingRequired("body") = error else {
                return XCTFail("Expected missingRequired(body), got \(error)")
            }
        }
        XCTAssertThrowsError(try tool.buildArgs(.object(["body": .string("hi")]))) { error in
            guard case MCPToolArgError.missingRequired("to") = error else {
                return XCTFail("Expected missingRequired(to), got \(error)")
            }
        }
    }

    // MARK: - Jobs tools

    func testJobToolsRegistered() {
        let names = Set(MCPToolRegistry.tools.map { $0.name })
        XCTAssertTrue(names.contains("job_run"))
        XCTAssertTrue(names.contains("job_show"))
        XCTAssertTrue(names.contains("job_list"))
        XCTAssertTrue(names.contains("job_wait"))
    }

    func testJobRunBuildsArgvWithTerminator() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "job_run"))
        let argv = try tool.buildArgs(.object(["argv": .array([
            .string("mail"), .string("list"),
        ])]))
        XCTAssertEqual(argv[0], "job")
        XCTAssertEqual(argv[1], "run")
        XCTAssertTrue(argv.contains("--"))
        XCTAssertTrue(argv.contains("mail"))
        XCTAssertTrue(argv.contains("list"))
        XCTAssertTrue(argv.contains("--format"))
        XCTAssertTrue(argv.contains("agent"))
    }

    func testJobRunRequiresArgv() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "job_run"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:]))) { error in
            guard case MCPToolArgError.missingRequired("argv") = error else {
                return XCTFail("Expected missingRequired(argv), got \(error)")
            }
        }
    }

    func testJobShowRequiresId() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "job_show"))
        XCTAssertThrowsError(try tool.buildArgs(.object([:])))
    }

    func testJobWaitPassesTimeout() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "job_wait"))
        let argv = try tool.buildArgs(.object([
            "id": .string("abc"),
            "timeout": .int(60),
        ]))
        XCTAssertTrue(argv.contains("abc"))
        XCTAssertTrue(argv.contains("--timeout=50")) // clamped under the 60s tool-call cap
    }

    // MARK: - Option values are bound with `=` (flag-confusion guard)

    //
    // Regression: option values were emitted as two argv tokens ["--flag",
    // value]. A value starting with "-" (an MCP client searching for "-19%", or
    // a note/reminder title that's a markdown bullet "- item") was then misparsed
    // by ArgumentParser as a stray flag, failing the whole tool call.

    func testArgHelpersOptionBindsValueWithEquals() {
        XCTAssertEqual(ArgHelpers.option("--body", "-x"), "--body=-x")
        XCTAssertEqual(ArgHelpers.option("--title", "- bullet item"), "--title=- bullet item")
    }

    func testDashPrefixedOptionValueIsSingleEqualsToken() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "mail_list"))
        let argv = try tool.buildArgs(.object(["account": .string("-weird")]))
        XCTAssertTrue(argv.contains("--account=-weird"),
                      "dash-prefixed value must bind with = so ArgumentParser can't read it as a flag")
        XCTAssertFalse(argv.contains("-weird"), "value must not appear as a bare argv token")
        XCTAssertFalse(argv.contains("--account"), "flag must not appear as a separate token")
    }

    func testRequiredDashPrefixedOptionValueIsBound() throws {
        // calendar_search --query is a required option; a "-"-leading query must bind.
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "calendar_search"))
        let argv = try tool.buildArgs(.object(["query": .string("-quarterly review")]))
        XCTAssertTrue(argv.contains("--query=-quarterly review"))
    }

    // MARK: - Positional values are terminated with `--` (pippin-bhn)

    //
    // Search queries and reminder titles are passed as POSITIONALS. A value
    // starting with "-" must sit LAST, right after a "--" separator (with every
    // option/flag and --format agent before it), or ArgumentParser reads it as a
    // flag and fails the whole tool call.

    func testPositionalSearchQueryIsTerminatedWithDashDash() throws {
        for toolName in ["notes_search", "reminders_search", "contacts_search", "messages_search"] {
            let tool = try XCTUnwrap(MCPToolRegistry.tool(named: toolName))
            let argv = try tool.buildArgs(.object(["query": .string("-foo")]))
            XCTAssertEqual(argv.last, "-foo", "\(toolName): query must be the last token")
            XCTAssertEqual(argv[argv.count - 2], "--", "\(toolName): query must follow a -- separator")
            let sep = try XCTUnwrap(argv.firstIndex(of: "--"))
            XCTAssertTrue(argv[..<sep].contains("--format"), "\(toolName): --format must precede --")
            XCTAssertTrue(argv[..<sep].contains("agent"), "\(toolName): agent must precede --")
        }
    }

    func testPositionalReminderTitleIsTerminatedWithDashDash() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "reminders_create"))
        let argv = try tool.buildArgs(.object([
            "title": .string("- buy milk"),
            "due": .string("2026-04-15"),
        ]))
        XCTAssertEqual(argv.last, "- buy milk", "title (a markdown bullet) must be the last token")
        XCTAssertEqual(argv[argv.count - 2], "--")
        XCTAssertTrue(argv.contains("--due=2026-04-15"), "options still bind before the separator")
    }
}
