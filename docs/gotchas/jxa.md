# JXA / Apple-App Bridge Gotchas

Session learnings for Mail, Notes, Reminders, Calendar, and the Audio/Contacts/Browser/Notes bridge family. Load this when touching any `*Bridge/` directory.

## Compound message ID

Format: `account||mailbox||numericId`. Parsed in `MailBridge` and `CompoundId` helpers. `mailbox` reflects the *resolved* mailbox name (e.g. `[Gmail]/Trash`), not the user-supplied alias.

## JXA script builders (`MailBridge.swift`)

- Scripts are built as Swift string templates and run via `osascript`.
- Shared helpers: `jsFindMailboxByName()`, `jsResolveMailbox()`, `jsMailReadyPoll()`.
- `jsResolveMailbox()` resolves user aliases (`Trash`, `Junk`, `Sent`, `Drafts`) to the provider-correct mailbox via JXA special accessors (`acct.trash()`, etc.): required because folder names vary by provider (Gmail, iCloud, Exchange).
- Tests assert on generated script *strings*: no osascript execution needed.

## Mail scan-window direction probe (GitHub #23/#24)

`list`/`search`/`activity` JXA must NOT assume `mailbox.messages()` is oldest-first. Collection direction varies. The builders probe receipt time with a guarded `dateReceived()` and fall back to `dateSent()`, then walk the true newest-N window. Assuming an order reintroduced #23/#24: `activity` surfaced 2018 mail and date-filtered searches returned empty. Operational ordering and date filters use receipt time with sent-time fallback, while emitted `date` remains sent time and optional `receivedAt` carries receipt time.

## Mail `-2700` errors need context

Generic `Application can't be found. (-2700)` text means the current automation
context could not resolve or drive Mail. It does not prove that Mail is absent.
`pippin doctor` classifies that generic form as an automation-context or app-lookup
failure. The Envelope Index path is separate: it reads metadata from a SQLite
snapshot under Full Disk Access and can remain healthy while JXA body automation
fails. A message-specific native `Message not found (-2700)` is still mapped to
the typed `message_not_found` error.

## IMAP body fetch

- Always call `msg.content()` before `msg.htmlContent()`: `content()` triggers the IMAP body download.
- Retry `htmlContent()` once after `delay(0.5)` if still null.
- **`msg.content()` is THE expensive operation** (~1 to 2s/message; the root cause of `mail list --preview` / `search --body` / `show` timeouts). `MailBridge.readMessage` is the single Swift seam for it and now reads/writes through `MailBodyCache` (`pippin/MailBridge/MailBodyCache.swift`, `~/.config/pippin/mail-cache.db`), keyed by compound id and validated by the message date, because Mail can give an id to a different message (pippin-pvak; the semantic `mail-embeddings.db` stores the date for the same reason, pippin-log5). Repeat reads are ~75× faster and `mail index`'s per-message N+1 is amortized. Pass `cache: nil` to `readMessage` to force a live fetch (`mail show --no-cache`). The cache stores the whole `MailMessage`, so read/unread state is as-of cache time; `mail search` (and any non-preview `mail list`) deliberately bypass it and stay live.

### Bulk preview caching: `mail list --preview N` (pippin-8fq)

`mail list --preview N` now reads/writes through `MailBodyCache` too, via a **2-pass** design in `MailBridge.listMessagesCached` (NOT N single-message `readMessage` spawns: that would be slower than today on a cold cache):

1. **Metadata pass**: `listMessages(preview: nil)`: cheap enumeration, no `msg.content()`. Yields the **live** read/unread + metadata rows with compound ids.
2. **Batch body pass**: for rows whose body is already cached, derive the preview locally; for misses, fetch every body in ONE osascript via `buildBatchBodiesScript` (miss ids grouped by account+mailbox, each mailbox resolved once), then write them through the cache.

