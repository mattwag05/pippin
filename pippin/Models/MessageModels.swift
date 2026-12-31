import Foundation

public struct MessageParticipant: Codable, Sendable, Equatable {
    public let handle: String
    public let service: String
    public let displayName: String?

    public init(handle: String, service: String, displayName: String? = nil) {
        self.handle = handle
        self.service = service
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey {
        case handle
        case service
        case displayName = "display_name"
    }

    /// `display_name` is always present: an unknown contact is `null`, never a
    /// missing key, so every participant row has the same keys (pippin-gprw).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(handle, forKey: .handle)
        try container.encode(service, forKey: .service)
        if let displayName {
            try container.encode(displayName, forKey: .displayName)
        } else {
            try container.encodeNil(forKey: .displayName)
        }
    }
}

extension MessageConversation: EssentialRow {
    public static let essentialFields = ["id", "display_name", "is_group", "last_message_at", "last_message_preview", "unread_count"]
}

public struct MessageConversation: Codable, Sendable, Equatable {
    public let id: String
    public let service: String
    public let displayName: String?
    public let participants: [MessageParticipant]
    public let isGroup: Bool
    public let lastMessageAt: String?
    public let lastMessagePreview: String?
    public let unreadCount: Int

    public init(
        id: String,
        service: String,
        displayName: String?,
        participants: [MessageParticipant],
        isGroup: Bool,
        lastMessageAt: String?,
        lastMessagePreview: String?,
        unreadCount: Int
    ) {
        self.id = id
        self.service = service
        self.displayName = displayName
        self.participants = participants
        self.isGroup = isGroup
        self.lastMessageAt = lastMessageAt
        self.lastMessagePreview = lastMessagePreview
        self.unreadCount = unreadCount
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case service
        case displayName = "display_name"
        case participants
        case isGroup = "is_group"
        case lastMessageAt = "last_message_at"
        case lastMessagePreview = "last_message_preview"
        case unreadCount = "unread_count"
    }

    /// `display_name` is always present, `null` when the conversation has no
    /// name (pippin-gprw). The other nullable keys keep omitting nil.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(service, forKey: .service)
        if let displayName {
            try container.encode(displayName, forKey: .displayName)
        } else {
            try container.encodeNil(forKey: .displayName)
        }
        try container.encode(participants, forKey: .participants)
        try container.encode(isGroup, forKey: .isGroup)
        try container.encodeIfPresent(lastMessageAt, forKey: .lastMessageAt)
        try container.encodeIfPresent(lastMessagePreview, forKey: .lastMessagePreview)
        try container.encode(unreadCount, forKey: .unreadCount)
    }
}

/// Attachment metadata on a message row (from `message_attachment_join` +
/// `attachment`). `filename` is a display name — the last path component when
/// the DB stores a full path.
public struct MessageAttachment: Codable, Sendable, Equatable {
    public let filename: String?
    public let mimeType: String?

    public init(filename: String?, mimeType: String?) {
        self.filename = filename
        self.mimeType = mimeType
    }

    private enum CodingKeys: String, CodingKey {
        case filename
        case mimeType = "mime_type"
    }
}

public struct MessageItem: Codable, Sendable, Equatable {
    public let id: String
    public let conversationId: String
    public let date: String
    public let text: String?
    public let fromHandle: String?
    public let fromDisplayName: String?
    public let isFromMe: Bool
    public let isRead: Bool
    public let service: String
    /// True for a message that came as SMS or RCS, where a sender's number can
    /// be faked; nil (key omitted) for iMessage and for messages you sent.
    public let senderUnproven: Bool?
    /// nil (key omitted in JSON) when the message has no attachments.
    public let attachments: [MessageAttachment]?

    public init(
        id: String,
        conversationId: String,
        date: String,
        text: String?,
        fromHandle: String?,
        fromDisplayName: String?,
        isFromMe: Bool,
        isRead: Bool,
        service: String,
        attachments: [MessageAttachment]? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.date = date
        self.text = text
        self.fromHandle = fromHandle
        self.fromDisplayName = fromDisplayName
        self.isFromMe = isFromMe
        self.isRead = isRead
        self.service = service
        senderUnproven = !isFromMe && !service.lowercased().hasPrefix("imessage") ? true : nil
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case conversationId = "conversation_id"
        case date
        case text
        case fromHandle = "from_handle"
        case fromDisplayName = "from_display_name"
        case isFromMe = "is_from_me"
        case isRead = "is_read"
        case service
        case senderUnproven = "sender_unproven"
        case attachments
    }

    /// `from_display_name` is always present, `null` when the sender has no
    /// contact match (pippin-gprw). The other nullable keys keep omitting nil.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(conversationId, forKey: .conversationId)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(fromHandle, forKey: .fromHandle)
        if let fromDisplayName {
            try container.encode(fromDisplayName, forKey: .fromDisplayName)
        } else {
            try container.encodeNil(forKey: .fromDisplayName)
        }
        try container.encode(isFromMe, forKey: .isFromMe)
        try container.encode(isRead, forKey: .isRead)
        try container.encode(service, forKey: .service)
        try container.encodeIfPresent(senderUnproven, forKey: .senderUnproven)
        try container.encodeIfPresent(attachments, forKey: .attachments)
    }
}

