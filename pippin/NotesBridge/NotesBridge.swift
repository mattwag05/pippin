import Foundation

enum NotesBridge {
    // MARK: - Public API

    /// Outcome of a JXA query that walks an unbounded collection (notes,
    /// folders). The `timedOut` flag is set when the script's internal
    /// soft-timeout fires, so callers can surface a "partial results" advisory.
    /// Shared with `ContactsBridge.Outcome` via `BridgeOutcome<T>` (the
    /// `Decodable` conformance, used here to parse the JXA JSON, is conditional
    /// on `T: Decodable`). `MailBridge.ScanOutcome` stays separate by design.
    typealias Outcome<T: Decodable> = BridgeOutcome<T>

    /// Hard ceiling on the `limit` (page-window size) of a single `listNotes`
    /// fetch. Apple Notes JXA enumeration is slow, so the number of notes whose
    /// body/plaintext is fetched per call is capped to bound execution time.
    /// Pagination pushes `offset` down natively (the script skips the first
    /// `offset` sorted notes and returns only `pageSize + 1`), so deep pages are
    /// NOT bound by this ceiling — the all-notes sort enumeration is instead
    /// bounded by the soft timeout, surfaced as `timedOut`.
    static let maxListLimit = 500

    /// `fields` names the row fields the caller will keep (nil = all). The
    /// script skips the reads behind fields nobody asked for; a skipped field
    /// comes back as an empty string.
    static func listNotes(
        folder: String? = nil, account: String? = nil, limit: Int = 50, offset: Int = 0, seekingAfter anchor: Cursor.Anchor? = nil,
        fields: Set<String>? = nil, softTimeoutMs: Int = 22000
    ) throws -> Outcome<[NoteInfo]> {
        let clampedLimit = max(1, min(limit, maxListLimit))
        let script = buildListScript(
            folder: folder, account: account, limit: clampedLimit, offset: max(0, offset), seekingAfter: anchor,
            fields: fields, softTimeoutMs: softTimeoutMs
        )
        let json = try runScript(script, idempotent: true)
        return try decode(Outcome<[NoteInfo]>.self, from: json)
    }

    /// Keyset position of a listed note (newest modification first, then id ascending).
    static func pageAnchor(_ note: NoteInfo) -> Cursor.Anchor {
        let ms = ISODate.fractional.date(from: note.modificationDate).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0
        return Cursor.Anchor(epoch: ms, id: note.id)
    }

    static func showNote(id: String) throws -> NoteInfo {
        let script = buildShowScript(id: id)
        let json = try runScript(script, idempotent: true)
        return try decode(NoteInfo.self, from: json)
    }

    static func searchNotes(
        query: String, folder: String? = nil, account: String? = nil, limit: Int = 50, fields: Set<String>? = nil,
        softTimeoutMs: Int = 22000
    ) throws -> Outcome<[NoteInfo]> {
        let clampedLimit = max(1, min(limit, 500))
        let script = buildSearchScript(
            query: query, folder: folder, account: account, limit: clampedLimit, fields: fields, softTimeoutMs: softTimeoutMs
        )
        let json = try runScript(script, idempotent: true)
        return try decode(Outcome<[NoteInfo]>.self, from: json)
    }

    static func listFolders(account: String? = nil, softTimeoutMs: Int = 22000) throws -> Outcome<[NoteFolder]> {
        let script = buildListFoldersScript(account: account, softTimeoutMs: softTimeoutMs)
        let json = try runScript(script, idempotent: true)
        return try decode(Outcome<[NoteFolder]>.self, from: json)
    }

    /// Count notes without fetching anything else. `pippin status` and similar
    /// dashboards just want `noteCount`. `app.notes.length` is one count Apple
    /// Event; `app.notes().length` materialized every note specifier first.
    static func countNotes(folder: String? = nil) throws -> Int {
        let script = buildCountScript(folder: folder)
        let json = try runScript(script, timeoutSeconds: 10, idempotent: true)
        return try decode(NoteCount.self, from: json).count
    }

    private struct NoteCount: Decodable { let count: Int }

    static func createNote(
        title: String, body: String? = nil, folder: String? = nil, account: String? = nil, html: Bool = false
    ) throws -> BridgeActionResult {
        let script = buildCreateScript(title: title, body: body, folder: folder, account: account, html: html)
        let json = try withWriteLock { try runScript(script, timeoutSeconds: 20) }
        return try decode(BridgeActionResult.self, from: json)
    }

    static func createFolder(name: String, parent: String? = nil, dryRun: Bool = false) throws -> BridgeActionResult {
        let script = buildCreateFolderScript(name: name, parent: parent, dryRun: dryRun)
        let json = try withWriteLock { try runScript(script, timeoutSeconds: 20) }
        return try decode(BridgeActionResult.self, from: json)
    }

    static func editNote(
        id: String, title: String? = nil, body: String? = nil, append: Bool = false, html: Bool = false,
        dryRun: Bool = false, force: Bool = false
    ) throws -> NoteEditResult {
        let script = buildEditScript(id: id, title: title, body: body, append: append, html: html, dryRun: dryRun, force: force)
        let json = try withWriteLock { try runScript(script, timeoutSeconds: 20) }
        return try decode(NoteEditResult.self, from: json)
    }

    static func deleteNote(id: String) throws -> BridgeActionResult {
        let script = buildDeleteScript(id: id)
        let json = try withWriteLock { try runScript(script, timeoutSeconds: 20) }
        return try decode(BridgeActionResult.self, from: json)
    }

    // MARK: - Write lock

    static let writeLockPath = NSHomeDirectory() + "/.config/pippin/notes-write.lock"

