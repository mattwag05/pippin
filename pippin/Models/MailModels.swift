import Foundation

// MARK: - MailBridgeError

public enum MailBridgeError: LocalizedError, Sendable {
    case scriptFailed(String)
    /// The compound id resolved to no message (JXA not-found signature or the
    /// Envelope Index). Associated value is the raw failure detail — surfaced
    /// only via `debugDetail`, never in `errorDescription` (agents see the
    /// clean message + `message_not_found` code + exit 3).
    case messageNotFound(String)
    /// `--account` named an account Mail doesn't have. Carries the known
    /// account names so a typo is self-correcting from the error alone.
    case accountNotFound(String, available: [String])
    case searchIncomplete
    /// A mail automation call hit its hard timeout. `hint` names only the
    /// narrowing flags the *calling command* accepts, so the message can never
    /// recommend a flag that command rejects (pippin-cmwj). nil for calls with
    /// nothing to narrow: the message then says to retry instead.
    case timeout(hint: String?)
    /// A send timed out. The message may or may not have gone out.
    case sendOutcomeUnknown
    /// Another `mail cache fill` holds the lock.
    case fillInProgress
    case decodingFailed(String)
    case invalidMessageId(String)
    case invalidMailbox(String)
    case accessDenied
    /// `--expect-message-id` did not match the message the id now resolves to.
    case messageIdentityMismatch
    /// This many of the original's attachments could not be read for a forward.
    case forwardAttachmentsUnavailable(Int)

    public var errorDescription: String? {
        switch self {
        case let .scriptFailed(msg): return "Mail automation script failed: \(msg.prefix(200))"
        case .messageNotFound:
            return "Message not found. The id may be stale — re-run `pippin mail list` or `mail search` to get current ids."
        case let .accountNotFound(name, available):
            guard !available.isEmpty else {
                return "Mail account not found: '\(name)'. Run `pippin mail accounts` to see the account names."
            }
            return "Mail account not found: '\(name)'. Available accounts: \(available.joined(separator: ", "))."
        case .searchIncomplete:
            return "Mail search timed out before examining a complete result set. Narrow with --account, --mailbox, --after, or --before and retry."
        case let .timeout(hint):
            let fallback = "There is nothing to narrow in this call; retry it, and open Mail.app if it keeps timing out."
            return "Mail automation timed out. \(hint ?? fallback)"
        case .fillInProgress:
            return "Another mail cache fill is already running."
        case .sendOutcomeUnknown:
            return "The send timed out and may or may not have been delivered. Check the Sent mailbox before sending again."
        case .decodingFailed: return "Failed to decode Mail response"
        case let .invalidMessageId(id): return "Invalid message id: \(id)"
        case let .invalidMailbox(name): return "Invalid mailbox name: \(name)"
        case .accessDenied: return "Mail automation is not authorized. Grant Automation control of Mail and retry."
        case .messageIdentityMismatch:
            return "This id now names a different message than the expected Message-ID. Nothing was changed. Re-run `pippin mail list` or `mail search` to get the current id."
        case let .forwardAttachmentsUnavailable(count):
            return "\(count) of the message's attachment(s) could not be read from Mail, so it was not forwarded. Open the message in Mail to download them and retry, or pass --no-attachments to forward only the text."
        }
    }

    /// Raw technical detail for debugging — do not write to stdout
    public var debugDetail: String? {
        switch self {
        case let .scriptFailed(msg): return msg
        case let .messageNotFound(msg): return msg
        case let .decodingFailed(msg): return msg
        default: return nil
        }
    }
}

extension MailBridgeError: RemediableError {
    public var agentCode: String {
        switch self {
        case .scriptFailed: return "script_failed"
        case .messageNotFound: return "message_not_found"
        case .accountNotFound: return "account_not_found"
        case .searchIncomplete: return "search_incomplete"
        case .timeout: return "timeout"
        case .sendOutcomeUnknown: return "send_outcome_unknown"
        case .fillInProgress: return "fill_in_progress"
        case .decodingFailed: return "decoding_failed"
        case .invalidMessageId: return "invalid_message_id"
        case .invalidMailbox: return "invalid_mailbox"
        case .accessDenied: return "access_denied"
        case .messageIdentityMismatch: return "message_identity_mismatch"
        case .forwardAttachmentsUnavailable: return "forward_attachments_unavailable"
        }
    }

