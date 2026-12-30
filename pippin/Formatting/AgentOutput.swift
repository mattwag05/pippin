import Foundation

/// Schema version for the agent-mode JSON envelope. Bumps on any breaking
/// change to the envelope shape; consumers gate on this field.
/// v2 (2026-07-15): messages list `data` is a bare array (was
/// `{excluded_count, conversations}`); notes `creationDate`/`modificationDate`
/// renamed `createdAt`/`modifiedAt`; all-day calendar events serialize
/// date-only (`YYYY-MM-DD`) start/end; memos dates gained `.000Z` millis.
/// v3 (2026-08-12): `data` no longer changes TYPE under pagination — it stays
/// the payload array, and the cursor moves to a top-level `next_cursor`
/// (pippin-37az). Previously `--page`/`--page-size`/`--cursor` silently
/// switched `data` from `[...]` to `{items, next_cursor}` with no version
/// change, so `for m in payload["data"]` iterated dict KEYS and yielded the
/// string "items" — legal in most languages, hence no error, just wrong data.
/// v4 (2026-11-08): `error` always carries `next_step` {retryable,
/// retry_after_seconds?, next_call?, human_action?} (pippin-pxz9).
public let AGENT_SCHEMA_VERSION = 4

// MARK: - Envelope types

/// Success envelope — wraps the original payload under `data`.
/// Shape: {"v":4,"status":"ok","duration_ms":234,"data":<payload>}
/// Optional `warnings` array surfaces non-fatal advisories (e.g. "scan exceeded
/// soft timeout, returning partial results"). Optional `partial: true` marks a
/// result set that is incomplete (soft timeout / scan-window shortfall) so
/// callers can distinguish "nothing found" from "scan didn't finish". Optional
/// `next_cursor` carries the pagination token for the next page (v3,
/// pippin-37az) — it lives HERE rather than inside `data` so that `data`'s type
/// never depends on whether a pagination flag was passed. All three are omitted
/// when empty/false/absent.
public struct AgentOkEnvelope<T: Encodable>: Encodable {
    public let v: Int
    public let status: String
    public let durationMs: Int
    public let partial: Bool?
    public let warnings: [String]?
    public let nextCursor: String?
    /// Pippin's own remarks about the outside text in `data`.
    public let securityNotes: [SecurityNote]?
    public let data: T

    enum CodingKeys: String, CodingKey {
        case v, status
        case durationMs = "duration_ms"
        case partial
        case warnings
        case nextCursor = "next_cursor"
        case securityNotes = "security_notes"
        case data
    }

    public init(
        v: Int,
        status: String,
        durationMs: Int,
        data: T,
        warnings: [String]? = nil,
        partial: Bool = false,
        nextCursor: String? = nil,
        securityNotes: [SecurityNote]? = nil
    ) {
        self.v = v
        self.status = status
        self.durationMs = durationMs
        self.partial = partial ? true : nil
        self.warnings = (warnings?.isEmpty ?? true) ? nil : warnings
        self.nextCursor = nextCursor
        self.securityNotes = (securityNotes?.isEmpty ?? true) ? nil : securityNotes
        self.data = data
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(v, forKey: .v)
        try container.encode(status, forKey: .status)
        try container.encode(durationMs, forKey: .durationMs)
        try container.encodeIfPresent(partial, forKey: .partial)
        try container.encodeIfPresent(warnings, forKey: .warnings)
        try container.encodeIfPresent(nextCursor, forKey: .nextCursor)
        try container.encodeIfPresent(securityNotes, forKey: .securityNotes)
        try container.encode(data, forKey: .data)
    }
}

/// Error envelope — wraps the `AgentError.ErrorPayload` under `error`.
/// Shape: {"v":4,"status":"error","duration_ms":12,"error":{"code":"…","message":"…","next_step":{…},"remediation":{…}?}}
public struct AgentErrorEnvelope: Encodable {
    public let v: Int
    public let status: String
    public let durationMs: Int
    public let error: AgentError.ErrorPayload

    enum CodingKeys: String, CodingKey {
        case v, status
        case durationMs = "duration_ms"
        case error
    }

    public init(v: Int, status: String, durationMs: Int, error: AgentError.ErrorPayload) {
        self.v = v
        self.status = status
        self.durationMs = durationMs
        self.error = error
    }
}

// MARK: - Print helpers

