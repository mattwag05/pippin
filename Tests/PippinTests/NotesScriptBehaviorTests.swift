import JavaScriptCore
@testable import PippinLib
import XCTest

/// Executes the generated Notes JXA in JavaScriptCore against a fake Notes, so
/// these tests pin what the scripts do (which reads and writes reach Notes)
/// rather than how their source text reads.
final class NotesScriptBehaviorTests: XCTestCase {
    /// Fake Notes. `__events` counts every Apple Event equivalent by name and
    /// `__writes` records every mutation, in order.
    static let fakeNotes = """
    var __clock = 1000000;
    Date.now = function() { return __clock; };
    var __events = {};
    var __writes = [];
    var __tick = 0;
    var Automation = {getDisplayString: function(spec) { return spec.__display; }};
    function __ev(name) { __events[name] = (__events[name] || 0) + 1; }
    function __total() { var n = 0; for (var k in __events) n += __events[k]; return n; }
    function __folderOf(row) {
        // A row names its folder; with two of one name it gives the id.
        for (var i = 0; i < __folders.length; i++) {
            if (__folders[i].id === row.folder || __folders[i].name === row.folder) return __folders[i];
        }
        return null;
    }
    // What a folder sits in: another folder, or an account.
    function __containerOf(f) {
        var up = f.parent || f.account || 'a-icloud';
        var folder = __folders.filter(function(x) { return x.id === up; })[0];
        if (folder) return {display: 'folders', id: up, specifier: __folder(folder)};
        var account = __accounts.filter(function(x) { return x.id === up; })[0];
        return {display: 'accounts', id: up, specifier: {
            id: function() { __ev('account.id'); return up; },
            name: function() { __ev('account.name'); return account.name; }
        }};
    }
    function __note(row) {
        var note = {
            id: function() { __ev('note.id'); return row.id; },
            plaintext: function() { __ev('note.plaintext'); __clock += __tick; return row.plain; },
            creationDate: function() { __ev('note.creationDate'); return new Date(row.created); },
            modificationDate: function() { __ev('note.modificationDate'); return new Date(row.mod); },
            container: function() {
                __ev('note.container');
                var f = __folderOf(row);
                if (!f) throw new Error('no container');
                return __folder(f);
            }
        };
        // JXA reads a property by calling it and writes it by assignment.
        Object.defineProperty(note, 'name', {
            get: function() { return function() { __ev('note.name'); return row.name; }; },
            set: function(v) { __writes.push({op: 'name', id: row.id, value: v}); row.name = v; }
        });
        Object.defineProperty(note, 'body', {
            get: function() {
                return function() {
                    __ev('note.body');
                    if (row.bodyThrows) throw new Error('Notes got an error: AppleEvent timed out.');
                    return row.body;
                };
            },
            set: function(v) { __writes.push({op: 'body', id: row.id, value: v}); row.body = v; }
        });
        // Like Notes, lists every attachment twice.
        note.attachments = {length: (row.attachments || 0) * 2, id: function() {
            var ids = [];
            for (var i = 0; i < row.attachments; i++) { ids.push('a' + i, 'a' + i); }
            return ids;
        }};
        return note;
    }
    function __notesSpec(rowsOf) {
        var spec = function() { __ev('notes()'); return rowsOf().map(__note); };
        function column(event, pick) {
            return function() {
                __ev(event);
                if (__bulkThrows[event]) throw new Error('bulk getter failed');
                var rows = rowsOf();
                if (rows.length === 0) throw new Error("Can't get object. (-1728)");
                if (__onBulk) __onBulk(event);
                return rowsOf().map(pick);
            };
        }
        spec.id = column('notes.id', function(r) { return r.id; });
        // A JS function's own `name` is read-only, so it has to be redefined.
        Object.defineProperty(spec, 'name', {value: column('notes.name', function(r) { return r.name; })});
        spec.plaintext = column('notes.plaintext', function(r) { return r.plain; });
        spec.modificationDate = column('notes.modificationDate', function(r) { return new Date(r.mod); });
        spec.creationDate = column('notes.creationDate', function(r) { return new Date(r.created); });
        // Notes answers a bulk `container` read with one by-id folder specifier per note.
        spec.container = column('notes.container', function(r) {
            var f = __folderOf(r);
            return {__display: 'Application("Notes").folders.byId("' + (f ? f.id : 'f-unlisted') + '")'};
        });
        spec.byId = function(id) {
            var hit = rowsOf().filter(function(r) { return r.id === id; })[0];
            if (!hit) throw new Error("Can't get object. (-1728)");
            return __note(hit);
        };
        spec.whose = function(cond) {
            return function() {
                __ev('notes.whose');
                return rowsOf().filter(function(r) { return r.id === cond.id; }).map(__note);
            };
        };
        Object.defineProperty(spec, 'length', {get: function() { __ev('notes.length'); return rowsOf().length; }});
        return spec;
    }
    function __folder(f) {
        return {
            id: function() { __ev('folder.id'); return f.id; },
            name: function() { __ev('folder.name'); return f.name; },
            container: function() { __ev('folder.container'); return __containerOf(f).specifier; },
            folders: __foldersSpec(function() { return __folders.filter(function(c) { return c.parent === f.id; }); }),
            notes: __notesSpec(function() { return __rows.filter(function(r) { return __folderOf(r) === f; }); })
        };
    }
    function __foldersSpec(foldersOf) {
        var spec = function() { __ev('folders()'); return foldersOf().map(__folder); };
        spec.id = function() { __ev('folders.id'); return foldersOf().map(function(f) { return f.id; }); };
        Object.defineProperty(spec, 'name', {value: function() {
            __ev('folders.name');
            return foldersOf().map(function(f) { return f.name; });
        }});
        spec.whose = function(cond) {
            return function() {
                __ev('folders.whose');
                return foldersOf().filter(function(f) { return f.name === cond.name; }).map(__folder);
            };
        };
        spec.byId = function(id) {
            var f = foldersOf().filter(function(x) { return x.id === id; })[0];
            if (!f) throw new Error("Can't get object. (-1728)");
            return __folder(f);
        };
        spec.container = function() {
            __ev('folders.container');
            if (__bulkThrows['folders.container']) throw new Error('bulk getter failed');
            return foldersOf().map(function(f) {
                var up = __containerOf(f);
                return {__display: 'Application("Notes").' + up.display + '.byId("' + up.id + '")'};
            });
        };
        // Chained plural specifier: one Apple Event for every folder's note ids.
        spec.notes = {
            id: function() {
                __ev('folders.notes.id');
                if (__bulkThrows['folders.notes.id']) throw new Error('chained getter refused');
                return foldersOf().map(function(f) {
                    return __rows.filter(function(r) { return __folderOf(r) === f; }).map(function(r) { return r.id; });
                });
            }
        };
        Object.defineProperty(spec, 'length', {get: function() { __ev('folders.length'); return foldersOf().length; }});
        return spec;
    }
    function __accountsSpec() {
        var spec = {
            id: function() {
                __ev('accounts.id');
                if (__bulkThrows['accounts.id']) throw new Error('bulk getter failed');
                return __accounts.map(function(a) { return a.id; });
            },
            name: function() { __ev('accounts.name'); return __accounts.map(function(a) { return a.name; }); },
            byId: function(id) {
                return {defaultFolder: function() {
                    return __folder(__folders.filter(function(f) { return (f.account || 'a-icloud') === id; })[0]);
                }};
            }
        };
        return spec;
    }
    function Application() {
        return {
            accounts: __accountsSpec(),
            notes: __notesSpec(function() { return __rows; }),
            folders: __foldersSpec(function() { return __folders; }),
            defaultAccount: function() { return {name: function() { return 'iCloud'; }}; },
            make: function(args) {
                if (args.new === 'folder') {
                    __writes.push({op: 'make folder', name: args.withProperties.name, at: args.at.name()});
                    return {id: function() { return 'f-new'; }, name: function() { return args.withProperties.name; }};
                }
                __writes.push({op: 'make', name: args.withProperties.name, at: args.at ? args.at.name() : null});
                __madeIn = args.at ? args.at.id() : null;
                if (__storedCreateName === null) __storedCreateName = args.withProperties.name;
                return {
                    id: function() { return 'x-coredata://new/ICNote/p999'; },
                    name: function() { return __storedCreateName; }
                };
            },
            delete: function(note) { __writes.push({op: 'delete', id: note.id()}); }
        };
    }
    var __bulkThrows = {};
    var __onBulk = null;
    var __madeIn = null;
    var __accounts = [{id: 'a-icloud', name: 'iCloud'}];
    var __folders = [
        {id: 'f-notes', name: 'Notes'}, {id: 'f-work', name: 'Work'}, {id: 'f-trash', name: 'Recently Deleted'}
    ];
    function __mk(n, folder, extra) {
        var row = {
            id: 'x-coredata://abc/ICNote/p' + n, name: 'Title ' + n, plain: 'Title ' + n + ' body text ' + n,
            body: '<div>Title ' + n + '</div><div>body text ' + n + '</div>',
            mod: Date.UTC(2026, 0, n), created: Date.UTC(2025, 0, n), folder: folder
        };
        for (var k in (extra || {})) row[k] = extra[k];
        return row;
    }
    var __storedCreateName = null;
    var __rows = [__mk(1, 'Notes'), __mk(2, 'Work'), __mk(3, 'Notes'), __mk(4, 'Recently Deleted'), __mk(5, 'Work')];
    """

