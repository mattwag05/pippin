import Foundation

enum RemoteSetupError: LocalizedError, RemediableError {
    case tailscaleMissing
    case tailscaleDown(String)
    case servePortBusy(Int, String)
    case serveFailed(String)
    case serveStatusUnreadable(String)
    case notSetUp

    var agentCode: String {
        switch self {
        case .tailscaleMissing: return "tailscale_missing"
        case .tailscaleDown: return "tailscale_not_running"
        case .servePortBusy: return "serve_port_in_use"
        case .serveFailed: return "serve_failed"
        case .serveStatusUnreadable: return "tailscale_serve_unreadable"
        case .notSetUp: return "remote_not_set_up"
        }
    }

    var nextStep: NextStep {
        switch self {
        case .notSetUp: return .call(tool: "remote setup", argv: ["remote", "setup"])
        default: return .none
        }
    }

    var errorDescription: String? {
        switch self {
        case .tailscaleMissing:
            return "Tailscale is not installed. Install it from tailscale.com, or put your own private HTTPS proxy in front of 127.0.0.1 and pass its URL with --public-url."
        case let .tailscaleDown(detail):
            return "Tailscale is not connected (\(detail)). Open Tailscale and sign in, then run this again."
        case let .servePortBusy(port, target):
            return "Port \(port) on this Mac's Tailscale name already serves \(target), or is published with Funnel. Pick another --serve-port; `tailscale serve status` lists the ports in use."
        case let .serveFailed(output):
            return "Tailscale Serve could not start: \(output). Nothing was published."
        case let .serveStatusUnreadable(output):
            return "Could not read `tailscale serve status` (\(output)), so setup cannot tell whether that port already serves something. Nothing was published."
        case .notSetUp:
            return "Remote access is not set up on this Mac."
        }
    }
}

/// What `pippin remote setup` and `status` report.
struct RemoteStatus: Encodable {
    let url: String
    let port: Int
    let writes: Bool
    let tunnel: String
    let running: Bool?
    let clients: Int?
    var agentTokens: Bool = false
    var oauth: Bool = true
    let nextSteps: [String]?

    enum CodingKeys: String, CodingKey {
        case url, port, writes, tunnel, running, clients, oauth
        case agentTokens = "agent_tokens"
        case nextSteps = "next_steps"
    }
}

/// Installs the HTTP server as a LaunchAgent and publishes it to your tailnet
/// with Tailscale Serve, never to the internet. Every external program goes through `run` so tests never
/// touch Tailscale or launchd.
struct RemoteSetup {
    static let label = "com.mattwag05.pippin.remote"
    static let defaultPort = 8790
    static let defaultServePort = 8448

    typealias Runner = @Sendable (_ executable: String, _ args: [String]) -> (status: Int32, output: String)

    let directory: String
    let run: Runner
    let uid: uid_t
    private let tailscaleOverride: String?

    init(directory: String? = nil, run: @escaping Runner = RemoteSetup.system, uid: uid_t = getuid(), tailscale: String? = nil) {
        tailscaleOverride = tailscale
        self.directory = directory
            ?? ProcessInfo.processInfo.environment["PIPPIN_LAUNCHAGENTS_DIR"]
            ?? NSHomeDirectory() + "/Library/LaunchAgents"
        self.run = run
        self.uid = uid
    }

    var plistPath: String {
        "\(directory)/\(Self.label).plist"
    }

