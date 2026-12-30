import Foundation
import GRDB

// MARK: - Errors

/// Typed failures for the Envelope Index fast path. Every one of these means
/// "fall back to JXA" at the MailBridge hook — none are surfaced to users
/// (the fast path is a silent accelerator, per pippin-60x).
enum MailEnvelopeIndexError: LocalizedError {
    case databaseNotFound(String)
    case unsupportedVersion(Int)
    /// macOS TCC (Full Disk Access) or another OS-level permission blocked the
    /// snapshot copy or the read. Raw message attached for `pippin doctor`.
    case accessDenied(String)
    /// The account name→UUID map is empty and couldn't be refreshed.
    case accountsUnavailable(String)
    /// The requested mailbox name matched no mailbox URL across the targeted
    /// accounts (e.g. localized mailbox names) — JXA's special-mailbox
    /// accessors may still resolve it, so fall back rather than return [].
    case mailboxUnresolved(String)
    /// `--account` names an account absent from the UUID map.
    case accountUnknown(String)

    var errorDescription: String? {
        switch self {
        case let .databaseNotFound(path):
            return "Envelope Index not found at: \(path)"
        case let .unsupportedVersion(version):
            return "Unsupported Envelope Index schema version: \(version). Known: \(MailEnvelopeIndex.knownVersions)"
        case let .accessDenied(detail):
            return "Envelope Index access denied (\(detail))"
        case let .accountsUnavailable(detail):
            return "Mail account map unavailable: \(detail)"
        case let .mailboxUnresolved(name):
            return "Mailbox '\(name)' not found in Envelope Index"
        case let .accountUnknown(name):
            return "Account '\(name)' not in Mail account map"
        }
    }
}

extension MailEnvelopeIndexError: RemediableError {
    var agentCode: String {
        switch self {
        case .databaseNotFound: return "database_not_found"
        case .unsupportedVersion: return "unsupported_version"
        case .accessDenied: return "access_denied"
        case .accountsUnavailable: return "accounts_unavailable"
        case .mailboxUnresolved: return "mailbox_unresolved"
        case .accountUnknown: return "account_unknown"
        }
    }

    var nextStep: NextStep {
        switch self {
        case .databaseNotFound: return .human("Open the Mail app once so it creates its Envelope Index.")
        case .unsupportedVersion:
            return .human("Update pippin to a release that supports this Mail Envelope Index schema version.")
        case .accessDenied:
            return .human(FullDiskAccessGuide.humanAction(integration: "Mail"))
        case .accountsUnavailable: return .call(tool: "doctor", argv: ["doctor"])
        case .mailboxUnresolved: return .call(tool: "mail_mailboxes", argv: ["mail", "mailboxes"])
        case .accountUnknown: return .call(tool: "mail_accounts", argv: ["mail", "accounts"])
        }
    }
}

// MARK: - Account record

/// One Mail account as the fast path needs it: the JXA-visible display name,
/// the address, and the UUID that prefixes every `mailboxes.url` in the
/// Envelope Index. Produced by the JXA accounts script (`acct.id()` == the
/// URL UUID, verified live 2026-07-15) and cached on disk.
struct MailAccountRecord: Codable, Sendable, Equatable {
    let name: String
    let email: String
    let uuid: String
}

// MARK: - Accounts cache

/// On-disk cache of the Mail account name→UUID map. The map only comes from a
/// JXA `accounts()` call (one Apple Event round-trip — normally ~1s, minutes
/// when Mail is wedged), and accounts change rarely, so the fast path never
/// pays for it twice: cached at `~/.config/pippin/mail-accounts.json`,
/// refreshed only when empty, when `--account` names something unknown, or
/// (TTL-limited) when the Envelope Index references a UUID we can't map.
enum MailAccountsCache {
    static func defaultPath() -> String {
        let home = NSHomeDirectory()
        return "\(home)/.config/pippin/mail-accounts.json"
    }

    private struct CacheFile: Codable {
        let fetchedAt: Date
        let accounts: [MailAccountRecord]
    }

    static func load(path: String = defaultPath()) -> (accounts: [MailAccountRecord], fetchedAt: Date?) {
        guard let data = FileManager.default.contents(atPath: path),
              let file = try? JSONDecoder.withISODates().decode(CacheFile.self, from: data)
        else { return ([], nil) }
        return (file.accounts, file.fetchedAt)
    }

    static func save(_ accounts: [MailAccountRecord], fetchedAt: Date, path: String = defaultPath()) {
        let file = CacheFile(fetchedAt: fetchedAt, accounts: accounts)
        guard let data = try? JSONEncoder.withISODates().encode(file) else { return }
        try? PrivateFile.writeAtomically(data, to: path)
    }

    /// Return a usable account map for a query, fetching via JXA only when
    /// necessary: empty cache always fetches (first run); a `--account` name
    /// absent from the cache fetches once (new account); a failed fetch falls
    /// back to the stale cache when one exists (resolution then throws its own
    /// typed error → JXA fallback) and throws `accountsUnavailable` when not.
    static func ensure(
        accountName: String?,
        path: String = defaultPath(),
        fetch: () throws -> [MailAccountRecord]
    ) throws -> [MailAccountRecord] {
        let (cached, _) = load(path: path)
        let nameMiss = accountName.map { name in !cached.contains { $0.name == name } } ?? false
        guard cached.isEmpty || nameMiss else { return cached }
        do {
            let fresh = try fetch()
            save(fresh, fetchedAt: Date(), path: path)
            return fresh
        } catch {
            guard !cached.isEmpty else {
                throw MailEnvelopeIndexError.accountsUnavailable(String(describing: error))
            }
            return cached
        }
    }

