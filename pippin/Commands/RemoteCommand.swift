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
        publishes it with Tailscale Funnel. Paste the printed URL into Claude as a
        custom connector; each sign-in needs Allow in a dialog on this Mac.
        Remote clients get read-only tools unless you pass --allow-writes.
        """,
        subcommands: [Setup.self, Status.self, List.self, Revoke.self, Disable.self]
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

        @OptionGroup public var output: OutputOptions

        public init() {}

        public func validate() throws {
            guard (1024 ... 65535).contains(port) else { throw ValidationError("--port must be 1024-65535.") }
            if let publicUrl {
                guard let url = URLComponents(string: publicUrl), url.scheme == "https", url.host != nil, url.path.isEmpty || url.path == "/" else {
                    throw ValidationError("--public-url must be an https:// origin with no path.")
                }
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let (port, publicUrl, allowWrites, apps, clientHosts) = (port, publicUrl, allowWrites, apps, clientHosts)
            let status = try await detachBlocking {
                try RemoteSetup().setup(
                    port: port, publicURL: publicUrl, writes: allowWrites, apps: apps, clientHosts: clientHosts,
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
        public static let configuration = CommandConfiguration(abstract: "Stop the server, turn off Funnel if setup turned it on, and disconnect every client.")

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            try await detachBlocking { try RemoteSetup().disable() }
            let revoked = try RemoteGrantStore().revoke(id: nil)
            return AgentResult(["disabled": 1, "revoked": revoked])
        }
    }
}
