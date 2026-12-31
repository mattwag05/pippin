import ArgumentParser
import Foundation

public struct ApprovalsCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "approvals", abstract: "See and change what agents may do without asking you.", subcommands: [Show.self, Change.self, Always.self, Allow.self, List.self, Revoke.self])
    public init() {}

    static func store() throws -> StandingApprovals {
        guard CallerIdentity.currentId() == nil else { throw ValidationError("Manage approvals in Terminal only.") }
        return StandingApprovals()
    }

    /// An agent sees its own switches; the owner in Terminal sees everyone's.
    struct Show: AgentCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Show what Pippin does without asking you.")
        @OptionGroup var output: OutputOptions

        mutating func execute() async throws -> AgentResult {
            let rows = try AlwaysAllow().rows()
            guard let who = CallerIdentity.current() else {
                return AgentResult(rows.map { SwitchState(action: $0.action, on: true, agent: $0.name, since: $0.createdAt) })
            }
            return AgentResult(AlwaysAllow.Action.allCases.map { action in
                let row = rows.first { $0.action == action && $0.belongs(to: who) }
                return SwitchState(action: action, on: row != nil, agent: ApprovalCard.oneLine(who.shortName, limit: 60), since: row?.createdAt)
            })
        }
    }

    /// Only the person at the Mac turns a switch on, in the window this opens for
    /// an agent. Opened from Terminal it shows what is on, to turn off. An agent
    /// may turn off its own.
    struct Change: AgentCommand {
        static let configuration = CommandConfiguration(commandName: "change", abstract: "Open a window on this Mac with what Pippin does without asking. From Terminal, it turns switches off.")
        @Option(help: "Turn this one off for whoever asks, with no window. Pippin asks about it again.") var turnOff: AlwaysAllow.Action?
        @OptionGroup var output: OutputOptions

        mutating func execute() async throws -> AgentResult {
            let store = AlwaysAllow()
            let who = CallerIdentity.current()
            if let turnOff {
                guard let who else { throw ValidationError("In Terminal, clear its tick in the window `pippin approvals change` opens, or turn everything off with `pippin approvals revoke --all`.") }
                try store.set(turnOff, on: false, for: who)
                return AgentResult(SwitchChange(turnedOff: turnOff, opened: false, tellUser: "Pippin asks again before it lets \(ApprovalCard.oneLine(who.shortName, limit: 60)) \(turnOff.phrase)."))
            }
            if let reason = try SwitchWindow.open(SwitchSheet(path: store.path, rows: store.rows(), who: who), forAgent: who != nil) {
                throw SafetyError.approvalUnavailable(tool: "approvals_change", reason: "Pippin could not open a window: \(reason)")
            }
            return AgentResult(SwitchChange(turnedOff: nil, opened: true, tellUser: "A Pippin window is open on this Mac's screen. " + (who == nil ? "Clear a tick to have Pippin ask again" : "Tick what Pippin may do without asking, or clear a tick") + ", then press Save."))
        }
    }

    /// For an agent on another computer, when nobody is at the Mac's screen.
    struct Always: AgentCommand {
        static let configuration = CommandConfiguration(commandName: "always", abstract: "Always allow one agent on another computer an action, from Terminal.")
        @Argument var action: AlwaysAllow.Action
        @Option(name: .customLong("for"), help: "The agent's name in `pippin remote agent list`.") var name: String
        @OptionGroup var output: OutputOptions

        mutating func execute() async throws -> AgentResult {
            _ = try ApprovalsCommand.store()
            var who = CallerIdentity.agent(name)
            who.generation = try AgentTokenStore().generation(name)
            try AlwaysAllow().set(action, on: true, for: who)
            return AgentResult(SwitchState(action: action, on: true, agent: name, since: Date()))
        }
    }

    struct Allow: AgentCommand {
        static let configuration = CommandConfiguration(abstract: "Allow an exact action from Terminal.")
        @OptionGroup var output: OutputOptions
        @Argument var tools: [String]
        @Option(name: .customLong("for")) var name: String
        @Option(help: "Exact MCP arguments as a JSON object.") var arguments: String
        @Option var to: [String] = []
        @Option var days: Int?

        mutating func execute() async throws -> AgentResult {
            let store = try ApprovalsCommand.store()
            guard name == "local" || AgentTokenStore().summaries().contains(where: { $0.name == name && $0.expiresAt > Date() }),
                  days.map({ (1 ... 36500).contains($0) }) ?? true else { throw ValidationError("Check the agent and duration.") }
            let raw = try JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8))
            guard case var .object(fields) = raw else { throw ValidationError("Supply an arguments object.") }
            fields.removeValue(forKey: "idempotencyKey")
            guard fields["dryRun"]?.boolValue != true, fields["confirm"]?.boolValue != false else { throw ValidationError("Supply the acting arguments, not a preview.") }
            let args = JSONValue.object(fields)
            let generation = name == "local" ? nil : try AgentTokenStore().generation(name)
            let hashes = ProtectedAction.fileHashes(ProtectedAction.attached(args))
            guard !hashes.contains("unreadable") else { throw ValidationError("Attachment unavailable.") }
            let rows = try tools.map { nameOfTool -> StandingApprovals.Rule in
                guard let tool = MCPToolRegistry.tool(named: nameOfTool), tool.effect != .readOnly,
                      !["batch", "undo", "job_run"].contains(nameOfTool) else { throw ValidationError("Expected an exact protected tool name.") }
                try SchemaValidator.validate(args: args, against: tool.inputSchema)
                let argv = try tool.buildArgs(args)
                guard try ProtectedAction.action(tool: nameOfTool, argv: argv) != nil || nameOfTool == "calendar_edit" || SafetyPolicy.load().rule(for: tool).rule == .approve else { throw ValidationError("This action is not protected.") }
                if StandingApprovals.mail.contains(nameOfTool) {
                    guard !to.isEmpty, to.allSatisfy({ value in
                        value == "any" || (value.hasPrefix("@") && StandingApprovals.address("x" + value) != nil) ||
                            StandingApprovals.address(value) == value.lowercased()
                    }) else { throw ValidationError("Name each permitted address or @domain with --to, or use --to any.") }
                } else if !to.isEmpty { throw ValidationError("--to applies to mail only.") }
                return StandingApprovals.Rule(caller: name == "local" ? name : "agent:" + name, tool: nameOfTool,
                                              to: to.isEmpty ? nil : to, source: "terminal", createdAt: Date(), expiresAt: Date() + Double(days ?? 1) * 86400,
                                              argumentsHash: StandingApprovals.permission(nameOfTool, args: args, hashes: hashes), generation: generation,
                                              summary: fields.keys.sorted().map { key in
                                                  let value = fields[key]!
                                                  if ["body", "subject", "notes", "text"].contains(key) { return "\(key) (\(value.stringValue?.count ?? 0) characters)" }
                                                  return ApprovalCard.oneLine(key + ": " + ArgRedactor.canonicalJSON(value), limit: 120)
                                              }.joined(separator: ", "))
            }
            try store.update { $0 += rows }
            return AgentResult(rows)
        }
    }

    struct List: AgentCommand {
        static let configuration = CommandConfiguration(abstract: "List saved approvals.")
        @OptionGroup var output: OutputOptions
        mutating func execute() async throws -> AgentResult { try AgentResult(ApprovalsCommand.store().list()) }
    }

    struct Revoke: AgentCommand {
        static let configuration = CommandConfiguration(abstract: "Revoke one saved approval, or with --all every approval and switch.")
        @OptionGroup var output: OutputOptions
        @Argument var id: String?
        @Flag var all = false
        mutating func execute() async throws -> AgentResult {
            let store = try ApprovalsCommand.store()
            guard all != (id != nil) else { throw ValidationError("Supply an id or --all.") }
            if all {
                try store.clear()
                try AlwaysAllow(beside: store.path).clear()
            } else { try store.update { rows in rows.removeAll { $0.id == id } } }
            return try AgentResult(store.list())
        }
    }
}

extension AlwaysAllow.Action: ExpressibleByArgument {}

struct SwitchState: Codable, Sendable {
    let action: AlwaysAllow.Action
    let what: String
    let on: Bool
    let agent: String
    let since: String?

    init(action: AlwaysAllow.Action, on: Bool, agent: String, since: Date?) {
        self.action = action
        what = action.phrase
        self.on = on
        self.agent = agent
        self.since = since.map { ISO8601DateFormatter().string(from: $0) }
    }
}

struct SwitchChange: Codable, Sendable {
    let turnedOff: AlwaysAllow.Action?
    let opened: Bool
    let tellUser: String

    enum CodingKeys: String, CodingKey {
        case turnedOff = "turned_off"
        case opened
        case tellUser = "tell_user"
    }
}