    /// Run a Notes write while holding an exclusive advisory lock, so
    /// concurrent pippin processes take turns. An append is a read-modify-write
    /// across two Apple Events; five parallel appends all reported success and
    /// one survived (RT-30). The lock only orders pippin's own writes: an edit
    /// made in the Notes app, or a sync, can still land between the read and
    /// the write. The wait is unbounded here; each holder is bounded by its
    /// script timeout and the kernel drops the lock when a holder exits.
    static func withWriteLock<T>(path: String = writeLockPath, _ body: () throws -> T) throws -> T {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        do { return try FileLock.hold(path, body) } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.userInfo[NSFilePathErrorKey] as? String == path {
            throw NotesBridgeError.scriptFailed("Could not take the Notes write lock at \(path); nothing was written.")
        }
    }

    // MARK: - JXA Helpers

    /// JXA shared by list, search and folders: whole-column reads on the plural
    /// specifier. One Apple Event returns a property for EVERY note, where a
    /// per-note loop costs one event per note per property; that loop made
    /// `notes list` about 217 ms a row, and `notes search` hit the soft cap
    /// before it had read the vault (pippin-mo7, PERF-1/2/6).
    ///
    /// `_bulkRead` brackets the columns with two reads of the id column. A sync
    /// that adds or removes a note mid-read shifts every later index, and
    /// zipping the columns anyway would give each note its neighbour's fields,
    /// so a mismatch is retried once and then fails (DAT-09). `optional`
    /// columns that Notes refuses come back null for the caller to handle.
    ///
    /// An empty collection, or a folder that does not exist, answers the first
    /// read with -1728, so no separate length read is spent on it.
    ///
    /// `_folderIndex` reads every folder's id and name in two events and, when
    /// asked, every folder's note ids in a third through the chained specifier.
    /// Plural getters throw -1728 on an empty collection, hence the length
    /// guards. Expects `app` to be declared.
    static let jsBulkNotes = """
    function _bulkRead(spec, columns, optional) {
        var all = columns.concat(optional);
        var none = {id: []};
        all.forEach(function(c) { none[c] = []; });
        if (!spec) { return none; }
        for (var attempt = 0; attempt < 2; attempt++) {
            var ids;
            try { ids = spec.id(); } catch (e) {
                if (e.errorNumber === -1728 || /\\(-1728\\)/.test(String(e))) { return none; }
                throw e;
            }
            var out = {id: ids};
            var aligned = true;
            all.forEach(function(c) {
                try { out[c] = spec[c](); } catch (e) {
                    if (optional.indexOf(c) === -1) { throw e; }
                    out[c] = null;
                }
                if (out[c] !== null && out[c].length !== out.id.length) { aligned = false; }
            });
            var after = spec.id();
            if (aligned && after.length === out.id.length && after.join('\\n') === out.id.join('\\n')) { return out; }
        }
        throw new Error('Notes changed while it was being read. Retry.');
    }
    function _folderIndex(withNotes) {
        var spec = app.folders;
        var ids;
        try { ids = spec.id(); } catch (e) {
            if (e.errorNumber === -1728 || /\\(-1728\\)/.test(String(e))) { return {id: [], name: [], notes: []}; }
            throw e;
        }
        var out = {id: ids, name: spec.name(), notes: null};
        if (!withNotes) {
            if (out.name.length !== out.id.length) { throw new Error('Notes folders changed while they were being read. Retry.'); }
            return out;
        }
        try { out.notes = spec.notes.id(); } catch (e) { out.notes = null; }
        if (out.notes === null) {
            // Chained read refused: one read per folder. An empty folder throws.
            var each = spec();
            out.notes = [];
            for (var f = 0; f < each.length; f++) {
                try { out.notes.push(each[f].notes.id()); } catch (e) { out.notes.push([]); }
            }
        }
        if (out.name.length !== out.id.length || out.notes.length !== out.id.length) {
            throw new Error('Notes folders changed while they were being read. Retry.');
        }
        return out;
    }
    """