/// The encoder for everything that goes under `data`. A `Date` a payload
/// leaves to the encoder comes out as an ISO 8601 string like every other date
/// in the envelope, not as Foundation's default seconds since 2001.
func agentPayloadEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}

/// Compact JSON for agent consumption, wrapped in the envelope.
///
/// - Parameters:
///   - value: the original payload (becomes `.data`).
///   - startedAt: wall-clock time when the command began; used to compute
///     `duration_ms`.
public func agentJSON(
    _ value: some Encodable,
    startedAt: Date = Date(),
    warnings: [String]? = nil,
    partial: Bool = false,
    nextCursor: String? = nil,
    securityNotes: [SecurityNote]? = nil
) throws -> String {
    let envelope = AgentOkEnvelope(
        v: AGENT_SCHEMA_VERSION,
        status: "ok",
        durationMs: durationMs(from: startedAt),
        data: value,
        warnings: warnings,
        partial: partial,
        nextCursor: nextCursor,
        securityNotes: securityNotes
    )
    return try LocalTimes.rewrite(String(decoding: agentPayloadEncoder().encode(envelope), as: UTF8.self))
}

/// String form of the projected ok-envelope. The single definition of the
/// hand-built frame, which MUST stay in lockstep with `AgentOkEnvelope`
/// (v/status/duration_ms/warnings) — hand-built because `data` here is an
/// opaque, already-projected JSON object, not a typed `Encodable` the generic
/// envelope can wrap. `AgentEnvelopeTests.testProjectedFrameMatchesTyped`
/// fails if the two diverge.
public func projectedAgentJSON(
    _ value: some Encodable,
    fields: [String],
    shortId: (([String: Any]) -> String?)? = nil,
    startedAt: Date = Date(),
    warnings: [String]? = nil,
    partial: Bool = false,
    nextCursor: String? = nil,
    securityNotes: [SecurityNote]? = nil
) throws -> String {
    let projected = try FieldProjection.projectedObject(value, fields: fields, shortId: shortId)
    var envelope: [String: Any] = [
        "v": AGENT_SCHEMA_VERSION,
        "status": "ok",
        "duration_ms": durationMs(from: startedAt),
        "data": projected,
    ]
    if partial {
        envelope["partial"] = true
    }
    if let warnings, !warnings.isEmpty {
        envelope["warnings"] = warnings
    }
    if let nextCursor {
        envelope["next_cursor"] = nextCursor
    }
    if let securityNotes, !securityNotes.isEmpty {
        envelope["security_notes"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(securityNotes))
    }
    let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    return LocalTimes.rewrite(String(decoding: data, as: UTF8.self))
}

// MARK: - Agent Error Output

/// Structured error payload for agent mode.
/// Output shape inside envelope:
///   {"code":"snake_case_code","message":"...","next_step":{...},"remediation":{...}?}
/// The `remediation` field is omitted (not null) when no catalog entry exists
/// for the error's code, so unchanged error shapes remain backward-compatible.
public struct AgentError: Encodable {
    public struct ErrorPayload: Encodable {
        public let code: String
        public let message: String
        public let nextStep: NextStep
        public let remediation: Remediation?

        private enum CodingKeys: String, CodingKey {
            case code, message, remediation
            case nextStep = "next_step"
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(code, forKey: .code)
            try container.encode(message, forKey: .message)
            try container.encode(nextStep, forKey: .nextStep)
            try container.encodeIfPresent(remediation, forKey: .remediation)
        }
    }

    public let error: ErrorPayload

    public init(code: String, message: String, remediation: Remediation? = nil, nextStep: NextStep? = nil) {
        error = ErrorPayload(
            code: code, message: message,
            nextStep: nextStep ?? .derived(fromCode: code), remediation: remediation
        )
    }

    /// Injected by the executable entry point with `ParsableCommand.message(for:)`
    /// on the root command. ArgumentParser wraps thrown `ValidationError`s (and
    /// parsing failures) in non-public error types whose `localizedDescription`
    /// is the opaque "(ArgumentParser.CommandError error N.)" — the actionable
    /// validation text is only recoverable via `message(for:)`. PippinLib can't
    /// reference the root `Pippin` command (it lives in the executable target),
    /// so the entry point injects the extractor here. See pippin-kzi.
    public nonisolated(unsafe) static var argumentParserMessage: ((Error) -> String)?

