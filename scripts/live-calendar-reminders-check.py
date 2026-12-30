#!/usr/bin/env python3
"""Check Calendar, Reminders and digest output on the real apps, with made-up records only.

Usage, in Terminal, by the person who owns the Mac:  live-calendar-reminders-check.py <pippin> [--notes]

It makes one new calendar and one new reminders list with a random name, puts
made-up records in them through Pippin's MCP server, reads them back, checks the
answers against docs/schemas, checks that an agent limited to them sees nothing
else, and has you answer Pippin's own approval dialog for the deletes. It then
removes both and checks that they are gone. It prints counts and codes, never
the content of anything it did not make. Your settings are not read or changed:
policy, config, action log and agent list are temporary files.

With --notes it checks Notes instead: one made-up folder and note, create, show,
edit --title (title and first line agree), delete, then the folder removed.
"""
import datetime, http.client, json, os, pty, re, shutil, socket, subprocess, sys, tempfile, threading, time, uuid

# Nothing below may touch a real app unless the call is exactly right.
if len(sys.argv) not in (2, 3) or sys.argv[1].startswith("-") or sys.argv[2:] not in ([], ["--notes"]):
    sys.exit(__doc__)
BIN = os.path.realpath(sys.argv[1])
if not os.path.isfile(BIN) or not os.access(BIN, os.X_OK):
    sys.exit(f"No program at {BIN}. Nothing was opened.")
NOTES = "--notes" in sys.argv[2:]
SCHEMAS = os.path.join(os.path.dirname(os.path.realpath(__file__)), "../docs/schemas/v4/tools")
T = tempfile.mkdtemp(prefix="pippin-live-")
NAME = "Pippin test " + uuid.uuid4().hex[:8]
OLD_LIVE = os.path.expanduser("~/.local/bin/pippin")
ENV = {**{k: v for k, v in os.environ.items() if not k.startswith("PIPPIN_")},
       "PIPPIN_CONFIG": T + "/config.json", "PIPPIN_POLICY": T + "/policy.json", "PIPPIN_STATE_DIR": T + "/state",
       "PIPPIN_REMOTE_AGENTS": T + "/agents.json", "PIPPIN_REMOTE_GRANTS": T + "/grants.json"}
failed = 0
servers = []


def check(what, ok, detail=""):
    global failed
    failed += not ok
    print(("ok    " if ok else "FAIL  ") + what + ("" if ok else f"  <- {detail}"), flush=True)
    return ok


def cli(*args):
    r = subprocess.run([BIN, *args, "--format", "agent"], env=ENV, capture_output=True, text=True, timeout=120)
    try:
        return json.loads(r.stdout)
    except ValueError:
        return {"status": "error", "error": {"code": f"no_json_exit_{r.returncode}", "message": r.stderr[-300:]}}


def in_terminal(*args):
    """Run a read the way a person does, in a terminal: only then may Pippin raise the macOS question.
    What it prints is thrown away."""
    ours, theirs = pty.openpty()

    def drain():
        try:
            while os.read(ours, 65536):
                pass
        except OSError:
            pass
    threading.Thread(target=drain, daemon=True).start()
    try:
        subprocess.run([BIN, *args], env=ENV, stdin=theirs, stdout=theirs, stderr=theirs, timeout=300)
    except subprocess.TimeoutExpired:
        pass
    os.close(theirs)


def code(envelope):
    return "ok" if envelope.get("status") == "ok" else (envelope.get("error") or {}).get("code")


def apple(app, line):
    r = subprocess.run(["/usr/bin/osascript", "-e", f'tell application "{app}" to {line}'], capture_output=True, text=True, timeout=120)
    return r.stdout.strip() if r.returncode == 0 else "error " + r.stderr.strip()[-160:]