    /// JXA shared by every script that names a folder or an account.
    ///
    /// `_folderTree` maps each folder id to its account, parent and path. Two
    /// folders can carry one name, so a folder is known by its place in the
    /// tree. It costs three bulk reads whatever the number of folders or notes,
    /// and is read only when a row, a filter or a clash needs it. A folder
    /// whose container the bulk read does not give is asked once itself.
    ///
    /// `_findFolder` resolves a `--folder` value: an id, else a name, else a
    /// path with or without the account. Paths are compared whole and not
    /// split, because a folder name may contain "/". A value that fits several
    /// folders throws, and none returns null. Names match in any case, as Notes
    /// itself matches them.
    ///
    /// Expects `app`, `accountFilter` and `jsBulkNotes`.
    static let jsFolders = """
    var _foldersRead = null, _tree = null, _accounts = null;
    function _folders(withNotes) {
        if (_foldersRead === null || (withNotes === true && !_foldersRead.withNotes)) {
            var read = _folderIndex(withNotes === true);
            read.nameOf = {};
            read.withNotes = withNotes === true;
            read.id.forEach(function(id, i) { read.nameOf[id] = read.name[i]; });
            _foldersRead = read;
        }
        return _foldersRead;
    }
    function _accountNames() {
        if (_accounts === null) {
            var ids = app.accounts.id(), names = app.accounts.name(), out = {};
            ids.forEach(function(id, i) { out[id] = names[i]; });
            _accounts = out;
        }
        return _accounts;
    }
    // The id in a by-id specifier's display string, which costs no Apple Event.
    function _specId(spec) {
        var m = spec ? /byId\\("([^"]+)"\\)$/.exec(Automation.getDisplayString(spec)) : null;
        return m ? m[1] : null;
    }
    function _fold(s) { return String(s).normalize('NFC').toLowerCase(); }
    function _folderTree() {
        if (_tree !== null) { return _tree; }
        var read = _folders(), nameOf = read.nameOf, accounts = {}, containers = null, upOf = {}, tree = {};
        try { accounts = _accountNames(); } catch (e) { if (accountFilter !== null) { throw e; } }
        try { containers = app.folders.container(); } catch (e) {}
        if (containers && containers.length !== read.id.length) { containers = null; }
        read.id.forEach(function(id, i) {
            var up = containers ? _specId(containers[i]) : null;
            if (nameOf[up] === undefined && accounts[up] === undefined) {
                try { up = app.folders.byId(id).container().id(); } catch (e) {}
            }
            upOf[id] = up;
        });
        read.id.forEach(function(id) {
            var names = [nameOf[id]], up = upOf[id];
            for (var depth = 0; depth < 32 && nameOf[up] !== undefined; depth++) {
                names.unshift(nameOf[up]);
                up = upOf[up];
            }
            var known = accounts[up] !== undefined;
            var inner = names.join('/');
            tree[id] = {
                accountId: known ? up : null,
                account: known ? accounts[up] : null,
                parentId: nameOf[upOf[id]] !== undefined ? upOf[id] : null,
                inner: inner,
                path: known ? accounts[up] + '/' + inner : inner
            };
        });
        // An empty answer to an account filter must mean no notes, not that no
        // folder's account could be read.
        if (accountFilter !== null && read.id.length > 0 && !read.id.some(function(id) { return tree[id].accountId !== null; })) {
            throw new Error('Could not read which account the Notes folders belong to.');
        }
        _tree = tree;
        return tree;
    }
    function _namedAccounts() {
        var names = _accountNames();
        var ids = Object.keys(names);
        var hits = ids.filter(function(id) { return _fold(names[id]) === _fold(accountFilter); });
        if (hits.length === 0) {
            throw new Error('NOTESBRIDGE_ERR_ACCOUNT_NOT_FOUND: '
                + JSON.stringify({wanted: accountFilter, names: ids.map(function(id) { return names[id]; })}));
        }
        return hits;
    }
    var _wantedAccounts = accountFilter === null ? null : _namedAccounts();
    function _inAccount(folderId) {
        if (_wantedAccounts === null) { return true; }
        var at = _folderTree()[folderId];
        return at !== undefined && _wantedAccounts.indexOf(at.accountId) !== -1;
    }
    function _onlyFolder(ids, wanted) {
        ids = ids.filter(function(id, i) { return ids.indexOf(id) === i; });
        if (ids.length > 1) {
            var paths = ids.map(function(id) { var at = _folderTree()[id]; return at ? at.path : id; });
            throw new Error('NOTESBRIDGE_ERR_AMBIGUOUS_FOLDER: ' + JSON.stringify({wanted: wanted, names: paths.map(function(p, i) {
                return paths.indexOf(p) === paths.lastIndexOf(p) ? p : p + ' (id ' + ids[i] + ')';
            })}));
        }
        return ids.length === 1 ? ids[0] : null;
    }
    function _findFolder(wanted) {
        var nameOf = _folders().nameOf;
        var live = Object.keys(nameOf).filter(function(id) { return !\(jsIsTrash("nameOf[id]")) && _inAccount(id); });
        if (live.indexOf(wanted) !== -1) { return wanted; }
        var hits = live.filter(function(id) { return _fold(nameOf[id]) === _fold(wanted); });
        if (hits.length === 0 && wanted.indexOf('/') !== -1) {
            hits = live.filter(function(id) {
                var at = _folderTree()[id];
                return _fold(at.path) === _fold(wanted) || _fold(at.inner) === _fold(wanted);
            });
        }
        return _onlyFolder(hits, wanted);
    }
    """

    /// JXA shared by list and search: resolve the note collection `_notesRef`
    /// and the two ways to learn a note's folder.
    ///
    /// `_folderAt` uses the bulk `container` column: one Apple Event returns a
    /// by-id folder specifier per note, and a specifier's display string
    /// carries the folder id without asking Notes again. A folder's own `notes`
    /// list is NOT a substitute: on a real vault one folder listed notes whose
    /// container was a different folder. `_folderOfNote` asks the note itself
    /// (three events), for the rows the bulk read could not place.
    /// The folder filter reads the folder index, which the rows need anyway; a
    /// filter that fits no folder is no notes. Without a filter the index is
    /// read only once a row needs it, so an empty result costs one event. A
    /// chained `notes.container.name` read would save the index, but Notes
    /// answers it with nulls (pippin-ai5s).
    /// Expects `folderFilter`, `jsNeeds`, `jsBulkNotes` and `jsFolders`.
    static let jsResolveNotes = """
    var _filterId = folderFilter !== null ? _findFolder(folderFilter) : null;
    var _notesRef = folderFilter === null ? app.notes : (_filterId === null ? null : app.folders.byId(_filterId).notes);
    function _folderAt(cols, j) {
        var id = _specId(cols.container ? cols.container[j] : null);
        var name = id === null ? undefined : _folders().nameOf[id];
        return name === undefined ? null : {id: id, name: name};
    }
    function _accountOf(folderId) {
        var at = needAccount ? _folderTree()[folderId] : undefined;
        return at ? at.account : null;
    }
    function _folderOfNote(noteId) {
        try {
            var c = _notesRef.byId(noteId).container();
            return {id: c.id(), name: c.name()};
        } catch (e) { return {id: '', name: ''}; }
    }
    """

    /// JS flags for the optional row fields. `plainText`, `createdAt` and
    /// `account` cost reads the default output drops, so they are fetched only
    /// on request.
    static func jsNeeds(_ fields: Set<String>?) -> String {
        let plain = fields?.contains("plainText") ?? true
        let created = fields?.contains("createdAt") ?? true
        let account = fields?.contains("account") ?? true
        return "var needPlain = \(plain); var needCreated = \(created); var needAccount = \(account);"
    }

