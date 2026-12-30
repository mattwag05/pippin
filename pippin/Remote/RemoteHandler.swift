import CryptoKit
import Foundation

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    /// Lowercased names.
    let headers: [String: String]
    let body: Data
}

struct HTTPResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return HTTPResponse(status: status, headers: headers.merging(["Content-Type": "application/json"]) { $1 }, body: body)
    }

    static func html(_ status: Int, _ html: String, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers.merging([
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'",
            "X-Frame-Options": "DENY",
            "Referrer-Policy": "no-referrer",
            "Cache-Control": "no-store",
        ]) { $1 }, body: Data(html.utf8))
    }

    static func redirect(_ location: String) -> HTTPResponse {
        HTTPResponse(status: 302, headers: ["Location": location, "Cache-Control": "no-store"])
    }
}

/// The Mac owner's answer to the approval dialog.
enum ApprovalAnswer: Sendable, Equatable {
    /// They typed this into the dialog.
    case typed(String)
    /// They clicked Deny, or let the dialog give up.
    case declined
    /// The dialog could not be shown (for example a background launch gets
    /// AppleScript error -1713), so nobody refused anything.
    case unavailable(String)
}

/// What the Mac's owner is asked to approve.
struct ApprovalPrompt: Sendable, Equatable {
    let clientName: String
    let clientHost: String
    let redirectHost: String
    let allowsWrites: Bool
}

/// How much one caller may ask for. Counted in memory: a restart starts afresh.
struct CallerThrottle {
    static let limit = SafetyPolicy.Limit(max: 240, perSeconds: 60)
    static let atOnce = 16

    private let ceilings: [String: Int]

    private let invalid: Bool
    init(ceilings: [String: Int]? = nil, json: String = ProcessInfo.processInfo.environment["PIPPIN_AGENT_RATES"] ?? "{}") {
        let values = try? JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        invalid = ceilings == nil && values == nil
        self.ceilings = ceilings ?? values?.mapValues { value in guard case let .int(n) = value else { return 0 }; return Int(n) } ?? [:]
    }

    var hasInvalidRates: Bool { invalid || ceilings.values.contains { $0 <= 0 } }

    private var starts: [String: [Date]] = [:]
    private var running: [String: Int] = [:]

    /// Why this request must wait, or nil after counting it in.
    mutating func begin(_ caller: String, tool: String?, now: Date, cost: Int = 1) -> SafetyError? {
        let maximum = caller.hasPrefix("agent:") ? ceilings[String(caller.dropFirst(6))] : nil
        if caller.hasPrefix("agent:"), invalid || (maximum ?? 1) <= 0 { return .invalidAgentRates }
        let limit = SafetyPolicy.Limit(max: max(1, maximum ?? Self.limit.max), perSeconds: 60)
        let cutoff = now - TimeInterval(limit.perSeconds)
        let recent = (starts[caller] ?? []).filter { $0 > cutoff }
        starts[caller] = recent
        let charge = max(1, cost)
        guard charge <= limit.max else { return .rateLimited(tool: "Split the batch", limit: limit, retryAfter: 60) }
        guard recent.count <= limit.max - charge else {
            let wait = recent[recent.count + charge - limit.max - 1].timeIntervalSince(cutoff)
            return .rateLimited(tool: "This caller", limit: limit, retryAfter: max(1, Int(wait.rounded(.up))))
        }
        if tool != nil {
            guard running[caller, default: 0] < Self.atOnce else { return .tooManyAtOnce(limit: Self.atOnce) }
            running[caller, default: 0] += 1
        }
        starts[caller] = recent + Array(repeating: now, count: charge)
        return nil
    }

    mutating func end(_ caller: String) {
        let left = running[caller, default: 1] - 1
        running[caller] = left > 0 ? left : nil
    }
}

/// Who a request's token belongs to, and a way to ask again later whether that
/// token still carries the same access.
struct RemoteCaller: Sendable {
    let identity: CallerIdentity
    let stillAuthorized: @Sendable () -> Bool
}