def problems(value, schema, at="$"):
    """What the schema refuses in `value`: the parts of Draft 2020-12 that Pippin's own schemas use."""
    if "anyOf" in schema and not any(not problems(value, s, at) for s in schema["anyOf"]):
        return [f"{at}: no alternative fits"]
    kinds = {"object": dict, "array": list, "string": str, "boolean": bool, "integer": int, "number": (int, float), "null": type(None)}
    kind = schema.get("type")
    if kind:
        wanted = kind if isinstance(kind, list) else [kind]
        if not any(isinstance(value, kinds[k]) and not (isinstance(value, bool) and k in ("integer", "number")) for k in wanted):
            return [f"{at}: {type(value).__name__} is not {kind}"]
    if "enum" in schema and value not in schema["enum"]:
        return [f"{at}: not in enum"]
    out = []
    if isinstance(value, dict):
        out += [f"{at}.{k}: missing" for k in schema.get("required", []) if k not in value]
        for k, v in value.items():
            if k in schema.get("properties", {}):
                out += problems(v, schema["properties"][k], f"{at}.{k}")
            elif schema.get("properties"):
                out.append(f"{at}.{k}: not in the schema")
    if isinstance(value, list) and "items" in schema:
        for i, v in enumerate(value):
            out += problems(v, schema["items"], f"{at}[{i}]")
    return out


class Local:
    def __init__(self):
        self.p = subprocess.Popen([BIN, "mcp-server"], env=ENV, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        servers.append(self.p)
        self.n = 0
        self.rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "live check", "version": "0"}})

    def rpc(self, method, params):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params}) + "\n")
        self.p.stdin.flush()
        while True:
            m = json.loads(self.p.stdout.readline())
            if m.get("id") == self.n:
                return m

    def call(self, tool, **arguments):
        result = self.rpc("tools/call", {"name": tool, "arguments": arguments})["result"]
        return json.loads(result["content"][0]["text"])


def fits(tool, envelope):
    schema = json.load(open(f"{SCHEMAS}/{tool}.output.schema.json"))
    found = problems(envelope.get("data"), schema) if code(envelope) == "ok" else [str(code(envelope))]
    check(f"{tool}: the answer fits its published format", not found, found[:5])


def notes_main():
    """pippin-90hn: a note's title is its first line. Create, show, retitle, delete."""
    if BIN == os.path.realpath(OLD_LIVE):
        sys.exit("That is the installed Pippin. Give the path of the build to test.")
    print(f"Testing {BIN}\nmacOS may ask whether this file may use Notes. Click Allow Full Access.\n", flush=True)
    in_terminal("notes", "folders")
    a = code(cli("notes", "folders"))
    if not check("Notes lets this build in", a == "ok", a):
        print("\nStopped before making anything.")
        return
    r = cli("notes", "folders", "create", NAME)
    if not check("a new empty test folder", code(r) == "ok", r.get("error")):
        return
    title, renamed = NAME + " note", NAME + " renamed"
    local = Local()
    fits("notes_folders_create", r)
    r = local.call("notes_create", title=title, body="made-up line one\nmade-up line two", folder=NAME)
    check("notes_create", code(r) == "ok", r.get("error"))
    fits("notes_create", r)
    note = (r.get("data") or {}).get("details", {}).get("id")
    r = local.call("notes_show", id=note)
    check("notes_show: the title is the note's name", code(r) == "ok" and r["data"]["title"] == title, (code(r), (r.get("data") or {}).get("title")))
    lines = [x.strip() for x in (r.get("data") or {}).get("plainText", "").splitlines() if x.strip()]
    check("create adds no title line to the body", lines == ["made-up line one", "made-up line two"], lines)
    fits("notes_show", r)
    r = local.call("notes_edit", id=note, title=renamed)
    check("notes_edit --title updates the first line", code(r) == "ok" and (r.get("data") or {}).get("titleLineUpdated") is True, r.get("error"))
    fits("notes_edit", r)
    r = local.call("notes_show", id=note)
    lines = [x.strip() for x in (r.get("data") or {}).get("plainText", "").splitlines() if x.strip()]
    check("title and first line agree after the edit", code(r) == "ok" and r["data"]["title"] == renamed and lines == [renamed, "made-up line one", "made-up line two"], (code(r), lines))
    print('\nPippin will now ask about the test note. Click ALLOW ONCE.', flush=True)
    for _ in range(8):
        r = local.call("notes_delete", id=note, confirm=True)
        if code(r) != "approval_pending":
            break
    check("notes_delete: Allow Once lets it through", code(r) == "ok", r.get("error"))
    check("and the note is gone", code(local.call("notes_show", id=note)) != "ok")