    /// Apple Notes `delete` is a soft-delete into this folder (no scriptable
    /// hard-delete / empty-trash exists — pippin-cxd). list/show/search/folders
    /// exclude it so a "deleted" note stops appearing; it still auto-purges from
    /// the trash after 30 days, exactly like the Notes UI.
    /// Notes names the folder in the user's language and the scripting
    /// dictionary has no "is deleted" flag, so every name it may carry is
    /// matched: English, plus the name Notes itself shows (pippin-nrrx).
    static let recentlyDeletedFolderNames = trashFolderNames(
        localized: notesStringsTable().flatMap { trashFolderName(in: $0, preferences: Locale.preferredLanguages) }
    )

    /// Notes' own name for the folder, per language (`[language: name]`).
    static func notesStringsTable() -> [String: [String: String]]? {
        let path = "/System/Library/PrivateFrameworks/NotesShared.framework/Resources/Localizable.loctable"
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        // Values mix strings and plural-rule dictionaries: keep only the one key.
        return (plist as? [String: Any])?.compactMapValues { language in
            ((language as? [String: Any])?["Recently Deleted"] as? String).map { ["Recently Deleted": $0] }
        }
    }

    /// The folder name in the best match for `preferences` that the table has.
    static func trashFolderName(in table: [String: [String: String]], preferences: [String]) -> String? {
        let languages = table.filter { $0.value["Recently Deleted"] != nil }.map(\.key)
        guard let best = Bundle.preferredLocalizations(from: languages, forPreferences: preferences).first else { return nil }
        return table[best]?["Recently Deleted"]
    }

    static func trashFolderNames(localized: String?) -> [String] {
        guard let localized, localized != "Recently Deleted" else { return ["Recently Deleted"] }
        return ["Recently Deleted", localized]
    }

    /// JXA boolean: `expr` (a folder name) is one of `names`.
    static func jsIsTrash(_ expr: String, names: [String] = recentlyDeletedFolderNames) -> String {
        "(" + names.map { "\(expr) === '\(jsEscape($0))'" }.joined(separator: " || ") + ")"
    }

    /// `_notesWithId`: the notes an id names. Lists print `p1200` for
    /// `x-coredata://<store>/ICNote/p1200`, and an account id names the store.
    static let jsNotesWithId = """
    function _notesWithId(wanted) {
        if (!/^p[0-9]+$/.test(wanted)) { return app.notes.whose({id: wanted})(); }
        var stores = {}, found = [];
        app.accounts.id().forEach(function(id) { var m = /^(.*\\/)ICAccount\\/p[0-9]+$/.exec(String(id)); if (m) { stores[m[1] + 'ICNote/'] = true; } });
        Object.keys(stores).forEach(function(store) { found = found.concat(app.notes.whose({id: store + wanted})()); });
        if (found.length > 1) { throw new Error('More than one note has the id ' + wanted + '. Use the full id from notes_show.'); }
        return found;
    }
    """

    /// JXA fragment for the mutating scripts: refuse a `note` that already sits
    /// in Recently Deleted. A second `delete` there is how Notes purges a note
    /// permanently (RT-32), so the delete script passes `failClosed` and treats
    /// an unreadable folder as "might be trashed". Edit tolerates an unreadable
    /// folder, since Notes itself rejects writes to a trashed note.
    /// Matches every name in `recentlyDeletedFolderNames`, like the read paths.
    static func jsRefuseTrashedNote(_ safeId: String, failClosed: Bool) -> String {
        let read = jsIsTrash("note.container().name()")
        return """
        var _trashed = false;
        \(failClosed ? "_trashed = \(read);" : "try { _trashed = \(read); } catch(e) {}")
        if (_trashed) { throw new Error('NOTESBRIDGE_ERR_IN_TRASH: \(safeId)'); }
        """
    }

    // MARK: - JXA Script Builders

