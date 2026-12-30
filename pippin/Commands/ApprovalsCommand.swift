import ArgumentParser
import Foundation

public struct ApprovalsCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "approvals", abstract: "Manage exact MCP approvals in Terminal.", subcommands: [Allow.self, List.self, Revoke.self])
    public init() {}

    static func store() throws -> StandingApprovals {
        guard CallerIdentity.currentId() == nil else { throw ValidationError("Manage approvals in Terminal only.") }
        return StandingApprovals()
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
                guard ProtectedAction.action(tool: nameOfTool, argv: argv) != nil || nameOfTool == "calendar_edit" else { throw ValidationError("This action is not protected.") }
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
        static let configuration = CommandConfiguration(abstract: "Revoke a saved approval or all approvals.")
        @OptionGroup var output: OutputOptions
        @Argument var id: String?
        @Flag var all = false
        mutating func execute() async throws -> AgentResult {
            let store = try ApprovalsCommand.store()
            guard all != (id != nil) else { throw ValidationError("Supply an id or --all.") }
            if all { try store.clear() } else { try store.update { rows in rows.removeAll { $0.id == id } } }
            return try AgentResult(store.list())
        }
    }
}