/// Serves `pippin mcp-server --http`: OAuth 2.1 authorization server, protected
/// resource metadata and the MCP endpoint, all behind one public base URL.
///
/// Authorization needs the owner to type, into a dialog on this Mac, the code
/// the browser page shows. A stranger who finds the URL sees the code but not
/// the dialog, and the owner sees the dialog but not the stranger's code, so a
/// stranger can at most raise a dialog (one at a time, with a cooldown).
actor RemoteHandler {
    /// Shows the dialog and returns the person's answer.
    typealias Approver = @Sendable (ApprovalPrompt) async -> ApprovalAnswer
    typealias Dispatch = @Sendable (JSONRPCRequest, RemoteCaller) async -> JSONRPCResponse?
    /// Runs a request for an agent that presented its own token, under its grant.
    typealias AgentDispatch = @Sendable (JSONRPCRequest, AgentAccess, RemoteCaller) async -> JSONRPCResponse?

    let issuer: String
    let resource: String
    let allowsWrites: Bool
    let clientHosts: [String]?
    /// False serves no OAuth endpoints at all: only agent tokens get in, and
    /// nobody on the network can raise a sign-in dialog on this Mac.
    let oauthEnabled: Bool
    private let store: RemoteGrantStore
    private let agents: AgentTokenStore?
    private let agentDispatch: AgentDispatch?
    private let fetchClient: ClientMetadataFetcher.Fetch
    private let approve: Approver
    private let dispatch: Dispatch
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void

    static let approvalTimeout: TimeInterval = 180
    static let cooldownAfterFailure: TimeInterval = 30
    /// Client metadata hosts trusted by default: Claude's apps publish theirs there.
    static let defaultClientHosts = ["claude.ai", "claude.com"]
    static let codeLifetime: TimeInterval = 60

    private struct Pending {
        let client: ClientMetadata
        let redirectURI: String
        let state: String?
        let codeChallenge: String
        let pairingCode: String
        let created: Date
        var decision: Decision?
    }

    private enum Decision: Equatable {
        case approved
        case denied
        /// The dialog never reached the person, so nobody said no.
        case unavailable(String)
    }

    private struct IssuedCode {
        let clientId: String
        let clientName: String
        let redirectURI: String
        let codeChallenge: String
        let expires: Date
    }

    private var pending: [String: Pending] = [:]
    private var codes: [String: IssuedCode] = [:]
    private var cooldownUntil = Date.distantPast
    private var throttle = CallerThrottle()
    /// Tool calls being answered, so a client can cancel its own.
    private var inFlight: [CallKey: [UUID: Task<JSONRPCResponse?, Never>]] = [:]
    /// Wrong tokens in the last minute, and how many refusals are being held back.
    private var wrongTokens: [Date] = []
    private var heldRefusals = 0

    private struct CallKey: Hashable {
        let caller: String
        let id: JSONRPCID
    }

    /// Set while a client document is being fetched, so parallel requests
    /// cannot fan out fetches before the one-at-a-time gate.
    private var reserved = false

    init(
        publicURL: String,
        allowsWrites: Bool,
        clientHosts: [String]? = RemoteHandler.defaultClientHosts,
        store: RemoteGrantStore,
        oauthEnabled: Bool = true,
        agents: AgentTokenStore? = nil,
        agentDispatch: AgentDispatch? = nil,
        fetchClient: @escaping ClientMetadataFetcher.Fetch = ClientMetadataFetcher.live,
        approve: @escaping Approver,
        dispatch: @escaping Dispatch,
        now: @escaping @Sendable () -> Date = { Date() },
        log: @escaping @Sendable (String) -> Void = { MCPStdioWriter.log($0) }
    ) {
        issuer = publicURL.hasSuffix("/") ? String(publicURL.dropLast()) : publicURL
        resource = issuer + "/mcp"
        self.allowsWrites = allowsWrites
        self.clientHosts = clientHosts
        self.store = store
        self.oauthEnabled = oauthEnabled
        self.agents = agentDispatch == nil ? nil : agents
        self.agentDispatch = agentDispatch
        self.fetchClient = fetchClient
        self.approve = approve
        self.dispatch = dispatch
        self.now = now
        self.log = log
    }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        // Only the tunnel's public name reaches this server legitimately; a web
        // page aiming at 127.0.0.1 or a rebound DNS name carries another Host.
        if let host = request.headers["host"], !Self.hostMatches(host, issuer: issuer) {
            return HTTPResponse(status: 421)
        }
        // Tailscale marks what came in from the public internet. Pippin is for
        // this Mac and the tailnet only, whatever else publishes its port.
        guard request.headers["tailscale-funnel-request"] == nil else {
            return .json(403, ["error": "pippin does not answer requests from the public internet"])
        }
        if !oauthEnabled, request.path != "/mcp" {
            return HTTPResponse(status: 404)
        }
        switch (request.method, request.path) {
        case ("GET", "/.well-known/oauth-protected-resource"), ("GET", "/.well-known/oauth-protected-resource/mcp"):
            return .json(200, [
                "resource": resource,
                "authorization_servers": [issuer],
                "bearer_methods_supported": ["header"],
                "scopes_supported": ["pippin"],
                "resource_name": "pippin",
            ])
        case ("GET", "/.well-known/oauth-authorization-server"), ("GET", "/.well-known/oauth-authorization-server/mcp"):
            return .json(200, [
                "issuer": issuer,
                "authorization_endpoint": issuer + "/authorize",
                "token_endpoint": issuer + "/token",
                "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["none"],
                "client_id_metadata_document_supported": true,
                "authorization_response_iss_parameter_supported": true,
                "scopes_supported": ["pippin"],
            ])
        case ("GET", "/authorize"):
            return await authorize(request.query)
        case ("GET", "/authorize/status"):
            return authorizeStatus(request.query["request"] ?? "")
        case ("POST", "/token"):
            return token(request)
        case ("POST", "/mcp"):
            return await mcp(request)
        case (_, "/mcp"):
            return HTTPResponse(status: 405, headers: ["Allow": "POST"])
        default:
            return HTTPResponse(status: 404)
        }
    }

    // MARK: Authorization endpoint

    private func authorize(_ q: [String: String]) async -> HTTPResponse {
        // Until client_id and redirect_uri check out, errors go to the browser,
        // never to an unverified redirect (RFC 6749 §4.1.2.1).
        guard q["response_type"] == "code" else { return errorPage("response_type must be code.") }
        guard q["code_challenge_method"] == "S256", let challenge = q["code_challenge"],
              (43 ... 128).contains(challenge.count)
        else { return errorPage("PKCE with S256 is required.") }
        guard let clientId = q["client_id"], let redirectURI = q["redirect_uri"] else {
            return errorPage("client_id and redirect_uri are required.")
        }
        if let asked = q["resource"], !matchesResource(asked) {
            return errorPage("This server only issues tokens for \(resource).")
        }
        let clientHost = URLComponents(string: clientId)?.host ?? ""
        if let clientHosts, !clientHosts.contains(clientHost) {
            return errorPage("This server only accepts sign-ins from \(clientHosts.joined(separator: ", ")). Its owner can allow more with --client-hosts.", status: 403)
        }
        // Gate before any outbound fetch, and hold the slot across the await.
        guard gateOpen() else {
            return errorPage("Another sign-in is waiting for approval on the Mac. Try again in a minute.", status: 429)
        }
        reserved = true
        let client: ClientMetadata
        do { client = try await fetchClient(clientId) } catch {
            reserved = false
            return errorPage("\(error)")
        }
        reserved = false
        guard client.allows(redirectURI: redirectURI) else {
            return errorPage("redirect_uri is not registered for this client.")
        }
        guard gateOpen() else {
            return errorPage("Another sign-in is waiting for approval on the Mac. Try again in a minute.", status: 429)
        }
        let current = now()

        let requestId = RemoteGrantStore.newToken(prefix: "")
        let pairing = Self.pairingCode()
        pending[requestId] = Pending(
            client: client, redirectURI: redirectURI, state: q["state"], codeChallenge: challenge,
            pairingCode: pairing, created: current, decision: nil
        )
        let prompt = ApprovalPrompt(
            clientName: client.clientName,
            clientHost: clientHost,
            redirectHost: URLComponents(string: redirectURI)?.host ?? redirectURI,
            allowsWrites: allowsWrites
        )
        let approve = approve
        Task { [weak self] in
            let decision: Decision = switch await approve(prompt) {
            case let .typed(typed): Self.sameCode(typed, pairing) ? .approved : .denied
            case .declined: .denied
            case let .unavailable(reason): .unavailable(reason)
            }
            await self?.decide(requestId, decision)
        }
        return waitingPage(requestId: requestId, pairing: pairing, clientName: client.clientName)
    }

    private func gateOpen() -> Bool {
        let current = now()
        pending = pending.filter { current.timeIntervalSince($0.value.created) < Self.approvalTimeout }
        return pending.isEmpty && !reserved && current >= cooldownUntil
    }

    private func decide(_ requestId: String, _ decision: Decision) {
        guard pending[requestId] != nil else { return }
        pending[requestId]?.decision = decision
        let outcome = switch decision {
        case .approved: "approved"
        case .denied: "not approved"
        case let .unavailable(reason): "approval prompt unavailable: \(reason)"
        }
        log("remote sign-in from \(pending[requestId]?.client.clientId ?? "?"): \(outcome)")
        // Still one dialog attempt at a time: a launch that cannot show dialogs
        // must not let a stranger retry without pause.
        if decision != .approved { cooldownUntil = now() + Self.cooldownAfterFailure }
    }

    /// Case, spaces and dashes don't matter; one typo means start over.
    static func sameCode(_ typed: String, _ code: String) -> Bool {
        let norm: (String) -> [UInt8] = { Array($0.uppercased().filter { $0.isLetter || $0.isNumber }.utf8) }
        let (a, b) = (norm(typed), norm(code))
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func authorizeStatus(_ requestId: String) -> HTTPResponse {
        guard let entry = pending[requestId] else { return errorPage("This sign-in request expired. Start again from your app.") }
        if entry.decision == nil, now().timeIntervalSince(entry.created) < Self.approvalTimeout {
            return waitingPage(requestId: requestId, pairing: entry.pairingCode, clientName: entry.client.clientName)
        }
        pending[requestId] = nil
        if entry.decision == nil { cooldownUntil = now() + Self.cooldownAfterFailure }
        if case .unavailable = entry.decision {
            return .redirect(Self.appending(entry.redirectURI, [
                "error": "temporarily_unavailable",
                "error_description": "pippin could not show its approval dialog on the Mac.",
                "state": entry.state, "iss": issuer,
            ]))
        }
        guard entry.decision == .approved else {
            return .redirect(Self.appending(entry.redirectURI, ["error": "access_denied", "state": entry.state, "iss": issuer]))
        }
        let code = RemoteGrantStore.newToken(prefix: "pip_ac_")
        codes[RemoteGrantStore.hash(code)] = IssuedCode(
            clientId: entry.client.clientId, clientName: entry.client.clientName, redirectURI: entry.redirectURI,
            codeChallenge: entry.codeChallenge, expires: now() + Self.codeLifetime
        )
        return .redirect(Self.appending(entry.redirectURI, ["code": code, "state": entry.state, "iss": issuer]))
    }

    // MARK: Token endpoint

    private func token(_ request: HTTPRequest) -> HTTPResponse {
        let form = Self.parseForm(request.body)
        let noStore = ["Cache-Control": "no-store", "Pragma": "no-cache"]
        func fail(_ error: String, _ status: Int = 400) -> HTTPResponse {
            .json(status, ["error": error], headers: noStore)
        }
        guard let clientId = form["client_id"] else { return fail("invalid_client", 401) }
        if let asked = form["resource"], !matchesResource(asked) { return fail("invalid_target") }

        let issued: IssuedTokens
        switch form["grant_type"] {
        case "authorization_code":
            guard let code = form["code"], let verifier = form["code_verifier"] else { return fail("invalid_request") }
            codes = codes.filter { $0.value.expires > now() }
            // Single use: removed before any check, so a replay always fails.
            guard let entry = codes.removeValue(forKey: RemoteGrantStore.hash(code)),
                  entry.clientId == clientId,
                  entry.redirectURI == form["redirect_uri"],
                  Self.s256(verifier) == entry.codeChallenge
            else { return fail("invalid_grant") }
            guard let tokens = try? store.issue(clientId: clientId, clientName: entry.clientName, resource: resource, now: now()) else {
                return fail("server_error", 500)
            }
            issued = tokens
        case "refresh_token":
            guard let refresh = form["refresh_token"] else { return fail("invalid_request") }
            guard let tokens = try? store.refresh(refresh, clientId: clientId, resource: resource, now: now()) else {
                return fail("invalid_grant")
            }
            issued = tokens
        default:
            return fail("unsupported_grant_type")
        }
        return .json(200, [
            "access_token": issued.accessToken,
            "token_type": "Bearer",
            "expires_in": issued.expiresIn,
            "refresh_token": issued.refreshToken,
            "scope": "pippin",
        ], headers: noStore)
    }

    // MARK: MCP endpoint

    private func mcp(_ request: HTTPRequest) async -> HTTPResponse {
        // Browsers send Origin; nothing legitimate calls this from a web page.
        if let origin = request.headers["origin"], origin != issuer {
            return .json(403, ["error": "origin not allowed"])
        }
        let auth = request.headers["authorization"]
        let presented = auth.flatMap { $0.lowercased().hasPrefix("bearer ") ? String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) : nil }
        func unauthorized(_ description: String? = nil) -> HTTPResponse {
            var params: [String] = []
            if oauthEnabled {
                params += ["resource_metadata=\"\(issuer)/.well-known/oauth-protected-resource/mcp\"", "scope=\"pippin\""]
            }
            if auth != nil { params.append("error=\"invalid_token\"") }
            if let description { params.append("error_description=\"\(description)\"") }
            var body: [String: Any] = ["error": "invalid_token"]
            if let description { body["error_description"] = description }
            let challenge = params.isEmpty ? "Bearer" : "Bearer " + params.joined(separator: ", ")
            return .json(401, body, headers: ["WWW-Authenticate": challenge])
        }
        var agent: AgentAccess?
        let caller: RemoteCaller
        if let presented, presented.hasPrefix(AgentTokenStore.tokenPrefix), let agents {
            switch agents.authorize(token: presented, now: now()) {
            case let .success(access):
                agent = access
                let now = now
                var identity = CallerIdentity.agent(access.name, scope: access.scope)
                identity.generation = RemoteGrantStore.hash(presented).sha256Hex
                caller = RemoteCaller(identity: identity) {
                    agents.authorize(token: presented, now: now()) == .success(access)
                }
            case let .failure(.expired(name)):
                log("agent \(name): token expired; run `pippin remote agent rotate \(name)`")
                return await slowed(unauthorized("token expired"))
            case .failure(.unknown):
                log("agent token not recognized (revoked, rotated or never issued)")
                return await slowed(unauthorized())
            }
        } else {
            guard oauthEnabled, let presented, let grant = store.authorize(accessToken: presented, resource: resource, now: now()) else {
                // Asking without a token is how a client finds the sign-in page.
                return auth == nil ? unauthorized() : await slowed(unauthorized())
            }
            let (store, resource, now) = (store, resource, now)
            caller = RemoteCaller(identity: .oauth(grantId: grant.id, clientName: grant.clientName)) {
                store.authorize(accessToken: presented, resource: resource, now: now())?.id == grant.id
            }
        }

        guard let rpc = try? JSONDecoder().decode(JSONRPCRequest.self, from: request.body) else {
            return rpcError(400, .null, JSONRPCError.parseError, "Body must be one JSON-RPC request")
        }
        let id = rpc.id ?? .null
        let headerVersion = request.headers["mcp-protocol-version"]
        let metaVersion = rpc.params?["_meta"]?["io.modelcontextprotocol/protocolVersion"]?.stringValue
        if headerVersion == nil, metaVersion != nil {
            return rpcError(400, id, JSONRPCError.headerMismatch, "MCP-Protocol-Version header is required")
        }
        if let headerVersion {
            guard mcpSupportedVersions.contains(headerVersion) else {
                return rpcError(400, id, JSONRPCError.unsupportedProtocolVersion, "Unsupported protocol version", data: .object([
                    "supported": .array(mcpSupportedVersions.map { .string($0) }), "requested": .string(headerVersion),
                ]))
            }
            let stateless = headerVersion == mcpSupportedVersions[0]
            let methodMismatch = stateless && request.headers["mcp-method"] != rpc.method
            let nameMismatch = stateless && rpc.method == "tools/call" && request.headers["mcp-name"] != rpc.params?["name"]?.stringValue
            if (metaVersion.map { $0 != headerVersion } ?? stateless) || methodMismatch || nameMismatch {
                return rpcError(400, id, JSONRPCError.headerMismatch, "MCP headers do not match the request body")
            }
        }

        let callerId = caller.identity.id
        if rpc.method == "notifications/cancelled" {
            // Two calls under one id (two sessions of one agent) cannot be told apart, so neither is stopped.
            if let target = JSONRPCID(rpc.params?["requestId"]), let calls = inFlight[CallKey(caller: callerId, id: target)], calls.count == 1 {
                calls.values.first?.cancel()
            }
            return HTTPResponse(status: 202)
        }
        let calledTool = rpc.method == "tools/call" ? rpc.params?["name"]?.stringValue ?? "" : nil
        let cost = calledTool == "batch" && rpc.params?["requestState"] == nil ? rpc.params?["arguments"]?["calls"]?.arrayValue?.count ?? 1 : 1
        if let refusal = throttle.begin(callerId, tool: calledTool, now: now(), cost: cost) {
            log("\(callerId): \(refusal.agentCode)")
            guard calledTool != nil, !rpc.isNotification else {
                if case .invalidAgentRates = refusal {
                    return .json(503, ["error": refusal.agentCode, "message": refusal.localizedDescription])
                }
                var retry: [String: String] = [:]
                if case let .rateLimited(_, _, seconds) = refusal { retry["Retry-After"] = String(seconds) }
                return .json(429, ["error": refusal.agentCode], headers: retry)
            }
            return rpcResponse(MCPDispatcher.errorResult(id: id, refusal, startedAt: now()))
        }
        defer { if calledTool != nil { throttle.end(callerId) } }

        let work: Task<JSONRPCResponse?, Never>
        if let agent, let agentDispatch {
            // Both come from the client: keep them to one short, plain line.
            let plain: (String) -> String = { String($0.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "_/".contains($0)) }.prefix(64)) }
            let tool = rpc.method == "tools/call" ? rpc.params?["name"]?.stringValue.map { " " + plain($0) } ?? "" : ""
            log("agent \(agent.name): \(plain(rpc.method))\(tool)")
            work = Task { await agentDispatch(rpc, agent, caller) }
        } else {
            let dispatch = dispatch
            work = Task { await dispatch(rpc, caller) }
        }
        let (key, callId) = (CallKey(caller: callerId, id: id), UUID())
        inFlight[key, default: [:]][callId] = work
        defer {
            inFlight[key]?[callId] = nil
            if inFlight[key]?.isEmpty == true { inFlight[key] = nil }
        }
        let stateless = headerVersion == mcpSupportedVersions[0]
        // In the stateless version hanging up is the cancel; before it, a lost
        // connection was not one, and clients say `notifications/cancelled`.
        let answered = stateless
            ? await withTaskCancellationHandler { await work.value } onCancel : { work.cancel() }:
            await work.value
        guard let response = answered else { return HTTPResponse(status: 202) }
        let status = switch response.error?.code {
        case JSONRPCError.methodNotFound? where stateless: 404
        case JSONRPCError.invalidRequest?: 400
        case JSONRPCError.invalidParams? where stateless && !Self.namesCapabilities(rpc): 400
        default: 200
        }
        return rpcResponse(response, status: status)
    }

    private static func namesCapabilities(_ rpc: JSONRPCRequest) -> Bool {
        if case .object? = rpc.params?["_meta"]?["io.modelcontextprotocol/clientCapabilities"] { true } else { false }
    }

    private func rpcResponse(_ response: JSONRPCResponse, status: Int = 200) -> HTTPResponse {
        let body = (try? MCPDispatcher.encoder().encode(response)) ?? Data()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json", "Cache-Control": "no-store"], body: body)
    }

    /// Holds back the answer to a wrong token, longer the more of them came in
    /// the last minute. Only refusals wait, so nobody with a good token does.
    private func slowed(_ refusal: HTTPResponse) async -> HTTPResponse {
        let current = now()
        wrongTokens = wrongTokens.suffix(500).filter { current.timeIntervalSince($0) < 60 } + [current]
        let count = wrongTokens.count
        guard count > 5 else { return refusal }
        if count == 6 || count % 50 == 0 { log("\(count) requests with a wrong token in the last minute; answering them slowly") }
        guard heldRefusals < 32 else { return HTTPResponse(status: 429, headers: ["Retry-After": "30"]) }
        heldRefusals += 1
        try? await Task.sleep(for: .milliseconds(min(5000, 100 << min(count - 6, 6))))
        heldRefusals -= 1
        return refusal
    }

    private func rpcError(_ status: Int, _ id: JSONRPCID, _ code: Int, _ message: String, data: JSONValue? = nil) -> HTTPResponse {
        let body = (try? JSONEncoder().encode(JSONRPCResponse(id: id, error: JSONRPCError(code: code, message: message, data: data)))) ?? Data()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: body)
    }

    // MARK: Helpers

    /// A public URL with a port (a private Serve port) accepts only `host:port`,
    /// so a request that arrived on the same name's port 443 (a Funnel left on,
    /// say) is refused. Without a port, the bare host or `host:443` is accepted.
    static func hostMatches(_ header: String, issuer: String) -> Bool {
        guard let url = URLComponents(string: issuer), let host = url.host else { return false }
        if let port = url.port { return header == "\(host):\(port)" }
        return header == host || header == "\(host):443"
    }

    private func matchesResource(_ asked: String) -> Bool {
        let trimmed = asked.hasSuffix("/") ? String(asked.dropLast()) : asked
        return trimmed == resource || trimmed == issuer
    }

    static func s256(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Six characters from an alphabet without look-alikes, shown as ABC-DEF.
    static func pairingCode() -> String {
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        let chars = (0 ..< 6).map { _ in alphabet[Int.random(in: 0 ..< alphabet.count, using: &rng)] }
        return String(chars[0 ..< 3]) + "-" + String(chars[3 ..< 6])
    }

    static func parseForm(_ body: Data) -> [String: String] {
        var form: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map {
                String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            }
            if parts.count == 2 { form[parts[0]] = parts[1] }
        }
        return form
    }

    static func appending(_ uri: String, _ params: [String: String?]) -> String {
        guard var parts = URLComponents(string: uri) else { return uri }
        var items = parts.queryItems ?? []
        for (key, value) in params.sorted(by: { $0.key < $1.key }) {
            if let value { items.append(URLQueryItem(name: key, value: value)) }
        }
        parts.queryItems = items
        return parts.string ?? uri
    }

    private func errorPage(_ message: String, status: Int = 400) -> HTTPResponse {
        .html(status, Self.page(title: "Can't connect to pippin", body: "<p>\(Self.escape(message))</p>"))
    }

    private func waitingPage(requestId: String, pairing: String, clientName: String) -> HTTPResponse {
        let next = "/authorize/status?request=\(requestId)"
        return .html(200, Self.page(
            title: "Approve on your Mac",
            body: """
            <p><strong>\(Self.escape(clientName))</strong> wants to use pippin\(allowsWrites ? "" : " (read-only)").</p>
            <p>Type this code into the dialog on your Mac:</p>
            <p class="code">\(Self.escape(pairing))</p>
            <p class="muted">This page continues on its own once you answer. No dialog? The Mac may be asleep or locked.</p>
            """,
            refresh: next
        ))
    }

    static func page(title: String, body: String, refresh: String? = nil) -> String {
        let meta = refresh.map { "<meta http-equiv=\"refresh\" content=\"2;url=\(escape($0))\">" } ?? ""
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\(meta)
        <title>\(escape(title))</title><style>body{font:16px/1.5 -apple-system,system-ui,sans-serif;max-width:32rem;margin:4rem auto;padding:0 1rem;color:#1d1d1f}
        .code{font:600 2rem ui-monospace,monospace;letter-spacing:.15em}.muted{color:#6e6e73}@media(prefers-color-scheme:dark){body{background:#1d1d1f;color:#f5f5f7}.muted{color:#a1a1a6}}</style>
        </head><body><h1>\(escape(title))</h1>\(body)</body></html>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