    public var nextStep: NextStep {
        switch self {
        case .scriptFailed: return .call(tool: "doctor", argv: ["doctor"])
        case .messageNotFound, .messageIdentityMismatch: return .call(tool: "mail_list", argv: ["mail", "list"])
        case .accountNotFound: return .call(tool: "mail_accounts", argv: ["mail", "accounts"])
        // The message tells the agent to narrow and retry (pippin-sgdx), so the
        // machine signal must agree: the narrowed query is the same call with
        // better bounds and runs in well under the soft timeout.
        case .searchIncomplete: return .retry()
        case .decodingFailed, .invalidMessageId: return .none
        case .timeout: return .retry(after: 5)
        case .forwardAttachmentsUnavailable:
            return .human("Open the message in Mail so its attachments download, or confirm that it may be forwarded without them.")
        case .fillInProgress: return .call(tool: "job_list", argv: ["job", "list"])
        case .sendOutcomeUnknown:
            return .call(tool: "mail_list", args: ["mailbox": "Sent"], argv: ["mail", "list", "--mailbox", "Sent"])
        case .invalidMailbox: return .call(tool: "mail_mailboxes", argv: ["mail", "mailboxes"])
        case .accessDenied:
            return .human("Run `pippin permissions` in a terminal and approve Automation control of Mail.")
        }
    }

    public var remediation: Remediation? {
        switch self {
        case .accessDenied: return .automationAccess(app: "Mail", trigger: "pippin mail list")
        default: return nil
        }
    }
}

// MARK: - MailMessage

extension MailMessage: EssentialRow {
    public static let essentialFields = ["id", "from", "fromContact", "subject", "date", "read", "hasAttachment", "bodyPreview"]
}

public struct MailMessage: Codable, Sendable {
    public let id: String // compound: "account||mailbox||messageId"
    public let account: String
    public let mailbox: String
    public let subject: String
    public let from: String
    public let to: [String]
    public let date: String // ISO 8601
    /// Receipt timestamp when Mail exposes one. `date` remains the sender's sent time.
    public let receivedAt: String?
    public let read: Bool // snapshot at fetch/cache time, NOT live — use `mail list`/`search` for live read state
    public let body: String? // only populated by `show` command
    public let size: Int? // bytes; available in list/search
    public let hasAttachment: Bool? // quick flag; available in list/search
    public let bodyPreview: String? // populated by `list --preview N` for agent scan workflows
    public let htmlBody: String? // only populated by `show`
    public let headers: [String: String]? // only populated by `show`
    public let attachments: [Attachment]? // only populated by `show`
    public let fromContact: String? // Apple Contacts display name for the sender, when resolved
    public let headerAnomalies: [String]? // derived by `show` (pippin-0pk); nil when nothing anomalous
    /// RFC Message-ID without angle brackets. Unlike `id`, it never comes to
    /// name a different message; pass it as `--expect-message-id` when mutating.
    public let messageIdHeader: String?

    public init(
        id: String,
        account: String,
        mailbox: String,
        subject: String,
        from: String,
        to: [String],
        date: String,
        receivedAt: String? = nil,
        read: Bool,
        body: String? = nil,
        size: Int? = nil,
        hasAttachment: Bool? = nil,
        bodyPreview: String? = nil,
        htmlBody: String? = nil,
        headers: [String: String]? = nil,
        attachments: [Attachment]? = nil,
        fromContact: String? = nil,
        headerAnomalies: [String]? = nil,
        messageIdHeader: String? = nil
    ) {
        self.id = id
        self.account = account
        self.mailbox = mailbox
        self.subject = subject
        self.from = from
        self.to = to
        self.date = date
        self.receivedAt = receivedAt
        self.read = read
        self.body = body
        self.size = size
        self.hasAttachment = hasAttachment
        self.bodyPreview = bodyPreview
        self.htmlBody = htmlBody
        self.headers = headers
        self.attachments = attachments
        self.fromContact = fromContact
        self.headerAnomalies = headerAnomalies
        self.messageIdHeader = messageIdHeader
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(account, forKey: .account)
        try container.encode(mailbox, forKey: .mailbox)
        try container.encode(subject, forKey: .subject)
        try container.encode(from, forKey: .from)
        try container.encode(to, forKey: .to)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(receivedAt, forKey: .receivedAt)
        try container.encode(read, forKey: .read)
        try container.encode(body, forKey: .body) // encodes nil as JSON null
        try container.encodeIfPresent(size, forKey: .size)
        try container.encodeIfPresent(hasAttachment, forKey: .hasAttachment)
        try container.encodeIfPresent(bodyPreview, forKey: .bodyPreview)
        try container.encodeIfPresent(htmlBody, forKey: .htmlBody)
        try container.encodeIfPresent(headers, forKey: .headers)
        try container.encodeIfPresent(attachments, forKey: .attachments)
        try container.encodeIfPresent(fromContact, forKey: .fromContact)
        try container.encodeIfPresent(headerAnomalies, forKey: .headerAnomalies)
        try container.encodeIfPresent(messageIdHeader, forKey: .messageIdHeader)
    }
}

public extension MailMessage {
    /// The timestamp used for Mail scan ordering, filtering, and CLI display.
    /// `date` deliberately remains the sender-declared sent time.
    var operationalDate: String { receivedAt ?? date }

