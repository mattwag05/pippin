@testable import PippinLib
import XCTest

/// Collects what the handler logs.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) {
        lock.lock(); lines.append(line); lock.unlock()
    }

    var all: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
}

final class AgentTokenTests: XCTestCase {
    private var dir: URL!
    private let publicURL = "https://mac.example.net:8448"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() -> AgentTokenStore {
        AgentTokenStore(path: dir.appendingPathComponent("agents.json").path)
    }

    private func handler(_ agents: AgentTokenStore, oauth: Bool = false, serverApps: Set<String>? = nil, log: Lines = Lines()) -> RemoteHandler {
        RemoteHandler(
            publicURL: publicURL, allowsWrites: false,
            store: RemoteGrantStore(path: dir.appendingPathComponent("grants.json").path),
            oauthEnabled: oauth, agents: agents,
            agentDispatch: McpServerCommand.agentDispatch(pippinPath: "/bin/echo", apps: serverApps),
            fetchClient: { _ in throw ClientMetadataError.invalid("no fetch in these tests") },
            approve: { _ in .declined },
            dispatch: { request, _ in await MCPDispatcher.handle(request, pippinPath: "/bin/echo", readOnly: true) },
            log: { log.append($0) }
        )
    }

    private func call(_ handler: RemoteHandler, token: String?, _ body: String) async -> HTTPResponse {
        var headers = ["host": "mac.example.net:8448"]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return await handler.handle(HTTPRequest(method: "POST", path: "/mcp", query: [:], headers: headers, body: Data(body.utf8)))
    }

