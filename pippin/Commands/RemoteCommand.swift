import ArgumentParser
import Foundation

/// `pippin remote`: let cloud Claude clients (custom connectors, Cowork, Duet)
/// reach this Mac's pippin over HTTPS, with OAuth sign-in approved on the Mac.
public struct RemoteCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "remote",
        abstract: "Let cloud Claude clients reach Pippin on this Mac over HTTPS.",
        discussion: """
        `pippin remote setup` runs `pippin mcp-server --http` as a LaunchAgent and
        publishes it with Tailscale Funnel, or with private Tailscale Serve when you
        pass --serve-port. Paste the printed URL into Claude as a custom connector;
        each sign-in needs Allow in a dialog on this Mac. Remote clients get
        read-only tools unless you pass --allow-writes. Agents on your own network
        can use tokens instead (`pippin remote agent`, setup --agent-tokens).
        """,
        subcommands: [Setup.self, Status.self, List.self, Revoke.self, Disable.self, Agent.self]
    )

    public init() {}

    public struct Setup: AgentCommand {
        public static let configuration = CommandConfiguration(
            abstract: "Start the HTTPS MCP server for cloud clients and print its URL."
        )

        @Option(name: .long, help: "Local port for the server (127.0.0.1 only).")
        public var port: Int = RemoteSetup.defaultPort

        @Option(name: .long, help: "Use your own HTTPS tunnel (for example Cloudflare Tunnel) at this URL instead of Tailscale Funnel.")
        public var publicUrl: String?

        @Flag(name: .long, help: "Also expose tools that change data. Writes still pass the safety gate.")
        public var allowWrites: Bool = false

        @Option(name: .long, help: "Expose only these tool groups, comma-separated (see `mcp-server --apps`).")
        public var apps: String?

        @Option(name: .long, help: "Hosts whose client metadata documents may sign in, comma-separated, or `*` for any (see `mcp-server --client-hosts`).")
        public var clientHosts: String?

        @Option(name: .long, help: "Publish with private Tailscale Serve on this HTTPS port (tailnet only) instead of Funnel. Setup refuses a port already in use.")
        public var servePort: Int?

        @Flag(name: .long, help: "Accept agent tokens from `pippin remote agent add` (see `mcp-server --agent-tokens`).")
        public var agentTokens: Bool = false

        @Flag(name: .long, help: "Agent tokens only: no OAuth sign-in, so no client can raise a sign-in dialog. Implies --agent-tokens.")
        public var agentsOnly: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public func validate() throws {
            guard (1024 ... 65535).contains(port) else { throw ValidationError("--port must be 1024-65535.") }
            if let servePort {
                guard (1 ... 65535).contains(servePort) else { throw ValidationError("--serve-port must be 1-65535.") }
                guard publicUrl == nil else { throw ValidationError("--serve-port and --public-url are two different tunnels; pass one.") }
            }
            // Agent tokens are for your own network: never put them behind Funnel.
            if agentTokens || agentsOnly, servePort == nil, publicUrl == nil {
                throw ValidationError("--agent-tokens and --agents-only need --serve-port (private Tailscale Serve) or your own --public-url; setup will not publish agent tokens with Funnel.")
            }
            if agentsOnly, allowWrites || clientHosts != nil {
                throw ValidationError("--allow-writes and --client-hosts apply to OAuth clients; with --agents-only, grant writes per agent with `pippin remote agent add --allow-write`.")
            }
            if let publicUrl {
                guard let url = URLComponents(string: publicUrl), url.scheme == "https", url.host != nil, url.path.isEmpty || url.path == "/" else {
                    throw ValidationError("--public-url must be an https:// origin with no path.")
                }
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let (port, publicUrl, allowWrites, apps, clientHosts) = (port, publicUrl, allowWrites, apps, clientHosts)
            let (servePort, agentTokens, agentsOnly) = (servePort, agentTokens || agentsOnly, agentsOnly)
            let status = try await detachBlocking {
                try RemoteSetup().setup(
                    port: port, publicURL: publicUrl, writes: allowWrites, apps: apps, clientHosts: clientHosts,
                    servePort: servePort, agentTokens: agentTokens, noOAuth: agentsOnly,
                    pippinPath: MCPServerRuntime.stablePippinPath()
                )
            }
            return AgentResult(status)
        }
    }

    public struct Status: AgentCommand {
        public static let configuration = CommandConfiguration(abstract: "Show the remote URL, whether the server runs, and how many clients are connected.")

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let status = try await detachBlocking {
                try RemoteSetup().status(clients: RemoteGrantStore().summaries().count)
            }
            return AgentResult(status)
        }
    }

    public struct List: AgentCommand {
        public static let configuration = CommandConfiguration(abstract: "List remote clients you approved.")

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            AgentResult(RemoteGrantStore().summaries())
        }
    }

    public struct Revoke: AgentCommand {
        public static let configuration = CommandConfiguration(abstract: "Disconnect a remote client; it must sign in and be approved again.")

        @Argument(help: "Client id from `pippin remote list`.")
        public var id: String?

        @Flag(name: .long, help: "Disconnect every remote client.")
        public var all: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public func validate() throws {
            guard (id == nil) != !all else { throw ValidationError("Pass a client id or --all.") }
        }

        public mutating func execute() async throws -> AgentResult {
            let removed = try RemoteGrantStore().revoke(id: all ? nil : id)
            guard removed > 0 || all else { throw ValidationError("No remote client '\(id ?? "")'. See `pippin remote list`.") }
            return AgentResult(["revoked": removed])
        }
    }

    public struct Disable: AgentCommand {
        public static let configuration = CommandConfiguration(abstract: "Stop the server, turn off Funnel or Serve if setup turned it on, and disconnect every client and agent.")

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            try await detachBlocking { try RemoteSetup().disable() }
            let revoked = try RemoteGrantStore().revoke(id: nil) + AgentTokenStore().revoke(name: nil)
            return AgentResult(["disabled": 1, "revoked": revoked])
        }
    }

    /// `pippin remote agent`: tokens for agents on your own network.
    public struct Agent: AsyncParsableCommand {
        public static let configuration = CommandConfiguration(
            abstract: "Give agents on your own network (for example Hermes on another machine) a token each.",
            discussion: """
            Each agent sends its token as `Authorization: Bearer <token>`. The server
            must run with --agent-tokens. An agent is read-only unless you name the
            write tools it may call, and writes still pass the safety gate.
            Tokens are shown once: send them to a file with --token-file, store them
            in your password manager, then delete the file. Only a hash is kept here.
            """,
            subcommands: [Add.self, List.self, Rotate.self, Revoke.self]
        )

        public init() {}

        struct Issued: Encodable {
            let name: String
            let expiresAt: Date
            let tokenFile: String?
            let token: String?

            enum CodingKeys: String, CodingKey {
                case name, token
                case expiresAt = "expires_at"
                case tokenFile = "token_file"
            }
        }

        /// Shared by add and rotate: where the new token goes.
        public struct TokenOutput: ParsableArguments {
            @Option(name: .long, help: "Write the token to this new file (mode 0600) instead of printing it. The file must not exist.")
            public var tokenFile: String?

            @Flag(name: .long, help: "Print the token in the output. It is shown only this once.")
            public var printToken: Bool = false

            public init() {}

            public func validate() throws {
                guard (tokenFile == nil) == printToken else {
                    throw ValidationError("Pass --token-file <path> or --print-token, so the token never lands somewhere by accident.")
                }
                if let tokenFile, FileManager.default.fileExists(atPath: tokenFile) {
                    throw ValidationError("\(tokenFile) already exists.")
                }
            }

            /// Creates the token file (0600, must not exist) before any token is
            /// issued, so a file that cannot be written never costs a working token.
            func reserve() throws -> FileHandle? {
                guard let tokenFile else { return nil }
                let fd = open(tokenFile, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: tokenFile]) }
                return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }

            /// Removes a reserved file when issuing failed.
            func abandon(_ handle: FileHandle?) {
                guard let handle, let tokenFile else { return }
                try? handle.close()
                unlink(tokenFile)
            }

            func deliver(_ handle: FileHandle?, name: String, token: String, expiresAt: Date) throws -> Issued {
                guard let handle else { return Issued(name: name, expiresAt: expiresAt, tokenFile: nil, token: token) }
                try handle.write(contentsOf: Data(token.utf8))
                try handle.close()
                return Issued(name: name, expiresAt: expiresAt, tokenFile: tokenFile, token: nil)
            }

            /// Reserve the file, issue the token, write it. If issuing fails the
            /// file goes; if writing fails the file goes and `undo` runs.
            func issue(name: String, store: AgentTokenStore, undo: () -> Void = {}, _ make: () throws -> String) throws -> Issued {
                let handle = try reserve()
                let token: String
                do { token = try make() } catch {
                    abandon(handle)
                    throw error
                }
                let expires = store.summaries().first { $0.name == name }?.expiresAt ?? Date()
                do {
                    return try deliver(handle, name: name, token: token, expiresAt: expires)
                } catch {
                    abandon(handle)
                    undo()
                    throw error
                }
            }
        }

        public struct Add: AgentCommand {
            public static let configuration = CommandConfiguration(abstract: "Issue a token for a new agent.")

            @Argument(help: "Agent name: lowercase letters, digits and dashes (for example `iris`).")
            public var name: String

            @Option(name: .long, help: "Tool groups this agent may see, comma-separated (for example `calendar,reminders`). Default: every group the server exposes.")
            public var apps: String?

            @Option(name: .long, help: "Write tools this agent may call, comma-separated, by exact name (for example `reminders_create`). Default: none, so read-only.")
            public var allowWrite: String?

            @Option(name: .long, help: "Days until the token expires.")
            public var days: Int = AgentTokenStore.defaultLifetimeDays

            @OptionGroup public var tokenOutput: TokenOutput
            @OptionGroup public var output: OutputOptions

            public init() {}

            static func list(_ value: String?) -> [String]? {
                value.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            }

            public func validate() throws {
                guard AgentTokenStore.validName(name) else { throw ValidationError(AgentTokenError.badName(name).localizedDescription) }
                guard (1 ... 365).contains(days) else { throw ValidationError("--days must be 1-365.") }
                do {
                    try AgentTokenStore.checkGrant(apps: Self.list(apps), writeTools: Self.list(allowWrite) ?? [])
                } catch {
                    throw ValidationError(error.localizedDescription)
                }
            }

            public mutating func execute() async throws -> AgentResult {
                let store = AgentTokenStore()
                let (name, apps, writes, days) = (name, Self.list(apps), Self.list(allowWrite) ?? [], days)
                // A token that was issued but could not be written is no use: take it back.
                return try AgentResult(tokenOutput.issue(name: name, store: store, undo: { try? store.revoke(name: name) }) {
                    try store.add(name: name, apps: apps, writeTools: writes, lifetimeDays: days)
                })
            }
        }

        public struct List: AgentCommand {
            public static let configuration = CommandConfiguration(abstract: "List agents with tokens, their grants and expiry dates.")

            @OptionGroup public var output: OutputOptions

            public init() {}

            public mutating func execute() async throws -> AgentResult {
                AgentResult(AgentTokenStore().summaries())
            }
        }

        public struct Rotate: AgentCommand {
            public static let configuration = CommandConfiguration(abstract: "Replace an agent's token. The old one stops working at once.")

            @Argument(help: "Agent name from `pippin remote agent list`.")
            public var name: String

            @Option(name: .long, help: "Days until the new token expires.")
            public var days: Int = AgentTokenStore.defaultLifetimeDays

            @OptionGroup public var tokenOutput: TokenOutput
            @OptionGroup public var output: OutputOptions

            public init() {}

            public func validate() throws {
                guard (1 ... 365).contains(days) else { throw ValidationError("--days must be 1-365.") }
            }

            public mutating func execute() async throws -> AgentResult {
                let store = AgentTokenStore()
                let (name, days) = (name, days)
                // The file is created first, so the old token keeps working if it cannot be.
                return try AgentResult(tokenOutput.issue(name: name, store: store) {
                    try store.rotate(name: name, lifetimeDays: days)
                })
            }
        }

        public struct Revoke: AgentCommand {
            public static let configuration = CommandConfiguration(abstract: "Remove an agent's token. Its next request is refused.")

            @Argument(help: "Agent name from `pippin remote agent list`.")
            public var name: String?

            @Flag(name: .long, help: "Remove every agent token.")
            public var all: Bool = false

            @OptionGroup public var output: OutputOptions

            public init() {}

            public func validate() throws {
                guard (name == nil) != !all else { throw ValidationError("Pass an agent name or --all.") }
            }

            public mutating func execute() async throws -> AgentResult {
                let removed = try AgentTokenStore().revoke(name: all ? nil : name)
                guard removed > 0 || all else { throw ValidationError(AgentTokenError.notFound(name ?? "").localizedDescription) }
                return AgentResult(["revoked": removed])
            }
        }
    }
}