    /// Whether the cache is old enough to justify a self-heal refresh when the
    /// Envelope Index references an account UUID we can't map (new account
    /// added, or a permanently unmappable UUID — the TTL stops the latter from
    /// re-triggering a JXA call on every command).
    static func isStale(fetchedAt: Date?, now: Date = Date(), ttl: TimeInterval = 3600) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) > ttl
    }
}

private extension JSONDecoder {
    static func withISODates() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

private extension JSONEncoder {
    static func withISODates() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

// MARK: - Snapshot reuse

/// Hands out one Envelope Index snapshot per process for as long as it is
/// still current, so a command that scans several accounts (`digest`,
/// `status`) or a long-lived process (`mail watch`) copies the index once.
///
/// Invalidation rule: a snapshot is reused only while Mail's database file and
/// its `-wal` each have the inode, size and modification time they had just
/// before the snapshot was copied, and the account map is the same. Mail
/// appends every change to the `-wal` (or rewrites the database at a
/// checkpoint), so any new or changed message moves a stamp and the next call
/// copies again. The stamp is read BEFORE the copy: a write that lands during
/// the copy leaves the stored stamp older than the files, which forces a fresh
/// copy next time instead of reusing a snapshot of unknown age.
final class MailEnvelopeIndexMemo: @unchecked Sendable {
    typealias Opener = @Sendable (String, [MailAccountRecord]) throws -> MailEnvelopeIndex

    struct FileStamp: Equatable {
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Key: Equatable {
        let dbPath: String
        let database: FileStamp?
        let wal: FileStamp?
        let accounts: [MailAccountRecord]
    }

    // @unchecked Sendable: `entry` is only touched under `lock`.
    private let lock = NSLock()
    private var entry: (key: Key, index: MailEnvelopeIndex)?

    /// The current snapshot, opening one through `open` only when there is none
    /// or the stored one is stale. The lock is held across `open` so concurrent
    /// callers share one copy instead of racing to make several.
    func index(
        dbPath: String,
        accounts: [MailAccountRecord],
        open: Opener = { try MailEnvelopeIndex(dbPath: $0, accounts: $1, baselineStore: SenderBaselineStore.shared) }
    ) throws -> MailEnvelopeIndex {
        lock.lock()
        defer { lock.unlock() }
        let key = Key(
            dbPath: dbPath,
            database: FileStamp(path: dbPath),
            wal: FileStamp(path: dbPath + "-wal"),
            accounts: accounts
        )
        if let entry, entry.key == key { return entry.index }
        entry = nil // drop the stale snapshot (and its temp dir) before copying again
        let index = try open(dbPath, accounts)
        entry = (key, index)
        return index
    }

    /// Release the held snapshot so its temp dir is removed.
    func clear() {
        lock.lock()
        entry = nil
        lock.unlock()
    }
}

// MARK: - Reader

/// Read-only view over a snapshot of Mail's Envelope Index SQLite for
/// list/search/activity METADATA (~31ms vs 10–95s JXA budgets, pippin-60x).
///
/// Non-negotiables (from the spike):
/// - NEVER opens Mail's live DB files directly — `init(dbPath:)` copies
///   db + -wal + -shm to a private temp dir first (the WAL holds the newest
///   messages; an `immutable=1` open silently misses them).
/// - NEVER writes anything Mail-owned. The snapshot is discarded on deinit.
/// - Schema-version guard: `properties.version` must be a known value or the
///   whole fast path refuses (macOS releases can reshape this undocumented DB).
/// - Compound ids are `account||mailboxLeaf||ROWID` — byte-compatible with the
///   JXA path because Mail's AppleScript `msg.id()` IS the Envelope Index
///   ROWID (verified both directions live; an index rebuild renumbers both
///   spaces together). show/mark/move need no changes.
final class MailEnvelopeIndex: Sendable {
    /// `properties.version` values this reader understands (macOS 27β Mail V10).
    static let knownVersions: Set<Int> = [4]

    private let dbQueue: DatabaseQueue
    private let accounts: [MailAccountRecord]
    private let baselineStore: SenderBaselineStore?
    private let snapshotDir: String?

    // MARK: Paths

    /// Newest `~/Library/Mail/V*/MailData/Envelope Index` on disk. The V-number
    /// bumps across macOS releases (V10 on macOS 27) — scan rather than hardcode.
    ///
    /// Returns nil only when Mail has genuinely never run (no ~/Library/Mail,
    /// or no versioned index inside). A directory that exists but cannot be
    /// listed (TCC/Full Disk Access denial) throws `accessDenied` instead:
    /// "no index" and "no permission to look" must not collapse into the same
    /// answer, because `pippin doctor` reports nil as "Mail.app never used"
    /// (pippin-25ay).
    static func defaultDBPath() throws -> String? {
        try defaultDBPath(mailRoot: NSHomeDirectory() + "/Library/Mail")
    }