    private func toolNames(_ response: HTTPResponse) throws -> [String] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let tools = try XCTUnwrap((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        return tools.compactMap { $0["name"] as? String }
    }

    private let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#

    // MARK: Store

    func testFileKeepsOnlyHashesAndIsPrivate() throws {
        let agents = store()
        let token = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        XCTAssertTrue(token.hasPrefix("pip_ag_"))
        let path = dir.appendingPathComponent("agents.json").path
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertFalse(text.contains(token))
        XCTAssertTrue(text.contains(RemoteGrantStore.hash(token)))
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
    }

    func testNamesAreUniqueAndPlain() throws {
        let agents = store()
        _ = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        XCTAssertThrowsError(try agents.add(name: "agent-c", apps: nil, writeTools: [])) {
            XCTAssertEqual($0 as? AgentTokenError, .exists("agent-c"))
        }
        for bad in ["", "Agent-C", "agent-c agent-d", "a/b", String(repeating: "a", count: 33)] {
            XCTAssertFalse(AgentTokenStore.validName(bad), bad)
        }
        XCTAssertTrue(AgentTokenStore.validName("agent-d-2"))
    }

    func testGrantsAreCheckedAgainstTheRegistry() {
        XCTAssertNoThrow(try AgentTokenStore.checkGrant(apps: ["calendar", "reminders"], writeTools: ["reminders_create"]))
        for tool in ["job_run", "undo"] {
            XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: nil, writeTools: [tool])) {
                XCTAssertEqual($0 as? AgentTokenError, .forbiddenWriteTool(tool))
            }
        }
        XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: nil, writeTools: ["mail_list"]), "a read tool is not a write grant")
        XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: nil, writeTools: ["no_such_tool"]))
        XCTAssertThrowsError(try AgentTokenStore.checkGrant(apps: ["nope"], writeTools: []))
    }

    func testRotateReplacesAndRevokeRemoves() throws {
        let agents = store()
        let first = try agents.add(name: "agent-c", apps: ["calendar"], writeTools: [])
        let generation = try agents.generation("agent-c")
        try Data("[".utf8).write(to: URL(fileURLWithPath: agents.path + ".approvals"))
        let second = try agents.rotate(name: "agent-c")
        let next = try agents.generation("agent-c")
        XCTAssertNotEqual(generation, next)
        XCTAssertEqual(agents.authorize(token: first), .failure(.unknown))
        XCTAssertEqual(agents.authorize(token: second), .success(AgentAccess(name: "agent-c", apps: ["calendar"], writeTools: [], scope: AgentScope(apps: ["calendar"]))))
        XCTAssertEqual(try agents.revoke(name: "agent-c"), 1)
        XCTAssertEqual(agents.authorize(token: second), .failure(.unknown))
        XCTAssertThrowsError(try agents.rotate(name: "agent-c"))
        _ = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        XCTAssertNotEqual(next, try agents.generation("agent-c"))
    }

    func testExpiryIsNamedNotSilent() throws {
        let agents = store()
        let token = try agents.add(name: "agent-a", apps: nil, writeTools: [], lifetimeDays: 1, now: Date(timeIntervalSinceNow: -2 * 86400))
        XCTAssertEqual(agents.authorize(token: token), .failure(.expired(name: "agent-a")))
        XCTAssertEqual(agents.summaries().map(\.name), ["agent-a"], "an expired agent stays listed so you can rotate it")
    }

    func testAgentGroupsNarrowTheServer() {
        XCTAssertNil(McpServerCommand.agentGroups(server: nil, agent: nil))
        XCTAssertEqual(McpServerCommand.agentGroups(server: nil, agent: ["mail"]), ["mail"])
        XCTAssertEqual(McpServerCommand.agentGroups(server: ["mail", "calendar"], agent: nil), ["mail", "calendar"])
        XCTAssertEqual(McpServerCommand.agentGroups(server: ["mail", "calendar"], agent: ["calendar", "notes"]), ["calendar"])
    }

    // MARK: Server

    func testAnAgentIsReadOnlyByDefault() async throws {
        let agents = store()
        let token = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        let names = try await toolNames(call(handler(agents), token: token, list))
        XCTAssertFalse(names.isEmpty)
        let writes = Set(MCPToolRegistry.tools.filter { $0.effect != .readOnly }.map(\.name))
        XCTAssertTrue(writes.isDisjoint(with: names), "a read-only agent listed a write tool")
        let refused = await call(handler(agents), token: token,
                                 #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_create","arguments":{}}}"#)
        let error = try XCTUnwrap((JSONSerialization.jsonObject(with: refused.body) as? [String: Any])?["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, JSONRPCError.invalidParams)
    }

    func testEachAgentGetsOnlyItsOwnGrant() async throws {
        let agents = store()
        let agentC = try agents.add(name: "agent-c", apps: ["calendar", "reminders"], writeTools: ["reminders_create"])
        let agentA = try agents.add(name: "agent-a", apps: ["notes"], writeTools: [])
        let server = handler(agents)
        let agentCTools = try await toolNames(call(server, token: agentC, list))
        let firstTools = try await toolNames(call(server, token: agentA, list))
        XCTAssertTrue(agentCTools.contains("reminders_create"))
        XCTAssertFalse(agentCTools.contains("reminders_delete"), "only the named write tool")
        XCTAssertTrue(agentCTools.allSatisfy { $0.hasPrefix("calendar_") || $0.hasPrefix("reminders_") })
        XCTAssertTrue(firstTools.allSatisfy { $0.hasPrefix("notes_") })
        XCTAssertFalse(firstTools.contains("notes_create"))
        XCTAssertFalse(firstTools.contains("reminders_create"))
    }

    func testServerAppsStillBoundAnAgent() async throws {
        let agents = store()
        let token = try agents.add(name: "agent-c", apps: nil, writeTools: ["mail_send"])
        let names = try await toolNames(call(handler(agents, serverApps: ["calendar"]), token: token, list))
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("calendar_") })
        XCTAssertFalse(names.contains("mail_send"))
    }

    func testRevokedExpiredAndUnknownTokensGet401AndTheLogNamesNoToken() async throws {
        let agents = store()
        let log = Lines()
        let server = handler(agents, log: log)
        let revoked = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        try agents.revoke(name: "agent-c")
        let expired = try agents.add(name: "agent-a", apps: nil, writeTools: [], lifetimeDays: 1, now: Date(timeIntervalSinceNow: -2 * 86400))

        for token in [revoked, expired, "pip_ag_madeup", nil] {
            let response = await call(server, token: token, list)
            XCTAssertEqual(response.status, 401)
            XCTAssertNotNil(response.headers["WWW-Authenticate"])
            XCTAssertFalse(response.headers["WWW-Authenticate"]?.contains("resource_metadata") ?? true,
                           "with OAuth off there is no sign-in to point at")
        }
        let expiredResponse = await call(server, token: expired, list)
        let expiredBody = try XCTUnwrap(JSONSerialization.jsonObject(with: expiredResponse.body) as? [String: Any])
        XCTAssertEqual(expiredBody["error_description"] as? String, "token expired")
        XCTAssertTrue(log.all.contains { $0.contains("agent agent-a: token expired") })
        for line in log.all {
            XCTAssertFalse(line.contains("pip_ag_"), "no token in the log: \(line)")
        }
    }

    func testWithOAuthOffNothingButMcpIsServed() async {
        let server = handler(store())
        for path in ["/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-authorization-server", "/authorize", "/authorize/status"] {
            let response = await server.handle(HTTPRequest(method: "GET", path: path, query: [:], headers: ["host": "mac.example.net:8448"], body: Data()))
            XCTAssertEqual(response.status, 404, path)
        }
        let token = await server.handle(HTTPRequest(method: "POST", path: "/token", query: [:], headers: ["host": "mac.example.net:8448"], body: Data()))
        XCTAssertEqual(token.status, 404)
    }

    func testAnOAuthTokenDoesNotWorkWithOAuthOff() async throws {
        let grants = RemoteGrantStore(path: dir.appendingPathComponent("grants.json").path)
        let issued = try grants.issue(clientId: "https://client.example.com/m.json", clientName: "C", resource: publicURL + "/mcp")
        let response = await call(handler(store()), token: issued.accessToken, list)
        XCTAssertEqual(response.status, 401)
    }

    func testAgentCallsAreLoggedByNameWithoutClientText() async throws {
        let agents = store()
        let log = Lines()
        let token = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        _ = await call(handler(agents, log: log), token: token,
                       #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"mail_list\nforged line","arguments":{}}}"#)
        XCTAssertEqual(log.all, ["agent agent-c: tools/call mail_listforgedline"])
    }

    func testCallsOutsideAGrantAreRefused() async throws {
        let agents = store()
        let agentC = try agents.add(name: "agent-c", apps: ["calendar", "reminders"], writeTools: ["reminders_create"])
        let agentA = try agents.add(name: "agent-a", apps: ["notes"], writeTools: [])
        let server = handler(agents)
        for (token, tool) in [(agentA, "calendar_list"), (agentC, "reminders_delete"), (agentC, "notes_list"), (agentA, "notes_create")] {
            let response = await call(server, token: token,
                                      #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#)
            let error = try XCTUnwrap((JSONSerialization.jsonObject(with: response.body) as? [String: Any])?["error"] as? [String: Any], tool)
            XCTAssertEqual(error["code"] as? Int, JSONRPCError.invalidParams, tool)
        }
    }

    func testAPortInThePublicURLMustBeInTheHostHeader() {
        XCTAssertTrue(RemoteHandler.hostMatches("mac.example.net:8448", issuer: "https://mac.example.net:8448"))
        XCTAssertFalse(RemoteHandler.hostMatches("mac.example.net", issuer: "https://mac.example.net:8448"),
                       "a request that came in on port 443 (a Funnel left on) must not reach a Serve-port server")
        XCTAssertFalse(RemoteHandler.hostMatches("mac.example.net:443", issuer: "https://mac.example.net:8448"))
        XCTAssertTrue(RemoteHandler.hostMatches("mac.example.net", issuer: "https://mac.example.net"))
        XCTAssertTrue(RemoteHandler.hostMatches("mac.example.net:443", issuer: "https://mac.example.net"))
        XCTAssertFalse(RemoteHandler.hostMatches("mac.example.net:8448", issuer: "https://mac.example.net"))
        XCTAssertTrue(RemoteHandler.hostMatches("127.0.0.1:8790", issuer: "http://127.0.0.1:8790"))
    }

    func testAnUnreadableFileIsAnErrorNotAnEmptyList() throws {
        let agents = store()
        _ = try agents.add(name: "agent-c", apps: nil, writeTools: [])
        let path = dir.appendingPathComponent("agents.json").path
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try agents.add(name: "agent-a", apps: nil, writeTools: []))
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "not json", "the file must not be overwritten")
        XCTAssertEqual(agents.authorize(token: "pip_ag_anything"), .failure(.unknown)) // pragma: allowlist secret (made-up token)
    }

    func testTokenFileIsPrivateAndOnlyKeptWhenATokenWasIssued() throws {
        let agents = store()
        let path = dir.appendingPathComponent("agent-c.token").path
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let output = try RemoteCommand.Agent.TokenOutput.parse(["--token-file", path])
        var issued = ""
        let result = try output.issue(name: "agent-c", store: agents) {
            issued = try agents.add(name: "agent-c", apps: nil, writeTools: [])
            return issued
        }
        XCTAssertNil(result.token, "with --token-file the token is not in the output")
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), issued)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)

        // Rotating an unknown agent fails before any token exists, and the file goes.
        let other = dir.appendingPathComponent("agentA.token").path
        let failing = try RemoteCommand.Agent.TokenOutput.parse(["--token-file", other])
        XCTAssertThrowsError(try failing.issue(name: "agent-a", store: agents) { try agents.rotate(name: "agent-a") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: other))
    }

    func testSetupTakesAgentTokensOnThePrivateNetwork() {
        XCTAssertNoThrow(try RemoteCommand.Setup.parse(["--agents-only"]))
        XCTAssertThrowsError(try RemoteCommand.Setup.parse(["--agents-only", "--serve-port", "8448", "--public-url", "https://a.example"]))
        XCTAssertNoThrow(try RemoteCommand.Setup.parse(["--agents-only", "--serve-port", "8448"]))
        XCTAssertThrowsError(try RemoteCommand.Setup.parse(["--agents-only", "--serve-port", "8448", "--allow-writes"]))
    }
}