    static func buildListScript(
        folder: String?, account: String? = nil, limit: Int, offset: Int = 0, seekingAfter anchor: Cursor.Anchor? = nil,
        fields: Set<String>? = nil, softTimeoutMs: Int = 22000
    ) -> String {
        let folderFilter = jsEscapeOptional(folder)
        let clampedTimeout = SoftTimeout.clamp(softTimeoutMs)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var folderFilter = \(folderFilter);
        var accountFilter = \(jsEscapeOptional(account));
        var limit = \(limit);
        var offset = \(max(0, offset));
        var anchorId = \(jsEscapeOptional(anchor?.id));
        var anchorMod = \(anchor?.epoch ?? 0);
        var softTimeoutMs = \(clampedTimeout);
        var _start = Date.now();
        var _meta = { timedOut: false };
        \(jsNeeds(fields))
        \(jsBulkNotes)
        \(jsFolders)
        \(jsResolveNotes)
        var cols = _bulkRead(
            _notesRef, ['name', 'modificationDate'].concat(needCreated ? ['creationDate'] : []),
            ['container'].concat(needPlain ? ['plaintext'] : [])
        );
        // Pure JS from here to the sort: no Apple Events. Soft-deleted notes
        // (pippin-cxd) are dropped BEFORE paging, so a page is not short.
        // Notes can report one id twice in a bulk read, so rows are keyed on the
        // note id and a repeat is skipped here, before the page window
        // (pippin-q19p).
        var rows = [];
        var _seen = {};
        for (var j = 0; j < cols.id.length; j++) {
            var _in = _folderAt(cols, j);
            if (_in && (\(jsIsTrash("_in.name")) || !_inAccount(_in.id))) { continue; }
            var _id = cols.id[j];
            if (_seen[_id]) { continue; }
            _seen[_id] = true;
            var _d = cols.modificationDate[j] || null;
            rows.push({j: j, folder: _in, mod: _d ? _d.getTime() : 0, iso: _d ? _d.toISOString() : ''});
        }
        // Newest first; ties by id so the order is total and a keyset cursor can resume in it.
        rows.sort(function(a, b) {
            if (a.mod !== b.mod) { return b.mod - a.mod; }
            var x = cols.id[a.j], y = cols.id[b.j];
            return x < y ? -1 : (x > y ? 1 : 0);
        });
        // A keyset cursor resumes after the anchor note, or at the first row sorting
        // after it when that note is gone; without one the offset applies.
        var start = offset;
        if (anchorId !== null) {
            start = rows.length;
            for (var k = 0; k < rows.length; k++) {
                if (cols.id[rows[k].j] === anchorId) { start = k + 1; break; }
            }
            if (start === rows.length) {
                for (var m = 0; m < rows.length; m++) {
                    var _id = cols.id[rows[m].j];
                    if (rows[m].mod < anchorMod || (rows[m].mod === anchorMod && _id > anchorId)) { start = m; break; }
                }
            }
        }
        // Emit only the `limit` window. The HTML body is never
        // fetched here (`notes show` does that).
        var results = [];
        for (var i = start; i < rows.length && results.length < limit; i++) {
            // Only the per-note reads below can be slow, so the soft cap is
            // checked here.
            if (Date.now() - _start > softTimeoutMs) { _meta.timedOut = true; break; }
            var row = rows[i];
            var noteId = cols.id[row.j];
            if (!row.folder) {
                row.folder = _folderOfNote(noteId);
                if (\(jsIsTrash("row.folder.name")) || !_inAccount(row.folder.id)) { continue; }
            }
            // plainText is read only when asked for: from the bulk column, or
            // per note if Notes refused the bulk read.
            var plain = '';
            if (needPlain && cols.plaintext) {
                plain = cols.plaintext[row.j] || '';
            } else if (needPlain) {
                try { plain = _notesRef.byId(noteId).plaintext() || ''; } catch (e) {}
            }
            var _created = needCreated ? cols.creationDate[row.j] : null;
            results.push({
                id: noteId,
                title: cols.name[row.j],
                plainText: plain,
                folder: row.folder.name,
                folderId: row.folder.id,
                account: _accountOf(row.folder.id),
                createdAt: _created ? _created.toISOString() : '',
                modifiedAt: row.iso
            });
        }
        JSON.stringify({results: results, meta: _meta});
        """
    }

    /// Returns `{count: N}` for the named folder (or whole vault when nil).
    /// No iteration, no body fetch: one count Apple Event.
    static func buildCountScript(folder: String?) -> String {
        let folderFilter = jsEscapeOptional(folder)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var folderFilter = \(folderFilter);
        var n = 0;
        if (folderFilter !== null) {
            var folders = app.folders.whose({name: folderFilter})();
            if (folders.length > 0) { n = folders[0].notes.length; }
        } else {
            n = app.notes.length;
        }
        JSON.stringify({count: n});
        """
    }

    static func buildShowScript(id: String) -> String {
        let safeId = jsEscape(id)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var accountFilter = null;
        \(jsBulkNotes)
        \(jsFolders)
        \(jsNotesWithId)
        var matches = _notesWithId('\(safeId)');
        if (matches.length === 0) { throw new Error('NOTESBRIDGE_ERR_NOT_FOUND: \(safeId)'); }
        var note = matches[0];
        var _fullId = note.id();
        var folderId = '';
        var folderName = '';
        try {
            var _c = note.container();
            folderId = _c.id();
            folderName = _c.name();
        } catch(e) {}
        // A soft-deleted note still resolves by id — treat it as gone (pippin-cxd).
        if (\(jsIsTrash("folderName"))) { throw new Error('NOTESBRIDGE_ERR_NOT_FOUND: \(safeId)'); }
        var accountName = null;
        try { accountName = _folderTree()[folderId].account; } catch(e) {}
        var result = {
            id: note.id(),
            title: note.name(),
            body: note.body(),
            plainText: note.plaintext(),
            folder: folderName,
            folderId: folderId,
            account: accountName,
            createdAt: note.creationDate().toISOString(),
            modifiedAt: note.modificationDate().toISOString()
        };
        JSON.stringify(result);
        """
    }

    static func buildSearchScript(
        query: String, folder: String?, account: String? = nil, limit: Int, fields: Set<String>? = nil,
        softTimeoutMs: Int = 22000
    ) -> String {
        let safeQuery = jsEscape(query)
        let folderFilter = jsEscapeOptional(folder)
        let clampedTimeout = SoftTimeout.clamp(softTimeoutMs)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var query = '\(safeQuery)'.toLowerCase();
        var folderFilter = \(folderFilter);
        var accountFilter = \(jsEscapeOptional(account));
        var limit = \(limit);
        var softTimeoutMs = \(clampedTimeout);
        var _start = Date.now();
        var _meta = { timedOut: false };
        \(jsNeeds(fields))
        \(jsBulkNotes)
        \(jsFolders)
        \(jsResolveNotes)
        // Titles and plaintext for the WHOLE collection in one Apple Event
        // each, so a query that matches nothing is still a complete answer.
        var cols = _bulkRead(
            _notesRef, ['name', 'modificationDate'].concat(needCreated ? ['creationDate'] : []),
            ['plaintext', 'container']
        );
        var plains = cols.plaintext;
        if (plains === null) {
            // Bulk plaintext refused: read it per note under the soft cap.
            // Notes not reached match on title only and the result is partial.
            plains = [];
            for (var p = 0; p < cols.id.length; p++) {
                if (Date.now() - _start > softTimeoutMs) { _meta.timedOut = true; break; }
                try { plains.push(_notesRef.byId(cols.id[p]).plaintext() || ''); } catch (e) { plains.push(''); }
            }
        }
        var rows = [];
        // Notes can report one id twice in a bulk read (the same note reached two
        // collections, or a collection listed twice). Keying the rows on the id
        // keeps a repeated note to one row, and keeps `limit` counting distinct
        // notes (pippin-q19p). A trashed repeat is skipped before this check, so
        // it cannot hide the live note.
        var _seen = {};
        for (var j = 0; j < cols.id.length; j++) {
            var title = cols.name[j] || '';
            var plain = plains[j] || '';
            if (title.toLowerCase().indexOf(query) === -1 && plain.toLowerCase().indexOf(query) === -1) { continue; }
            var _in = _folderAt(cols, j);
            // Skip soft-deleted notes (pippin-cxd).
            if (_in && (\(jsIsTrash("_in.name")) || !_inAccount(_in.id))) { continue; }
            if (_seen[cols.id[j]]) { continue; }
            _seen[cols.id[j]] = true;
            var _d = cols.modificationDate[j] || null;
            rows.push({j: j, title: title, plain: plain, folder: _in, mod: _d ? _d.getTime() : 0, iso: _d ? _d.toISOString() : ''});
        }
        // Most recently modified matches first.
        rows.sort(function(a, b) { return b.mod - a.mod; });
        var results = [];
        for (var i = 0; i < rows.length && results.length < limit; i++) {
            if (Date.now() - _start > softTimeoutMs) { _meta.timedOut = true; break; }
            var row = rows[i];
            if (!row.folder) {
                row.folder = _folderOfNote(cols.id[row.j]);
                if (\(jsIsTrash("row.folder.name")) || !_inAccount(row.folder.id)) { continue; }
            }
            var _created = needCreated ? cols.creationDate[row.j] : null;
            results.push({
                id: cols.id[row.j],
                title: row.title,
                plainText: needPlain ? row.plain : '',
                folder: row.folder.name,
                folderId: row.folder.id,
                account: _accountOf(row.folder.id),
                createdAt: _created ? _created.toISOString() : '',
                modifiedAt: row.iso
            });
        }
        JSON.stringify({results: results, meta: _meta});
        """
    }

