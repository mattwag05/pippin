@testable import PippinLib
import XCTest

/// A cancelled call stops its work, one caller cannot keep the Mac busy, and
/// wrong tokens get slower answers without slowing anyone else.
final class CancelAndLimitTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - The child dies with its call

    /// A stand-in for pippin that starts a grandchild, says so, and would leave a mark after a while.
    private func slowTool() throws -> (path: String, started: String, mark: String) {
        let (path, started, mark) = (dir.appendingPathComponent("slow").path, dir.appendingPathComponent("started").path, dir.appendingPathComponent("mark").path)
        try "#!/bin/sh\n(sleep 2; touch '\(mark)') &\ntouch '\(started)'\nwait\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return (path, started, mark)
    }

    private func appears(_ path: String, within seconds: Double) async -> Bool {
        let deadline = Date() + seconds
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: path) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func request(_ id: Int, _ tool: String) throws -> JSONRPCRequest {
        try JSONDecoder().decode(JSONRPCRequest.self, from: Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#.utf8))
    }

    func testCancellingACallKillsTheChildAndEverythingItStarted() async throws {
        let tool = try slowTool()
        let call = try request(1, "mail_accounts")
        let gate = SafetyGate(policyPath: dir.appendingPathComponent("none.json").path, stateDir: dir.path, approve: { _ in .denied })
        // Without the in-process path, so a child runs.
        let tools = MCPToolRegistry.tools.map {
            MCPTool(name: $0.name, effect: $0.effect, description: $0.description, inputSchema: $0.inputSchema, buildArgs: $0.buildArgs)
        }
        let work = Task {
            await MCPDispatcher.handle(call, pippinPath: tool.path, tools: tools, safety: gate)
        }
        let started = await appears(tool.started, within: 5)
        XCTAssertTrue(started)
        let cancelledAt = Date()
        work.cancel()
        let response = await work.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 1.5)
        XCTAssertEqual(response?.result?["structuredContent"]?["error"]?["code"], .string("cancelled"))
        let finished = await appears(tool.mark, within: 3)
        XCTAssertFalse(finished, "the grandchild must not finish the work")
    }

    func testACallCancelledBeforeItStartsRunsNothing() throws {
        let tool = try slowTool()
        let stop = ChildStop()
        stop.stop()
        XCTAssertThrowsError(try MCPServerRuntime.runChild(argv: [], pippinPath: tool.path, stop: stop)) {
            guard case MCPServerRuntimeError.cancelled = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: tool.started))
    }

    func testAnInProcessReadStopsWaitingWhenCancelled() async throws {
        let work = Task { try await MCPInProcessTools.withDeadline(seconds: 30) { try await Task.sleep(for: .seconds(30)); return "late" } }
        try await Task.sleep(for: .milliseconds(50))
        let start = Date()
        work.cancel()
        do {
            _ = try await work.value
            XCTFail("a cancelled read must not answer")
        } catch MCPServerRuntimeError.cancelled {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testACancelledWriteIsLoggedAsUnknown() async throws {
        let gate = SafetyGate(policyPath: dir.appendingPathComponent("none.json").path, stateDir: dir.path, approve: { _ in .denied })
        let create = try XCTUnwrap(MCPToolRegistry.tools.first { $0.name == "reminders_create" })
        do {
            _ = try await gate.run(tool: create, arguments: .object(["title": .string("x")]), tools: MCPToolRegistry.tools) { _ in
                throw MCPServerRuntimeError.cancelled
            }
            XCTFail("it was cancelled")
        } catch {}
        XCTAssertEqual(gate.log.entries().first?.outcome, "outcome_unknown")
    }

    func testQueuedStdioCallsRunInTurnAndOnlyTheNamedOneIsDropped() async {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var ids: [Int] = []
            func add(_ id: Int) { lock.lock(); ids.append(id); lock.unlock() }
        }
        let (seen, calls) = (Seen(), StdioCalls())
        for id in 1 ... 4 {
            calls.add(.int(Int64(id))) {
                try? await Task.sleep(for: .milliseconds(40))
                seen.add(id)
            }
        }
        calls.cancel(.int(3))
        calls.cancel(.string("3"))
        calls.cancel(.int(99))
        await calls.finish()
        XCTAssertEqual(seen.ids, [1, 2, 4])
    }

    // MARK: - Over HTTP

    private let issuer = "https://mac.example.net"

    private func handler(_ dispatch: @escaping RemoteHandler.AgentDispatch) throws -> (RemoteHandler, [String]) {
        let agents = AgentTokenStore(path: dir.appendingPathComponent("agents.json").path)
        let tokens = try ["one", "two"].map { try agents.add(name: $0, apps: nil, writeTools: []) }
        return (RemoteHandler(
            publicURL: issuer, allowsWrites: false, store: RemoteGrantStore(path: dir.appendingPathComponent("grants.json").path),
            oauthEnabled: false, agents: agents, agentDispatch: dispatch, approve: { _ in .declined }, dispatch: { _, _ in nil }, log: { _ in }
        ), tokens)
    }

    private func post(_ token: String, _ body: String, _ headers: [String: String] = [:]) -> HTTPRequest {
        HTTPRequest(method: "POST", path: "/mcp", query: [:], headers: headers.merging(["authorization": "Bearer \(token)"]) { a, _ in a }, body: Data(body.utf8))
    }

    private static func waits(_ request: JSONRPCRequest) async -> JSONRPCResponse? {
        let start = Date()
        try? await Task.sleep(for: .seconds(5))
        return JSONRPCResponse(id: request.id ?? .null, result: .object(["cancelled": .bool(Date().timeIntervalSince(start) < 4)]))
    }

    private let call = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"mail_list","arguments":{}}}"#

    func testAnAgentCancelsItsOwnCallAndNobodyElses() async throws {
        let (handler, tokens) = try handler { request, _, _ in await Self.waits(request) }
        let (start, first) = (Date(), post(tokens[0], call))
        async let answer = handler.handle(first)
        try await Task.sleep(for: .milliseconds(100))
        let cancel = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#
        let others = await handler.handle(post(tokens[1], cancel))
        XCTAssertEqual(others.status, 202)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        _ = await handler.handle(post(tokens[0], cancel))
        let body = await answer.body
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.2, "the other agent's cancel did nothing")
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains(#""cancelled":true"#))
    }

    func testHangingUpCancelsOnlyInTheStatelessVersion() async throws {
        let (handler, tokens) = try handler { request, _, _ in await Self.waits(request) }
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let newCall = post(tokens[0], #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"mail_list","arguments":{},\#(meta)}}"#,
                           ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call", "mcp-name": "mail_list"])
        let oldCall = post(tokens[0], call, ["mcp-protocol-version": "2025-11-25"])
        for (request, cancels) in [(newCall, true), (oldCall, false)] {
            let work = Task { await handler.handle(request) }
            try await Task.sleep(for: .milliseconds(100))
            work.cancel()
            let text = await String(decoding: work.value.body, as: UTF8.self)
            XCTAssertTrue(text.contains(#""cancelled":\#(cancels)"#), text)
        }
    }

    func testOneCallerCannotRunTooManyCallsAtOnceOrTooFast() async throws {
        let (handler, tokens) = try handler { request, _, _ in
            try? await Task.sleep(for: .milliseconds(300))
            return JSONRPCResponse(id: request.id ?? .null, result: .object([:]))
        }
        let requests = (0 ..< CallerThrottle.atOnce + 5).map { _ in post(tokens[0], call) }
        let refused = await withTaskGroup(of: Bool.self) { group in
            for request in requests { group.addTask { await String(decoding: handler.handle(request).body, as: UTF8.self).contains("rate_limited") } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(refused, 5)

        // Rejects one agent's ceiling affecting the next.
        var limited = CallerThrottle(ceilings: ["one": 1])
        let instant = Date()
        XCTAssertNil(limited.begin("agent:one", tool: "x", now: instant))
        XCTAssertEqual(limited.begin("agent:one", tool: "x", now: instant)?.agentCode, "rate_limited")
        XCTAssertNil(limited.begin("agent:two", tool: "x", now: instant))
        var throttle = CallerThrottle()
        let now = Date()
        for _ in 0 ..< CallerThrottle.limit.max {
            XCTAssertNil(throttle.begin("agent:one", tool: "x", now: now))
            throttle.end("agent:one")
        }
        XCTAssertEqual(throttle.begin("agent:one", tool: "x", now: now)?.agentCode, "rate_limited")
        XCTAssertNil(throttle.begin("agent:two", tool: "x", now: now), "another caller is not held up")
        XCTAssertNil(throttle.begin("agent:one", tool: "x", now: now + 61))
    }

    func testWrongTokensAreAnsweredSlowlyAndGoodOnesAreNot() async throws {
        let (handler, tokens) = try handler { request, _, _ in JSONRPCResponse(id: request.id ?? .null, result: .object([:])) }
        for _ in 0 ..< 8 {
            let response = await handler.handle(post("pip_ag_wrong", call))
            XCTAssertEqual(response.status, 401)
        }
        let (start, wrong) = (Date(), post("pip_ag_wrong", call))
        async let slow = handler.handle(wrong)
        let good = await handler.handle(post(tokens[0], call))
        XCTAssertEqual(good.status, 200)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
        let status = await slow.status
        XCTAssertEqual(status, 401)
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.5)
    }

    func testPublicRequestsAreRefusedEvenWithAGoodToken() async throws {
        let (handler, tokens) = try handler { request, _, _ in JSONRPCResponse(id: request.id ?? .null, result: .object([:])) }
        let response = await handler.handle(post(tokens[0], call, ["tailscale-funnel-request": "?1"]))
        XCTAssertEqual(response.status, 403)
    }

    func testStatelessRequestsWithoutCapabilitiesGet400() async throws {
        let (handler, tokens) = try handler { request, agent, caller in
            await McpServerCommand.agentDispatch(pippinPath: "/usr/bin/true", apps: nil)(request, agent, caller)
        }
        let headers = ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/list"]
        let bad = await handler.handle(post(tokens[0], #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#, headers))
        XCTAssertEqual(bad.status, 400)
        XCTAssertTrue(String(decoding: bad.body, as: UTF8.self).contains("-32602"))
        let label = await handler.handle(post(tokens[0], #"{"jsonrpc":"3.0","id":1,"method":"tools/list"}"#))
        XCTAssertEqual(label.status, 400)
    }

    // MARK: - The pinned metadata fetch

    func testPinnedResponsesAreReadWholeOrNotAtAll() throws {
        let read = { (text: String, closed: Bool) in try PinnedHTTPS.parse(Data(text.utf8), closed: closed) }
        XCTAssertNil(try read("HTTP/1.1 200 OK\r\nContent-Le", false))
        XCTAssertNil(try read("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabc", false))
        XCTAssertThrowsError(try read("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabc", true))
        XCTAssertEqual(try read("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabc", false)?.body, Data("abc".utf8))
        XCTAssertEqual(try read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", false)?.body, Data("abc".utf8))
        XCTAssertEqual(try read("HTTP/1.1 302 Found\r\nLocation: https://10.0.0.1/\r\nContent-Length: 0\r\n\r\n", false)?.status, 302)
        XCTAssertThrowsError(try read("HTTP/1.1 200 OK\r\nContent-Length: 99999999\r\n\r\n", false))
        XCTAssertThrowsError(try read("SSH-2.0-OpenSSH\r\n\r\n", false))
    }

    func testNamesOfPrivateAddressesAreRefused() {
        XCTAssertThrowsError(try ClientMetadataFetcher.publicAddresses(of: "localhost"))
    }
}
