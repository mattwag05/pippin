import ArgumentParser
import Foundation

/// `pippin mcp-server` — run pippin as an MCP (Model Context Protocol) server over stdio.
///
/// Reads newline-delimited JSON-RPC 2.0 messages from stdin and writes responses to stdout.
/// Safe read-only tools (EventKit/Contacts — see `MCPInProcessTools`) run in-process;
/// every other `tools/call` spawns `pippin <subcommand> --format agent` as a child process.
/// Both paths return the same agent envelope (see `AGENT_SCHEMA_VERSION`) to the client.
public struct McpServerCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "mcp-server",
        abstract: "Run Pippin as an MCP server over stdio.",
        discussion: """
        Starts a JSON-RPC loop on stdin/stdout implementing the Model Context Protocol.
        Attach from any MCP-compatible client (Claude Code, Claude Desktop, Cursor) with:

            {"mcpServers":{"pippin":{"type":"stdio","command":"pippin","args":["mcp-server"]}}}

        Do not use this command interactively — it expects newline-delimited JSON input.

        With --http, serves MCP over Streamable HTTP on 127.0.0.1 instead, for
        cloud clients (Claude connectors, Cowork, Duet) behind an HTTPS tunnel.
        Clients sign in with OAuth and every sign-in needs approval in a dialog
        on this Mac. `pippin remote setup` configures this for you.
        """
    )

    @Flag(name: .long, help: "Print the tool registry as JSON and exit. Useful for debugging.")
    public var listTools: Bool = false

    @Option(name: .long, help: "Expose only these tool groups, comma-separated (for example `calendar,reminders`). A group is a tool name up to its first underscore. Fewer tools means less context per agent turn. `batch` and `job` can run any command, so list them only if you want that.")
    public var apps: String?

    @Option(name: .long, help: "Serve MCP over HTTP on 127.0.0.1:<port> instead of stdio. Needs --public-url.")
    public var http: UInt16?

    @Option(name: .long, help: "The public HTTPS base URL a tunnel forwards to --http (for example `https://mac.example.ts.net`). Used as the OAuth issuer.")
    public var publicUrl: String?

    @Flag(name: .long, help: "With --http, also expose tools that change data. Writes still pass the safety gate.")
    public var allowWrites: Bool = false

    @Option(name: .long, help: "With --http, hosts whose OAuth client metadata documents may sign in, comma-separated, or `*` for any. Default: claude.ai,claude.com.")
    public var clientHosts: String?

    @Flag(name: .long, help: "With --http, also accept agent tokens from `pippin remote agent add`. Each agent gets only its own tool groups and named write tools.")
    public var agentTokens: Bool = false

    @Flag(name: .long, help: "With --http and --agent-tokens, serve no OAuth sign-in at all, so nobody can raise a sign-in dialog on this Mac.")
    public var noOauth: Bool = false

    public init() {}

    /// The groups named by `--apps`, or nil for every tool.
    func appFilter() throws -> Set<String>? {
        guard let apps else { return nil }
        let asked = Set(apps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let known = Set(MCPToolRegistry.tools.map(MCPDispatcher.app(of:)))
        let unknown = asked.subtracting(known).sorted()
        guard !asked.isEmpty, unknown.isEmpty else {
            throw ValidationError("--apps: unknown group \(unknown.joined(separator: ", ")). Known groups: \(known.sorted().joined(separator: ", ")).")
        }
        return asked
    }

    /// The switches a person sets in an agent app that installs Pippin with one
    /// click: `PIPPIN_USE_MAIL=false` turns Mail off. Nil when none is off.
    /// An app hands over what it has, so a switch it left out or did not fill in
    /// stays on, as it shows there, and any other value is off.
    static func chosenApps(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Set<String>? {
        let off = SetupApp.allCases.map(\.rawValue).filter { app in
            guard let value = environment["PIPPIN_USE_\(app.uppercased())"]?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
            return !["", "true", "1"].contains(value) && !value.hasPrefix("${")
        }
        return off.isEmpty ? nil : Set(MCPToolRegistry.tools.map(MCPDispatcher.app(of:))).subtracting(off)
    }

    public func validate() throws {
        _ = try appFilter()
        if http != nil {
            guard let publicUrl, let url = URLComponents(string: publicUrl), let host = url.host, url.path.isEmpty || url.path == "/",
                  url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host))
            else {
                throw ValidationError("--http needs --public-url: an https:// origin with no path (http://127.0.0.1 is accepted for local testing).")
            }
            if noOauth {
                guard agentTokens else { throw ValidationError("--no-oauth needs --agent-tokens, or nothing could connect.") }
                guard !allowWrites, clientHosts == nil else {
                    throw ValidationError("--allow-writes and --client-hosts apply to OAuth clients; with --no-oauth, grant writes per agent with `pippin remote agent add --allow-write`.")
                }
            }
        } else if publicUrl != nil || allowWrites || clientHosts != nil || agentTokens || noOauth {
            throw ValidationError("--public-url, --allow-writes, --client-hosts, --agent-tokens and --no-oauth only apply with --http.")
        }
    }

    public func run() async throws {
        // An app the person switched off is off in every tool, also those that gather from several.
        let chosen = http == nil ? Self.chosenApps() : nil
        let named = try appFilter()
        let apps = chosen.map { named?.intersection($0) ?? $0 } ?? named
        var caller = CallerIdentity.local(startedBy: LocalApp.current)
        caller.scope = chosen.map { AgentScope(apps: $0.sorted()) }
        if listTools {
            try printToolListing(apps: apps)
            return
        }

        // In-process tool handlers run in THIS process, so the MCP budget clamps
        // keyed off `isMCPContext()` (PIPPIN_MCP=1) must be visible here — not
        // just in spawned children, whose env `runChild` still populates. Set it
        // before the first request so every environment read sees it.
        setenv("PIPPIN_MCP", "1", 1)

        let pippinPath = MCPServerRuntime.resolvePippinPath()
        if let http, let publicUrl {
            try await serveHTTP(port: http, publicURL: publicUrl, pippinPath: pippinPath, apps: apps)
            return
        }
        MCPStdioWriter.log("pippin mcp-server ready (\(MCPToolRegistry.tools.count) tools, binary: \(pippinPath))")

        // Tool calls run one after another, in order; everything else is answered
        // at once, so a cancel or a ping gets through while a call is running.
        // The loop ends when the client closes stdin, and queued calls finish first.
        let calls = StdioCalls()
        let pipe = FormPipe()
        var forms = false
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            guard let data = trimmed.data(using: .utf8) else {
                sendParseError(id: .null, message: "Invalid UTF-8 on stdin")
                continue
            }

            if let reply = try? JSONDecoder().decode(JSONValue.self, from: data), reply["method"] == nil, let id = JSONRPCID(reply["id"]) {
                if reply["result"] != nil || reply["error"] != nil {
                    await pipe.receive(reply)
                } else {
                    try? MCPStdioWriter.send(JSONRPCResponse(id: id, error: JSONRPCError(code: JSONRPCError.invalidRequest, message: "Missing method")))
                }
                continue
            }
            let request: JSONRPCRequest
            do {
                request = try JSONDecoder().decode(JSONRPCRequest.self, from: data)
            } catch {
                sendParseError(id: .null, message: "Invalid JSON-RPC request: \(error.localizedDescription)")
                continue
            }

            if request.method == "notifications/cancelled" {
                if let id = JSONRPCID(request.params?["requestId"]) { calls.cancel(id) }
                continue
            }
            if request.method == "initialize" {
                let version = request.params?["protocolVersion"]?.stringValue ?? ""
                forms = mcpSupportedVersions.dropFirst().contains(version) && ApprovalContext.supports(request.params?["capabilities"])
            }
            let activePipe = forms ? pipe : nil
            let caller = caller
            let answer: @Sendable () async -> Void = {
                guard let response = await MCPDispatcher.$legacyPipe.withValue(activePipe, operation: { await MCPDispatcher.handle(request, pippinPath: pippinPath, apps: apps, caller: caller) }), !Task.isCancelled else { return }
                do {
                    try MCPStdioWriter.send(response)
                } catch {
                    MCPStdioWriter.log("Failed to write response: \(error.localizedDescription)")
                }
            }
            if request.method == "tools/call", let id = request.id {
                calls.add(id, answer)
            } else {
                await answer()
            }
        }
        await pipe.close()
        // A client may close stdin and still read the last answers. Once it no longer
        // reads either, nobody is there for the owner to answer.
        let watch = Task {
            while !Self.nobodyReads() { try await Task.sleep(for: .milliseconds(500)) }
            await SafetyGate.shared.desk.clientGone()
        }
        await calls.finish()
        watch.cancel()

        MCPStdioWriter.log("pippin mcp-server: stdin closed, exiting")
    }

    private static func nobodyReads(_ output: Int32 = STDOUT_FILENO) -> Bool {
        var end = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
        return poll(&end, 1, 0) > 0 && end.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
    }

    private func serveHTTP(port: UInt16, publicURL: String, pippinPath: String, apps: Set<String>?) async throws {
        let readOnly = !allowWrites
        let handler = RemoteHandler(
            publicURL: publicURL,
            allowsWrites: allowWrites,
            clientHosts: clientHosts == "*" ? nil
                : clientHosts.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                ?? RemoteHandler.defaultClientHosts,
            store: RemoteGrantStore(),
            oauthEnabled: !noOauth,
            agents: agentTokens ? AgentTokenStore() : nil,
            agentDispatch: agentTokens ? Self.agentDispatch(pippinPath: pippinPath, apps: apps) : nil,
            approve: MacApprover.live,
            dispatch: { request, caller in
                await MCPDispatcher.handle(
                    request, pippinPath: pippinPath, apps: apps, readOnly: readOnly,
                    caller: caller.identity, stillAuthorized: caller.stillAuthorized
                )
            }
        )
        let listener = try HTTPListener(port: port) { request in
            let response = await handler.handle(request)
            MCPStdioWriter.log("\(request.method) \(request.path) \(response.status)")
            return response
        }
        try await listener.start()
        let count = MCPDispatcher.exposed(MCPToolRegistry.tools, apps: apps, readOnly: readOnly).count
        let auth = [noOauth ? nil : "OAuth", agentTokens ? "agent tokens" : nil].compactMap { $0 }.joined(separator: " + ")
        MCPStdioWriter.log("pippin mcp-server listening on 127.0.0.1:\(port) for \(handler.resource) (\(count) tools, \(readOnly ? "read-only" : "read-write") for OAuth clients, auth: \(auth), binary: \(pippinPath))")
        // Serve until killed; launchd restarts it.
        while true {
            try await Task.sleep(nanoseconds: 3_600_000_000_000)
        }
    }

    /// An agent sees the server's tool groups narrowed to its own, is otherwise
    /// read-only, and may call only the write tools it was granted by name.
    static func agentDispatch(pippinPath: String, apps: Set<String>?) -> RemoteHandler.AgentDispatch {
        { request, agent, caller in
            await MCPDispatcher.handle(
                request, pippinPath: pippinPath, apps: agentGroups(server: apps, agent: agent.apps),
                readOnly: true, writeAllowlist: agent.writeTools,
                caller: caller.identity, stillAuthorized: caller.stillAuthorized
            )
        }
    }

    static func agentGroups(server: Set<String>?, agent: Set<String>?) -> Set<String>? {
        guard let server else { return agent }
        guard let agent else { return server }
        return server.intersection(agent)
    }

    private func sendParseError(id: JSONRPCID, message: String) {
        let response = JSONRPCResponse(
            id: id,
            error: JSONRPCError(code: JSONRPCError.parseError, message: message)
        )
        try? MCPStdioWriter.send(response)
    }

    private func printToolListing(apps: Set<String>?) throws {
        let descriptors = MCPDispatcher.exposed(MCPToolRegistry.tools, apps: apps).map { $0.descriptor }
        let result = MCPToolsListResult(tools: descriptors)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(result)
        print(String(decoding: data, as: UTF8.self))
    }
}

/// The stdio transport's tool calls: a queue of one at a time, each cancellable by its id.
final class StdioCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Task<Void, Never>?
    private var waiting: [JSONRPCID: Task<Void, Never>] = [:]

    func add(_ id: JSONRPCID, _ work: @escaping @Sendable () async -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let previous = last
        let task = Task {
            await previous?.value
            if !Task.isCancelled { await work() }
            self.remove(id)
        }
        last = task
        waiting[id] = task
    }

    /// Stops a running call or drops a queued one. An unknown id is ignored, as the protocol asks.
    func cancel(_ id: JSONRPCID) {
        lock.lock()
        let task = waiting[id]
        lock.unlock()
        task?.cancel()
    }

    func finish() async {
        await current()?.value
    }

    private func current() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return last
    }

    private func remove(_ id: JSONRPCID) {
        lock.lock()
        waiting[id] = nil
        lock.unlock()
    }
}