    static func buildListFoldersScript(account: String? = nil, softTimeoutMs: Int = 22000) -> String {
        let clampedTimeout = SoftTimeout.clamp(softTimeoutMs)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var accountFilter = \(jsEscapeOptional(account));
        var softTimeoutMs = \(clampedTimeout);
        var _start = Date.now();
        var _meta = { timedOut: false };
        \(jsBulkNotes)
        \(jsFolders)
        // Six Apple Events for every folder; the count is the length of each
        // folder's id column, not a materialized note list (PERF-6).
        var _fi = _folders(true);
        var results = [];
        for (var i = 0; i < _fi.id.length; i++) {
            // Hide the soft-delete trash folder from the live folder list (pippin-cxd).
            if (\(jsIsTrash("_fi.name[i]")) || !_inAccount(_fi.id[i])) { continue; }
            var _at = _folderTree()[_fi.id[i]];
            results.push({
                id: _fi.id[i],
                name: _fi.name[i],
                account: _at.account,
                path: _at.path,
                parentId: _at.parentId,
                noteCount: _fi.notes[i].length
            });
        }
        JSON.stringify({results: results, meta: _meta});
        """
    }

    /// Convert plain text to the HTML shape Notes.app itself produces: each
    /// line becomes `<div>line</div>`, a blank line becomes `<div><br></div>`
    /// (paragraph separation falls out of that). `&`, `<`, `>` are entity-
    /// escaped first so literal text survives. A single trailing newline is
    /// dropped so it doesn't produce a stray empty div. Needed because
    /// `note.body` is an HTML property — assigning plain text collapses all
    /// newlines (issue #26).
    static func textToNotesHTML(_ text: String) -> String {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.hasSuffix("\n") { normalized.removeLast() }
        guard !normalized.isEmpty else { return "" }
        return normalized
            .components(separatedBy: "\n")
            .map { line in
                guard !line.isEmpty else { return "<div><br></div>" }
                return "<div>\(htmlEscape(line))</div>"
            }
            .joined()
    }

    private static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// JS `_withTitle(html, oldTitle, title, titleHTML)`: `html` with `title` as
    /// its first line. Notes names a note after that line, so a title written
    /// only to `note.name` is lost at the next body write (pippin-4phd). The
    /// first line is replaced only when it is exactly the old title; any other
    /// first line (a long one Notes cut short for the name, a table) is content,
    /// so the title goes above it.
    static let jsWithTitle = """
    function _norm(s) { return s.replace(/[\\s\\u00a0]+/g, ' ').trim(); }
    function _withTitle(html, oldTitle, title, titleHTML) {
        var m = /^\\s*<(div|p|h[1-6])\\b[^>]*>([\\s\\S]*?)<\\/\\1>/i.exec(html);
        if (m && !/<(div|table|object|img)\\b/i.test(m[2])) {
            var raw = m[2].replace(/<[^>]*>/g, '');
            // Notes writes entities back without the semicolon.
            var text = _norm(raw.replace(/&nbsp;?/g, ' ').replace(/&lt;?/g, '<').replace(/&gt;?/g, '>')
                .replace(/&quot;?/g, '"').replace(/&amp;?/g, '&'));
            if (text === _norm(title)) { return html; }
            if (text !== '' && text === _norm(oldTitle)) {
                // One run of text: swap it in place, which keeps the line's formatting.
                var at = m[0].indexOf('>' + raw + '<');
                var line = at === -1 ? '<div>' + titleHTML + '</div>'
                    : m[0].slice(0, at + 1) + titleHTML + m[0].slice(at + 1 + raw.length);
                return line + html.slice(m[0].length);
            }
        }
        return '<div>' + titleHTML + '</div>' + html;
    }
    """

    static func buildCreateScript(
        title: String, body: String?, folder: String?, account: String? = nil, html: Bool = false
    ) -> String {
        let safeTitle = jsEscape(title)
        let safeBody = jsEscape(html ? (body ?? "") : textToNotesHTML(body ?? ""))
        let folderFilter = jsEscapeOptional(folder)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var folderFilter = \(folderFilter);
        var accountFilter = \(jsEscapeOptional(account));
        \(jsBulkNotes)
        \(jsFolders)
        var targetId = null;
        if (folderFilter !== null) {
            targetId = _findFolder(folderFilter);
            // A missing folder is an error: falling back to the default folder
            // reported success for a note filed somewhere unasked (RT-5).
            if (targetId === null) { throw new Error('NOTESBRIDGE_ERR_FOLDER_NOT_FOUND: ' + folderFilter); }
        } else if (accountFilter !== null) {
            targetId = _onlyFolder(_wantedAccounts.map(function(id) { return app.accounts.byId(id).defaultFolder().id(); }), accountFilter);
        }
        var targetFolder = targetId === null ? null : app.folders.byId(targetId);
        var props ={name: '\(safeTitle)', body: '\(safeBody)'};
        var note;
        if (targetFolder !== null) {
            note = app.make({new: 'note', withProperties: props, at: targetFolder});
        } else {
            note = app.make({new: 'note', withProperties: props});
        }
        JSON.stringify({
            success: true,
            action: 'create',
            details: {
                id: note.id(),
                title: note.name()
            }
        });
        """
    }