Key invariants:
- **Always-on**, no flag; `mail list --preview --no-cache` opts out (every row treated as a miss → live fetch, no cache I/O). MCP clients / morning-briefing benefit automatically since they shell out to the CLI.
- **Output borrows only `bodyPreview` from the cache**: read/unread and all other metadata stay live from pass 1 (the cached `read` snapshot is never surfaced). The truncation lives in Swift (`MailBridge.bodyPreview`, UTF-16 units to match JS `substring`), so cached-hit and fresh-miss previews are derived identically.
- **`timedOut` is OR'd across both passes** (`pass1.timedOut || fetchTimedOut`): either cutting off = partial results.
- **Cache entries stay first-class**: `buildBatchBodiesScript` returns the full message shape (body + htmlBody + headers + attachments) like `buildReadScript`: *including* the `delay(0.5)` htmlContent retry, so a preview-warmed entry is byte-for-byte as complete as a `mail show` fetch and never poisons a later `mail show` (HTML mail returns null htmlBody on the first attempt right after `content()`, so the retry is load-bearing, not optional). The compounded per-message delay is bounded by `softTimeoutMs`; a large miss batch that overruns just leaves later ids for the next run.

**`mail search --body` is still deferred (pippin-1wy)**: its body match lives inside the JXA loop interleaved with dedup / offset / limit / newest-first ordering, so moving it to Swift risks changing search output; revisit once the batch path bakes in.

## JXA `att.save()` attachment gotchas (pippin-20v, 2026-04-20)

- Key is `{in: Path(dest)}`, **not** `{to: ...}`: JXA maps the AppleScript preposition (`save a in POSIX file path`). `{to:}` raises -10000 "Some data was the wrong type."
- Pre-touch the save target before `att.save()`. `Path(dest)` coercion doesn't create the file; saving into a nonexistent path errors -10000. Use `Application.currentApplication().doShellScript('/usr/bin/touch ' + shellQuote(dest))`.
- Prefer `msg.source()` over `msg.content()` to trigger IMAP fetch for attachments. `content()` only guarantees the text body: attachment binaries can stay as metadata stubs. Fall back to `content()` if `source()` throws.
- Wrap `att.mimeType()` in try/catch with a fallback (e.g. `'application/octet-stream'`). It raises "AppleEvent handler failed" (-10000) on some IMAP-backed attachments even when the attachment is fully usable.
- Gmail label'd compound ids (e.g. `||Important||`) may not resolve cleanly via `resolveMailbox`; when the message isn't in the resolved mailbox, fall back to `collectAllMailboxes` + `.messages.whose({id})()` across every mailbox (skip the already-tried one).
- `mb.messages.whose({id: x})()` accepts `x` as a **string** as well as a number: JXA coerces it to the numeric id match (confirmed via `buildBatchBodiesScript`, which injects ids as JSON strings). So a batch of ids serialized through `JSONEncoder` works without converting them back to `Int`.

## Count an outgoing message's attachments with `attachments.length`

`msg.attachments()` on an `OutgoingMessage` fails with -10000 on macOS 27.3, also when the attachments are there; `msg.attachments.length` works (checked 2026-12-14). `msg.delete()` on one does not throw but does not remove it either: it stays in `mail.outgoingMessages` until Mail quits. Mail also saves it to Drafts within minutes. So check whatever can be refused first, and never make one for a preview (pippin-dbr6).

## Per-attachment try/catch required in *read* scripts too

The same `att.mimeType()` (and `att.name()`) flakiness that bit `buildSaveAttachmentsScript` also bites any script that just enumerates attachment metadata. A single outer try/catch around the loop swallows the *entire* iteration when one field accessor throws, returning `attachments: []` even though `hasAttachment: true`. Mirror the save-script pattern: one try/catch around `msg.mailAttachments()` to populate `atts`, then per-attachment try/catch around each of `att.name()`, `att.mimeType()`, `att.fileSize()` / `downloadedSize()` with sensible fallbacks (`'attachment_' + i`, `'application/octet-stream'`, `0`). Regression test: `JXAScriptBuilderTests.testReadScriptHandlesAttachmentMimeTypeFailure`.

## Shared mail validation helpers (`MailCommand.swift`)

`validateEmailAddresses(_:field:)` and `validateAttachmentPaths(_:)` are file-private free functions used by Send/Reply/Forward: add new outgoing commands there, not inline.

## Reply/Forward quoting

