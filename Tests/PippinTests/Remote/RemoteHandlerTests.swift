@testable import PippinLib
import XCTest

final class RemoteHandlerTests: XCTestCase {
    private var dir: URL!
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

    private func makeHandler(approve: Bool = true, allowsWrites: Bool = false) -> (RemoteHandler, RemoteGrantStore) {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("grants.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "Test Client", redirectURIs: [redirect, "http://localhost/callback"])
        let handler = RemoteHandler(
            publicURL: publicURL + "/",
            allowsWrites: allowsWrites,
            store: store,
            fetchClient: { [clientId] id in
                guard id == clientId else { throw ClientMetadataError.invalid("unknown") }
                return client
            },
            approve: { _ in approve },
            dispatch: { request in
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
        XCTAssertEqual((try json(response)["error"] as? [String: Any])?["code"] as? Int, JSONRPCError.invalidParams)
    }

    func testDeniedSignInRedirectsWithAccessDenied() async throws {
        let (handler, store) = makeHandler(approve: false)
        let location = try await authorizeRedirect(handler)
        XCTAssertEqual(location.queryItems?.first { $0.name == "error" }?.value, "access_denied")
        XCTAssertEqual(location.queryItems?.first { $0.name == "state" }?.value, "xyz")
        XCTAssertTrue(store.summaries().isEmpty)
    }

    func testLoopbackRedirectMatchesOnAnyPort() async throws {
        let (handler, _) = makeHandler()
        let location = try await authorizeRedirect(handler, redirectURI: "http://localhost:53682/callback")
        XCTAssertEqual(location.port, 53682)
        XCTAssertNotNil(location.queryItems?.first { $0.name == "code" })
    }

    func testUnregisteredRedirectIsRefusedWithoutRedirecting() async throws {
        let (handler, _) = makeHandler()
        let response = await get(handler, "/authorize", authorizeQuery(redirectURI: "https://evil.example/cb"))
        XCTAssertEqual(response.status, 400)
        XCTAssertNil(response.headers["Location"])
    }

    func testPlainPKCEIsRefused() async throws {
        let (handler, _) = makeHandler()
        var query = authorizeQuery()
        query["code_challenge_method"] = "plain"
        let response = await get(handler, "/authorize", query)
        XCTAssertEqual(response.status, 400)
    }

    func testWrongResourceIsRefused() async throws {
        let (handler, _) = makeHandler()
        var query = authorizeQuery()
        query["resource"] = "https://other.example/mcp"
        let response = await get(handler, "/authorize", query)
        XCTAssertEqual(response.status, 400)
    }

    func testOnlyOneSignInWaitsAtATime() async throws {
        let store = RemoteGrantStore(path: dir.appendingPathComponent("g.json").path)
        let client = ClientMetadata(clientId: clientId, clientName: "C", redirectURIs: [redirect])
        let handler = RemoteHandler(
            publicURL: publicURL, allowsWrites: false, store: store,
            fetchClient: { _ in client },
            approve: { _ in try? await Task.sleep(nanoseconds: 5_000_000_000); return false },
            dispatch: { _ in nil }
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

        let reuse = await post(handler, "/token", form: ["grant_type": "refresh_token", "refresh_token": refresh1, "client_id": clientId])
        XCTAssertEqual(try json(reuse)["error"] as? String, "invalid_grant")
        XCTAssertTrue(store.summaries().isEmpty, "refresh reuse must revoke the grant")
        let afterRevoke = await mcpCall(handler, token: access2, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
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

    func testMissingTokenGets401WithResourceMetadata() async throws {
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
        XCTAssertEqual((try json(bad)["error"] as? [String: Any])?["code"] as? Int, -32020)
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

    func testGetOnMCPIsNotAllowed() async {
        let (handler, _) = makeHandler()
        let response = await get(handler, "/mcp")
        XCTAssertEqual(response.status, 405)
    }
}

final class RemotePartsTests: XCTestCase {
    // MARK: HTTP parsing

    func testParsesContentLengthBody() throws {
        let raw = Data("POST /token?x=1 HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello".utf8)
        guard case let .complete(request) = HTTPListener.parse(raw) else { return XCTFail("not parsed") }
        XCTAssertEqual(request.path, "/token")
        XCTAssertEqual(request.query["x"], "1")
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello")
    }

    func testWaitsForTheRestOfTheBody() {
        let raw = Data("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nhello".utf8)
        guard case .needMore = HTTPListener.parse(raw) else { return XCTFail("should wait") }
    }

    func testDecodesChunkedBody() throws {
        let raw = Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        guard case let .complete(request) = HTTPListener.parse(raw) else { return XCTFail("not parsed") }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello world")
    }

    func testRejectsOversizeAndAmbiguousRequests() {
        let big = Data("POST / HTTP/1.1\r\nContent-Length: \(HTTPListener.maxBodyBytes + 1)\r\n\r\n".utf8)
        guard case .failed(.tooLarge) = HTTPListener.parse(big) else { return XCTFail("oversize accepted") }
        let smuggle = Data("POST / HTTP/1.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".utf8)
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
                    "https://printer.local/m", "https://client.example.com:8443/m", "https://client.example.com/", "https://intranet/m"]
        {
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
        let good = Data(#"{"client_id":"https://client.example.com/m.json","client_name":"Bad\nName\u0007","redirect_uris":["https://c/cb"]}"#.utf8)
        let parsed = try ClientMetadata.parse(good, clientId: id)
        XCTAssertEqual(parsed.clientName, "BadName")
        let other = Data(#"{"client_id":"https://evil.example/m.json","redirect_uris":["https://c/cb"]}"#.utf8)
        XCTAssertThrowsError(try ClientMetadata.parse(other, clientId: id))
        let confidential = Data(#"{"client_id":"https://client.example.com/m.json","redirect_uris":["https://c/cb"],"token_endpoint_auth_method":"client_secret_basic"}"#.utf8)
        XCTAssertThrowsError(try ClientMetadata.parse(confidential, clientId: id))
    }

    func testApprovalMessageShowsTheCodeAndAccess() {
        let prompt = ApprovalPrompt(clientName: "Claude", clientHost: "claude.ai", redirectHost: "claude.ai", pairingCode: "ABC-DEF", allowsWrites: false)
        let text = MacApprover.message(prompt)
        XCTAssertTrue(text.contains("ABC-DEF"))
        XCTAssertTrue(text.contains("read (not change)"))
    }
}