    /// `app.folders` holds every folder, nested ones too; a folder's own
    /// `folders` holds only its direct children.
    static func buildCreateFolderScript(name: String, parent: String?, dryRun: Bool = false) -> String {
        """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        var folderName = '\(jsEscape(name))';
        var parentName = \(jsEscapeOptional(parent));
        var dryRun = \(dryRun);
        var accountFilter = null;
        \(jsBulkNotes)
        \(jsFolders)
        var parent = null;
        if (parentName !== null) {
            var parentId = _findFolder(parentName);
            if (parentId === null) { throw new Error('NOTESBRIDGE_ERR_FOLDER_NOT_FOUND: ' + parentName); }
            parent = app.folders.byId(parentId);
        }
        var matches = (parent || app).folders.whose({name: folderName})();
        var foundId = _onlyFolder(matches.map(function(f) { return f.id(); }), folderName);
        var folder = foundId === null ? null : app.folders.byId(foundId);
        var created = folder === null && !dryRun;
        if (created) {
            folder = app.make({new: 'folder', withProperties: {name: folderName}, at: parent || app.defaultAccount()});
        }
        var details = {name: folder ? folder.name() : folderName, created: String(created), dryRun: String(dryRun)};
        if (folder) { details.id = folder.id(); }
        JSON.stringify({success: true, action: 'create_folder', details: details});
        """
    }

    static func buildEditScript(
        id: String, title: String?, body: String?, append: Bool, html: Bool = false, dryRun: Bool = false,
        force: Bool = false
    ) -> String {
        let safeId = jsEscape(id)
        let safeTitle = jsEscapeOptional(title)
        // Append concatenates two HTML fragments, which is fine — the appended
        // fragment gets the same plain-text→HTML conversion as a replacement.
        let safeBody = jsEscapeOptional(html ? body : body.map(textToNotesHTML))
        let safeTitleHTML = jsEscapeOptional(title.map(htmlEscape))
        return """
        \(jsWithTitle)
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        \(jsNotesWithId)
        var matches = _notesWithId('\(safeId)');
        if (matches.length === 0) { throw new Error('NOTESBRIDGE_ERR_NOT_FOUND: \(safeId)'); }
        var note = matches[0];
        var _fullId = note.id();
        \(jsRefuseTrashedNote(safeId, failClosed: false))
        var newTitle = \(safeTitle);
        var newBody = \(safeBody);
        var isAppend = \(append ? "true" : "false");
        var dryRun = \(dryRun ? "true" : "false");
        // Read the current body BEFORE any write and let a failed read throw.
        // Swallowing it turned an append into a replace: the note's whole body
        // became the appended fragment (RC-04).
        var existing = note.body();
        if (typeof existing !== 'string') { throw new Error('Could not read the current note body; nothing was written.'); }
        // Notes drops images, files, scans and drawings from any body it is
        // given, so an append loses them as surely as a replace. A table is an
        // attachment too, but the body HTML carries it and it survives. An
        // attachment can be listed more than once, hence the ids.
        var attachmentsLost = 0;
        if (newBody !== null && note.attachments.length > 0) {
            var _seen = {};
            note.attachments.id().forEach(function(a) { _seen[a] = true; });
            attachmentsLost = Math.max(0, Object.keys(_seen).length - (existing.match(/<object[^>]*>\\s*<table/gi) || []).length);
        }
        if (attachmentsLost > 0 && !dryRun && !\(force)) {
            throw new Error('NOTESBRIDGE_ERR_HAS_ATTACHMENTS: ' + attachmentsLost);
        }
        var replaces = newBody !== null && !isAppend;
        var finalBody = replaces ? newBody : existing;
        var oldTitle = note.name();
        var titleLineUpdated;
        if (newTitle !== null) {
            // Rewriting a body drops attachments, and a checklist reads back as a
            // plain <ul>. A title alone is not worth that: set only the name.
            titleLineUpdated = newBody !== null || (note.attachments.length === 0 && !/<ul\\b/i.test(existing));
            if (titleLineUpdated) { finalBody = _withTitle(finalBody, oldTitle, newTitle, \(safeTitleHTML)); }
        }
        if (newBody !== null && isAppend) { finalBody += newBody; }
        if (!dryRun) {
            if (newBody !== null || titleLineUpdated) { note.body = finalBody; } else if (newTitle !== null) { note.name = newTitle; }
        }
        JSON.stringify({
            success: true,
            action: 'edit',
            details: {
                id: _fullId
            },
            title: newTitle !== null ? newTitle : oldTitle,
            previousBodyLength: existing.length,
            newBodyLength: finalBody.length,
            dryRun: dryRun,
            titleLineUpdated: titleLineUpdated,
            attachmentsLost: attachmentsLost || undefined,
            listsFlattened: (newBody !== null && isAppend && /<ul\\b/i.test(existing)) || undefined
        });
        """
    }

