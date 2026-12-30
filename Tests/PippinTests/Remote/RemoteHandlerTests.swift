@testable import PippinLib
import XCTest

/// Stands in for the person at the Mac: types whatever the test puts here.
private actor TypedCode {
    var value: String?
    func set(_ code: String) {
        value = code
    }

    func wait() async -> String? {
        for _ in 0 ..< 200 {
            if let value { return value }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return nil
    }
}

/// Collects what the handler logs.
private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

final class RemoteHandlerTests: XCTestCase {
    private var dir: URL!
    private var typed = TypedCode()
    private let publicURL = "https://mac.example.net"
    private let clientId = "https://client.example.com/oauth/metadata.json"
    private let redirect = "https://client.example.com/callback"
    private let verifier = String(repeating: "v", count: 64)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// `approve` false: the person clicks Deny. `typo`: they type a wrong code.
    private func makeHandler(approve: Bool = true, typo: Bool = false, allowsWrites: Bool = false) -> (RemoteHandler, RemoteGrantStore) {
        typed = TypedCode()
        let typed = typed
        let store = RemoteGrantStore(path: dir.appendingPathComponent("grants.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "Test Client", redirectURIs: [redirect, "http://localhost/callback"])
        let handler = RemoteHandler(
            publicURL: publicURL + "/",
            allowsWrites: allowsWrites,
            clientHosts: ["client.example.com"],
            store: store,
            fetchClient: { [clientId] id in
                guard id == clientId else { throw ClientMetadataError.invalid("unknown") }
                return client
            },
            approve: { _ in
                guard approve else { return .declined }
                guard let code = await typed.wait() else { return .declined }
                return .typed(typo ? "ZZZ-ZZZ" : code.lowercased().replacingOccurrences(of: "-", with: " "))
            },
            dispatch: { request, _ in
                await MCPDispatcher.handle(request, pippinPath: "/bin/echo", readOnly: !allowsWrites)
            }
        )
        return (handler, store)
    }

    private func get(_ handler: RemoteHandler, _ path: String, _ query: [String: String] = [:]) async -> HTTPResponse {
        await handler.handle(HTTPRequest(method: "GET", path: path, query: query, headers: [:], body: Data()))
    }

    private func post(_ handler: RemoteHandler, _ path: String, form: [String: String]) async -> HTTPResponse {
        let body = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&")
        return await handler.handle(HTTPRequest(
            method: "POST", path: path, query: [:],
            headers: ["content-type": "application/x-www-form-urlencoded"], body: Data(body.utf8)
        ))
    }

    private func json(_ response: HTTPResponse) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    private func authorizeQuery(redirectURI: String? = nil) -> [String: String] {
        [
            "response_type": "code", "client_id": clientId, "redirect_uri": redirectURI ?? redirect,
            "code_challenge": RemoteHandler.s256(verifier), "code_challenge_method": "S256",
            "state": "xyz", "resource": publicURL + "/mcp",
        ]
    }

    /// Runs /authorize, waits for the approver, and returns the final redirect.
    private func authorizeRedirect(_ handler: RemoteHandler, redirectURI: String? = nil) async throws -> URLComponents {
        let first = await get(handler, "/authorize", authorizeQuery(redirectURI: redirectURI))
        XCTAssertEqual(first.status, 200)
        let html = String(decoding: first.body, as: UTF8.self)
        let requestId = try XCTUnwrap(html.range(of: "request=").map { String(html[$0.upperBound...].prefix { $0 != "\"" }) })
        let code = try XCTUnwrap(html.range(of: "class=\"code\">").map { String(html[$0.upperBound...].prefix { $0 != "<" }) })
        XCTAssertEqual(code.count, 7)
        await typed.set(code)
        for _ in 0 ..< 100 {
            let next = await get(handler, "/authorize/status", ["request": requestId])
            if next.status == 302 { return try XCTUnwrap(URLComponents(string: next.headers["Location"] ?? "")) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("approval never resolved")
        throw CancellationError()
    }

    private func signIn(_ handler: RemoteHandler) async throws -> [String: Any] {
        let location = try await authorizeRedirect(handler)
        let code = try XCTUnwrap(location.queryItems?.first { $0.name == "code" }?.value)
        let token = await post(handler, "/token", form: [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
            "client_id": clientId, "redirect_uri": redirect, "resource": publicURL + "/mcp",
        ])
        XCTAssertEqual(token.status, 200)
        return try json(token)
    }

    private func accessToken(_ handler: RemoteHandler) async throws -> String {
        let tokens = try await signIn(handler)
        return try XCTUnwrap(tokens["access_token"] as? String)
    }

    private func mcpCall(_ handler: RemoteHandler, token: String?, body: String, headers: [String: String] = [:]) async -> HTTPResponse {
        var all = headers
        if let token { all["authorization"] = "Bearer \(token)" }
        return await handler.handle(HTTPRequest(method: "POST", path: "/mcp", query: [:], headers: all, body: Data(body.utf8)))
    }

    // MARK: Metadata

    func testMetadataNamesIssuerAndResource() async throws {
        let (handler, _) = makeHandler()
        let resource = try json(await get(handler, "/.well-known/oauth-protected-resource/mcp"))
        XCTAssertEqual(resource["resource"] as? String, publicURL + "/mcp")
        XCTAssertEqual(resource["authorization_servers"] as? [String], [publicURL])
        let server = try json(await get(handler, "/.well-known/oauth-authorization-server"))
        XCTAssertEqual(server["issuer"] as? String, publicURL)
        XCTAssertEqual(server["code_challenge_methods_supported"] as? [String], ["S256"])
        XCTAssertEqual(server["client_id_metadata_document_supported"] as? Bool, true)
        XCTAssertEqual(server["token_endpoint_auth_methods_supported"] as? [String], ["none"])
    }

    // MARK: Full flow

    func testApprovedSignInGetsTokensThatCallTools() async throws {
        let (handler, store) = makeHandler()
        let tokens = try await signIn(handler)
        let access = try XCTUnwrap(tokens["access_token"] as? String)
        XCTAssertTrue(access.hasPrefix("pip_at_"))
        XCTAssertEqual(store.summaries().map(\.clientName), ["Test Client"])

        let listed = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(listed.status, 200)
        let tools = try XCTUnwrap((json(listed)["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertFalse(tools.isEmpty)
        XCTAssertTrue(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true },
                      "read-only server listed a write tool")
        XCTAssertFalse(tools.contains { $0["name"] as? String == "batch" })
    }

    func testReadOnlyServerRefusesAWriteTool() async throws {
        let (handler, _) = makeHandler()
        let access = try await accessToken(handler)
        let response = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"mail_send","arguments":{}}}"#)
        XCTAssertEqual(try (json(response)["error"] as? [String: Any])?["code"] as? Int, JSONRPCError.invalidParams)
    }

    func testDeniedSignInRedirectsWithAccessDenied() async throws {
        let (handler, store) = makeHandler(approve: false)
        let location = try await authorizeRedirect(handler)
        XCTAssertEqual(location.queryItems?.first { $0.name == "error" }?.value, "access_denied")
        XCTAssertEqual(location.queryItems?.first { $0.name == "state" }?.value, "xyz")
        XCTAssertTrue(store.summaries().isEmpty)
    }

    func testAWrongCodeIsNotApprovalAndCoolsDown() async throws {
        let (handler, store) = makeHandler(typo: true)
        let location = try await authorizeRedirect(handler)
        XCTAssertEqual(location.queryItems?.first { $0.name == "error" }?.value, "access_denied")
        XCTAssertTrue(store.summaries().isEmpty)
        let again = await get(handler, "/authorize", authorizeQuery())
        XCTAssertEqual(again.status, 429, "a failed sign-in must cool down before the next dialog")
    }

    func testAPromptThatCannotShowIsNotADenialAndSaysWhy() async throws {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("u.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "C", redirectURIs: [redirect])
        let logged = LogLines()
        let handler = RemoteHandler(
            publicURL: publicURL, allowsWrites: false, clientHosts: nil, store: store,
            fetchClient: { _ in client },
            approve: { _ in MacApprover.answer(scriptOutput: "error:-1713\n", exitStatus: 0) },
            dispatch: { _, _ in nil },
            log: { logged.append($0) }
        )
        let page = String(decoding: await get(handler, "/authorize", authorizeQuery()).body, as: UTF8.self)
        let requestId = try XCTUnwrap(page.range(of: "request=").map { String(page[$0.upperBound...].prefix { $0 != "\"" }) })
        let pairing = try XCTUnwrap(page.range(of: "class=\"code\">").map { String(page[$0.upperBound...].prefix { $0 != "<" }) })
        var location: String?
        for _ in 0 ..< 100 {
            let next = await get(handler, "/authorize/status", ["request": requestId])
            if next.status == 302 { location = next.headers["Location"]; break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let redirectTo = try XCTUnwrap(location.flatMap(URLComponents.init(string:)))
        XCTAssertEqual(redirectTo.queryItems?.first { $0.name == "error" }?.value, "temporarily_unavailable",
                       "a dialog that never showed must not read as Deny")
        XCTAssertEqual(redirectTo.queryItems?.first { $0.name == "state" }?.value, "xyz")
        XCTAssertTrue(store.summaries().isEmpty)

        let lines = logged.all
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasSuffix("approval prompt unavailable: no user interaction allowed (-1713)"), lines[0])
        for text in try lines + [XCTUnwrap(location)] {
            XCTAssertFalse(text.contains(pairing), "the sign-in code must not reach the log or the redirect")
            XCTAssertFalse(text.contains("pip_"), "no token may reach the log or the redirect")
        }
        let again = await get(handler, "/authorize", authorizeQuery())
        XCTAssertEqual(again.status, 429, "an unshowable dialog still holds the one-at-a-time cooldown")
    }

    func testMacApproverMapsTheScriptOutput() {
        XCTAssertEqual(MacApprover.answer(scriptOutput: "code:ABC-123\n", exitStatus: 0), .typed("ABC-123"))
        XCTAssertEqual(MacApprover.answer(scriptOutput: "\n", exitStatus: 0), .declined, "Deny and give-up print nothing")
        XCTAssertEqual(MacApprover.answer(scriptOutput: "error:-1713", exitStatus: 0),
                       .unavailable("no user interaction allowed (-1713)"))
        XCTAssertEqual(MacApprover.answer(scriptOutput: "error:-2700", exitStatus: 0), .unavailable("AppleScript error -2700"))
        XCTAssertEqual(MacApprover.answer(scriptOutput: "", exitStatus: 1), .unavailable("osascript exited with status 1"))
    }

    func testTheDialogNeverShowsTheCode() async throws {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("d.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "C", redirectURIs: [redirect])
        let seen = TypedCode()
        let handler = RemoteHandler(
            publicURL: publicURL, allowsWrites: false, clientHosts: nil, store: store,
            fetchClient: { _ in client },
            approve: { prompt in await seen.set(MacApprover.message(prompt)); return .declined },
            dispatch: { _, _ in nil }
        )
        let page = String(decoding: await get(handler, "/authorize", authorizeQuery()).body, as: UTF8.self)
        let code = try XCTUnwrap(page.range(of: "class=\"code\">").map { String(page[$0.upperBound...].prefix { $0 != "<" }) })
        let shown = await seen.wait()
        let dialog = try XCTUnwrap(shown)
        XCTAssertFalse(dialog.contains(code), "the dialog must not show the code the browser shows")
        XCTAssertTrue(dialog.contains("type the code"))
    }

    func testClientFromAnUntrustedHostIsRefusedBeforeAnyFetch() async {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("h.json").path)
        let fetched = TypedCode()
        let handler = RemoteHandler(
            publicURL: publicURL, allowsWrites: false, store: store,
            fetchClient: { _ in await fetched.set("fetched"); throw ClientMetadataError.invalid("x") },
            approve: { _ in .declined }, dispatch: { _, _ in nil }
        )
        let response = await get(handler, "/authorize", authorizeQuery())
        XCTAssertEqual(response.status, 403)
        let didFetch = await fetched.value
        XCTAssertNil(didFetch)
    }

    func testOtherHostHeaderIsRefused() async {
        let (handler, _) = makeHandler()
        let response = await handler.handle(HTTPRequest(method: "GET", path: "/.well-known/oauth-authorization-server", query: [:],
                                                        headers: ["host": "127.0.0.1:8790"], body: Data()))
        XCTAssertEqual(response.status, 421)
        let ok = await handler.handle(HTTPRequest(method: "GET", path: "/.well-known/oauth-authorization-server", query: [:],
                                                  headers: ["host": "mac.example.net"], body: Data()))
        XCTAssertEqual(ok.status, 200)
    }

    func testConcurrentRefreshIsRefusedWithoutRevoking() async throws {
        let (handler, store) = makeHandler()
        let tokens = try await signIn(handler)
        let refresh = try XCTUnwrap(tokens["refresh_token"] as? String)
        let first = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientId])
        XCTAssertEqual(first.status, 200)
        let racing = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientId])
        XCTAssertEqual(racing.status, 400)
        XCTAssertEqual(store.summaries().count, 1, "a racing refresh within the grace window must not revoke")
    }

    func testLoopbackRedirectMatchesOnAnyPort() async throws {
        let (handler, _) = makeHandler()
        let location = try await authorizeRedirect(handler, redirectURI: "http://localhost:53682/callback")
        XCTAssertEqual(location.port, 53682)
        XCTAssertNotNil(location.queryItems?.first { $0.name == "code" })
    }

    func testUnregisteredRedirectIsRefusedWithoutRedirecting() async {
        let (handler, _) = makeHandler()
        let response = await get(handler, "/authorize", authorizeQuery(redirectURI: "https://evil.example/cb"))
        XCTAssertEqual(response.status, 400)
        XCTAssertNil(response.headers["Location"])
    }

    func testPlainPKCEIsRefused() async {
        let (handler, _) = makeHandler()
        var query = authorizeQuery()
        query["code_challenge_method"] = "plain"
        let response = await get(handler, "/authorize", query)
        XCTAssertEqual(response.status, 400)
    }

    func testWrongResourceIsRefused() async {
        let (handler, _) = makeHandler()
        var query = authorizeQuery()
        query["resource"] = "https://other.example/mcp"
        let response = await get(handler, "/authorize", query)
        XCTAssertEqual(response.status, 400)
    }

    func testOnlyOneSignInWaitsAtATime() async {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("g.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "C", redirectURIs: [redirect])
        let handler = RemoteHandler(
            publicURL: publicURL, allowsWrites: false, clientHosts: nil, store: store,
            fetchClient: { _ in client },
            approve: { _ in try? await Task.sleep(nanoseconds: 5_000_000_000); return .declined },
            dispatch: { _, _ in nil }
        )
        let first = await get(handler, "/authorize", authorizeQuery())
        XCTAssertEqual(first.status, 200)
        let second = await get(handler, "/authorize", authorizeQuery())
        XCTAssertEqual(second.status, 429)
    }

    // MARK: Token endpoint

    func testCodeIsSingleUseAndNeedsTheVerifier() async throws {
        let (handler, _) = makeHandler()
        let location = try await authorizeRedirect(handler)
        let code = try XCTUnwrap(location.queryItems?.first { $0.name == "code" }?.value)
        let form = ["grant_type": "authorization_code", "code": code, "client_id": clientId, "redirect_uri": redirect]

        var wrong = form
        wrong["code_verifier"] = String(repeating: "w", count: 64)
        let bad = await post(handler, "/token", form: wrong)
        XCTAssertEqual(try json(bad)["error"] as? String, "invalid_grant")

        // The failed attempt burned the code: the right verifier is now too late.
        var right = form
        right["code_verifier"] = verifier
        let replay = await post(handler, "/token", form: right)
        XCTAssertEqual(try json(replay)["error"] as? String, "invalid_grant")
    }

    func testRefreshRotatesAndReuseRevokesTheGrant() async throws {
        let (handler, store) = makeHandler()
        let first = try await signIn(handler)
        let refresh1 = try XCTUnwrap(first["refresh_token"] as? String)

        let second = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh1, "client_id": clientId])
        XCTAssertEqual(second.status, 200)
        let access2 = try XCTUnwrap(try json(second)["access_token"] as? String)
        let old = await mcpCall(handler, token: first["access_token"] as? String, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(old.status, 401, "rotated-out access token still works")

        // Rotate once more, so refresh1 is no longer the token a racing refresh could hold.
        let refresh2 = try XCTUnwrap(try json(second)["refresh_token"] as? String)
        let third = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh2, "client_id": clientId])
        XCTAssertEqual(third.status, 200)
        let access3 = try XCTUnwrap(try json(third)["access_token"] as? String)

        let reuse = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh1, "client_id": clientId])
        XCTAssertEqual(try json(reuse)["error"] as? String, "invalid_grant")
        XCTAssertTrue(store.summaries().isEmpty, "refresh reuse must revoke the grant")
        _ = access2
        let afterRevoke = await mcpCall(handler, token: access3, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(afterRevoke.status, 401)
    }

    func testRevokeCutsOffTheClient() async throws {
        let (handler, store) = makeHandler()
        let access = try await accessToken(handler)
        XCTAssertEqual(try store.revoke(id: nil), 1)
        let response = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(response.status, 401)
    }

    func testExpiredAccessTokenIsRejected() throws {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("e.json").path)
        let issued = try store.issue(clientId: clientId, clientName: "C", resource: "r", now: Date(timeIntervalSinceNow: -7200))
        XCTAssertNil(store.authorize(accessToken: issued.accessToken, resource: "r"))
        XCTAssertNotNil(store.authorize(accessToken: issued.accessToken, resource: "r", now: Date(timeIntervalSinceNow: -7000)))
    }

    func testGrantFileHoldsNoTokensAndIsPrivate() throws {
        let path = dir.appendingPathComponent("p.json").path
        let store = RemoteGrantStore(path: path)
        let issued = try store.issue(clientId: clientId, clientName: "C", resource: "r")
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertFalse(text.contains(issued.accessToken))
        XCTAssertFalse(text.contains(issued.refreshToken))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    // MARK: MCP endpoint

    func testMissingTokenGets401WithResourceMetadata() async {
        let (handler, _) = makeHandler()
        let response = await mcpCall(handler, token: nil, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(response.status, 401)
        XCTAssertEqual(
            response.headers["WWW-Authenticate"],
            "Bearer resource_metadata=\"\(publicURL)/.well-known/oauth-protected-resource/mcp\", scope=\"pippin\""
        )
        let bogus = await mcpCall(handler, token: "pip_at_forged", body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#) // pragma: allowlist secret
        XCTAssertEqual(bogus.status, 401)
    }

    func testBrowserOriginIsRejected() async throws {
        let (handler, _) = makeHandler()
        let access = try await accessToken(handler)
        let response = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
                                     headers: ["origin": "https://evil.example"])
        XCTAssertEqual(response.status, 403)
    }

    func testStatelessHeadersMustMatchTheBody() async throws {
        let (handler, _) = makeHandler()
        let access = try await accessToken(handler)
        let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        let good = await mcpCall(handler, token: access, body: body,
                                 headers: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/list"])
        XCTAssertEqual(good.status, 200)
        let bad = await mcpCall(handler, token: access, body: body,
                                headers: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call"])
        XCTAssertEqual(bad.status, 400)
        XCTAssertEqual(try (json(bad)["error"] as? [String: Any])?["code"] as? Int, -32020)
    }

    func testLegacyClientWithoutMethodHeadersWorks() async throws {
        let (handler, _) = makeHandler()
        let access = try await accessToken(handler)
        let initialize = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}"#)
        XCTAssertEqual(initialize.status, 200)
        let notification = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                                         headers: ["mcp-protocol-version": "2025-11-25"])
        XCTAssertEqual(notification.status, 202)
    }

    func testStatelessUnknownMethodIs404AndMetaNeedsTheHeader() async throws {
        let (handler, _) = makeHandler()
        let access = try await accessToken(handler)
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let unknown = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"bogus/x","params":{\#(meta)}}"#,
                                    headers: ["mcp-protocol-version": "2026-07-28", "mcp-method": "bogus/x"])
        XCTAssertEqual(unknown.status, 404)
        let noHeader = await mcpCall(handler, token: access, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(meta)}}"#)
        XCTAssertEqual(noHeader.status, 400)
    }

    func testGetOnMCPIsNotAllowed() async {
        let (handler, _) = makeHandler()
        let response = await get(handler, "/mcp")
        XCTAssertEqual(response.status, 405)
    }
}