def main():
    if NOTES:
        return notes_main()
    if BIN == os.path.realpath(OLD_LIVE):
        sys.exit("That is the installed Pippin. Give the path of the build to test.")
    print(f"Testing {BIN}\nmacOS may ask whether this file may use Calendar and Reminders. Click Allow Full Access.\n", flush=True)
    in_terminal("calendar", "list")
    in_terminal("reminders", "lists")
    a, b = code(cli("calendar", "list")), code(cli("reminders", "lists"))
    if not (check("Calendar lets this build in", a == "ok", a) & check("Reminders lets this build in", b == "ok", b)):
        print("\nStopped before making anything.")
        return

    made = apple("Calendar", f'make new calendar with properties {{name:"{NAME}"}}')
    if not check("a new empty test calendar", not made.startswith("error"), made):
        return
    if not check("a new empty test list", code(cli("reminders", "lists", "create", NAME)) == "ok"):
        return
    day = (datetime.date.today() + datetime.timedelta(days=1)).isoformat()
    wide = (datetime.date.today() + datetime.timedelta(days=60)).isoformat()
    local = Local()

    def until_seen(tool, count, **arguments):
        """A new calendar can take a moment to reach other programs."""
        for _ in range(20):
            r = local.call(tool, **arguments)
            if code(r) == "ok" and len(r["data"]) == count:
                break
            time.sleep(1)
        return r

    ids = {}
    for title, extra in {"Made-up visit": {"alert": ["30m"], "location": "12 Example Street"}, "Made-up lunch": {"allDay": False}}.items():
        for _ in range(20):  # until the new calendar is known
            r = local.call("calendar_create", title=title, start=f"{day} 09:00", end=f"{day} 09:30", calendar=NAME, **extra)
            if code(r) == "ok":
                break
            time.sleep(1)
        check(f"calendar_create: {title}", code(r) == "ok", r.get("error"))
        ids[title] = (r.get("data") or {}).get("id")
    r = local.call("reminders_create", title="Made-up errand", list=NAME, due=f"{day} 10:00", notes="Nothing real")
    check("reminders_create", code(r) == "ok", r.get("error"))
    reminder = (r.get("data") or {}).get("id")

    r = until_seen("calendar_events", 2, calendarName=NAME, **{"from": day, "to": wide}, fields="all")
    check("calendar_events: exactly the two test events", code(r) == "ok" and {e["title"] for e in r["data"]} == set(ids), code(r))
    fits("calendar_events", r)
    fits("calendar_show", local.call("calendar_show", id=ids["Made-up visit"]))
    r = until_seen("reminders_list", 1, list=NAME, fields="all")
    check("reminders_list: exactly the test reminder", code(r) == "ok" and [x["title"] for x in r["data"]] == ["Made-up errand"], code(r))
    fits("reminders_list", r)
    fits("reminders_show", local.call("reminders_show", id=reminder))
    r = local.call("digest", calendar=[NAME], list=[NAME], skip=["mail", "notes"])
    titles = set(re.findall(r'"title": "([^"]*)"', json.dumps(r.get("data"))))
    check("digest: only test records", code(r) == "ok" and "Made-up visit" in titles and titles <= {*ids, "Made-up errand"}, f"{code(r)}, {len(titles)} titles")
    fits("digest", r)

    # An agent that may see only the test calendar and list.
    added = subprocess.run([BIN, "remote", "agent", "add", "live-check", "--apps", "calendar,reminders", "--calendar", NAME, "--list", NAME,
                            "--token-file", T + "/token"], env=ENV, capture_output=True, text=True)
    check("a limited agent can be made", added.returncode == 0, added.stderr[-200:])
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    servers.append(subprocess.Popen([BIN, "mcp-server", "--http", str(port), "--public-url", f"http://127.0.0.1:{port}", "--agent-tokens", "--no-oauth"],
                                    env=ENV, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    for _ in range(100):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close()
            break
        except OSError:
            time.sleep(0.1)

    def agent(tool, **arguments):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=120)
        c.request("POST", "/mcp", json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments, "_meta": {
            "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientInfo": {"name": "live check", "version": "0"},
            "io.modelcontextprotocol/clientCapabilities": {}}}}), {
            "Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Authorization": "Bearer " + open(T + "/token").read().strip(),
            "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/call", "Mcp-Name": tool})
        body = json.loads(c.getresponse().read())
        return json.loads(body["result"]["content"][0]["text"]) if "result" in body else {"status": "error", "error": {"code": str(body.get("error"))}}

    r = agent("calendar_list")
    check("the limited agent sees one calendar", code(r) == "ok" and [x["title"] for x in r["data"]] == [NAME], (code(r), len(r.get("data") or [])))
    r = agent("reminders_lists")
    check("the limited agent sees one list", code(r) == "ok" and [x["title"] for x in r["data"]] == [NAME], (code(r), len(r.get("data") or [])))
    r = agent("calendar_events", **{"from": datetime.date.today().isoformat(), "to": wide})
    check("its events are only the test events", code(r) == "ok" and {x["title"] for x in r["data"]} <= set(ids) and r["data"], (code(r), len(r.get("data") or [])))
    r = agent("reminders_list")
    check("its reminders are only the test reminder", code(r) == "ok" and [x["title"] for x in r["data"]] == ["Made-up errand"], (code(r), len(r.get("data") or [])))

    print('\nPippin will now ask about "Made-up visit". Click DENY.', flush=True)
    r = local.call("calendar_delete", id=ids["Made-up visit"], confirm=True)
    check("Deny refuses the delete", code(r) not in ("ok", None), code(r))
    check("and the event is still there", code(local.call("calendar_show", id=ids["Made-up visit"])) == "ok")
    print('\nPippin will now ask about "Made-up lunch", then "Made-up errand". Click ALLOW ONCE both times.', flush=True)
    for tool, item, show in (("calendar_delete", ids["Made-up lunch"], "calendar_show"), ("reminders_delete", reminder, "reminders_show")):
        for _ in range(8):  # a call may come back while the dialog is still open; the same call picks up the answer
            r = local.call(tool, id=item, confirm=True)
            if code(r) != "approval_pending":
                break
        check(f"{tool}: Allow Once lets it through", code(r) == "ok", r.get("error"))
        check("and it is gone", code(local.call(show, id=item)) != "ok")