    static func buildDeleteScript(id: String) -> String {
        let safeId = jsEscape(id)
        return """
        var app = Application('Notes');
        app.includeStandardAdditions = true;
        \(jsNotesWithId)
        var matches = _notesWithId('\(safeId)');
        if (matches.length === 0) { throw new Error('NOTESBRIDGE_ERR_NOT_FOUND: \(safeId)'); }
        var note = matches[0];
        var _fullId = note.id();
        \(jsRefuseTrashedNote(safeId, failClosed: true))
        app.delete(note);
        JSON.stringify({
            success: true,
            action: 'delete',
            details: {
                id: _fullId
            }
        });
        """
    }

    // MARK: - Process Runner

    private static func runScript(_ script: String, timeoutSeconds: Int = 35, idempotent: Bool = false) throws -> String {
        do {
            return try ScriptRunner.run(
                script,
                timeoutSeconds: timeoutSeconds,
                appName: "Notes",
                idempotent: idempotent,
                automationBundleID: "com.apple.Notes"
            )
        } catch ScriptRunnerError.automationDenied {
            throw NotesBridgeError.accessDenied
        } catch ScriptRunnerError.timeout {
            guard idempotent else { throw ScriptRunnerError.outcomeUnknown(app: "Notes") }
            throw NotesBridgeError.timeout
        } catch let ScriptRunnerError.nonZeroExit(msg) {
            throw mapScriptFailure(msg)
        } catch let ScriptRunnerError.stderrOnSuccess(msg) {
            throw mapScriptFailure(msg)
        } catch let ScriptRunnerError.launchFailed(msg) {
            throw NotesBridgeError.scriptFailed("osascript launch failed: \(msg)")
        }
    }

    /// Map a raw osascript failure to a typed error. JXA errors always arrive
    /// as opaque stderr text, so the show/edit/delete scripts throw the
    /// sentinel `NOTESBRIDGE_ERR_NOT_FOUND: <id>` and this seam detects it,
    /// producing `.noteNotFound` (agent code `note_not_found` → exit 3) instead
    /// of `.scriptFailed` (exit 5). The osascript wrapper text looks like
    /// `execution error: Error: NOTESBRIDGE_ERR_NOT_FOUND: <id> (-2700)`, so
    /// the id is the first whitespace-delimited token after the marker.
    static func mapScriptFailure(_ msg: String) -> NotesBridgeError {
        if let id = sentinelDetail("NOTESBRIDGE_ERR_NOT_FOUND", in: msg) { return .noteNotFound(id) }
        if let id = sentinelDetail("NOTESBRIDGE_ERR_IN_TRASH", in: msg) { return .noteInTrash(id) }
        if let count = sentinelDetail("NOTESBRIDGE_ERR_HAS_ATTACHMENTS", in: msg) { return .noteHasAttachments(Int(count) ?? 1) }
        if let found = sentinelNames("NOTESBRIDGE_ERR_AMBIGUOUS_FOLDER", in: msg) {
            return .ambiguousFolder(found.wanted, matches: found.names)
        }
        if let found = sentinelNames("NOTESBRIDGE_ERR_ACCOUNT_NOT_FOUND", in: msg) {
            return .accountNotFound(found.wanted, available: found.names)
        }
        // A folder name may contain spaces: take everything up to osascript's
        // trailing " (-2700)" error number.
        if let range = msg.range(of: "NOTESBRIDGE_ERR_FOLDER_NOT_FOUND: ") {
            let name = msg[range.upperBound...].replacing(/\s*\(-\d+\)\s*$/, with: "")
            return .folderNotFound(String(name))
        }
        return .scriptFailed(msg)
    }

    /// The first whitespace-delimited token after `marker`, or nil when the
    /// message does not carry it.
    private static func sentinelDetail(_ marker: String, in msg: String) -> String? {
        guard let range = msg.range(of: marker) else { return nil }
        let tail = msg[range.upperBound...].drop { $0 == ":" || $0 == " " }
        return tail.components(separatedBy: .whitespacesAndNewlines).first ?? ""
    }

    private struct SentinelNames: Decodable { let wanted: String; let names: [String] }

    /// The JSON object after `marker`, for sentinels that carry folder or
    /// account names, which can hold spaces and any punctuation.
    private static func sentinelNames(_ marker: String, in msg: String) -> SentinelNames? {
        guard let range = msg.range(of: marker + ": "), let end = msg.lastIndex(of: "}"), range.upperBound <= end else { return nil }
        return try? JSONDecoder().decode(SentinelNames.self, from: Data(msg[range.upperBound ... end].utf8))
    }

    // MARK: - Decoder

    static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        try decodeScriptJSON(type, from: json, makeError: NotesBridgeError.decodingFailed)
    }
}