    /// Test seam: same resolution against an explicit Mail root.
    static func defaultDBPath(mailRoot: String) throws -> String? {
        let fm = FileManager.default
        let entries: [String]
        do {
            entries = try fm.contentsOfDirectory(atPath: mailRoot)
        } catch {
            let ns = error as NSError
            guard ns.code == NSFileReadNoSuchFileError else {
                throw MailEnvelopeIndexError.accessDenied(ns.localizedDescription)
            }
            return nil
        }
        let versions = entries.compactMap { name -> (Int, String)? in
            guard name.hasPrefix("V"), let n = Int(name.dropFirst()) else { return nil }
            let candidate = "\(mailRoot)/\(name)/MailData/Envelope Index"
            guard fm.fileExists(atPath: candidate) else { return nil }
            return (n, candidate)
        }
        return versions.max { $0.0 < $1.0 }?.1
    }

    // MARK: Init

    /// Snapshot-copy the live Envelope Index (db + -wal + -shm) into a private
    /// temp dir, open the copy, and validate the schema version. The copy is
    /// what makes reads safe (no lock contention with Mail) and fresh (WAL
    /// included). FDA denial surfaces as a copy failure → `.accessDenied`.
    init(dbPath: String, accounts: [MailAccountRecord], baselineStore: SenderBaselineStore? = nil) throws {
        self.baselineStore = baselineStore
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else {
            throw MailEnvelopeIndexError.databaseNotFound(dbPath)
        }
        let dir = fm.temporaryDirectory
            .appendingPathComponent("pippin-envelope-\(UUID().uuidString)").path
        let copyPath = dir + "/index.db"
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try fm.copyItem(atPath: dbPath, toPath: copyPath)
            for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: dbPath + suffix) {
                try fm.copyItem(atPath: dbPath + suffix, toPath: copyPath + suffix)
            }
        } catch {
            try? fm.removeItem(atPath: dir)
            throw MailEnvelopeIndexError.accessDenied(error.localizedDescription)
        }
        Self.adviseReadAhead(path: copyPath)
        do {
            // Writable open on OUR copy: SQLite needs to recover the copied WAL,
            // which a readonly config can refuse. Nothing here ever writes SQL.
            dbQueue = try DatabaseQueue(path: copyPath)
        } catch {
            try? fm.removeItem(atPath: dir)
            throw MailEnvelopeIndexError.accessDenied(error.localizedDescription)
        }
        self.accounts = accounts
        snapshotDir = dir
        do {
            try validateSchema()
        } catch {
            try? fm.removeItem(atPath: dir)
            throw error
        }
    }

    /// Ask the kernel to page the whole snapshot in with one sequential
    /// read-ahead. The copy is an APFS clone, a new file with an empty page
    /// cache, so without this the first query faults its pages in one random
    /// read at a time: measured 188 ms against 34 ms for a 64 MB index.
    /// Advisory only: a failure changes nothing but speed.
    @discardableResult
    static func adviseReadAhead(path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return false }
        var advice = radvisory(ra_offset: 0, ra_count: Int32(clamping: info.st_size))
        return fcntl(fd, F_RDADVISE, &advice) == 0
    }

    /// Test seam: pre-built (in-memory) queue, no snapshot.
    init(dbQueue: DatabaseQueue, accounts: [MailAccountRecord], baselineStore: SenderBaselineStore? = nil) throws {
        self.baselineStore = baselineStore
        self.dbQueue = dbQueue
        self.accounts = accounts
        snapshotDir = nil
        try validateSchema()
    }

    deinit {
        if let snapshotDir {
            try? FileManager.default.removeItem(atPath: snapshotDir)
        }
    }

    // MARK: Schema guard

    private func validateSchema() throws {
        // No `properties` table (zero-byte or foreign file) reads as version 0,
        // which is refused below with a typed error.
        let version = (try? dbQueue.read { db -> Int in
            let raw = try String.fetchOne(
                db, sql: "SELECT value FROM properties WHERE key = 'version'"
            )
            return raw.flatMap(Int.init) ?? 0
        }) ?? 0
        guard Self.knownVersions.contains(version) else {
            throw MailEnvelopeIndexError.unsupportedVersion(version)
        }
    }

    // MARK: Mailbox resolution

    private struct MailboxRef {
        let rowid: Int64
        let accountName: String
        let leaf: String
        /// `mailboxes.source` — non-NULL marks a LABEL VIEW rather than a real
        /// mailbox (Gmail). See `MailboxTargets` for what that changes.
        let source: Int64?

        var isLabel: Bool { source != nil }
    }

    /// A resolved mailbox target set, split by storage model (pippin-z0f6).
    ///
    /// Mail's index stores a message against exactly ONE mailbox
    /// (`messages.mailbox`). Gmail's IMAP mailboxes are mostly *label views*
    /// over `[Gmail]/All Mail`: their `mailboxes.source` points at the backing
    /// mailbox, `messages.mailbox` NEVER points at them, and membership lives
    /// in `labels(message_id, mailbox_id)` instead. So a plain
    /// `m.mailbox IN (...)` matches zero rows for Gmail INBOX/Important/Starred
    /// and every custom label, which silently returned an empty inbox rather
    /// than an error (measured: 5,422 inbox messages across 3 accounts).
    /// Only All Mail / Trash / Spam / Drafts are real mailboxes on Gmail.
    ///
    /// Both models are queried in one statement: real targets match on
    /// `m.mailbox`, label targets via the `labels` join. `matchColumn` reports
    /// which target a row actually matched, because for a label hit
    /// `m.mailbox` is the backing All Mail rowid, not the requested mailbox —
    /// the compound id and `mailbox` field must name what the caller asked for
    /// (JXA parity). A row matching both prefers the real mailbox, so
    /// "all mailboxes of this account" keeps naming All Mail as it does today.
    private struct MailboxTargets {
        let byRowid: [Int64: MailboxRef]
        private let realList: String
        private let labelList: String