def cleanup():
    if NOTES:
        print("\nRemoving the test folder and any note in it.", flush=True)
        for _ in range(3):
            left = apple("Notes", f'count of (folders whose name is "{NAME}")')
            if left == "0":
                break
            apple("Notes", f'delete (every note of (first folder whose name is "{NAME}"))')
            apple("Notes", f'delete (every folder whose name is "{NAME}")')
            time.sleep(1)
        left = apple("Notes", f'count of (folders whose name is "{NAME}")')
        check("no test folder is left", left == "0", f"{left}: remove \"{NAME}\" by hand in Notes")
        for p in servers:
            p.terminate()
        shutil.rmtree(T, ignore_errors=True)
        return
    print("\nRemoving the test calendar and list.", flush=True)
    for app, kind in (("Calendar", "calendar"), ("Reminders", "list")):
        count = lambda: apple(app, f'count of ({kind}s whose name is "{NAME}")')
        for _ in range(3):
            if count() == "0":
                break
            apple(app, f'delete (every {kind} whose name is "{NAME}")')
            time.sleep(1)
        left = count()
        check(f"no test {kind} is left", left == "0", f"{left}: remove \"{NAME}\" by hand in {app}")
    for p in servers:
        p.terminate()
    shutil.rmtree(T, ignore_errors=True)


try:
    main()
except KeyboardInterrupt:
    failed += 1
finally:
    cleanup()
print("\nPASS" if not failed else f"\n{failed} checks failed")
sys.exit(bool(failed))