    static let system: Runner = { executable, args in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        // Tailscale can wait on a sign-in forever: give up after 30s.
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Tailscale

    func tailscalePath() -> String? {
        if let tailscaleOverride { return tailscaleOverride }
        let candidates = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/tailscale" }
            + ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// This device's MagicDNS name, from `tailscale status --json`.
    static func dnsName(statusJSON: String) throws -> String {
        guard let doc = try? JSONSerialization.jsonObject(with: Data(statusJSON.utf8)) as? [String: Any] else {
            throw RemoteSetupError.tailscaleDown("unreadable status")
        }
        let state = doc["BackendState"] as? String ?? "unknown"
        guard state == "Running" else { throw RemoteSetupError.tailscaleDown(state) }
        guard let name = (doc["Self"] as? [String: Any])?["DNSName"] as? String, !name.isEmpty else {
            throw RemoteSetupError.tailscaleDown("no MagicDNS name; turn on MagicDNS and HTTPS certificates in the admin console")
        }
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    /// Something other than our local port already on `host:servePort` (a web
    /// handler, a TCP forward, or Funnel), if anything. Fails closed: output it
    /// cannot read is an error, not "nothing there".
    static func otherService(serveJSON: String, host: String, servePort: Int, port: Int) throws -> String? {
        guard let doc = try? JSONSerialization.jsonObject(with: Data(serveJSON.utf8)) as? [String: Any] else {
            throw RemoteSetupError.serveStatusUnreadable(String(serveJSON.prefix(200)))
        }
        if (doc["AllowFunnel"] as? [String: Any])?["\(host):\(servePort)"] as? Bool == true {
            return "a Funnel (public) address"
        }
        if let tcp = (doc["TCP"] as? [String: Any])?[String(servePort)] as? [String: Any], tcp["HTTPS"] as? Bool != true {
            return "a TCP forward"
        }
        guard let web = doc["Web"] as? [String: Any],
              let site = web["\(host):\(servePort)"] as? [String: Any],
              let handlers = site["Handlers"] as? [String: Any]
        else { return nil }
        let ours = "http://127.0.0.1:\(port)"
        for (path, value) in handlers.sorted(by: { $0.key < $1.key }) {
            let target = (value as? [String: Any])?["Proxy"] as? String
            if target != ours { return "\(path) -> \(target ?? "a non-proxy handler")" }
        }
        return nil
    }

    // MARK: Plist

    static func plist(pippinPath: String, port: Int, publicURL: String, writes: Bool, apps: String?, clientHosts: String? = nil,
                      agentTokens: Bool = false, noOAuth: Bool = false, servePort: Int? = nil,
                      tailscale: String?, logPath: String) -> [String: Any] {
        var args = [pippinPath, "mcp-server", "--http", String(port), "--public-url", publicURL]
        if writes { args.append("--allow-writes") }
        if let apps { args += ["--apps", apps] }
        if let clientHosts { args += ["--client-hosts", clientHosts] }
        if agentTokens { args.append("--agent-tokens") }
        if noOAuth { args.append("--no-oauth") }
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": args,
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Interactive",
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]
        if let tailscale { plist["PippinTailscale"] = tailscale }
        if let servePort { plist["PippinServePort"] = servePort }
        return plist
    }

    // MARK: Commands

    /// Publishes with private Tailscale Serve on `servePort`, reachable from your
    /// tailnet only, unless `publicURL` names a proxy of your own. `agentTokens` lets agents in with
    /// their own tokens; `noOAuth` turns OAuth sign-in (and its dialog) off.
    func setup(port: Int, publicURL: String?, writes: Bool, apps: String?, clientHosts: String? = nil,
               servePort askedPort: Int? = nil, agentTokens: Bool = false, noOAuth: Bool = false,
               pippinPath: String) throws -> RemoteStatus {
        let rates = "PIPPIN_AGENT_RATES"
        let configuredRates = ProcessInfo.processInfo.environment[rates] ?? (loaded()?["EnvironmentVariables"] as? [String: String])?[rates]
        if let configuredRates, CallerThrottle(json: configuredRates).hasInvalidRates { throw SafetyError.invalidAgentRates }
        let servePort = publicURL == nil ? askedPort ?? Self.defaultServePort : nil
        var tailscale: String?
        let url: String
        if let publicURL {
            url = publicURL.hasSuffix("/") ? String(publicURL.dropLast()) : publicURL
        } else {
            guard let path = tailscalePath() else { throw RemoteSetupError.tailscaleMissing }
            let status = run(path, ["status", "--json"])
            let host = try Self.dnsName(statusJSON: status.output)
            let serve = run(path, ["serve", "status", "--json"])
            guard serve.status == 0 else { throw RemoteSetupError.serveStatusUnreadable(serve.output) }
            // An empty serve config prints nothing at all.
            let serveJSON = serve.output.isEmpty ? "{}" : serve.output
            if let servePort, let busy = try Self.otherService(serveJSON: serveJSON, host: host, servePort: servePort, port: port) {
                throw RemoteSetupError.servePortBusy(servePort, busy)
            }
            tailscale = path
            url = servePort.map { $0 == 443 ? "https://\(host)" : "https://\(host):\($0)" } ?? "https://\(host)"
        }

        // A previous setup may have published another port (an older version could
        // use Funnel on 443, or another Serve port). Take that down first, so switching never leaves
        // an old address, public or not, pointing at the server.
        if let old = loaded(), let oldTailscale = old["PippinTailscale"] as? String {
            let oldServe = old["PippinServePort"] as? Int
            let same = tailscale != nil && oldServe == servePort
            if !same { Self.unpublish(run: run, tailscale: oldTailscale, servePort: oldServe) }
        }

        let log = NSHomeDirectory() + "/.config/pippin/remote.log"
        var body = Self.plist(pippinPath: pippinPath, port: port, publicURL: url, writes: writes, apps: apps, clientHosts: clientHosts,
                              agentTokens: agentTokens, noOAuth: noOAuth, servePort: tailscale == nil ? nil : servePort,
                              tailscale: tailscale, logPath: log)
        if let value = configuredRates {
            body["EnvironmentVariables"] = [rates: value]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        _ = run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.label)"])
        try PrivateFile.writeAtomically(data, to: plistPath)
        let boot = run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plistPath])
        guard boot.status == 0 else {
            try? FileManager.default.removeItem(atPath: plistPath)
            throw ScheduleError.launchctlFailed(boot.output)
        }

        if let tailscale, let servePort {
            let publish = run(tailscale, ["serve", "--bg", "--https=\(servePort)", "http://127.0.0.1:\(port)"])
            guard publish.status == 0 else {
                _ = run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.label)"])
                try? FileManager.default.removeItem(atPath: plistPath)
                throw RemoteSetupError.serveFailed(publish.output)
            }
        }