    static func noteId(_ n: Int) -> String {
        "x-coredata://abc/ICNote/p\(n)"
    }

    struct ScriptError: Error, CustomStringConvertible {
        let description: String
    }

    func makeContext(setup: String = "") throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(Self.fakeNotes + "\n" + setup)
        if let exception = context.exception {
            throw ScriptError(description: "fake setup failed: \(exception)")
        }
        return context
    }

    /// Run a generated script; a thrown JS error becomes a Swift error carrying
    /// its message, as osascript's stderr would.
    func run(_ script: String, in context: JSContext) throws -> String {
        let value = context.evaluateScript(script)
        if let exception = context.exception {
            context.exception = nil
            throw ScriptError(description: exception.toString())
        }
        return try XCTUnwrap(value?.toString())
    }

    func writes(_ context: JSContext) throws -> [[String: String]] {
        let json = try XCTUnwrap(context.evaluateScript("JSON.stringify(__writes)")?.toString())
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        return raw.map { $0.compactMapValues { $0 as? String } }
    }

    func events(_ context: JSContext) throws -> [String: Int] {
        let json = try XCTUnwrap(context.evaluateScript("JSON.stringify(__events)")?.toString())
        return try JSONDecoder().decode([String: Int].self, from: Data(json.utf8))
    }

    // MARK: - notes edit (RC-04)

    func testAppendAbortsWithoutWritingWhenTheBodyReadFails() throws {
        let context = try makeContext(setup: "__rows[0].bodyThrows = true;")
        let script = NotesBridge.buildEditScript(id: Self.noteId(1), title: nil, body: "more", append: true)
        XCTAssertThrowsError(try run(script, in: context), "a failed read must fail the edit")
        // The regression: the read error was swallowed and the note body was
        // then REPLACED by the appended fragment alone.
        XCTAssertEqual(try writes(context), [], "nothing may be written after a failed read")
    }

    private func edit(
        _ n: Int, title: String? = nil, body: String? = nil, append: Bool = false, dryRun: Bool = false,
        force: Bool = false, in context: JSContext
    ) throws -> NoteEditResult {
        let script = NotesBridge.buildEditScript(
            id: Self.noteId(n), title: title, body: body, append: append, dryRun: dryRun, force: force
        )
        return try NotesBridge.decode(NoteEditResult.self, from: run(script, in: context))
    }

    func testAppendWritesTheExistingBodyPlusTheFragment() throws {
        let context = try makeContext()
        let before = "<div>Title 1</div><div>body text 1</div>"
        let result = try edit(1, body: "more", append: true, in: context)
        XCTAssertEqual(try writes(context), [["op": "body", "id": Self.noteId(1), "value": before + "<div>more</div>"]])
        XCTAssertEqual(result.previousBodyLength, before.count)
        XCTAssertEqual(result.newBodyLength, before.count + "<div>more</div>".count)
        XCTAssertFalse(result.dryRun)
        XCTAssertEqual(result.details["id"], Self.noteId(1), "existing details.id stays")
    }

    func testABodyWriteThatWouldDeleteAttachmentsIsRefused() throws {
        for append in [true, false] {
            let context = try makeContext(setup: "__rows[0].attachments = 2;")
            XCTAssertThrowsError(try edit(1, body: "more", append: append, in: context)) { error in
                let mapped = NotesBridge.mapScriptFailure("execution error: \(error) (-2700)")
                guard case .noteHasAttachments(2) = mapped else { return XCTFail("got \(mapped)") }
                XCTAssertEqual(agentErrorCode(for: mapped), "note_has_attachments")
            }
            XCTAssertEqual(try writes(context), [])

            let preview = try edit(1, body: "more", append: append, dryRun: true, in: context)
            XCTAssertEqual(preview.attachmentsLost, 2)
            XCTAssertTrue(NotesCommand.Edit.warnings(preview)?.first?.contains("--force") == true)

            XCTAssertEqual(try edit(1, body: "more", append: append, force: true, in: context).attachmentsLost, 2)
            XCTAssertEqual(try writes(context).count, 1)
        }
    }

    func testATableDoesNotBlockABodyWrite() throws {
        let table = "<div><object><table><tbody></tbody></table></object><br></div>"
        let context = try makeContext(setup: "__rows[0].attachments = 1; __rows[0].body = '\(table)';")
        let result = try edit(1, body: "more", append: true, in: context)
        XCTAssertNil(result.attachmentsLost)
        XCTAssertEqual(try writes(context).first?["value"], table + "<div>more</div>")
        _ = context.evaluateScript("__rows[0].attachments = 2; __rows[0].body = '\(table)';")
        XCTAssertThrowsError(try edit(1, body: "more", append: true, in: context), "a table and an image")
    }

    func testAppendToANoteWithAListWarns() throws {
        let context = try makeContext(setup: "__rows[0].body = '<div>Title 1</div><ul><li>a</li></ul>';")
        let result = try edit(1, body: "more", append: true, in: context)
        XCTAssertEqual(result.listsFlattened, true)
        XCTAssertTrue(NotesCommand.Edit.warnings(result)?.first?.contains("checkmarks") == true)
        XCTAssertNil(try NotesCommand.Edit.warnings(edit(2, body: "more", append: true, in: context)))
    }

    func testReplaceReportsHowMuchBodyItReplaced() throws {
        let context = try makeContext()
        let result = try edit(1, body: "x", in: context)
        XCTAssertEqual(try writes(context), [["op": "body", "id": Self.noteId(1), "value": "<div>x</div>"]])
        XCTAssertEqual(result.previousBodyLength, "<div>Title 1</div><div>body text 1</div>".count)
        XCTAssertEqual(result.newBodyLength, "<div>x</div>".count)
    }

    func testDryRunReportsLengthsAndWritesNothing() throws {
        let context = try makeContext()
        let result = try edit(1, title: "Renamed", body: "x", dryRun: true, in: context)
        XCTAssertEqual(try writes(context), [], "dry run must not write the title or the body")
        XCTAssertTrue(result.dryRun)
        XCTAssertEqual(result.title, "Renamed")
        XCTAssertEqual(result.previousBodyLength, "<div>Title 1</div><div>body text 1</div>".count)
        XCTAssertEqual(result.newBodyLength, "<div>Renamed</div><div>x</div>".count)
        XCTAssertEqual(result.details["id"], Self.noteId(1))
    }

    // Notes names a note after its first line, so a title has to land there: a
    // name-only write is undone by the next body write (pippin-4phd).

    private func bodyAfterEdit(
        title: String, body: String? = nil, append: Bool = false, html: Bool = false, name: String = "Title 1", existing: String
    ) throws -> String? {
        let context = try makeContext()
        context.setObject(existing, forKeyedSubscript: "__body" as NSString)
        context.setObject(name, forKeyedSubscript: "__name" as NSString)
        context.evaluateScript("__rows[0].body = __body; __rows[0].name = __name;")
        let script = NotesBridge.buildEditScript(id: Self.noteId(1), title: title, body: body, append: append, html: html)
        let result = try NotesBridge.decode(NoteEditResult.self, from: run(script, in: context))
        let writes = try writes(context)
        XCTAssertEqual(writes.map { $0["op"] }, ["body"], "one write, so the edit cannot half-apply")
        XCTAssertEqual(result.titleLineUpdated, true)
        XCTAssertEqual(result.newBodyLength, writes.first?["value"]?.utf16.count)
        return writes.first?["value"]
    }

    func testTitleOnlyEditReplacesTheTitleLineAndNothingElse() throws {
        XCTAssertEqual(
            try bodyAfterEdit(title: "A & <b> $& new", existing: "<div>Title 1</div>\n<div>Title 1 again</div>"),
            "<div>A &amp; &lt;b&gt; $&amp; new</div>\n<div>Title 1 again</div>"
        )
    }

    func testTitleEditKeepsTheTitleLineFormatting() throws {
        XCTAssertEqual(
            try bodyAfterEdit(title: "New", name: "b", existing: "<div><b><span style=\"font-size: 24px\">b</span></b></div><div>x</div>"),
            "<div><b><span style=\"font-size: 24px\">New</span></b></div><div>x</div>"
        )
        XCTAssertEqual(
            try bodyAfterEdit(title: "New", name: "R&D plan", existing: "<div>R&amp;D <b>plan</b><br></div><div>x</div>"),
            "<div>New</div><div>x</div>"
        )
        // Notes writes entities back without the semicolon.
        XCTAssertEqual(
            try bodyAfterEdit(title: "New", name: "R&D <t> &lt", existing: "<div>R&ampD &ltt&gt &amplt</div><div>x</div>"),
            "<div>New</div><div>x</div>"
        )
    }

    func testTitleEditNeverDropsAFirstLineThatIsNotTheTitle() throws {
        // A long first line is the note's content; Notes shows it cut short.
        let long = "<div>A long opening sentence that goes on</div><div>x</div>"
        XCTAssertEqual(try bodyAfterEdit(title: "New", name: "A long opening\u{2026}", existing: long), "<div>New</div>" + long)
        let table = "<div><object><table><tr><td><div>Title 1</div></td></tr></table></object><br></div>"
        XCTAssertEqual(try bodyAfterEdit(title: "New", existing: table), "<div>New</div>" + table)
    }

    func testTitleWithABodyKeepsBoth() throws {
        let old = "<div>Title 1</div><div>old</div>"
        XCTAssertEqual(try bodyAfterEdit(title: "New", body: "a\nb", existing: old), "<div>New</div><div>a</div><div>b</div>")
        XCTAssertEqual(try bodyAfterEdit(title: "New", body: "more", append: true, existing: old), "<div>New</div><div>old</div><div>more</div>")
        // A caller that already puts the title first does not get it twice.
        XCTAssertEqual(try bodyAfterEdit(title: "New", body: "New\na", existing: old), "<div>New</div><div>a</div>")
        XCTAssertEqual(try bodyAfterEdit(title: "New", body: "<h1>New</h1><p>a</p>", html: true, existing: old), "<h1>New</h1><p>a</p>")
    }

    func testTitleOnlyEditDoesNotRewriteABodyThatCouldLoseContent() throws {
        for setup in ["__rows[0].attachments = 1;", "__rows[0].body = '<div>Title 1</div><ul><li>a</li></ul>';"] {
            let context = try makeContext(setup: setup)
            let result = try edit(1, title: "Renamed", in: context)
            XCTAssertEqual(try writes(context), [["op": "name", "id": Self.noteId(1), "value": "Renamed"]])
            XCTAssertEqual(result.titleLineUpdated, false)
            XCTAssertEqual(result.previousBodyLength, result.newBodyLength)
        }
    }

    func testEditRefusesAnEmptyTitle() {
        XCTAssertThrowsError(try NotesCommand.Edit.parse([Self.noteId(1), "--title", " "]))
    }

    func testFailedBodyReadAlsoStopsTheTitleWrite() throws {
        // The title is written before the body, so the read has to come first.
        let context = try makeContext(setup: "__rows[0].bodyThrows = true;")
        XCTAssertThrowsError(try edit(1, title: "Renamed", body: "x", append: true, in: context))
        XCTAssertEqual(try writes(context), [])
    }

    func testEditDryRunFlagReachesTheCommandAndMCP() throws {
        XCTAssertTrue(try NotesCommand.Edit.parse([Self.noteId(1), "--body", "x", "--dry-run"]).dryRun)
        XCTAssertFalse(try NotesCommand.Edit.parse([Self.noteId(1), "--body", "x"]).dryRun)
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "notes_edit"))
        let argv = try tool.buildArgs(.object(["id": .string(Self.noteId(1)), "body": .string("x"), "dryRun": .bool(true)]))
        XCTAssertTrue(argv.contains("--dry-run"), "\(argv)")
        let plain = try tool.buildArgs(.object(["id": .string(Self.noteId(1)), "body": .string("x")]))
        XCTAssertFalse(plain.contains("--dry-run"))
    }

    // MARK: - Notes already in Recently Deleted (RT-32, RT-33)

    func testDeleteRefusesANoteAlreadyInRecentlyDeleted() throws {
        // Note 4 sits in Recently Deleted. Deleting it again is how Notes
        // purges a note for good, so the second delete must not reach Notes.
        let context = try makeContext()
        XCTAssertThrowsError(try run(NotesBridge.buildDeleteScript(id: Self.noteId(4)), in: context)) { error in
            guard case let NotesBridgeError.noteInTrash(id) = NotesBridge.mapScriptFailure("\(error)") else {
                return XCTFail("Expected noteInTrash, got \(error)")
            }
            XCTAssertEqual(id, Self.noteId(4))
        }
        XCTAssertEqual(try writes(context), [], "the purge must not happen")
    }

    func testDeleteFailsClosedWhenTheFolderCannotBeRead() throws {
        // Unknown folder means "might be in the trash": refuse, do not purge.
        let context = try makeContext(setup: "__rows[0].folder = 'gone';")
        XCTAssertThrowsError(try run(NotesBridge.buildDeleteScript(id: Self.noteId(1)), in: context))
        XCTAssertEqual(try writes(context), [])
    }

    func testDeleteOfALiveNoteStillDeletes() throws {
        let context = try makeContext()
        _ = try run(NotesBridge.buildDeleteScript(id: Self.noteId(1)), in: context)
        XCTAssertEqual(try writes(context), [["op": "delete", "id": Self.noteId(1)]])
    }

    func testEditRefusesANoteAlreadyInRecentlyDeleted() throws {
        let context = try makeContext()
        let script = NotesBridge.buildEditScript(id: Self.noteId(4), title: "x", body: "y", append: false)
        XCTAssertThrowsError(try run(script, in: context)) { error in
            guard case NotesBridgeError.noteInTrash = NotesBridge.mapScriptFailure("\(error)") else {
                return XCTFail("Expected noteInTrash, got \(error)")
            }
        }
        XCTAssertEqual(try writes(context), [])
    }

    func testNoteInTrashIsATypedNonRetryableError() {
        let error = NotesBridge.mapScriptFailure(
            "execution error: Error: NOTESBRIDGE_ERR_IN_TRASH: x-coredata://abc/ICNote/p4 (-2700)"
        )
        XCTAssertEqual(agentErrorCode(for: error), "note_in_trash")
        XCTAssertFalse(error.nextStep.retryable)
        XCTAssertTrue(error.errorDescription?.contains("x-coredata://abc/ICNote/p4") == true)
        XCTAssertFalse(error.errorDescription?.contains("NOTESBRIDGE") == true, "the JXA marker stays internal")
    }

    // MARK: - notes create --folder (RT-5)

    func testCreateKeepsTheTitleOutOfTheBody() throws {
        // Notes takes the title from the name given at create; the body is
        // stored as given, so the title must not be repeated as its first line.
        let context = try makeContext()
        let script = NotesBridge.buildCreateScript(title: "My Title", body: "first line\nsecond", folder: nil)
        _ = try run(script, in: context)
        XCTAssertTrue(try writes(context).contains(["op": "make", "name": "My Title"]))
        XCTAssertTrue(script.contains("name: 'My Title', body: '<div>first line</div><div>second</div>'"), script)
        XCTAssertFalse(script.contains("<div>My Title</div>"), "create must not add a title line")
    }

    func testCreateInAMissingFolderFailsInsteadOfUsingTheDefaultFolder() throws {
        let context = try makeContext()
        let script = NotesBridge.buildCreateScript(title: "T", body: "b", folder: "No Such Folder")
        XCTAssertThrowsError(try run(script, in: context)) { error in
            // osascript appends the error number to the message.
            guard case let NotesBridgeError.folderNotFound(name) = NotesBridge.mapScriptFailure("\(error) (-2700)") else {
                return XCTFail("Expected folderNotFound, got \(error)")
            }
            XCTAssertEqual(name, "No Such Folder", "a folder name with spaces survives")
        }
        XCTAssertEqual(try writes(context), [], "the note must not be created somewhere else")
    }

    func testCreateInAnExistingFolderAndWithNoFolderStillWork() throws {
        let context = try makeContext()
        _ = try run(NotesBridge.buildCreateScript(title: "T", body: "b", folder: "Work"), in: context)
        _ = try run(NotesBridge.buildCreateScript(title: "U", body: "b", folder: nil), in: context)
        XCTAssertEqual(try writes(context), [
            ["op": "make", "name": "T", "at": "Work"],
            ["op": "make", "name": "U"],
        ])
    }

    // MARK: - Create folder (pippin-plxk)

    private func createFolder(
        _ name: String, parent: String? = nil, dryRun: Bool = false, in context: JSContext
    ) throws -> [String: String] {
        let json = try run(NotesBridge.buildCreateFolderScript(name: name, parent: parent, dryRun: dryRun), in: context)
        return try NotesBridge.decode(BridgeActionResult.self, from: json).details
    }

    func testCreateFolderMakesAMissingFolderOnce() throws {
        let context = try makeContext()
        let made = try createFolder("Trips 'n More", in: context)
        XCTAssertEqual(made, ["id": "f-new", "name": "Trips 'n More", "created": "true", "dryRun": "false"])
        let existing = try createFolder("Work", in: context)
        XCTAssertEqual(existing, ["id": "f-work", "name": "Work", "created": "false", "dryRun": "false"])
        XCTAssertEqual(try writes(context), [["op": "make folder", "name": "Trips 'n More", "at": "iCloud"]])
    }

    func testCreateFolderInAParentLooksOnlyAtItsOwnSubfolders() throws {
        let context = try makeContext(setup: "__folders.push({id: 'f-sub', name: 'Sub', parent: 'f-work'});")
        XCTAssertEqual(try createFolder("Sub", parent: "Work", in: context)["id"], "f-sub")
        XCTAssertEqual(try createFolder("Sub", parent: "Notes", in: context)["created"], "true")
        XCTAssertEqual(try writes(context), [["op": "make folder", "name": "Sub", "at": "Notes"]])
        XCTAssertThrowsError(try createFolder("Sub", parent: "No Such", in: context)) { error in
            XCTAssertTrue("\(error)".contains("NOTESBRIDGE_ERR_FOLDER_NOT_FOUND: No Such"), "\(error)")
        }
    }

    func testCreateFolderDryRunWritesNothing() throws {
        let context = try makeContext()
        XCTAssertEqual(try createFolder("New", dryRun: true, in: context), ["name": "New", "created": "false", "dryRun": "true"])
        XCTAssertEqual(try writes(context), [])
    }

    func testCreateFolderRefusesBlankAndTrashNames() {
        XCTAssertThrowsError(try NotesCommand.FoldersCreate.parse(["  "]))
        XCTAssertThrowsError(try NotesCommand.FoldersCreate.parse(["recently deleted"]))
        XCTAssertThrowsError(try NotesCommand.FoldersCreate.parse(["x", "--folder", "Recently Deleted"]))
        XCTAssertNoThrow(try NotesCommand.FoldersCreate.parse(["x", "--folder", "Work", "--dry-run"]))
    }

    func testCreateEnvelopeReportsTheStoredTitleNotTheRequestedOne() throws {
        // Notes truncates long titles (64 chars + ellipsis). The create envelope
        // must echo what the note actually has, so callers never record a title
        // that does not exist. Regression for pippin-b1mg.
        let truncated = "Project notes · 2026-10-05 · quarterly planning review with a ve…"
        let truncatedLit = truncated.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let context = try makeContext(setup: "__storedCreateName = \"\(truncatedLit)\";")
        let script = NotesBridge.buildCreateScript(
            title: "Project notes · 2026-10-05 · quarterly planning review with a very long descriptive title",
            body: "<div>x</div>", folder: "Work", html: true
        )
        let result = try run(script, in: context)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        let details = try XCTUnwrap(raw["details"] as? [String: Any])
        XCTAssertEqual(details["title"] as? String, truncated, "create envelope must report the stored title")
        XCTAssertEqual(details["id"] as? String, "x-coredata://new/ICNote/p999")
    }

    func testFolderNotFoundIsATypedNotFoundError() {
        let error = NotesBridgeError.folderNotFound("Nope")
        XCTAssertEqual(agentErrorCode(for: error), "folder_not_found")
        XCTAssertEqual(PippinExitCode.from(error), 3)
        XCTAssertEqual(error.nextStep.nextCall?.tool, "notes_folders")
    }

    // MARK: - Read cost (PERF-1, PERF-2, PERF-6)

    /// A vault of `count` notes, alternating between two folders.
    static func vault(_ count: Int) -> String {
        "__rows = []; for (var n = 1; n <= \(count); n++) { __rows.push(__mk(n, n % 2 ? 'Notes' : 'Work')); }"
    }

    func testSearchMissReadsTheWholeVaultInAFixedNumberOfAppleEvents() throws {
        // Per-note name() + plaintext() reads made a no-match search cost two
        // Apple Events per note, so it hit the soft cap before finishing.
        let context = try makeContext(setup: Self.vault(300))
        let json = try run(NotesBridge.buildSearchScript(query: "zzz-no-such-text", folder: nil, limit: 50), in: context)
        let outcome = try NotesBridge.decode(NotesBridge.Outcome<[NoteInfo]>.self, from: json)
        XCTAssertEqual(outcome.results.count, 0)
        XCTAssertFalse(outcome.timedOut, "a miss must be a complete answer, not a partial one")
        let seen = try events(context)
        XCTAssertLessThan(seen.values.reduce(0, +), 15, "cost must not scale with the vault: \(seen)")
    }

    func testListCostDoesNotGrowWithTheNumberOfRows() throws {
        let context = try makeContext(setup: Self.vault(300))
        let json = try run(NotesBridge.buildListScript(folder: nil, limit: 50), in: context)
        let outcome = try NotesBridge.decode(NotesBridge.Outcome<[NoteInfo]>.self, from: json)
        XCTAssertEqual(outcome.results.count, 50)
        let seen = try events(context)
        XCTAssertLessThan(seen.values.reduce(0, +), 15, "about 7 Apple Events per row before: \(seen)")
    }

    func testFoldersCountNotesWithoutMaterializingThem() throws {
        let context = try makeContext()
        let json = try run(NotesBridge.buildListFoldersScript(), in: context)
        let outcome = try NotesBridge.decode(NotesBridge.Outcome<[NoteFolder]>.self, from: json)
        XCTAssertEqual(outcome.results.map(\.name), ["Notes", "Work"], "Recently Deleted stays hidden")
        XCTAssertEqual(outcome.results.map(\.noteCount), [2, 2])
        let seen = try events(context)
        XCTAssertNil(seen["notes()"], "counting must not materialize every note: \(seen)")
        XCTAssertLessThan(seen.values.reduce(0, +), 7, "cost must not scale with the folder count: \(seen)")
    }

    // MARK: - List and search behavior

    private func list(
        folder: String? = nil, account: String? = nil, limit: Int = 50, offset: Int = 0,
        seekingAfter anchor: Cursor.Anchor? = nil, fields: Set<String>? = nil, in context: JSContext
    ) throws -> NotesBridge.Outcome<[NoteInfo]> {
        let script = NotesBridge.buildListScript(
            folder: folder, account: account, limit: limit, offset: offset, seekingAfter: anchor, fields: fields
        )
        return try NotesBridge.decode(NotesBridge.Outcome<[NoteInfo]>.self, from: run(script, in: context))
    }

    private func search(
        _ query: String, folder: String? = nil, account: String? = nil, limit: Int = 50, fields: Set<String>? = nil,
        softTimeoutMs: Int = 22000, in context: JSContext
    ) throws -> NotesBridge.Outcome<[NoteInfo]> {
        let script = NotesBridge.buildSearchScript(
            query: query, folder: folder, account: account, limit: limit, fields: fields, softTimeoutMs: softTimeoutMs
        )
        return try NotesBridge.decode(NotesBridge.Outcome<[NoteInfo]>.self, from: run(script, in: context))
    }

    private func ids(_ notes: [NoteInfo]) -> [Int] {
        notes.compactMap { Int($0.id.components(separatedBy: "/p").last ?? "") }
    }

    func testListIsNewestFirstWithTheRightFolderAndNoTrashedNotes() throws {
        let context = try makeContext()
        let notes = try list(in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2, 1], "note 4 is in Recently Deleted")
        XCTAssertEqual(notes.map(\.folder), ["Work", "Notes", "Work", "Notes"])
        XCTAssertEqual(notes.map(\.folderId), ["f-work", "f-notes", "f-work", "f-notes"])
        XCTAssertEqual(notes.map(\.title), ["Title 5", "Title 3", "Title 2", "Title 1"], "each id keeps its own title")
        XCTAssertEqual(notes[0].modificationDate, "2026-01-05T00:00:00.000Z")
        XCTAssertEqual(notes[0].creationDate, "2025-01-05T00:00:00.000Z")
        XCTAssertEqual(notes[0].plainText, "Title 5 body text 5")
    }

    /// The list has the same duplicate-id exposure as search: one note reported
    /// twice must appear once, and must not shorten a page (pippin-q19p).
    func testAListRowIsNeverTheSameNoteTwice() throws {
        let context = try makeContext(setup: "__rows.push(__mk(3, 'Work'));")
        let notes = try list(limit: 3, in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2])
        XCTAssertEqual(notes.count, Set(notes.map(\.id)).count)
    }

    func testListReadsOnlyTheFieldsTheCallerKeeps() throws {
        let context = try makeContext()
        let notes = try list(fields: ["id", "title", "folder", "modifiedAt"], in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2, 1])
        XCTAssertEqual(notes.map(\.folder), ["Work", "Notes", "Work", "Notes"])
        let seen = try events(context)
        // The default output drops these, so they must not be fetched at all.
        XCTAssertNil(seen["notes.plaintext"], "\(seen)")
        XCTAssertNil(seen["note.plaintext"], "\(seen)")
        XCTAssertNil(seen["notes.creationDate"], "\(seen)")
        XCTAssertEqual(notes.map(\.plainText), ["", "", "", ""])

        let asked = try makeContext()
        let withText = try list(fields: ["id", "plainText"], in: asked).results
        XCTAssertEqual(withText[0].plainText, "Title 5 body text 5")
        XCTAssertNil(try events(asked)["notes.creationDate"])
    }

    func testListPagesAreFullEvenWhenATrashedNoteSitsInTheWindow() throws {
        // Sorted: 5, 4 (trashed), 3, 2, 1. Trashed notes are dropped before paging.
        let context = try makeContext()
        XCTAssertEqual(try ids(list(limit: 2, in: context).results), [5, 3])
        XCTAssertEqual(try ids(list(limit: 2, offset: 2, in: context).results), [2, 1])
        XCTAssertEqual(try ids(list(limit: 2, offset: 4, in: context).results), [])
    }

    func testListResumesAfterTheAnchorNoteWhenANewerNoteArrives() throws {
        let context = try makeContext()
        let page1 = try list(limit: 2, in: context).results
        XCTAssertEqual(ids(page1), [5, 3])
        let anchor = try NotesBridge.pageAnchor(XCTUnwrap(page1.last))

        context.evaluateScript("__rows.push(__mk(6, 'Notes'));") // newer than everything served
        XCTAssertEqual(try ids(list(limit: 2, offset: 2, in: context).results), [3, 2], "offset paging repeats note 3")
        let page2 = try list(limit: 2, offset: 2, seekingAfter: anchor, in: context).results
        XCTAssertEqual(ids(page2), [2, 1])
    }

    func testListResumesAtTheNextRowWhenTheAnchorNoteWasDeleted() throws {
        let context = try makeContext()
        let anchor = try NotesBridge.pageAnchor(XCTUnwrap(list(limit: 2, in: context).results.last))
        context.evaluateScript("__rows = __rows.filter(function(r) { return r.id !== '\(Self.noteId(3))'; });")
        XCTAssertEqual(try ids(list(limit: 2, offset: 2, seekingAfter: anchor, in: context).results), [2, 1])
    }

    func testListBreaksModificationTimeTiesByIdSoPagesCannotSplitATie() throws {
        let context = try makeContext(setup: "__rows[0].mod = __rows[2].mod; __rows[1].mod = __rows[2].mod;")
        let all = try ids(list(in: context).results)
        XCTAssertEqual(all, [5, 1, 2, 3], "notes 1, 2, 3 tie; ids ascend within the tie")
        let anchor = try NotesBridge.pageAnchor(XCTUnwrap(list(limit: 2, in: context).results.last))
        XCTAssertEqual(try ids(list(limit: 2, offset: 2, seekingAfter: anchor, in: context).results), [2, 3])
    }

    func testListAnchorIdIsEscapedAsAStringLiteral() throws {
        let context = try makeContext()
        let hostile = Cursor.Anchor(epoch: 0, id: "x'); __writes.push('pwned'); ('")
        XCTAssertEqual(try ids(list(seekingAfter: hostile, in: context).results), [])
        XCTAssertEqual(try writes(context), [])
    }

    func testListFolderFilterAndUnknownFolder() throws {
        let context = try makeContext()
        XCTAssertEqual(try ids(list(folder: "Work", in: context).results), [5, 2])
        XCTAssertEqual(try ids(list(folder: "No Such Folder", in: context).results), [])
        XCTAssertEqual(try ids(list(folder: "Recently Deleted", in: context).results), [], "trash stays hidden")
    }

    func testEmptyVaultIsAnEmptyListNotAnError() throws {
        // Plural getters throw -1728 on an empty collection.
        let context = try makeContext(setup: "__rows = [];")
        XCTAssertEqual(try list(in: context).results.count, 0)
        XCTAssertEqual(try search("x", in: context).results.count, 0)
    }

    // MARK: - Column alignment (DAT-09)

    func testAVaultThatChangesMidReadIsRetriedOnceAndStaysAligned() throws {
        // A sync deletes the newest note between the id read and the name
        // read, shifting every later index by one.
        let context = try makeContext(setup: """
        var __shifted = false;
        __onBulk = function(event) {
            if (event === 'notes.name' && !__shifted) { __shifted = true; __rows.shift(); }
        };
        """)
        let notes = try list(in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2], "second attempt reads the settled vault")
        for note in notes {
            let n = try XCTUnwrap(ids([note]).first)
            XCTAssertEqual(note.title, "Title \(n)", "a note must never get its neighbour's title")
            XCTAssertEqual(note.modificationDate, String(format: "2026-01-%02dT00:00:00.000Z", n))
        }
    }

    func testAVaultThatKeepsChangingFailsInsteadOfZippingMisalignedColumns() throws {
        let context = try makeContext(setup: """
        __rows = []; for (var n = 1; n <= 20; n++) { __rows.push(__mk(n, 'Notes')); }
        __onBulk = function(event) { if (event === 'notes.name') { __rows.shift(); } };
        """)
        XCTAssertThrowsError(try list(in: context)) { error in
            XCTAssertTrue("\(error)".contains("changed while it was being read"), "\(error)")
        }
        let searching = try makeContext(setup: """
        __rows = []; for (var n = 1; n <= 20; n++) { __rows.push(__mk(n, 'Notes')); }
        __onBulk = function(event) { if (event === 'notes.plaintext') { __rows.pop(); } };
        """)
        XCTAssertThrowsError(try search("title", in: searching))
    }

    // MARK: - Fallbacks when Notes refuses a bulk read

    func testListFallsBackToAskingEachNoteForItsFolder() throws {
        let context = try makeContext(setup: "__bulkThrows['notes.container'] = true;")
        let notes = try list(fields: ["id", "folder"], in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2, 1], "the trashed note is still skipped")
        XCTAssertEqual(notes.map(\.folder), ["Work", "Notes", "Work", "Notes"])
        XCTAssertEqual(try events(context)["note.container"], 5, "only the scanned window is asked")
    }

    /// A default list costs seven Apple Events whatever the vault size: ids,
    /// names, dates and containers, ids again to check nothing moved, and the
    /// folder ids and names. No `whose` lookup and no length reads (pippin-ai5s).
    func testTheDefaultListMakesSevenAppleEvents() throws {
        for folder in [nil, "Work"] {
            let context = try makeContext()
            let notes = try list(folder: folder, fields: Set(NoteInfo.essentialFields), in: context).results
            XCTAssertEqual(ids(notes), folder == nil ? [5, 3, 2, 1] : [5, 2])
            XCTAssertEqual(try events(context), [
                "notes.id": 2, "notes.name": 1, "notes.modificationDate": 1, "notes.container": 1,
                "folders.id": 1, "folders.name": 1,
            ], folder ?? "all notes")
        }
    }

    func testAFolderFilterThatMatchesNothingIsAnEmptyList() throws {
        let context = try makeContext()
        let script = NotesBridge.buildListScript(folder: "No Such Folder", limit: 50, fields: Set(NoteInfo.essentialFields))
        XCTAssertTrue(try run(script, in: context).contains(#""results":[]"#))
    }

    func testListFallsBackToPerNotePlaintext() throws {
        let context = try makeContext(setup: "__bulkThrows['notes.plaintext'] = true;")
        let notes = try list(limit: 2, in: context).results
        XCTAssertEqual(notes.map(\.plainText), ["Title 5 body text 5", "Title 3 body text 3"])
        XCTAssertEqual(try events(context)["note.plaintext"], 2)
    }

    func testANoteInAFolderNotesDoesNotListKeepsAnEmptyFolder() throws {
        let context = try makeContext(setup: "__rows[0].folder = 'Elsewhere';")
        let note = try XCTUnwrap(list(in: context).results.last)
        XCTAssertEqual(ids([note]), [1])
        XCTAssertEqual(note.folder, "")
        XCTAssertEqual(note.folderId, "")
    }

    // MARK: - Search

    func testSearchMatchesTitleOrBodyCaseInsensitivelyNewestFirst() throws {
        let context = try makeContext(setup: """
        __rows[0].plain = 'has the Needle in its body';
        __rows[4].name = 'NEEDLE in the title';
        __rows[3].plain = 'needle in a trashed note';
        """)
        let notes = try search("needle", in: context).results
        XCTAssertEqual(ids(notes), [5, 1], "newest first, trashed note 4 excluded")
        XCTAssertEqual(notes.map(\.title), ["NEEDLE in the title", "Title 1"])
        XCTAssertEqual(notes[1].plainText, "has the Needle in its body")
        XCTAssertEqual(notes.map(\.folder), ["Work", "Notes"])
        XCTAssertEqual(try ids(search("title", limit: 2, in: context).results), [5, 3])
        XCTAssertEqual(try ids(search("title", folder: "Work", in: context).results), [5, 2])
    }

    /// Notes can hand back the same note id twice in one bulk read (a note that
    /// reached two collections, or a collection listed twice). The row loop used
    /// to key on the column index, so the note came back twice and `limit`
    /// counted it twice (pippin-q19p).
    func testASearchRowIsNeverTheSameNoteTwice() throws {
        let context = try makeContext(setup: "__rows.push(__mk(3, 'Work'));")
        let notes = try search("title", in: context).results
        XCTAssertEqual(ids(notes), [5, 3, 2, 1], "the repeating note yields one row")
        XCTAssertEqual(notes.count, Set(notes.map(\.id)).count)
    }

    /// The duplicate must not eat the page either: a caller asking for two
    /// results gets two different notes.
    func testDuplicateRowsDoNotConsumeTheSearchLimit() throws {
        let context = try makeContext(setup: "__rows.push(__mk(5, 'Work'), __mk(5, 'Work'), __mk(3, 'Notes'));")
        let notes = try search("title", limit: 2, in: context).results
        XCTAssertEqual(ids(notes), [5, 3])
    }

    /// A note that is trashed in one collection and live in another keeps the
    /// live row rather than being dropped with the trashed duplicate, whichever
    /// of the two the bulk read puts first.
    func testADuplicateInTheTrashDoesNotHideTheLiveNote() throws {
        let duplicateLast = try makeContext(setup: "__rows.push(__mk(1, 'Recently Deleted'));")
        let notes = try search("title", in: duplicateLast).results
        XCTAssertEqual(ids(notes), [5, 3, 2, 1])
        XCTAssertEqual(notes.last?.folder, "Notes")

        let duplicateFirst = try makeContext(setup: "__rows.unshift(__mk(1, 'Recently Deleted'));")
        let reordered = try search("title", in: duplicateFirst).results
        XCTAssertEqual(ids(reordered), [5, 3, 2, 1])
        XCTAssertEqual(reordered.last?.folder, "Notes")
    }

    func testSearchOmitsPlaintextFromRowsThatWillNotCarryIt() throws {
        let context = try makeContext()
        let notes = try search("body text", fields: ["id", "title"], in: context).results
        XCTAssertEqual(notes.count, 4, "the body is still what was searched")
        XCTAssertEqual(Set(notes.map(\.plainText)), [""])
    }

    func testSearchFallsBackToPerNotePlaintextAndReportsAnUnfinishedScan() throws {
        let refused = try makeContext(setup: "__bulkThrows['notes.plaintext'] = true; __rows[0].plain = 'needle';")
        let complete = try search("needle", in: refused)
        XCTAssertEqual(ids(complete.results), [1])
        XCTAssertFalse(complete.timedOut)

        // Each per-note read costs 400 ms against a 1 s soft cap.
        let slow = try makeContext(setup: """
        __bulkThrows['notes.plaintext'] = true; __tick = 400; __rows[4].plain = 'needle';
        """)
        let partial = try search("needle", softTimeoutMs: 1000, in: slow)
        XCTAssertTrue(partial.timedOut, "an unfinished scan must say so")
        XCTAssertEqual(ids(partial.results), [], "note 5 was never reached, and that is reported, not hidden")
    }

    // MARK: - Folders and count

    func testFoldersFallBackWhenTheChainedReadIsRefused() throws {
        let context = try makeContext(setup: "__bulkThrows['folders.notes.id'] = true;")
        let json = try run(NotesBridge.buildListFoldersScript(), in: context)
        let outcome = try NotesBridge.decode(NotesBridge.Outcome<[NoteFolder]>.self, from: json)
        XCTAssertEqual(outcome.results.map(\.noteCount), [2, 2])
        XCTAssertEqual(outcome.results.map(\.id), ["f-notes", "f-work"])
    }

    func testAnEmptyFolderCountsZero() throws {
        let context = try makeContext(setup: "__folders.push({id: 'f-empty', name: 'Empty'});")
        let json = try run(NotesBridge.buildListFoldersScript(), in: context)
        let outcome = try NotesBridge.decode(NotesBridge.Outcome<[NoteFolder]>.self, from: json)
        XCTAssertEqual(outcome.results.last?.name, "Empty")
        XCTAssertEqual(outcome.results.last?.noteCount, 0)
    }

    func testCountIsOneCountEvent() throws {
        let context = try makeContext()
        XCTAssertEqual(try run(NotesBridge.buildCountScript(folder: nil), in: context), #"{"count":5}"#)
        XCTAssertEqual(try events(context), ["notes.length": 1])
        let inFolder = try makeContext()
        XCTAssertEqual(try run(NotesBridge.buildCountScript(folder: "Work"), in: inFolder), #"{"count":2}"#)
        XCTAssertNil(try events(inFolder)["notes()"])
    }

    // MARK: - Accounts and folders with one name (pippin-566y, pippin-44xe)

    /// iCloud: Notes, Work (note 2), Work/Archive (note 3), "Q1/Q2" (note 5).
    /// Gmail: Notes (note 6), Work (note 7), Work/Archive.
    static let twoAccounts = """
    __accounts = [{id: 'a-icloud', name: 'iCloud'}, {id: 'a-gmail', name: 'Gmail'}];
    __folders = [
        {id: 'f-notes', name: 'Notes'}, {id: 'f-work', name: 'Work'}, {id: 'f-arch', name: 'Archive', parent: 'f-work'},
        {id: 'f-slash', name: 'Q1/Q2'}, {id: 'f-trash', name: 'Recently Deleted'},
        {id: 'g-notes', name: 'Notes', account: 'a-gmail'}, {id: 'g-work', name: 'Work', account: 'a-gmail'},
        {id: 'g-arch', name: 'Archive', parent: 'g-work'}, {id: 'g-trash', name: 'Recently Deleted', account: 'a-gmail'}
    ];
    __rows = [
        __mk(1, 'f-notes'), __mk(2, 'f-work'), __mk(3, 'f-arch'), __mk(4, 'f-trash'), __mk(5, 'f-slash'),
        __mk(6, 'g-notes'), __mk(7, 'g-work'), __mk(8, 'g-trash')
    ];
    """

    private func folders(account: String? = nil, in context: JSContext) throws -> [NoteFolder] {
        let json = try run(NotesBridge.buildListFoldersScript(account: account), in: context)
        return try NotesBridge.decode(NotesBridge.Outcome<[NoteFolder]>.self, from: json).results
    }

    /// The typed error a throwing script reaches the caller as.
    private func bridgeError(_ body: () throws -> Void) -> NotesBridgeError? {
        do { try body() } catch { return NotesBridge.mapScriptFailure("execution error: \(error) (-2700)") }
        return nil
    }

    private func assertAmbiguous(_ matches: [String], line: UInt = #line, _ body: () throws -> Void) {
        guard case let .ambiguousFolder(_, found)? = bridgeError(body) else { return XCTFail("not ambiguous", line: line) }
        XCTAssertEqual(found, matches, line: line)
    }

    func testNotesNameTheirAccountThroughNestedFolders() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        let notes = try list(in: context).results
        XCTAssertEqual(ids(notes), [7, 6, 5, 3, 2, 1])
        XCTAssertEqual(notes.map(\.account), ["Gmail", "Gmail", "iCloud", "iCloud", "iCloud", "iCloud"])
        let seen = try events(context)
        XCTAssertNil(seen["folder.container"], "one bulk read places every folder: \(seen)")
        XCTAssertEqual(try search("title 3", in: context).results.map(\.account), ["iCloud"])

        let shown = try run(NotesBridge.buildShowScript(id: Self.noteId(3)), in: context)
        XCTAssertEqual(try NotesBridge.decode(NoteInfo.self, from: shown).account, "iCloud")
    }

    func testAccountIsReadOnlyWhenAsked() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        XCTAssertNil(try list(fields: Set(NoteInfo.essentialFields), in: context).results[0].account)
        let seen = try events(context)
        XCTAssertNil(seen["accounts.id"], "\(seen)")
        XCTAssertNil(seen["folders.container"], "\(seen)")
        XCTAssertEqual(try list(fields: ["id", "account"], in: context).results[0].account, "Gmail")
    }

    func testARefusedContainerReadAsksEachFolderOnce() throws {
        let context = try makeContext(
            setup: Self.twoAccounts + "for (var n = 10; n < 60; n++) { __rows.push(__mk(n, 'f-arch')); }"
                + "__bulkThrows['folders.container'] = true;"
        )
        let notes = try list(limit: 100, in: context).results
        XCTAssertEqual(notes.count, 56)
        XCTAssertEqual(notes.last?.account, "iCloud")
        XCTAssertEqual(try events(context)["folder.container"], 9, "one read per folder, not per note")
    }

    func testUnreadableAccountsLeaveTheListWholeButFailAnAccountFilter() throws {
        let context = try makeContext(setup: Self.twoAccounts + "__bulkThrows['accounts.id'] = true;")
        let notes = try list(in: context).results
        XCTAssertEqual(notes.count, 6)
        XCTAssertNil(notes[0].account)
        XCTAssertThrowsError(try list(account: "iCloud", in: context), "not an empty answer")
    }

    func testAFolderLoopEndsWithoutAnAccount() throws {
        let context = try makeContext(setup: Self.twoAccounts + "__folders[1].parent = 'f-arch';")
        XCTAssertNil(try list(folder: "f-work", in: context).results.first?.account)
    }

    func testFoldersShowAccountPathAndParent() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        let all = try folders(in: context)
        XCTAssertEqual(all.map(\.path), [
            "iCloud/Notes", "iCloud/Work", "iCloud/Work/Archive", "iCloud/Q1/Q2",
            "Gmail/Notes", "Gmail/Work", "Gmail/Work/Archive",
        ])
        XCTAssertEqual(all.map(\.parentId), [nil, nil, "f-work", nil, nil, nil, "g-work"])
        XCTAssertEqual(all.map(\.noteCount), [1, 1, 1, 1, 1, 1, 0])
        XCTAssertEqual(try folders(account: "gmail", in: context).map(\.id), ["g-notes", "g-work", "g-arch"])
    }

    func testTheAccountFilterAppliesBeforePagingAndToSearch() throws {
        for setup in ["", "__bulkThrows['notes.container'] = true;"] {
            let context = try makeContext(setup: Self.twoAccounts + setup)
            XCTAssertEqual(try ids(list(account: "iCloud", limit: 2, in: context).results), [5, 3])
            XCTAssertEqual(try ids(list(account: "Gmail", in: context).results), [7, 6])
            XCTAssertEqual(try ids(search("title", account: "gmail", in: context).results), [7, 6])
        }
    }

    func testAnUnknownAccountIsATypedErrorEverywhere() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        let calls: [() throws -> Void] = [
            { _ = try self.list(account: "Yahoo", in: context) },
            { _ = try self.search("x", account: "Yahoo", in: context) },
            { _ = try self.folders(account: "Yahoo", in: context) },
            { _ = try self.run(NotesBridge.buildCreateScript(title: "T", body: nil, folder: nil, account: "Yahoo"), in: context) },
        ]
        for call in calls {
            let error = try XCTUnwrap(bridgeError(call))
            XCTAssertEqual(error.agentCode, "account_not_found")
            XCTAssertEqual(error.errorDescription, "No Notes account named \"Yahoo\". Accounts: iCloud, Gmail.")
            XCTAssertEqual(PippinExitCode.from(error), 3)
        }
        XCTAssertEqual(try writes(context), [])
    }

    func testAFolderIsFoundByIdPathOrName() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        for (value, note) in [
            ("g-work", 7), ("Gmail/Work", 7), ("icloud/work", 2), ("iCloud/Work/Archive", 3),
            ("Q1/Q2", 5), ("iCloud/Q1/Q2", 5),
        ] {
            XCTAssertEqual(try ids(list(folder: value, in: context).results), [note], value)
            XCTAssertEqual(try ids(search("title", folder: value, in: context).results), [note], value)
        }
        XCTAssertEqual(try ids(list(folder: "Work/Archive", account: "iCloud", in: context).results), [3])
        XCTAssertEqual(try ids(list(folder: "Work", account: "Gmail", in: context).results), [7])
        for none in ["Work/Nope", "Archive/Work", "Gmail/Recently Deleted", "f-trash", "f-gone"] {
            XCTAssertEqual(try ids(list(folder: none, in: context).results), [], none)
        }
        XCTAssertEqual(try ids(list(folder: "g-work", account: "iCloud", in: context).results), [])
    }

    func testAFolderValueThatFitsSeveralIsRefusedWithTheirPaths() throws {
        let context = try makeContext(setup: Self.twoAccounts)
        assertAmbiguous(["iCloud/Work", "Gmail/Work"]) { _ = try self.list(folder: "Work", in: context) }
        assertAmbiguous(["iCloud/Work/Archive", "Gmail/Work/Archive"]) { _ = try self.search("x", folder: "Work/Archive", in: context) }
        assertAmbiguous(["iCloud/Notes", "Gmail/Notes"]) {
            _ = try self.run(NotesBridge.buildCreateScript(title: "T", body: nil, folder: "Notes"), in: context)
        }
        assertAmbiguous(["iCloud/Work", "Gmail/Work"]) { _ = try self.createFolder("Work", in: context) }
        assertAmbiguous(["iCloud/Work", "Gmail/Work"]) { _ = try self.createFolder("New", parent: "Work", in: context) }
        XCTAssertEqual(try writes(context), [], "nothing may be made in an arbitrary one")

        // Two folders side by side with one name: only the ids differ.
        let twins = try makeContext(setup: "__folders.push({id: 'f-twin', name: 'Work'});")
        assertAmbiguous(["iCloud/Work (id f-work)", "iCloud/Work (id f-twin)"]) { _ = try self.list(folder: "Work", in: twins) }
    }

    func testAnAmbiguousFolderIsATypedError() {
        let error = NotesBridge.mapScriptFailure(
            #"execution error: Error: Error: NOTESBRIDGE_ERR_AMBIGUOUS_FOLDER: {"wanted":"A {b}","names":["x/A {b}","y/A {b}"]} (-2700)"#
        )
        XCTAssertEqual(error.agentCode, "ambiguous_folder")
        XCTAssertEqual(
            error.errorDescription,
            "\"A {b}\" fits more than one Notes folder: x/A {b}, y/A {b}. Pass one of these paths, or the folder's id from `notes folders`."
        )
        XCTAssertEqual(error.nextStep.nextCall?.tool, "notes_folders")
    }

    func testCreateFilesTheNoteInTheNamedAccountAndFolder() throws {
        for (folder, account, id) in [
            ("Gmail/Work/Archive", nil, "g-arch"), ("Work", "Gmail", "g-work"), ("g-notes", nil, "g-notes"), (nil, "gmail", "g-notes"),
        ] as [(String?, String?, String)] {
            let context = try makeContext(setup: Self.twoAccounts)
            _ = try run(NotesBridge.buildCreateScript(title: "T", body: "b", folder: folder, account: account), in: context)
            XCTAssertEqual(context.evaluateScript("__madeIn")?.toString(), id)
        }
        let context = try makeContext(setup: Self.twoAccounts)
        XCTAssertEqual(try createFolder("Archive", parent: "Gmail/Work", in: context)["id"], "g-arch")
    }

    func testTheAccountOptionReachesTheCommandsAndMCP() throws {
        XCTAssertEqual(try NotesCommand.List.parse(["--account", "iCloud"]).account, "iCloud")
        XCTAssertEqual(try NotesCommand.Folders.parse(["--account", "iCloud"]).account, "iCloud")
        for (name, extra) in [("notes_list", [:]), ("notes_folders", [:]), ("notes_search", ["query": "x"]), ("notes_create", ["title": "x"])] {
            let tool = try XCTUnwrap(MCPToolRegistry.tool(named: name))
            var args: [String: JSONValue] = ["account": .string("iCloud")]
            for (key, value) in extra { args[key] = .string(value) }
            XCTAssertTrue(try tool.buildArgs(.object(args)).contains { $0.contains("iCloud") }, name)
        }
    }

    // MARK: - Fields reach the bridge

    func testEmittedFieldsFollowTheFieldsOption() throws {
        XCTAssertEqual(try NotesCommand.emittedFields(NotesCommand.List.parse([]).output), Set(NoteInfo.essentialFields))
        XCTAssertEqual(
            try NotesCommand.emittedFields(NotesCommand.List.parse(["--fields", "id, plainText"]).output),
            ["id", "plainText"]
        )
        XCTAssertNil(try NotesCommand.emittedFields(NotesCommand.List.parse(["--fields", "all"]).output))
        XCTAssertFalse(NotesBridge.jsNeeds(Set(NoteInfo.essentialFields)).contains("true"))
        XCTAssertFalse(NotesBridge.jsNeeds(nil).contains("false"), "other callers of listNotes get every field")
    }
}
