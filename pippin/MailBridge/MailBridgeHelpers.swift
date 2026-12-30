import Foundation

extension MailBridge {
    // MARK: - JS Escape Helpers

    static func jsStringArray(_ items: [String]) -> String {
        let escaped = items.map { "'\(jsEscape($0))'" }.joined(separator: ", ")
        return "[\(escaped)]"
    }

    // MARK: - Message identity (RC-19)

    /// An RFC Message-ID in the one form pippin compares and emits: trimmed,
    /// without the angle brackets (the Envelope Index stores them, JXA's
    /// `messageId()` does not).
    static func normalizeMessageId(_ raw: String) -> String {
        var id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.hasPrefix("<") { id.removeFirst() }
        if id.hasSuffix(">") { id.removeLast() }
        return id
    }

    /// JXA declaring `requireIdentity(msg)`. A compound id is a row number Mail
    /// can hand to another message, so a mutating script calls this on the
    /// message it resolved, before acting. No expectation means no check.
    static func jsRequireIdentity(expectMessageId: String?) -> String {
        """
        var expectedMessageId = \(jsEscapeOptional(expectMessageId.map(normalizeMessageId)));
        function requireIdentity(msg) {
            if (expectedMessageId === null) return;
            var actual = '';
            try { actual = String(msg.messageId() || ''); } catch(e) {}
            if (actual.trim().replace(/^</, '').replace(/>$/, '') !== expectedMessageId) {
                throw new Error('MAILBRIDGE_ERR_IDENTITY_MISMATCH');
            }
        }
        """
    }

    /// The Swift-side check for reply and forward, whose action is a send built
    /// from `message`: the message that was read is the one that is quoted.
    static func requireIdentity(of message: MailMessage, expectMessageId: String?) throws {
        guard let expectMessageId else { return }
        let actual = message.messageIdHeader
            ?? message.headers?.first { $0.key.caseInsensitiveCompare("Message-ID") == .orderedSame }?.value
        guard let actual, normalizeMessageId(actual) == normalizeMessageId(expectMessageId) else {
            throw MailBridgeError.messageIdentityMismatch
        }
    }

    // MARK: - JXA Snippet Generators

    static func jsMailReadyPoll(
        maxAttempts: Int,
        errorMessage: String = "Mail not ready: no accounts visible after startup"
    ) -> String {
        """
        var ready = false;
        for (var attempt = 0; attempt < \(maxAttempts); attempt++) {
            if (mail.accounts().length > 0) { ready = true; break; }
            delay(0.5);
        }
        if (!ready) { throw new Error('\(errorMessage)'); }
        """
    }

    static func jsFindMailboxByName() -> String {
        """
        function findMailboxByName(mailboxes, name) {
            for (var i = 0; i < mailboxes.length; i++) {
                if (mailboxes[i].name() === name) return mailboxes[i];
                try {
                    var sub = mailboxes[i].mailboxes();
                    var found = findMailboxByName(sub, name);
                    if (found !== null) return found;
                } catch(e) {}
            }
            return null;
        }
        """
    }

    /// Gmail IMAP nests message-bearing mailboxes (`[Gmail]/All Mail`, `[Gmail]/Sent Mail`) under
    /// a top-level `[Gmail]` container, so `acct.mailboxes()` alone misses them.
    static func jsCollectAllMailboxes() -> String {
        """
        function collectAllMailboxes(mailboxes, accum) {
            for (var i = 0; i < mailboxes.length; i++) {
                accum.push(mailboxes[i]);
                try {
                    var sub = mailboxes[i].mailboxes();
                    if (sub && sub.length > 0) collectAllMailboxes(sub, accum);
                } catch(e) {}
            }
            return accum;
        }
        """
    }