        init(_ refs: [MailboxRef]) {
            byRowid = Dictionary(refs.map { ($0.rowid, $0) }, uniquingKeysWith: { a, _ in a })
            realList = refs.filter { !$0.isLabel }.map { String($0.rowid) }.joined(separator: ",")
            labelList = refs.filter(\.isLabel).map { String($0.rowid) }.joined(separator: ",")
        }

        private var labelMatch: String {
            "(SELECT MIN(l.mailbox_id) FROM labels l WHERE l.message_id = m.ROWID AND l.mailbox_id IN (\(labelList)))"
        }

        /// Membership predicate. Non-Gmail target sets produce the exact
        /// `m.mailbox IN (...)` clause this had before labels were handled.
        var membershipSQL: String {
            let real = "m.mailbox IN (\(realList))"
            let label = "m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id IN (\(labelList)))"
            if labelList.isEmpty { return real }
            if realList.isEmpty { return label }
            return "(\(real) OR \(label))"
        }

        /// SELECT expression yielding the matched mailbox ROWID (`mb_rowid`).
        var matchColumn: String {
            if labelList.isEmpty { return "m.mailbox" }
            if realList.isEmpty { return labelMatch }
            return "COALESCE(NULLIF(CASE WHEN m.mailbox IN (\(realList)) THEN m.mailbox ELSE 0 END, 0), \(labelMatch))"
        }
    }

    /// Special-mailbox alias groups mirroring `jsResolveMailbox` in
    /// MailBridgeHelpers.swift: a request for any name in a group matches a
    /// mailbox whose decoded URL leaf is any name in the same group (JXA maps
    /// e.g. "Trash" → `acct.trash()` whatever the provider calls it on disk).
    private static let aliasGroups: [Set<String>] = [
        ["inbox"],
        ["sent", "sent messages", "sent mail", "sent items"],
        ["trash", "deleted", "deleted messages", "deleted items", "bin"],
        ["junk", "spam"],
        ["drafts", "draft"],
    ]

    /// Every name the mailbox called `name` may go by, lowercased.
    static func mailboxNames(for name: String) -> Set<String> {
        let lowered = name.lowercased()
        return aliasGroups.first { $0.contains(lowered) } ?? [lowered]
    }

    /// `scheme://ACCOUNT-UUID/percent-encoded/path` → (uuid, decoded leaf).
    /// Manual parse — Foundation URL normalizes hosts in ways we don't want.
    static func parseMailboxURL(_ url: String) -> (uuid: String, leaf: String)? {
        guard let schemeRange = url.range(of: "://") else { return nil }
        let comps = url[schemeRange.upperBound...]
            .split(separator: "/", omittingEmptySubsequences: false)
        guard comps.count >= 2, !comps[0].isEmpty,
              let last = comps.last, !last.isEmpty,
              let leaf = String(last).removingPercentEncoding
        else { return nil }
        return (String(comps[0]), leaf)
    }