    /// Return a copy with `bodyPreview` replaced, all other fields preserved.
    /// Used by `MailBridge.assemblePreviews` to attach a derived preview to a
    /// live metadata row without disturbing its read/unread or other fields.
    func withBodyPreview(_ preview: String?) -> MailMessage {
        MailMessage(
            id: id, account: account, mailbox: mailbox, subject: subject,
            from: from, to: to, date: date, receivedAt: receivedAt, read: read, body: body,
            size: size, hasAttachment: hasAttachment, bodyPreview: preview,
            htmlBody: htmlBody, headers: headers, attachments: attachments,
            fromContact: fromContact, headerAnomalies: headerAnomalies, messageIdHeader: messageIdHeader
        )
    }

    /// Return a copy with another body and HTML body.
    func withBodies(_ body: String?, html: String?) -> MailMessage {
        MailMessage(
            id: id, account: account, mailbox: mailbox, subject: subject,
            from: from, to: to, date: date, receivedAt: receivedAt, read: read, body: body,
            size: size, hasAttachment: hasAttachment, bodyPreview: bodyPreview,
            htmlBody: html, headers: headers, attachments: attachments,
            fromContact: fromContact, headerAnomalies: headerAnomalies, messageIdHeader: messageIdHeader
        )
    }

    /// Return a copy with `fromContact` set — used by the command layer to tie the
    /// sender to an Apple Contacts name after the (JXA) bridge fetch returns.
    func withFromContact(_ contact: String?) -> MailMessage {
        MailMessage(
            id: id, account: account, mailbox: mailbox, subject: subject,
            from: from, to: to, date: date, receivedAt: receivedAt, read: read, body: body,
            size: size, hasAttachment: hasAttachment, bodyPreview: bodyPreview,
            htmlBody: htmlBody, headers: headers, attachments: attachments,
            fromContact: contact, headerAnomalies: headerAnomalies, messageIdHeader: messageIdHeader
        )
    }

    /// Return a copy with `headerAnomalies` set to precomputed warnings —
    /// used by `MailBridge.attachCachedAnomalies` (pippin-fwa), where the
    /// warnings come from a cached copy's headers, not this row's own (nil).
    func withHeaderAnomalies(_ warnings: [String]) -> MailMessage {
        MailMessage(
            id: id, account: account, mailbox: mailbox, subject: subject,
            from: from, to: to, date: date, receivedAt: receivedAt, read: read, body: body,
            size: size, hasAttachment: hasAttachment, bodyPreview: bodyPreview,
            htmlBody: htmlBody, headers: headers, attachments: attachments,
            fromContact: fromContact,
            headerAnomalies: warnings.isEmpty ? nil : warnings,
            messageIdHeader: messageIdHeader
        )
    }

    /// Return a copy with `headerAnomalies` recomputed from this message's own
    /// headers (pippin-0pk). Applied by `MailBridge.readMessage` on both the
    /// live-fetch and cache-hit paths, so pre-existing cache entries gain the
    /// field too. `extra` appends sender-baseline deviation warnings
    /// (pippin-ml9) after the stateless checks.
    func withDetectedHeaderAnomalies(extra: [String] = []) -> MailMessage {
        let warnings = (HeaderAnomalies.detect(from: from, to: to, headers: headers) ?? []) + extra
        return MailMessage(
            id: id, account: account, mailbox: mailbox, subject: subject,
            from: from, to: to, date: date, receivedAt: receivedAt, read: read, body: body,
            size: size, hasAttachment: hasAttachment, bodyPreview: bodyPreview,
            htmlBody: htmlBody, headers: headers, attachments: attachments,
            fromContact: fromContact,
            headerAnomalies: warnings.isEmpty ? nil : warnings,
            messageIdHeader: messageIdHeader
        )
    }
}

public struct MailAccount: Codable, Sendable {
    public let name: String
    public let email: String
}

public struct Attachment: Codable, Sendable {
    public let name: String
    public let mimeType: String
    public let size: Int
    public let savedPath: String? // nil unless --save-dir was used and the save worked
    public let saveError: String? // why a requested save did not happen; omitted otherwise
    /// Pippin's own note on a risky file name or type; omitted when there is none.
    public let warning: String?

    public init(name: String, mimeType: String, size: Int, savedPath: String? = nil, saveError: String? = nil) {
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.savedPath = savedPath
        self.saveError = saveError
        warning = AgentFileAccess.warning(forName: name)
    }

    private enum CodingKeys: String, CodingKey {
        case name, mimeType, size, savedPath, saveError, warning
    }

    public init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: row.decode(String.self, forKey: .name), mimeType: row.decode(String.self, forKey: .mimeType),
            size: row.decode(Int.self, forKey: .size), savedPath: row.decodeIfPresent(String.self, forKey: .savedPath),
            saveError: row.decodeIfPresent(String.self, forKey: .saveError)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(size, forKey: .size)
        try container.encodeIfPresent(savedPath, forKey: .savedPath)
        try container.encodeIfPresent(saveError, forKey: .saveError)
        try container.encodeIfPresent(warning, forKey: .warning)
    }
}

public struct Mailbox: Codable, Sendable {
    public let name: String
    public let account: String
    public let messageCount: Int
    public let unreadCount: Int
}