Happens in Swift (`buildReplyQuote`, `buildForwardPrefix`) before the JXA send script runs, not inside osascript. Subject de-duplication (`Re:`/`Fwd:`) also in Swift via `buildReplySubject`/`buildForwardSubject`.

## A threaded reply needs `mail.reply()`, and `content` must be set before it is read

An `OutgoingMessage` has no way to set headers, so only `mail.reply(msg, {openingWindow: false})` produces `In-Reply-To` and `References` (checked in saved drafts 2026-12-14, pippin-0i7e). Mail leaves the body of such a reply empty, so Pippin sets its own quote. Reading `content()` before the first set makes Mail ignore the set without an error; `buildSendScript` sets first, then refuses to send if the body reads back empty. Mail fills in the Reply-To address as recipient, which the script replaces with the previewed ones.

To check a change here without sending, run the generated script with `msg.send()` replaced by `msg.save()` and read `source()` of the draft.

## New bridge pattern (Audio / Contacts / Browser / Notes)

JXA/subprocess bridges follow MailBridge's pattern: `nonisolated(unsafe)` vars + `DispatchGroup` concurrent pipe drain + `DispatchWorkItem` SIGTERM→SIGKILL timeout. Copy `runScript` from any existing bridge. JXA bridges are `enum` with `static` methods (not class); commands are `ParsableCommand` (not Async).

## EventKit Reminders bridge

`EKEventStore.fetchReminders(matching:)` uses a completion handler and `EKReminder` is not `Sendable`: cannot use `withCheckedThrowingContinuation` in Swift 6 strict mode. Use `DispatchSemaphore` + `nonisolated(unsafe) var` instead. See `RemindersBridge.fetchRemindersSync()`.

## Verifying privacy-gated commands: TCC blocks the freshly-built binary

Running `.build/release/pippin calendar create` / `reminders` / `contacts` / `memos transcribe` from a test shell often fails with `access_denied` (exit 4) even when the code is correct: macOS TCC attaches the Calendars/Contacts/Reminders/Full-Disk grant to the *launching app* (Terminal/iTerm/the test runner), not the unsigned freshly-built binary. That's an environment limit, not your change.

To verify parse/validation logic without the grant, branch on the exit code: **exit 4** = input parsed + validated, reached the bridge (only TCC stopped it); **exit 2** = rejected at validation. Lock the actual semantics (wall-clock time, etc.) in unit tests against the pure helper, and use the real binary only to confirm "reached the bridge, didn't reject."

## JXA typed error trap