        var steps: [String] = []
        if !noOAuth {
            steps += [
                "In a client on your own network, add \(url)/mcp as an MCP server over HTTP.",
                "Sign in there. Type the code the browser shows into the dialog on your Mac.",
                "Run `pippin remote list` to see connected clients and `pippin remote revoke` to cut one off.",
            ]
        }
        if agentTokens {
            steps += [
                "Give each agent a token: `pippin remote agent add <name> --token-file <path>`, then store it in your password manager.",
                "Point the agent at \(url)/mcp with the header `Authorization: Bearer <token>`.",
            ]
        }
        if tailscale == nil { steps.append("Point your private HTTPS proxy at http://127.0.0.1:\(port).") }
        return RemoteStatus(
            url: url + "/mcp", port: port, writes: writes, tunnel: Self.tunnelName(tailscale: tailscale, servePort: servePort),
            running: true, clients: nil, agentTokens: agentTokens, oauth: !noOAuth, nextSteps: steps
        )
    }

    static func tunnelName(tailscale: String?, servePort: Int?) -> String {
        guard tailscale != nil else { return "external" }
        return servePort == nil ? "tailscale-funnel" : "tailscale-serve"
    }

    func loaded() -> [String: Any]? {
        NSDictionary(contentsOfFile: plistPath) as? [String: Any]
    }

    func status(clients: Int) throws -> RemoteStatus {
        guard let plist = loaded(), let args = plist["ProgramArguments"] as? [String] else { throw RemoteSetupError.notSetUp }
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        let running = run("/bin/launchctl", ["print", "gui/\(uid)/\(Self.label)"]).output.contains("state = running")
        return RemoteStatus(
            url: (value(after: "--public-url") ?? "") + "/mcp",
            port: Int(value(after: "--http") ?? "") ?? 0,
            writes: args.contains("--allow-writes"),
            tunnel: Self.tunnelName(tailscale: plist["PippinTailscale"] as? String, servePort: plist["PippinServePort"] as? Int),
            running: running, clients: clients,
            agentTokens: args.contains("--agent-tokens"), oauth: !args.contains("--no-oauth"), nextSteps: nil
        )
    }

    /// Stops the server, stops publishing it if setup did, and deletes the agent.
    func disable() throws {
        guard let plist = loaded() else { throw RemoteSetupError.notSetUp }
        _ = run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.label)"])
        if let tailscale = plist["PippinTailscale"] as? String {
            Self.unpublish(run: run, tailscale: tailscale, servePort: plist["PippinServePort"] as? Int)
        }
        try? FileManager.default.removeItem(atPath: plistPath)
    }

    /// Turns off what setup published: Serve on `servePort`, or the Funnel on 443 that versions before 3.0 could turn on.
    static func unpublish(run: Runner, tailscale: String, servePort: Int?) {
        if let servePort {
            _ = run(tailscale, ["serve", "--https=\(servePort)", "off"])
        } else {
            _ = run(tailscale, ["funnel", "--https=443", "off"])
        }
    }
}