    /// Extract a full message row from a JXA `msg` handle (with `acct`/`mb` in
    /// scope) into a local `__row` object: triggers the IMAP body download via
    /// `content()`, then `htmlContent()` with a `delay(0.5)` retry, parses
    /// `allHeaders()`, walks attachments, and grabs `messageSize()`.
    ///
    /// Shared by `buildReadScript` (single message) and `buildBatchBodiesScript`
    /// (the `mail list --preview` cache-miss batch) so a cache-warmed entry is
    /// byte-for-byte identical to a `mail show` fetch — the cache-coherence
    /// invariant is enforced by construction, not by keeping two copies in sync.
    /// The `delay(0.5)` html retry is load-bearing: HTML mail returns null
    /// htmlBody on the first attempt right after `content()`.
    static func jsExtractMessageRow() -> String {
        """
        // Trigger IMAP download by accessing plain-text content first
        var bodyText = null;
        try { bodyText = msg.content(); } catch(e) {}

        // Attempt htmlContent (IMAP body should now be available)
        var htmlBody = null;
        try { htmlBody = msg.htmlContent(); } catch(e) {}
        // Retry once after short delay if still null
        if (htmlBody === null) {
            delay(0.5);
            try { htmlBody = msg.htmlContent(); } catch(e) {}
        }

        var headerDict = {};
        try {
            var allHeaders = msg.allHeaders() || '';
            var lines = allHeaders.split('\\n');
            var currentKey = '';
            // First occurrence wins, compared case-insensitively. Each server
            // prepends its headers, so the topmost Authentication-Results is the
            // receiving server's and any later one came with the message.
            var seenHeaders = {};
            var keepHeader = false;
            for (var h = 0; h < lines.length; h++) {
                var line = lines[h];
                if (/^[A-Za-z0-9-]+:/.test(line)) {
                    var colonIdx = line.indexOf(':');
                    currentKey = line.substring(0, colonIdx);
                    var seenKey = currentKey.toLowerCase();
                    keepHeader = seenHeaders[seenKey] !== true;
                    seenHeaders[seenKey] = true;
                    if (keepHeader) headerDict[currentKey] = line.substring(colonIdx + 1).trim();
                } else if (currentKey && keepHeader && /^[ \\t]/.test(line)) {
                    headerDict[currentKey] += ' ' + line.trim();
                }
            }
        } catch(e) {}

        // See docs/gotchas/jxa.md — per-attachment try/catch required.
        var attachList = [];
        var msgHasAtt = false;
        var atts = [];
        try { atts = msg.mailAttachments(); msgHasAtt = atts.length > 0; } catch(e) {}
        for (var ai = 0; ai < atts.length; ai++) {
            var att = atts[ai];
            var attName = 'attachment_' + ai;
            try { attName = att.name(); } catch(e) {}
            var attMime = 'application/octet-stream';
            try { var m = att.mimeType(); if (m) attMime = m; } catch(e) {}
            var attSize = 0;
            try { attSize = att.fileSize(); } catch(e) {
                try { attSize = att.downloadedSize(); } catch(e2) {}
            }
            attachList.push({ name: attName, mimeType: attMime, size: attSize });
        }

        var msgSize = null;
        try { msgSize = msg.messageSize(); } catch(e) {}

        var rfcMessageId = null;
        try { rfcMessageId = msg.messageId() || null; } catch(e) {}

        var dates = mailDates(msg);
        var rowDate = dates.sentDate || dates.operationalDate;
        var __row = {
            messageIdHeader: rfcMessageId,
            id: acct.name() + '||' + mb.name() + '||' + String(msg.id()),
            account: acct.name(),
            mailbox: mb.name(),
            subject: msg.subject(),
            from: msg.sender(),
            to: msg.toRecipients().map(function(r) { return r.address(); }),
            date: rowDate === null ? '' : rowDate.toISOString(),
            receivedAt: dates.receivedDate === null ? null : dates.receivedDate.toISOString(),
            read: msg.readStatus(),
            body: bodyText,
            size: msgSize,
            hasAttachment: msgHasAtt,
            htmlBody: htmlBody,
            headers: headerDict,
            attachments: attachList
        };
        """
    }

    static func jsResolveMailbox() -> String {
        """
        function resolveMailbox(acct, name) {
            var lc = name.toLowerCase();
            try {
                if (lc === 'trash' || lc === 'deleted' || lc === 'deleted messages' || lc === 'deleted items' || lc === 'bin') {
                    return acct.trash();
                }
            } catch(e) {}
            try {
                if (lc === 'junk' || lc === 'spam') { return acct.junk(); }
            } catch(e) {}
            try {
                if (lc === 'sent' || lc === 'sent messages' || lc === 'sent mail' || lc === 'sent items') { return acct.sent(); }
            } catch(e) {}
            try {
                if (lc === 'drafts' || lc === 'draft') { return acct.drafts(); }
            } catch(e) {}
            if (lc === 'inbox') {
                var mbs = acct.mailboxes();
                for (var i = 0; i < mbs.length; i++) {
                    if (mbs[i].name().toLowerCase() === 'inbox') return mbs[i];
                }
            }
            return findMailboxByName(acct.mailboxes(), name);
        }
        """
    }

    /// `findMessageById(acct, mailboxName, id)`, with the lookups it needs.
    /// For an agent held to some mailboxes of `account` the fallback stays in them:
    /// a message id with an allowed mailbox in front must not reach another one.
    static func jsFindMessageById(account: String) -> String {
        let named = AgentScope.current()?.mailboxes(of: account).map { Set($0.flatMap(MailEnvelopeIndex.mailboxNames(for:))).sorted() }
        let only = named.flatMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) } ?? "null"
        return """
        \(jsFindMailboxByName())
        \(jsCollectAllMailboxes())
        \(jsResolveMailbox())
        // Gmail labels (e.g. "Important", "Starred") are not addressable as mailboxes in Mail.app
        // — a message whose compound id embeds a label returns -1728 from the label lookup, but
        // lives in INBOX or [Gmail]/All Mail. Scan all mailboxes by id as a fallback.
        var onlyMailboxes = \(only);
        function findMessageById(acct, mbHint, msgId) {
            var mb = resolveMailbox(acct, mbHint);
            if (mb !== null) {
                try {
                    var direct = mb.messages.whose({id: msgId})();
                    if (direct.length > 0) return direct[0];
                } catch(e) {}
            }
            var all = collectAllMailboxes(acct.mailboxes(), []);
            for (var i = 0; i < all.length; i++) {
                if (mb !== null && all[i] === mb) continue; // already tried
                if (onlyMailboxes !== null && onlyMailboxes.indexOf(all[i].name().toLowerCase()) < 0) continue;
                try {
                    var found = all[i].messages.whose({id: msgId})();
                    if (found.length > 0) return found[0];
                } catch(e) {}
            }
            return null;
        }
        """
    }
}