    /// Resolve the mailboxes a query targets. `mailboxName == nil` means "all
    /// mailboxes of the targeted accounts" (cross-mailbox search). Throws
    /// (→ JXA fallback) when the account name is unknown or nothing matches —
    /// never silently returns [] for a resolution failure, because JXA's
    /// special-mailbox accessors can succeed where leaf-name matching can't
    /// (e.g. localized mailbox names).
    private func resolveMailboxes(accountFilter: String?, mailboxName: String?) throws -> [MailboxRef] {
        var targetUUIDs: [String: String] = [:] // uuid → account name
        if let accountFilter {
            guard let record = accounts.first(where: { $0.name == accountFilter }) else {
                throw MailEnvelopeIndexError.accountUnknown(accountFilter)
            }
            targetUUIDs[record.uuid.lowercased()] = record.name
        } else {
            for record in accounts {
                targetUUIDs[record.uuid.lowercased()] = record.name
            }
        }

        let aliasSet = mailboxName.map(Self.mailboxNames(for:))
        let scope = AgentScope.current()

        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT ROWID, url, source FROM mailboxes")
        }
        var refs: [MailboxRef] = []
        for row in rows {
            guard let rowid = row["ROWID"] as Int64?,
                  let url = row["url"] as String?,
                  let (uuid, leaf) = Self.parseMailboxURL(url),
                  let accountName = targetUUIDs[uuid.lowercased()]
            else { continue }
            if let aliasSet, !aliasSet.contains(leaf.lowercased()) { continue }
            if let scope, !scope.allowsMail(account: accountName, mailbox: leaf) { continue }
            refs.append(MailboxRef(
                rowid: rowid, accountName: accountName, leaf: leaf, source: row["source"] as Int64?
            ))
        }
        guard !refs.isEmpty else {
            throw MailEnvelopeIndexError.mailboxUnresolved(mailboxName ?? "(all)")
        }
        return refs
    }

    /// Account UUIDs referenced by mailbox URLs that the account map can't
    /// name. `local://` ("On My Mac") is excluded — JXA's `accounts()` never
    /// lists it, so it is invisible to BOTH paths (parity). A non-empty result
    /// means the cache may be missing a newly added account; the caller
    /// (`MailBridge.makeFastPathIndex`) refreshes the cache TTL-limited.
    func unknownAccountUUIDs() throws -> Set<String> {
        let known = Set(accounts.map { $0.uuid.lowercased() })
        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT url FROM mailboxes")
        }
        var unknown = Set<String>()
        for row in rows {
            guard let url = row["url"] as String?,
                  !url.hasPrefix("local://"),
                  let (uuid, _) = Self.parseMailboxURL(url)
            else { continue }
            if !known.contains(uuid.lowercased()) { unknown.insert(uuid) }
        }
        return unknown
    }

    /// Per-account mailbox counts, keyed by the account's display name — the
    /// fast-path equivalent of `MailBridge.listMailboxes(account:).count` for
    /// each account, in one `mailboxes`-table scan instead of N JXA round-trips
    /// (`pippin status`). `local://` ("On My Mac") is excluded to match JXA's
    /// `accounts()`, which never lists it. Accounts with zero index rows are
    /// still returned (count 0), so the set of keys mirrors `accounts`.
    func mailboxCountsByAccount() throws -> [String: Int] {
        var uuidToName: [String: String] = [:]
        var counts: [String: Int] = [:]
        for record in accounts {
            uuidToName[record.uuid.lowercased()] = record.name
            counts[record.name] = 0
        }
        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT url FROM mailboxes")
        }
        let scope = AgentScope.current()
        for row in rows {
            guard let url = row["url"] as String?,
                  !url.hasPrefix("local://"),
                  let (uuid, leaf) = Self.parseMailboxURL(url),
                  let name = uuidToName[uuid.lowercased()],
                  scope?.allowsMail(account: name, mailbox: leaf) ?? true
            else { continue }
            counts[name, default: 0] += 1
        }
        return counts
    }

    /// Per-mailbox message and unread counts (pippin-zxsq), counted from the
    /// per-message `read`/`deleted` flags rather than read off a cached
    /// property.
    ///
    /// JXA's `mb.unreadCount()` under-reports badly — measured 8 vs 140
    /// (Exchange), 34 vs 468 (Yahoo), 64 vs 396 (Gmail INBOX) — and always in
    /// the reassuring direction. Counting here agrees exactly with `mail list
    /// --unread` on every mailbox tested, and one pass over the whole index
    /// costs ~15ms versus ~5.4s for the JXA enumeration it replaces.
    ///
    /// Label mailboxes (Gmail — see `MailboxTargets`) count through `labels`,
    /// since no message row points at them. `local://` ("On My Mac") is
    /// excluded to match JXA's `accounts()`, which never lists it.
    func mailboxSummaries(account: String?) throws -> [Mailbox] {
        var uuidToName: [String: String] = [:]
        for record in accounts {
            if account == nil || record.name == account {
                uuidToName[record.uuid.lowercased()] = record.name
            }
        }
        if let account, uuidToName.isEmpty {
            throw MailEnvelopeIndexError.accountUnknown(account)
        }
        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT mb.ROWID AS rowid, mb.url AS url,
                   CASE WHEN mb.source IS NULL
                     THEN (SELECT count(*) FROM messages m
                           WHERE m.mailbox = mb.ROWID AND m.deleted = 0)
                     ELSE (SELECT count(*) FROM messages m
                           JOIN labels l ON l.message_id = m.ROWID
                           WHERE l.mailbox_id = mb.ROWID AND m.deleted = 0)
                   END AS total,
                   CASE WHEN mb.source IS NULL
                     THEN (SELECT count(*) FROM messages m
                           WHERE m.mailbox = mb.ROWID AND m.deleted = 0 AND m.read = 0)
                     ELSE (SELECT count(*) FROM messages m
                           JOIN labels l ON l.message_id = m.ROWID
                           WHERE l.mailbox_id = mb.ROWID AND m.deleted = 0 AND m.read = 0)
                   END AS unread
            FROM mailboxes mb
            """)
        }
        var result: [Mailbox] = []
        let scope = AgentScope.current()
        for row in rows {
            guard let url = row["url"] as String?,
                  !url.hasPrefix("local://"),
                  let (uuid, leaf) = Self.parseMailboxURL(url),
                  let accountName = uuidToName[uuid.lowercased()],
                  scope?.allowsMail(account: accountName, mailbox: leaf) ?? true
            else { continue }
            result.append(Mailbox(
                name: leaf,
                account: accountName,
                messageCount: (row["total"] as Int64?).map(Int.init) ?? 0,
                unreadCount: (row["unread"] as Int64?).map(Int.init) ?? 0
            ))
        }
        guard !result.isEmpty else {
            throw MailEnvelopeIndexError.mailboxUnresolved(account ?? "(all)")
        }
        return result
    }

    // MARK: Date handling

    /// `YYYY-MM-DD` → UTC midnight, matching JXA's `new Date('YYYY-MM-DD')`
    /// (JS parses date-only strings as UTC). Deliberately NOT
    /// `MailBridge.parseFilterDate`, which is local-midnight for the
    /// shortfall-hint display — using local here would drop rows near day
    /// boundaries that the JXA path keeps.
    static func parseFilterDateUTC(_ s: String) -> Date? {
        // The bridge resolves a day to an instant first (`dayFilterInstants`).
        if let date = ISO8601DateFormatter().date(from: s) { return date }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    /// Byte-parity with JS `Date.toISOString()` — callers compare/sort these strings.
    private static func isoString(_ epoch: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    // MARK: Row plumbing

    private struct RawRow {
        let rowid: Int64
        let mailboxRowid: Int64
        let subject: String
        let address: String
        let comment: String
        let sentEpoch: Int64
        let receivedEpoch: Int64?
        let operationalEpoch: Int64
        let read: Bool
        let size: Int?
        let hasAttachment: Bool
        let header: String?
    }

    /// The shared SELECT. `NULLIF(date, 0)` — some rows carry 0 instead of
    /// NULL; both mean "use the other date column". `mb_rowid` is the mailbox
    /// the row matched, which is `m.mailbox` except for Gmail label hits
    /// (see `MailboxTargets`).
    private static func baseSelect(_ targets: MailboxTargets) -> String {
        """
        SELECT m.ROWID AS msg_rowid, \(targets.matchColumn) AS mb_rowid,
               s.subject AS subj, a.address AS addr, a.comment AS cmt,
               COALESCE(NULLIF(m.date_sent, 0), NULLIF(m.date_received, 0), 0) AS sent_epoch,
               NULLIF(m.date_received, 0) AS received_epoch,
               COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) AS operational_epoch,
               m.read AS is_read, m.size AS size,
               EXISTS(SELECT 1 FROM attachments att WHERE att.message = m.ROWID) AS has_att,
               gd.message_id_header AS header
        FROM messages m
        LEFT JOIN subjects s ON s.ROWID = m.subject
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN message_global_data gd ON gd.ROWID = m.global_message_id
        """
    }

    // Every column read is optional-with-fallback: Apple's DB can hold NULL
    // anywhere and `row["x"] as T` traps on NULL (docs/gotchas/swift.md).
    private static func rawRow(_ row: Row) -> RawRow {
        RawRow(
            rowid: row["msg_rowid"] as Int64? ?? 0,
            mailboxRowid: row["mb_rowid"] as Int64? ?? 0,
            subject: row["subj"] as String? ?? "",
            address: row["addr"] as String? ?? "",
            comment: row["cmt"] as String? ?? "",
            sentEpoch: row["sent_epoch"] as Int64? ?? 0,
            receivedEpoch: row["received_epoch"] as Int64?,
            operationalEpoch: row["operational_epoch"] as Int64? ?? 0,
            read: (row["is_read"] as Int64? ?? 0) != 0,
            size: (row["size"] as Int64?).map(Int.init),
            hasAttachment: (row["has_att"] as Int64? ?? 0) != 0,
            header: row["header"] as String?
        )
    }

    /// JXA emits `msg.sender()` — the raw From header ("Name <addr>" or bare
    /// address). Compose the same shape from the normalized columns.
    private static func composeFrom(address: String, comment: String) -> String {
        if comment.isEmpty { return address }
        if address.isEmpty { return comment }
        return "\(comment) <\(address)>"
    }

    private func buildMessages(
        _ raws: [RawRow],
        targets: MailboxTargets,
        populateTo: Bool
    ) throws -> [MailMessage] {
        let refsByRowid = targets.byRowid
        var toByMessage: [Int64: [String]] = [:]
        if populateTo, !raws.isEmpty {
            let ids = raws.map { String($0.rowid) }.joined(separator: ",")
            let rows = try dbQueue.read { db in
                try Row.fetchAll(db, sql: """
                SELECT r.message AS msg, ra.address AS addr
                FROM recipients r JOIN addresses ra ON ra.ROWID = r.address
                WHERE r.type = 0 AND r.message IN (\(ids))
                ORDER BY r.message, r.position
                """)
            }
            for row in rows {
                guard let msg = row["msg"] as Int64?, let addr = row["addr"] as String? else { continue }
                toByMessage[msg, default: []].append(addr)
            }
        }
        let messages = raws.compactMap { raw -> MailMessage? in
            guard let ref = refsByRowid[raw.mailboxRowid] else { return nil }
            return MailMessage(
                id: "\(ref.accountName)||\(ref.leaf)||\(raw.rowid)",
                account: ref.accountName,
                mailbox: ref.leaf,
                subject: raw.subject,
                from: Self.composeFrom(address: raw.address, comment: raw.comment),
                to: toByMessage[raw.rowid] ?? [],
                date: Self.isoString(raw.sentEpoch),
                receivedAt: raw.receivedEpoch.map(Self.isoString),
                read: raw.read,
                body: nil,
                size: raw.size,
                hasAttachment: raw.hasAttachment,
                messageIdHeader: raw.header.map(MailBridge.normalizeMessageId).flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        harvestMessageIdDomains(messages)
        return messages
    }

    /// pippin-09ky: feed each scanned row's Message-ID domain to the sender
    /// baseline (msgid_domain only, insert-or-ignore, one transaction). Runs
    /// after the rows are built; a store failure never touches the result.
    private func harvestMessageIdDomains(_ messages: [MailMessage]) {
        guard let baselineStore else { return }
        let entries = messages.compactMap { m -> (compoundId: String, sender: String, msgidDomain: String)? in
            guard let header = m.messageIdHeader,
                  let domain = HeaderAnomalies.emailDomain(in: header),
                  let sender = HeaderAnomalies.emailAddress(in: m.from) else { return nil }
            return (m.id, sender, domain)
        }
        baselineStore.recordScanFingerprints(entries)
    }

    /// Dedup mirroring the JXA scripts: Gmail lists the same message in both
    /// INBOX and [Gmail]/All Mail — key on the RFC Message-ID header, falling
    /// back to subject+sender+date. Order-preserving (SQL already sorted).
    private static func dedup(_ raws: [RawRow]) -> [RawRow] {
        var seen = Set<String>()
        return raws.filter { raw in
            let key = raw.header ?? "\(raw.subject)\0\(raw.address)\0\(raw.operationalEpoch)"
            return seen.insert(key).inserted
        }
    }

    private static func dateFilterSQL(after: String?, before: String?) -> String {
        var sql = ""
        if let after, let d = parseFilterDateUTC(after) {
            // JXA keeps msgDate >= afterDate
            sql += " AND COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) >= \(Int64(d.timeIntervalSince1970))"
        }
        if let before, let d = parseFilterDateUTC(before) {
            // JXA skips msgDate > beforeDate
            sql += " AND COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) <= \(Int64(d.timeIntervalSince1970))"
        }
        return sql
    }

    // MARK: - Queries

    func listMessages(
        account: String?,
        mailbox: String,
        unread: Bool,
        limit: Int,
        offset: Int,
        after: String?,
        before: String?,
        seekingAfter anchor: Cursor.Anchor? = nil
    ) throws -> [MailMessage] {
        let targets = try MailboxTargets(resolveMailboxes(accountFilter: account, mailboxName: mailbox))
        var sql = Self.baseSelect(targets) + " WHERE m.deleted = 0 AND \(targets.membershipSQL)"
        if unread { sql += " AND m.read = 0" }
        sql += Self.dateFilterSQL(after: after, before: before)
        var offset = offset
        if let anchor {
            // Seek past the last row served; rows that arrived since cannot shift the page.
            sql += """
             AND (COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) < \(anchor.epoch)
                  OR (COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) = \(anchor.epoch)
                      AND m.ROWID > \(anchor.rowid)))
            """
            offset = 0
        }
        sql += " ORDER BY operational_epoch DESC, m.ROWID ASC LIMIT \(max(1, limit)) OFFSET \(max(0, offset))"
        let raws = try dbQueue.read { db in try Row.fetchAll(db, sql: sql) }.map(Self.rawRow)
        return try buildMessages(
            raws,
            targets: targets,
            populateTo: false // JXA list rows emit to: [] — parity
        )
    }

    /// Safety cap on pre-dedup candidate rows for search/activity. Far above
    /// any real limit (CLI clamps limit to 500); keeps a pathological LIKE
    /// from materializing the whole 28k-row table.
    static let candidateCap = 5000

    /// Rows plus whether the answer ran off the end of a candidate set that was
    /// cut at `candidateCap`: older matches may then exist that were never seen.
    struct Scan {
        let messages: [MailMessage]
        let hitCandidateCap: Bool
    }

    func searchMessages(
        query: String,
        account: String?,
        mailbox: String?,
        limit: Int,
        offset: Int,
        after: String?,
        before: String?,
        to: String?,
        from: String?,
        seekingAfter anchor: Cursor.Anchor? = nil
    ) throws -> [MailMessage] {
        try searchScan(
            query: query, account: account, mailbox: mailbox, limit: limit, offset: offset,
            after: after, before: before, to: to, from: from, seekingAfter: anchor
        ).messages
    }

    func searchScan(
        query: String,
        account: String?,
        mailbox: String?,
        limit: Int,
        offset: Int,
        after: String?,
        before: String?,
        to: String?,
        from: String?,
        seekingAfter anchor: Cursor.Anchor? = nil,
        candidateCap: Int = MailEnvelopeIndex.candidateCap
    ) throws -> Scan {
        let targets = try MailboxTargets(resolveMailboxes(accountFilter: account, mailboxName: mailbox))
        // JXA parity: case-insensitive substring over subject OR the composed
        // sender string ("Name <addr>"). LIKE ... COLLATE NOCASE is ASCII-only
        // case folding vs JS toLowerCase's Unicode folding — accepted drift.
        var sql = Self.baseSelect(targets) + """
         WHERE m.deleted = 0 AND \(targets.membershipSQL)
         AND (COALESCE(s.subject, '') LIKE '%' || :query || '%' COLLATE NOCASE
              OR COALESCE(a.comment, '') || ' <' || COALESCE(a.address, '') || '>'
                 LIKE '%' || :query || '%' COLLATE NOCASE)
        """
        var arguments: [String: (any DatabaseValueConvertible)?] = ["query": query]
        if let from {
            sql += """
             AND COALESCE(a.comment, '') || ' <' || COALESCE(a.address, '') || '>'
                 LIKE '%' || :from || '%' COLLATE NOCASE
            """
            arguments["from"] = from
        }
        if let to {
            // JXA checks toRecipients().address() only (type 0, addresses not names).
            sql += """
             AND EXISTS(SELECT 1 FROM recipients r JOIN addresses ra ON ra.ROWID = r.address
                        WHERE r.message = m.ROWID AND r.type = 0
                          AND ra.address LIKE '%' || :to || '%' COLLATE NOCASE)
            """
            arguments["to"] = to
        }
        sql += Self.dateFilterSQL(after: after, before: before)
        sql += " ORDER BY operational_epoch DESC, m.ROWID ASC LIMIT \(candidateCap)"
        let fetched = try dbQueue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }.map(Self.rawRow)
        // JXA applies offset AFTER dedup, and so does the keyset anchor. A row id's zero-padded
        // form is the tiebreak, so equal-second rows resume in ROWID order.
        let deduped = Self.dedup(fetched)
        let rowKey = { (rowid: Int64) in String(format: "%020lld", rowid) }
        let start = Pagination.keysetStart(
            in: deduped, offset: max(0, offset),
            anchor: anchor.flatMap { $0.id == nil ? nil : Cursor.Anchor(epoch: $0.epoch, id: rowKey($0.rowid)) },
            key: \.operationalEpoch, id: { rowKey($0.rowid) }, descending: true
        )
        let window = Array(deduped.dropFirst(start).prefix(max(1, limit)))
        return try Scan(
            messages: buildMessages(window, targets: targets, populateTo: true),
            hitCandidateCap: fetched.count >= candidateCap && window.count < max(1, limit)
        )
    }

    /// Mail's own snippet text (`messages.summary` → `summaries.summary`) for
    /// the given compound ids, keyed by compound id (pippin-521). Only a
    /// fraction of messages carry a summary row — absent ids simply aren't in
    /// the result (callers fall back to the batch body fetch). The snippet is
    /// Mail's semantic summary, not a body prefix.
    func summariesByCompoundId(for compoundIds: [String]) throws -> [String: String] {
        var rowidToCompound: [Int64: String] = [:]
        for cid in compoundIds {
            if let rowid = Int64(cid.components(separatedBy: "||").last ?? "") {
                rowidToCompound[rowid] = cid
            }
        }
        guard !rowidToCompound.isEmpty else { return [:] }
        let ids = rowidToCompound.keys.map(String.init).joined(separator: ",")
        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT m.ROWID AS msg, su.summary AS text
            FROM messages m JOIN summaries su ON su.ROWID = m.summary
            WHERE m.ROWID IN (\(ids))
            """)
        }
        var result: [String: String] = [:]
        for row in rows {
            guard let msg = row["msg"] as Int64?, let text = row["text"] as String?,
                  !text.isEmpty, let cid = rowidToCompound[msg] else { continue }
            result[cid] = text
        }
        return result
    }

    /// The `date` each compound id's message carries in a list row
    /// (`date_sent`, falling back to `date_received`), keyed by compound id.
    /// This is the identity `MailBodyCache` checks before serving a cached body
    /// for an id that has no list row in hand (`mail show`, reply, forward):
    /// a ROWID Mail has reassigned to another message reports a different date
    /// (pippin-pvak). Ids with no message row are absent.
    func sentDatesByCompoundId(for compoundIds: [String]) throws -> [String: String] {
        var compoundByRowid: [Int64: [String]] = [:]
        for cid in compoundIds {
            if let rowid = Int64(cid.components(separatedBy: "||").last ?? "") {
                compoundByRowid[rowid, default: []].append(cid)
            }
        }
        guard !compoundByRowid.isEmpty else { return [:] }
        let ids = compoundByRowid.keys.map(String.init).joined(separator: ",")
        let rows = try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT ROWID AS msg,
                   COALESCE(NULLIF(date_sent, 0), NULLIF(date_received, 0), 0) AS sent_epoch
            FROM messages WHERE ROWID IN (\(ids))
            """)
        }
        var result: [String: String] = [:]
        for row in rows {
            guard let msg = row["msg"] as Int64?, let cids = compoundByRowid[msg] else { continue }
            let date = Self.isoString(row["sent_epoch"] as Int64? ?? 0)
            for cid in cids {
                result[cid] = date
            }
        }
        return result
    }

    func listActivity(
        account: String?,
        mailboxes: [String],
        since: Date?,
        limit: Int
    ) throws -> [MailMessage] {
        try activityScan(account: account, mailboxes: mailboxes, since: since, limit: limit).messages
    }

    func activityScan(
        account: String?,
        mailboxes: [String],
        since: Date?,
        limit: Int,
        candidateCap: Int = MailEnvelopeIndex.candidateCap
    ) throws -> Scan {
        var refs: [MailboxRef] = []
        let limited = AgentScope.current()?.mail != nil
        for name in mailboxes {
            do {
                refs += try resolveMailboxes(accountFilter: account, mailboxName: name)
            } catch MailEnvelopeIndexError.mailboxUnresolved where limited {
                // Outside the agent's limits; the others may still answer.
                continue
            }
        }
        guard !refs.isEmpty else { throw MailEnvelopeIndexError.mailboxUnresolved(mailboxes.joined(separator: ", ")) }
        let targets = MailboxTargets(refs)
        var sql = Self.baseSelect(targets) + " WHERE m.deleted = 0 AND \(targets.membershipSQL)"
        if let since {
            sql += " AND COALESCE(NULLIF(m.date_received, 0), NULLIF(m.date_sent, 0), 0) >= \(Int64(since.timeIntervalSince1970))"
        }
        sql += " ORDER BY operational_epoch DESC, m.ROWID ASC LIMIT \(candidateCap)"
        let fetched = try dbQueue.read { db in try Row.fetchAll(db, sql: sql) }.map(Self.rawRow)
        let window = Array(Self.dedup(fetched).prefix(max(1, limit)))
        return try Scan(
            messages: buildMessages(window, targets: targets, populateTo: true),
            hitCandidateCap: fetched.count >= candidateCap && window.count < max(1, limit)
        )
    }
}