final class RemotePartsTests: XCTestCase {
    func testAChunkSizeNoBodyCouldHaveIsRefusedAndDoesNotCrash() {
        for size in ["7fffffffffffffff", "7ffffffffffffffd", "7ffffffffffffffe", "ffffffffffffffff", "-1", "100001"] {
            guard case .failed = HTTPListener.decodeChunked(Data("1\r\nA\r\n\(size)\r\nxx".utf8)) else {
                return XCTFail("size \(size) must be refused")
            }
        }
        guard case let .done(body) = HTTPListener.decodeChunked(Data("1\r\nA\r\n2\r\nBC\r\n0\r\n\r\n".utf8)) else { return XCTFail("a good body") }
        XCTAssertEqual(body, Data("ABC".utf8))
    }

    // MARK: HTTP parsing

    func testParsesContentLengthBody() {
        let raw = Data("POST /token?x=1 HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello".utf8)
        guard case let .complete(request) = HTTPListener.parse(raw) else { return XCTFail("not parsed") }
        XCTAssertEqual(request.path, "/token")
        XCTAssertEqual(request.query["x"], "1")
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello")
    }

    func testWaitsForTheRestOfTheBody() {
        let raw = Data("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 10\r\n\r\nhello".utf8)
        guard case .needMore = HTTPListener.parse(raw) else { return XCTFail("should wait") }
    }