JXA script errors arrive from `ScriptRunner` as a generic non-zero-exit failure, so a typed case like `noteNotFound` only exists if you *map* it in. The pattern (see `NotesBridge.mapScriptFailure`, `MailBridgeRunner.mapScriptFailure`): have the JXA script emit a sentinel (`NOTESBRIDGE_ERR_NOT_FOUND: <id>`, or rely on Mail's native `Message not found (-2700)`), then at the single seam where `runScript` turns a ScriptRunner failure into a `*BridgeError`, detect the sentinel/signature and throw the typed `.xNotFound(id)` case (agent code `x_not_found` → exit 3 automatically via `PippinExitCode`). Do this in ONE seam per bridge, not per call site. Without the mapping seam, every failure collapses to `script_failed`/exit 5, which is what shipped the not-found-classification bug the E2E audit caught (2026-07-15).

## Notes IDs prefix trap

Notes IDs start with `x-coredata://`: `String(id.prefix(8))` always yields `"x-coreda"`. Use `id.components(separatedBy: "/").last` for display.

## Memos progress output

Progress goes to stderr. Stdout carries only the envelope, so a stray `print()` corrupts it.

## `CalendarBridge` is `@unchecked Sendable`: parallelize reads

Multiple `bridge.listEvents(from:to:)` calls in the same command can run concurrently via `async let` (see `DigestCommand.swift` for today/upcoming pattern). Same applies anywhere you need a day-scoped + range-scoped read together.

## A note's title is its first line

Notes derives `note.name` from the first line of the body at every body write. Assigning `note.name` leaves the first line alone, so the next body write (an `--append`) restores the old title, and a body replace drops a title set in the same script (checked live 2026-12-11, pippin-4phd). To retitle, change the first line of the HTML: `NotesBridge.jsWithTitle`. A table counts in `note.attachments`, and `body()` gives no sign that a `<ul>` is a checklist, so a title-only edit leaves such bodies alone.

`notes create TITLE --body` passes the title as `name` and the body as given: it does not add a title line to the body, and the title is not duplicated (checked live 2026-12-09, pippin-90hn). A later `notes edit --title` then replaces the body's first line, which is content, not the title, so the new title goes above it.

## Writing `note.body` deletes attachments, also on an append

Checked live 2026-12-14 (pippin-ujfj): writing back a body read from the same note deletes its images and files, because `body()` inlines an image as a data URI that the setter turns into an empty line and shows a file not at all. Tables (`<object><table`) round-trip. `note.attachments` lists a file twice with one id, so count distinct ids. Lists come back as a plain `<ul>`: an ordered list is already a `<ul>` in what `body()` returns. Notes scripting has no insert or append, so `NotesBridge.buildEditScript` refuses instead.

## Soft timeout inside long-running JXA loops (mail + notes search/list/folders)

Any JXA loop that walks an unbounded collection (mailboxes, messages, notes, folders) must self-bound: the MCP `runChild` 60s hard cap will SIGKILL the child otherwise, leaving the user with no partial results.

Pattern (used by `MailBridge.buildSearchScript`, `NotesBridge.buildSearchScript`/`buildListScript`/`buildListFoldersScript`):
1. Take `softTimeoutMs: Int = 22000` builder param. Clamp to [1000, 300_000].
2. Inject `var _start = Date.now(); var _meta = { timedOut: false };` at the top of the script.
3. At the top of every iteration that does Apple-side I/O (per-mailbox, per-message, per-note, per-folder):
   ```js
   if (Date.now() - _start > softTimeoutMs) { _meta.timedOut = true; break; }
   ```
4. Wrap output as `JSON.stringify({results: results, meta: _meta})`.

In Swift the bridge returns `Outcome<T> { results, timedOut }` (mail uses a domain-specific `SearchOutcome { messages, timedOut }`; notes uses a generic `Outcome<T>`). Commands surface the flag via `output.emit(payload, timedOut:, timedOutHint:) { renderText() }`: that helper writes a stderr `Warning:`, threads `[hint]` into the agent envelope's `warnings: [...]`, and appends a `(partial results: ...)` trailer in text mode.

Defaults: the 22s soft cap (`SoftTimeout.defaultMs`) fires well before the caller-supplied ScriptRunner hard cap and the 60s MCP `runChild` failsafe (under MCP, `MailBridge.clampHardTimeout` pins hard caps to 55s). ScriptRunner's `timeoutSeconds` is caller-supplied, not a fixed constant: see `MailBridge.swift` for the per-method values. Don't raise a hard cap above the runChild failsafe without lowering it to match.

A hard cap must also sit above the soft cap it guards, with room for the script to sort and serialize afterward. Otherwise the soft cap never fires. `mail list` on one account used a 10s hard cap under the 22s soft cap. ScriptRunner treats a timeout as "Mail not running", so it relaunched Mail and retried, and every slow JXA scan (`--unread`, `--limit 500`) failed at about 20.6s instead of returning partial rows (pippin-zzdd, pippin-9rf0). `MailBridge.listScanTimeout` now floors the hard cap at the soft cap plus `softCapHeadroomSeconds`. A `timeout` that arrives at almost exactly twice a hard cap is this retry.

## Bulk property access: soft timeout alone doesn't save you (pippin-mo7)

A soft timeout self-bounds a JXA loop, but if the per-iteration body does **one Apple Event per item** (`notes[j].modificationDate()`, `msgs[j].dateSent()`), a large collection can spend the *entire* budget before the loop emits anything: the caller gets `timedOut=true` with **empty** results, which reads as "zero items" not "partial". `notes list`/`search` returned nothing on big vaults for exactly this reason.

Fix: fetch the property for the whole collection in **one** Apple Event via the bulk getter on the *plural specifier* (not the materialized array): `_notesRef.modificationDate()` returns a parallel array of all dates. Keep the specifier (`_notesRef = app.notes`), materialize elements once (`notes = _notesRef()`), bulk-fetch (`_mods = _notesRef.modificationDate()`), then the bounded loop is **pure JS** (zero Apple Events) and never starves. See `NotesBridge.jsResolveNotesAndBulkMods`. Per-note `.body()`/`.plaintext()` stay per-item but only for the returned page.

## Bulk Apple Event reads on Notes, measured (2026-11-09)

`notes list`, `search` and `folders` read whole columns with `NotesBridge.jsBulkNotes` (`_bulkRead`, `_folderIndex`). On a vault of 42 folders, medians of 5 runs, debug build: default `list` 12.8 s to 0.31 s, `list --fields all` 13.8 s to 0.34 s, a no-match `search` 22.1 s (partial) to 0.32 s (complete), `folders` 1.58 s to 0.21 s. Output was compared field by field against the per-note scripts and was identical.

- **A folder's `notes` list is not the note's container.** One folder listed 63 notes whose `container()` was a different folder, so a note-to-folder map built from `app.folders.notes.id()` mislabels rows. Use the bulk `container` column: `app.notes.container()` returns one by-id folder specifier per note in one Apple Event, and `Automation.getDisplayString(spec)` yields `...folders.byId("<id>")` without another event.
- `app.folders.notes.id()` (chained plural specifier) works and returns one id array per folder, which is what `folders` counts.
- Bulk `plaintext` for the whole vault costs less than 50 per-note reads here. The per-note read is kept only as the fallback when Notes refuses the bulk one.
- `_bulkRead` reads the id column before and after the other columns and fails after one retry on a mismatch, so a sync mid-read cannot pair a note with its neighbour's fields. It does **not** guarantee unique ids: on 2026-12-15 this vault returned 15 repeated ids in the newest 100 matches of `notes search "the"` (ids only, no content). `list` and `search` key their rows on the id, so each note is emitted once and `limit` counts distinct notes (pippin-q19p). Any new consumer of `cols.id` needs the same guard.
- The scripts are executed in JavaScriptCore against a fake Notes (`NotesScriptBehaviorTests`). In that fake, a specifier is a JS function, and a function's own `name` is read-only: define the bulk `name` getter with `Object.defineProperty`, or the assignment is silently ignored.

## A Notes folder's account and path

`NotesBridge.jsFolders` builds the folder tree from `app.folders.container()` (one by-id specifier per folder, an account or a parent folder) and `app.accounts.id()`/`.name()`: three events for the whole vault, read only when a row, a filter or a name clash needs it. A folder the bulk read does not place is asked once with `container().id()`. Resolve every folder value with `_findFolder`, never with `whose({name})[0]`: two folders can share a name, also in one account. Written against the scripting dictionary and the fake Notes in `NotesScriptBehaviorTests`, not yet checked live (pippin-566y, pippin-44xe).

## Bulk Apple Event reads on Mail, measured (pippin-25pr, 2026-11-08)

`scripts/measure-mail-bulk.sh` timed the per-message loop against plural-specifier getters on real mailboxes (Yahoo IMAP INBOX 2856, Exchange Inbox 6167, Gmail INBOX 3118, Gmail All Mail 6398; median of 3; raw rows in [`scripts/measure-mail-bulk-2026-11-08.jsonl`](../../scripts/measure-mail-bulk-2026-11-08.jsonl)):

| Read | Cost |
| --- | --- |
| Per-message loop (id, dates, read, subject, sender, size, attachments) | 66.7 ms per row on every account, so 200 rows cost 13.3s |
| One bulk getter for the WHOLE mailbox (`mb.messages.subject()` etc.) | 65 to 320 ms per property, about 0.05 ms per row |
| Volatile set in bulk (`id`, `dateReceived`, `readStatus`) | 241 to 547 ms for the whole mailbox |
| `messageId` in bulk | 0.5 to 2.1 s, fine for a background fill, not per answer |
| `mailAttachments` in bulk | 4.9 to 19 s: never bulk-read it; store `has_attachment` as nullable and fill lazily |
| `whose({dateReceived: {_greaterThan: d}})` + bulk getters | 4.6 to 9.4 s, slower than bulk-reading everything and filtering in JS |

Alignment held everywhere: every property array had the mailbox's length, `id()` was identical before and after the other reads, and 50 random per-message spot checks matched the bulk arrays on all four mailboxes. Gmail's `[Gmail]/All Mail` is nested, so `acct.mailboxes.byName('All Mail')` fails with -1728; enumerate `acct.mailboxes()` and match `name()`. A ranged AppleScript read (`messages a thru b`) was not measured because whole-mailbox bulk already meets the budget.

Plural getters throw -1728 on an empty mailbox rather than returning `[]`, so check `spec.length === 0` before treating a throw as a failure. Positional specifiers (`mb.messages[i]`) cost about 650 ms a row on a large mailbox; materialize once with `mb.messages()` and index that array.

Spotlight is not an option without Full Disk Access: `mdfind` for `com.apple.mail.emlx` and `kMDItemKind == "Mail Message"` returns 0 from a CLI on an index that is enabled (pippin-pnok).

## Parallel osascript into Mail.app: Apple Events do NOT serialize (pippin-17rq, measured 2026-07-30)

The plausible assumption that concurrent osascripts queue on Mail's main thread is **wrong**. Measured with two bounded per-account `mail search` probes (`PIPPIN_MAIL_FASTPATH=0`, 3 alternating rounds): serial total 7.32s vs concurrent total 6.08s ≈ max(1.35s, 5.97s): genuine parallelism, concurrent = max not sum. Per-account fan-out was still **not** built: wall time is bounded by the slowest account (real speedup only 1.20x on this account mix) and the JXA path is a rarely-hit, self-diagnosing fallback behind the ~70ms Envelope Index. Revisit only if the JXA fallback becomes hot AND account scan times are balanced (then speedup approaches N×). Full numbers in bd pippin-17rq (closed).

## Messages bodies live in `attributedBody` (typedstream), not `text` (pippin-cc1)

`MessagesBridge`/`MessagesDatabase` reads `~/Library/Messages/chat.db` via GRDB (not
JXA), but it shares the "the obvious column is empty" trap. On modern macOS the
`message.text` column is **NULL/empty** for almost all messages; the real body is in
`message.attributedBody` as a **typedstream** (the old `NSArchiver` format, header
`\x04\x0bstreamtyped…`): *not* an `NSKeyedArchiver` plist, so `NSKeyedUnarchiver`
**cannot** read it. The symmetric decoder is the deprecated `NSUnarchiver`, wrapped in
an ObjC `@try/@catch` shim (`CTypedStreamDecode` / `PippinDecodeAttributedBody`) because
it raises an uncatchable-from-Swift `NSException` on foreign/truncated blobs.
`MessagesDatabase.resolveBody(text:attributedBody:)` prefers a non-empty `text`, else
decodes the blob; strip the U+FFFC object-replacement marker (inline attachments) so
attachment-only messages read as "no text". SQLite `LIKE` does **not** match into BLOB
columns, so `search` can't prefilter on the blob: it decode-scans a bounded recent
window in Swift (`searchAttributedScanCap`). Reading chat.db needs Full Disk Access for
the *launching* binary's path (see permissions.md / the disclaim model).

## ScriptRunner runs a script once (pippin-z84j)

`ScriptRunner.run` never re-runs a script. With `idempotent: true` (reads, and `mail mark`) an app that is not running is launched first, inside the same deadline; the old run, time out, relaunch, run again sequence doubled the timeout and duplicated writes. A bridge wrapper maps the timeout of a non-idempotent script (Notes create/edit/delete, `mail move`, attachment save) to `ScriptRunnerError.outcomeUnknown`, which is not retryable. A new write call site gets that by leaving `idempotent` at its default. An osascript killed by any signal other than our timer is `script_crashed`, not a timeout.

Under MCP every script in the process shares one 55s budget measured from process start (`ScriptRunner.budget`), so a second script in the same command (reply reads, then sends) only gets what is left.