public struct MessagesSearchResult: Codable, Sendable {
    public let matches: [MessageItem]
    public let excludedCount: Int
    public let query: String
    /// True when the `attributedBody` decode-scan hit its recency cap, so older
    /// blob-only messages went unscanned. When true, a "no match" (or a partial
    /// match set) is NOT authoritative — there may be older matches outside the
    /// scanned window. (pippin-wve)
    public let scanTruncated: Bool
    /// The cap that bounded the `attributedBody` decode-scan (number of
    /// most-recent blob-only messages examined). Surfaced alongside
    /// `scanTruncated` so callers can report the scanned depth.
    public let scannedAttributedCap: Int

    public init(
        matches: [MessageItem],
        excludedCount: Int,
        query: String,
        scanTruncated: Bool,
        scannedAttributedCap: Int
    ) {
        self.matches = matches
        self.excludedCount = excludedCount
        self.query = query
        self.scanTruncated = scanTruncated
        self.scannedAttributedCap = scannedAttributedCap
    }

    private enum CodingKeys: String, CodingKey {
        case matches
        case excludedCount = "excluded_count"
        case query
        case scanTruncated = "scan_truncated"
        case scannedAttributedCap = "scanned_attributed_cap"
    }
}

public struct MessagesShowResult: Codable, Sendable {
    public let conversation: MessageConversation
    public let messages: [MessageItem]
    public let truncated: Bool

    public init(conversation: MessageConversation, messages: [MessageItem], truncated: Bool) {
        self.conversation = conversation
        self.messages = messages
        self.truncated = truncated
    }
}

/// A conversation and the name a person knows it by.
public struct MessagesNamedConversation: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
}

public struct MessagesExcludeResult: Codable, Sendable {
    public let action: String
    public let threads: [String]
    /// Names, where known: of the conversations a call changed when it was given
    /// a name, or, for the owner's own `list`, of every hidden one.
    public let conversations: [MessagesNamedConversation]?
    /// Groups the named person is in, which a person's name does not cover.
    public let notCovered: [MessagesNamedConversation]?

    public init(
        action: String, threads: [String], conversations: [MessagesNamedConversation]? = nil, notCovered: [MessagesNamedConversation]? = nil
    ) {
        self.action = action
        self.threads = threads
        self.conversations = conversations
        self.notCovered = notCovered
    }

    private enum CodingKeys: String, CodingKey {
        case action, threads, conversations
        case notCovered = "not_covered"
    }
}

/// What `pippin messages visible` answers: which conversations agents on this
/// Mac may read, before the exclude list.
public struct MessagesVisibleResult: Codable, Sendable, Equatable {
    public let action: String
    /// `all`, `named` or `none`.
    public let agentsRead: String
    /// The conversations the owner named; empty unless `agentsRead` is `named`.
    public let threads: [String]
    /// The conversations a call changed, when it was given a name.
    public let conversations: [MessagesNamedConversation]?
    /// Groups the named person is in, which a person's name does not cover.
    public let notCovered: [MessagesNamedConversation]?

    init(
        action: String, visibleToAgents: [String]?, conversations: [MessagesNamedConversation]? = nil, notCovered: [MessagesNamedConversation]? = nil
    ) {
        self.action = action
        self.conversations = conversations
        self.notCovered = notCovered
        let named = visibleToAgents ?? [MessagesVisibility.everyChat]
        let all = named.contains(MessagesVisibility.everyChat)
        agentsRead = all ? "all" : named.isEmpty ? "none" : "named"
        threads = all ? [] : named
    }

    private enum CodingKeys: String, CodingKey {
        case action
        case agentsRead = "agents_read"
        case threads
        case conversations
        case notCovered = "not_covered"
    }
}

public struct MessagesSendResult: Codable, Sendable {
    public let recipient: String
    /// The person or group, as this Mac's owner knows them. Absent for a draft.
    public let recipientName: String?
    /// True when there is no conversation with this number or address yet.
    public let newConversation: Bool?
    public let delivered: Bool
    public let mode: String
    public let detail: String?
    public let bodyHash: String

    public init(
        recipient: String,
        recipientName: String? = nil,
        newConversation: Bool? = nil,
        delivered: Bool,
        mode: String,
        detail: String? = nil,
        bodyHash: String
    ) {
        self.recipient = recipient
        self.recipientName = recipientName
        self.newConversation = newConversation
        self.delivered = delivered
        self.mode = mode
        self.detail = detail
        self.bodyHash = bodyHash
    }

    private enum CodingKeys: String, CodingKey {
        case recipient
        case recipientName = "recipient_name"
        case newConversation = "new_conversation"
        case delivered
        case mode
        case detail
        case bodyHash = "body_hash"
    }
}