    /// Derive an AgentError from any Swift Error.
    /// - `code`: snake_case case name derived from the error enum case (e.g. `accessDenied` → `access_denied`)
    /// - `message`: the ArgumentParser validation text for ArgumentParser errors,
    ///   else `errorDescription` if LocalizedError, otherwise `localizedDescription`
    /// - `remediation`: enrichment from `RemediationCatalog`, if the code is registered
    public static func from(_ error: Error) -> AgentError {
        let message = resolveMessage(for: error)
        let code = agentErrorCode(for: error)
        // Single source of truth shared with the human-mode CLI path: prefer an
        // error's own typed remediation over the code-based catalog, since
        // several permission errors share the `access_denied` code but need
        // different System Settings panes (pippin-ci2, pippin-oxy).
        let remediation = RemediationCatalog.resolve(for: error)
        return AgentError(
            code: code, message: message, remediation: remediation,
            nextStep: (error as? RemediableError)?.nextStep
        )
    }

    /// Resolve the user-facing message for an error, recovering ArgumentParser's
    /// validation text (which `localizedDescription` swallows) when available.
    private static func resolveMessage(for error: Error) -> String {
        if String(reflecting: type(of: error)).hasPrefix("ArgumentParser."),
           let extractor = argumentParserMessage {
            let recovered = extractor(error).trimmingCharacters(in: .whitespacesAndNewlines)
            if !recovered.isEmpty { return recovered }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// Print a structured JSON error to stdout for agent consumers, wrapped in
/// the current envelope (`AGENT_SCHEMA_VERSION`).
///
/// - Parameters:
///   - error: the underlying Swift error.
///   - startedAt: wall-clock start time; defaults to `Date()` (duration_ms ≈ 0).
public func printAgentError(_ error: Error, startedAt: Date = Date()) {
    let agentError = AgentError.from(error)
    let envelope = AgentErrorEnvelope(
        v: AGENT_SCHEMA_VERSION,
        status: "error",
        durationMs: durationMs(from: startedAt),
        error: agentError.error
    )
    if let data = try? JSONEncoder().encode(envelope),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

/// Compute elapsed milliseconds from `start` to now, clamped to non-negative.
private func durationMs(from start: Date) -> Int {
    max(0, Int(Date().timeIntervalSince(start) * 1000))
}

/// Derive a snake_case error code from an error's case name.
/// Examples: `scriptFailed("...")` → `"script_failed"`, `accessDenied` → `"access_denied"`
///
/// Foreign / bridged errors (NSError, URLError, CocoaError, DecodingError of
/// unexpected shape) have `String(describing:)` values that are full sentences
/// — e.g. `Error Domain=NSURLErrorDomain Code=-1001 "timed out"`. Those would
/// snake-case into per-instance junk like `error _domain=_n_s_u_r_l...` in the
/// `error.code` contract field. We only treat the leading token as a case name
/// when it's a bare identifier; otherwise we emit a stable, classifiable
/// `unknown_error`. Typed PippinLib enum codes are unaffected. (pippin-2tg)
public func agentErrorCode(for error: Error) -> String {
    if let authored = error as? RemediableError { return authored.agentCode }
    // ArgumentParser wraps thrown `ValidationError`s and parse failures (bad
    // `--format`, unknown flag, missing argument) in its own non-public types,
    // which would otherwise derive `command_error`/`validation_error`. They are
    // all usage mistakes, so they share the `usage` code (exit 2). Help and
    // version requests never reach here: `Pippin.main` intercepts them.
    if String(reflecting: type(of: error)).hasPrefix("ArgumentParser.") {
        return "usage"
    }
    // String(describing:) on an enum case gives "caseName(assoc)" or just "caseName"
    let description = String(describing: error)
    // Strip associated values
    let caseName = description.components(separatedBy: "(").first ?? description
    // Reject anything that isn't a bare Swift identifier (a real enum/struct
    // case name): the leading char must be a letter, and every char must be a
    // letter, digit, or underscore. Sentences (spaces, '=', quotes, '.') fail.
    guard let first = caseName.first, first.isLetter,
          caseName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
    else {
        return "unknown_error"
    }
    // Convert camelCase to snake_case
    return camelToSnakeCase(caseName)
}

private func camelToSnakeCase(_ input: String) -> String {
    var result = ""
    for (index, char) in input.enumerated() {
        if char.isUppercase, index > 0 {
            result.append("_")
        }
        result.append(char.lowercased())
    }
    return result
}