    func testDecodesChunkedBody() {
        let raw = Data("POST /mcp HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        guard case let .complete(request) = HTTPListener.parse(raw) else { return XCTFail("not parsed") }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello world")
    }

    func testRejectsOversizeAndAmbiguousRequests() {
        let noHost = Data("GET / HTTP/1.1\r\n\r\n".utf8)
        guard case .failed(.badRequest) = HTTPListener.parse(noHost) else { return XCTFail("missing Host accepted") }
        let big = Data("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: \(HTTPListener.maxBodyBytes + 1)\r\n\r\n".utf8)
        guard case .failed(.tooLarge) = HTTPListener.parse(big) else { return XCTFail("oversize accepted") }
        let smuggle = Data("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".utf8)
        guard case .failed(.badRequest) = HTTPListener.parse(smuggle) else { return XCTFail("CL+TE accepted") }
        let twoAuth = Data("GET / HTTP/1.1\r\nAuthorization: a\r\nAuthorization: b\r\n\r\n".utf8)
        guard case .failed(.badRequest) = HTTPListener.parse(twoAuth) else { return XCTFail("duplicate auth accepted") }
    }

    func testSerializedHeadersCannotBeSplit() {
        let data = HTTPListener.serialize(HTTPResponse(status: 302, headers: ["Location": "https://a\r\nSet-Cookie: x"]))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("\r\nSet-Cookie"))
    }

    // MARK: Client metadata

    func testClientIdMustBeAPublicHTTPSURL() {
        for bad in ["http://client.example.com/m", "https://localhost/m", "https://127.0.0.1/m", "https://[::1]/m",
                    "https://printer.local/m", "https://client.example.com:8443/m", "https://client.example.com/", "https://intranet/m"] {
            XCTAssertThrowsError(try ClientMetadataFetcher.validate(bad), bad)
        }
        XCTAssertNoThrow(try ClientMetadataFetcher.validate("https://claude.ai/oauth/claude-code-client-metadata"))
    }

    func testPrivateAddressesAreNotPublic() {
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([10, 0, 0, 1]))
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([100, 101, 2, 3]))
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([192, 168, 1, 8]))
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([169, 254, 169, 254]))
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([172, 20, 0, 1]))
        XCTAssertFalse(ClientMetadataFetcher.isPublicV4([127, 0, 0, 1]))
        XCTAssertTrue(ClientMetadataFetcher.isPublicV4([160, 79, 104, 10]))
    }

    func testDocumentMustNameItself() throws {
        let id = "https://client.example.com/m.json"
        let good = Data(#"{"client_id":"https://client.example.com/m.json","client_name":"Bad\nName\u0007","redirect_uris":["https://c.example/cb"]}"#.utf8)
        let parsed = try ClientMetadata.parse(good, clientId: id)
        XCTAssertEqual(parsed.clientName, "BadName")
        let other = Data(#"{"client_id":"https://evil.example/m.json","redirect_uris":["https://c/cb"]}"#.utf8)
        XCTAssertThrowsError(try ClientMetadata.parse(other, clientId: id))
        let confidential = Data(#"{"client_id":"https://client.example.com/m.json","redirect_uris":["https://c/cb"],"token_endpoint_auth_method":"client_secret_basic"}"#.utf8)
        XCTAssertThrowsError(try ClientMetadata.parse(confidential, clientId: id))
    }

    func testApprovalMessageNamesAccessAndWarnsOnLoopback() {
        let web = MacApprover.message(ApprovalPrompt(clientName: "Claude", clientHost: "claude.ai", redirectHost: "claude.ai", allowsWrites: false))
        XCTAssertTrue(web.contains("read (not change)"))
        XCTAssertTrue(web.contains("returns to claude.ai"))
        let local = MacApprover.message(ApprovalPrompt(clientName: "Claude Code", clientHost: "claude.ai", redirectHost: "localhost", allowsWrites: true))
        XCTAssertTrue(local.contains("read and change"))
        XCTAssertTrue(local.contains("not to a website"))
    }

    func testCodeComparisonIgnoresCaseSpacesAndDashes() {
        XCTAssertTrue(RemoteHandler.sameCode("abc def", "ABC-DEF"))
        XCTAssertFalse(RemoteHandler.sameCode("ABC-DEG", "ABC-DEF"))
        XCTAssertFalse(RemoteHandler.sameCode("", "ABC-DEF"))
    }

    func testRedirectURIsMustBeHTTPSOrLoopback() {
        let id = "https://client.example.com/m.json"
        let plain = Data(#"{"client_id":"https://client.example.com/m.json","redirect_uris":["http://evil.example/cb"]}"#.utf8)
        XCTAssertThrowsError(try ClientMetadata.parse(plain, clientId: id))
        let loopback = Data(#"{"client_id":"https://client.example.com/m.json","redirect_uris":["http://localhost/cb","https://c.example/cb"]}"#.utf8)
        XCTAssertNoThrow(try ClientMetadata.parse(loopback, clientId: id))
    }
}
