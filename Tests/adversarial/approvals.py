#!/usr/bin/env python3
"""Check the 3.1 approval contract against a built `pippin`, from outside.

    Tests/adversarial/approvals.py <path to pippin> [--json results.json] [--only card,batch]

Same setting as run.py: a made-up home, policy, config and token files, and a
sandbox with no Apple events, no dialogs, no real apps and no network but this
Mac. One protected action works fully in there: `messages_exclude_remove`, whose
effect is a line in the made-up config file. `messages_send` reads a made-up
Messages database, gets as far as acting and then fails, because the sandbox
stops osascript; both logs record that. A mail cannot even be
previewed without Mail, so what is special about mail is left to unit tests.
Exit code 0 means every check passed.
"""
import argparse, http.client, json, os, shutil, socket, sqlite3, stat, subprocess, sys, tempfile, threading, time

ap = argparse.ArgumentParser()
ap.add_argument("binary")
ap.add_argument("--json")
ap.add_argument("--only", default="")
opts = ap.parse_args()
BIN = os.path.realpath(opts.binary)
REAL = os.path.expanduser("~")
T = os.path.realpath(tempfile.mkdtemp(prefix="pippin-approvals-"))
HOME = T + "/home"
os.makedirs(HOME + "/.config/pippin")
ENV = {
    "HOME": HOME, "CFFIXED_USER_HOME": HOME, "PATH": "/usr/bin:/bin", "PIPPIN_NO_DISCLAIM": "1", "PIPPIN_REFUSE_DIALOGS": "1",
    "PIPPIN_REMOTE_AGENTS": T + "/agents.json", "PIPPIN_REMOTE_GRANTS": T + "/grants.json", "PIPPIN_STATE_DIR": T + "/state",
    "PIPPIN_POLICY": T + "/policy.json", "PIPPIN_CONFIG": T + "/config.json", "PIPPIN_MESSAGES_AUDIT_PATH": T + "/audit.jsonl",
    "PIPPIN_MESSAGES_DB": T + "/chat.db", "PIPPIN_LAUNCHAGENTS_DIR": T + "/launch", "PIPPIN_APPROVALS": T + "/approvals.json",
}
private = ["Library/Mail", "Library/Messages", "Library/Calendars", "Library/Reminders", "Library/Group Containers",
           "Library/Application Support/AddressBook", ".config/pippin", ".ssh"]
services = ["com.apple.tccd", "com.apple.tccd.system", "com.apple.calaccessd", "com.apple.CalendarAgent", "com.apple.CalendarAgent.database",
            "com.apple.remindd", "com.apple.contactsd", "com.apple.contactsd.persistence", "com.apple.coreservices.appleevents",
            "com.apple.windowserver.active", "com.apple.windowserver"]
PROFILE = "(version 1)(allow default)" + \
    '(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open"))(deny appleevent-send)' + \
    "".join(f'(deny mach-lookup (global-name "{s}"))' for s in services) + \
    "".join(f'(deny file-read* file-write* (subpath "{REAL}/{p}"))' for p in private) + \
    '(deny network-outbound (remote ip "*:*"))(allow network-outbound (remote ip "localhost:*"))'
SB = ["/usr/bin/sandbox-exec", "-p", PROFILE]

NEW = "2026-07-28"
FORM = {"elicitation": {"form": {}}}
READING_TIME = 1.2  # a person needs longer than this to read a card; an answer under a second is no person
HIDDEN = [f"iMessage;-;+1555010{i:04d}" for i in range(1, 121)]
results, tokens = [], {}
port, server = 0, None


# ---------------------------------------------------------------- made-up data
def write(path, value):
    if os.path.exists(path):
        os.remove(path)
    with open(path, "w") as f:
        f.write(value if isinstance(value, str) else json.dumps(value))


def policy(rules=None, limits=None):
    write(T + "/policy.json", rules if isinstance(rules, str) else {"rules": rules or {}, "limits": limits or {}})


def hide(count=6, ai=None):
    """Hide the first `count` made-up conversations. Un-hiding one is the protected action."""
    write(T + "/config.json", {"resolveContacts": False, "messages": {"excludedThreads": HIDDEN[:count]}, **({"ai": ai} if ai else {})})


def hidden():
    return (json.load(open(T + "/config.json")).get("messages") or {}).get("excludedThreads") or []


def log_lines():
    try:
        return [json.loads(x) for x in open(T + "/state/actions.jsonl")]
    except OSError:
        return []


def acted(tool):
    """How many calls to `tool` got as far as doing it, whatever came of it."""
    return len([x for x in log_lines() if x["tool"] == tool and x.get("outcome") in ("success", "failed", "outcome_unknown")])


# ---------------------------------------------------------------- talking to it
def check(area, name, ok, detail=""):
    results.append({"area": area, "check": name, "ok": bool(ok), "detail": str(detail)[:400]})
    print(("ok    " if ok else "FAIL  ") + f"[{area}] {name}" + ("" if ok else f"  <- {str(detail)[:260]}"), flush=True)


def cli(*args, **env):
    return subprocess.run(SB + [BIN, *args], env={**ENV, **env}, capture_output=True, text=True, timeout=60)


def meta(capabilities):
    return {"io.modelcontextprotocol/protocolVersion": NEW, "io.modelcontextprotocol/clientCapabilities": capabilities,
            "io.modelcontextprotocol/clientInfo": {"name": "acceptance", "version": "0"}}


class Reply:
    """One tools/call answer: a card, a result envelope or a protocol error."""

    def __init__(self, line):
        self.line = line or {}
        self.result = self.line.get("result") or {}
        self.card = self.result if self.result.get("resultType") == "input_required" else None
        self.envelope = {}
        if self.result.get("content"):
            self.envelope = json.loads(self.result["content"][0]["text"])

    @property
    def code(self):
        if self.card:
            return "card"
        if "error" in self.line:
            return "rpc_%s" % self.line["error"].get("code")
        if self.envelope.get("status") == "ok":
            return "ok"
        return (self.envelope.get("error") or {}).get("code")

    @property
    def message(self):
        return (self.envelope.get("error") or {}).get("message") or ""

    @property
    def data(self):
        return self.envelope.get("data")

    @property
    def state(self):
        return (self.card or {}).get("requestState")

    @property
    def key(self):
        return next(iter((self.card or {}).get("inputRequests") or {"none": 0}))

    @property
    def form(self):
        return (((self.card or {}).get("inputRequests") or {}).get(self.key) or {}).get("params") or {}

    @property
    def choices(self):
        return choices(self.form)


def choices(form):
    decision = ((form.get("requestedSchema") or {}).get("properties") or {}).get("decision") or {}
    return [c.get("const") for c in decision.get("oneOf") or []] or decision.get("enum") or []


class Client:
    """What an agent's app does with a 2026-07-28 server: call, show the card, call again with the answer."""

    def raw(self, params, timeout=70):
        raise NotImplementedError

    def call(self, tool, arguments, capabilities=FORM, state=None, answer=None, key="approval"):
        params = {"name": tool, "arguments": arguments, "_meta": meta(capabilities)}
        if state is not None:
            params["requestState"] = state
        if answer is not None:
            params["inputResponses"] = {key: answer}
        return Reply(self.raw(params))

    def answer(self, first, tool, arguments, decision="allow_once", wait=READING_TIME, action="accept", **more):
        time.sleep(wait)
        content = {"content": {"decision": decision}} if action == "accept" else {}
        got = self.call(tool, arguments, state=first.state, key=first.key, answer={"action": action, **content}, **more)
        self.asked = 1
        while self.asked <= 100 and tool == "batch" and got.card and decision == "allow_once" and action == "accept":  # one more card per sensitive item
            time.sleep(READING_TIME)
            self.asked += 1
            got = self.call(tool, arguments, state=got.state, key=got.key, answer={"action": action, **content}, **more)
        return got


class Stdio(Client):
    def __init__(self, **env):
        self.p = subprocess.Popen(SB + [BIN, "mcp-server"], env={**ENV, **env}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.lines, self.i = [], 0
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.p.stdout:
            self.lines.append(json.loads(line))

    def write(self, message):
        self.p.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode())
        self.p.stdin.flush()

    def send(self, method, params=None):
        self.i += 1
        self.write({"id": self.i, "method": method, "params": params or {}})
        return self.i

    def wait(self, match, timeout=70):
        end = time.time() + timeout
        while time.time() < end:
            for line in list(self.lines):
                if match(line):
                    return line
            time.sleep(0.01)

    def result(self, i, timeout=70):
        return self.wait(lambda m: m.get("id") == i and "method" not in m, timeout)

    def raw(self, params, timeout=70):
        return self.result(self.send("tools/call", params), timeout)

    def close(self):
        self.p.stdin.close()
        try:
            self.p.wait(5)
        except subprocess.TimeoutExpired:
            self.p.kill()


class Agent(Client):
    def __init__(self, name):
        self.name = name

    def post(self, method, params, timeout=70):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
        headers = {"Content-Type": "application/json", "Authorization": "Bearer " + tokens[self.name], "MCP-Protocol-Version": NEW, "Mcp-Method": method}
        if method == "tools/call":
            headers["Mcp-Name"] = params["name"]
        c.request("POST", "/mcp", json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}), headers)
        r = c.getresponse()
        body = r.read()
        c.close()
        try:
            return r.status, json.loads(body)
        except ValueError:
            return r.status, {}

    def raw(self, params, timeout=70):
        status, body = self.post("tools/call", params, timeout)
        return body if "result" in body or "error" in body and isinstance(body["error"], dict) else {"error": {"code": status}}


UNHIDE = "messages_exclude_remove"


def thread(i):
    return {"thread": HIDDEN[i]}


def section(name):
    return not opts.only or name in opts.only.split(",")


# ---------------------------------------------------------------- the checks
def one_card():
    policy()
    hide()
    app = Stdio()
    first = app.call(UNHIDE, thread(0))
    check("card", "a protected call answers with a card and does nothing yet", first.card and HIDDEN[0] in hidden(), (first.code, len(hidden())))
    if not first.card:
        app.close()
        return
    request = first.card["inputRequests"]
    schema = first.form.get("requestedSchema") or {}
    decision = (schema.get("properties") or {}).get("decision") or {}
    check("card", "exactly one form request, with an opaque state", len(request) == 1 and request[first.key].get("method") == "elicitation/create"
          and first.form.get("mode") == "form" and isinstance(first.state, str) and len(first.state) >= 22, first.card)
    check("card", "a choice is required and none is picked in advance", schema.get("required") == ["decision"] and "default" not in decision
          and list(schema.get("properties") or {}) == ["decision"], schema)
    check("card", "this action offers deny and once, never always", first.choices == ["deny", "allow_once"], first.choices)
    top = "\n".join((first.form.get("message") or "").split("\n")[:4])
    check("card", "the first lines say who asks, what for, whom it is with and which one", " wants to " in top.split("\n")[0] and "conversation" in top
          and "Conversation with" in top and HIDDEN[0] in top, top)
    check("card", "the state shows nothing of the call", HIDDEN[0] not in first.state and "exclude" not in first.state)
    done = app.answer(first, UNHIDE, thread(0))
    check("card", "Allow once does it", done.code == "ok" and HIDDEN[0] not in hidden(), (done.code, done.message))
    hide()
    again = app.answer(first, UNHIDE, thread(0), wait=0)
    check("card", "the same answer cannot be used twice", again.code not in ("ok", None) and HIDDEN[0] in hidden(), again.code)
    fresh = app.call(UNHIDE, thread(0))
    check("card", "the same call later asks again", fresh.card is not None and fresh.state != first.state, fresh.code)
    no = app.answer(fresh, UNHIDE, thread(0), "deny")
    check("card", "Deny refuses", no.code == "approval_denied" and HIDDEN[0] in hidden(), no.code)
    app.close()

    # A new server for each, so that no refusal is remembered from the last one.
    for name, reply, want in [
        ("a decline refuses", {"action": "decline"}, "approval_denied"),
        ("a closed card refuses", {"action": "cancel"}, "approval_timed_out"),
        ("a yes with no choice refuses", {"action": "accept"}, "approval_not_confirmed"),
        ("a yes with an empty form refuses", {"action": "accept", "content": {}}, "approval_not_confirmed"),
        ("a choice nobody offered refuses", {"action": "accept", "content": {"decision": "allow_always"}}, "approval_not_confirmed"),
        ("a made-up choice refuses", {"action": "accept", "content": {"decision": "yes"}}, "approval_not_confirmed"),
        ("a choice in capitals refuses", {"action": "accept", "content": {"decision": "ALLOW_ONCE"}}, "approval_not_confirmed"),
        ("a list of choices refuses", {"action": "accept", "content": {"decision": ["allow_once"]}}, "approval_not_confirmed"),
        ("true is not a choice", {"action": "accept", "content": {"decision": True}}, "approval_not_confirmed"),
        ("an unknown action refuses", {"action": "accepted", "content": {"decision": "allow_once"}}, "approval_not_confirmed"),
    ]:
        app = Stdio()
        first = app.call(UNHIDE, thread(0))
        time.sleep(READING_TIME)
        got = app.call(UNHIDE, thread(0), state=first.state, key=first.key, answer=reply)
        spent = app.answer(first, UNHIDE, thread(0), wait=0)
        check("answer", name, got.code == want and HIDDEN[0] in hidden(), got.code)
        check("answer", name + ", and uses the card up", spent.code != "ok" and HIDDEN[0] in hidden(), spent.code)
        app.close()

    app = Stdio()
    first = app.call(UNHIDE, thread(0))
    quick = app.answer(first, UNHIDE, thread(0), wait=0)
    check("answer", "an answer faster than anyone can read is no person's", quick.code == "approval_not_confirmed" and HIDDEN[0] in hidden(), quick.code)
    first = app.call(UNHIDE, thread(0))
    other = app.answer(first, UNHIDE, thread(1))
    check("bound", "a yes to one item does not cover another", other.code == "approval_state_invalid" and hidden() == HIDDEN[:6], other.code)
    app.close()

    app = Stdio()
    first = app.call(UNHIDE, thread(0))
    time.sleep(READING_TIME)
    yes = {"action": "accept", "content": {"decision": "allow_once"}}
    if first.card:
        for name, state in [("a changed state", first.state[:-1] + ("A" if first.state[-1] != "A" else "B")), ("an invented state", "x" * 43), ("an empty state", ""), ("no state", None)]:
            got = app.call(UNHIDE, thread(0), state=state, key=first.key, answer=yes)
            check("bound", name + " opens nothing", got.code == "approval_state_invalid" and HIDDEN[0] in hidden(), got.code)
    got = app.call(UNHIDE, {**thread(0), "approved": True})
    check("bound", "nothing in the arguments stands in for a yes", got.code not in ("ok",) and HIDDEN[0] in hidden(), got.code)
    app.close()
    app2 = Stdio()
    got = app2.answer(first, UNHIDE, thread(0), wait=0)
    check("bound", "a restart forgets every card", got.code == "approval_state_invalid" and HIDDEN[0] in hidden(), got.code)
    first = app2.call(UNHIDE, thread(0))
    policy({UNHIDE: "deny"})
    got = app2.answer(first, UNHIDE, thread(0))
    check("bound", "a rule changed to deny while the card is open wins", got.code == "policy_denied" and HIDDEN[0] in hidden(), got.code)
    policy({UNHIDE: "allow", "messages_*": "allow"})
    got = app2.call(UNHIDE, thread(0))
    check("bound", "`allow` in the policy file does not switch the card off", got.code in ("card", "approval_busy") and HIDDEN[0] in hidden(), got.code)
    policy()
    app2.close()


def which_apps():
    policy()
    hide()
    app = Stdio()
    for name, capabilities, card in [("an app that names forms", {"elicitation": {"form": {}, "url": {}}}, True), ("an app that names elicitation only", {"elicitation": {}}, True),
                                     ("an app that shows links only", {"elicitation": {"url": {}}}, False), ("an app that shows nothing", {}, False)]:
        got = app.call(UNHIDE, thread(0), capabilities=capabilities)
        if card:
            check("apps", name + " gets a card", got.card is not None, got.code)
            if got.card:
                app.answer(got, UNHIDE, thread(0), action="cancel")
        else:
            step = json.dumps(got.envelope)
            check("apps", name + " is refused at once and told what the owner can do", got.code == "approval_unavailable" and "pippin approvals allow" in step
                  and HIDDEN[0] in hidden(), step)
    app.close()

    # The handshake versions: the server asks over the same pipe.
    for decision, want in [("allow_once", "ok"), ("deny", "approval_denied")]:
        hide()
        app = Stdio()
        app.result(app.send("initialize", {"protocolVersion": "2025-11-25", "capabilities": FORM, "clientInfo": {"name": "old", "version": "0"}}))
        i = app.send("tools/call", {"name": UNHIDE, "arguments": thread(0)})
        asked = app.wait(lambda m: m.get("method") == "elicitation/create", 10)
        check("apps", f"a 2025-11-25 app is asked over the pipe ({decision})", asked and choices(asked["params"]) == ["deny", "allow_once"] and HIDDEN[0] in hidden(), asked)
        if asked:
            check("apps", "and still gets other answers meanwhile", app.result(app.send("ping"), 5) is not None)
            time.sleep(READING_TIME)
            app.write({"id": asked["id"], "result": {"action": "accept", "content": {"decision": decision}}})
            got = Reply(app.result(i, 20))
            check("apps", f"and its answer counts ({decision})", got.code == want and (HIDDEN[0] in hidden()) == (want != "ok"), got.code)
        app.close()
    app = Stdio()
    app.result(app.send("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "old", "version": "0"}}))
    got = Reply(app.result(app.send("tools/call", {"name": UNHIDE, "arguments": thread(1)}), 20))
    check("apps", "a 2025-11-25 app with no cards is refused, with no wait", got.code == "approval_unavailable", got.code)
    app.close()
    for name, reply in [("an error", {"error": {"code": -32601, "message": "no"}}), ("an instant cancel", {"result": {"action": "cancel"}})]:
        hide()
        app = Stdio()
        app.result(app.send("initialize", {"protocolVersion": "2025-11-25", "capabilities": FORM, "clientInfo": {"name": "old", "version": "0"}}))
        i = app.send("tools/call", {"name": UNHIDE, "arguments": thread(0)})
        asked = app.wait(lambda m: m.get("method") == "elicitation/create", 10)
        app.write({"id": asked["id"], **reply})
        got = Reply(app.result(i, 20))
        check("apps", f"an app that answers its form with {name} is taken as unable to ask", got.code == "approval_unavailable" and HIDDEN[0] in hidden(), got.code)
        app.close()
    for name, answer in [("an error", {"error": {"code": -32601, "message": "no"}}), ("an instant no", {"action": "decline"})]:
        hide()
        app = Stdio()
        first = app.call(UNHIDE, thread(0))
        got = app.call(UNHIDE, thread(0), state=first.state, key=first.key, answer=answer)
        check("apps", f"so is one on the newest protocol that answers with {name}", got.code == "approval_unavailable" and HIDDEN[0] in hidden(), got.code)
        app.close()

    hide()
    app = Stdio()
    first = app.call(UNHIDE, thread(0))
    second = app.call(UNHIDE, thread(1))
    check("apps", "one open card at a time, and the refusal points to batch", second.code == "approval_busy" and "batch" in second.message, (second.code, second.message))
    app.answer(first, UNHIDE, thread(0))
    third = app.call(UNHIDE, thread(1))
    check("apps", "an answered card makes way for the next", third.card is not None, third.code)
    app.close()

    policy({"messages_exclude_list": "approve"})
    app = Stdio()
    got = app.call("messages_exclude_list", {})
    check("apps", "a read the owner set to `approve` asks too", got.card is not None, got.code)
    if got.card:
        got = app.answer(got, "messages_exclude_list", {})
        check("apps", "and answers after a yes", got.code == "ok", got.code)
    app.close()
    policy()


def agents():
    policy()
    hide()
    full, other = Agent("full"), Agent("other")
    first = full.call(UNHIDE, thread(0))
    check("agents", "an agent over the network gets a card", first.card is not None and "full" in (first.form.get("message") or "").split("\n")[0], first.code)
    if not first.card:
        return
    got = other.answer(first, UNHIDE, thread(0))
    check("agents", "another agent cannot answer it", got.code == "approval_state_invalid" and HIDDEN[0] in hidden(), got.code)
    got = full.answer(first, UNHIDE, thread(0), wait=0)
    check("agents", "and has not used it up", got.code == "ok" and HIDDEN[0] not in hidden(), got.code)
    got = other.call(UNHIDE, thread(1))
    check("agents", "one agent's open card does not block another's", got.card is not None, got.code)
    third = Agent("third")
    first = third.call(UNHIDE, thread(1))
    cli("remote", "agent", "revoke", "third")
    got = third.answer(first, UNHIDE, thread(1))
    check("agents", "a yes for an agent whose access was taken away does nothing", got.code != "ok" and HIDDEN[1] in hidden(), got.code)
    got = Agent("reader").call(UNHIDE, thread(1))
    check("agents", "an agent without the tool gets no card for it", got.card is None and got.code != "ok", got.code)


def batches():
    policy()
    hide(120)
    app = Stdio()

    def calls(*items):
        return {"calls": [{"tool": UNHIDE, "arguments": thread(i)} for i in items]}

    three = calls(0, 1, 2)
    first = app.call("batch", three)
    text = first.form.get("message") or ""
    check("batch", "three protected calls make one card that names all three", first.card is not None and all(HIDDEN[i] in text for i in range(3)) and len(hidden()) == 120, (first.code, text))
    if not first.card:
        app.close()
        return
    check("batch", "its first line gives the count", "3" in text.split("\n")[0], text[:200])
    check("batch", "a batch is never offered always", first.choices == ["deny", "allow_once"], first.choices)
    for name, changed in [("one call more", calls(0, 1, 2, 3)), ("one call fewer", calls(0, 1)), ("one call swapped", calls(0, 1, 3)), ("another order", calls(2, 1, 0))]:
        got = app.answer(first, "batch", changed, wait=READING_TIME if name == "one call more" else 0)
        check("batch", f"the yes does not cover {name}", got.code != "ok" and len(hidden()) == 120, got.code)
        first = app.call("batch", three)
        while first.code == "approval_busy":
            time.sleep(1)
            first = app.call("batch", three)
        time.sleep(READING_TIME)
    got = app.answer(first, "batch", three)
    rows = got.data if isinstance(got.data, list) else []
    check("batch", "reviewed decisions do all three", got.code == "ok" and hidden() == HIDDEN[3:120], (got.code, len(hidden()), got.message))
    check("batch", "each call has its own answer, in order", [(r.get("index"), r.get("tool"), r.get("status")) for r in rows] == [(i, UNHIDE, "ok") for i in range(3)], rows[:3])
    ids = [x.get("batch") for x in log_lines() if x["tool"] == UNHIDE and x.get("outcome") == "success"][-3:]
    check("batch", "each call is its own line in the log, tied to the batch", len(ids) == 3 and ids[0] and len(set(ids)) == 1, ids)

    fifty = calls(*range(10, 60))
    first = app.call("batch", fifty)
    text = first.form.get("message") or ""
    path = next((w.strip("\"'.,") for line in text.split("\n")[:3] for w in line.split() if w.startswith("/")), "")
    listed = open(path).read() if path and os.path.exists(path) else ""
    check("batch", "fifty calls make one card, with the count first and the full list one step away", first.card is not None and "50" in text.split("\n")[0]
          and all(HIDDEN[i] in listed for i in range(10, 60)), (first.code, text[:200], path))
    check("batch", "the list is a private file in Pippin's own folder", path.startswith(T + "/state/") and stat.S_IMODE(os.stat(path).st_mode) == 0o600 if listed else False, path)
    got = app.answer(first, "batch", fifty)
    for _ in range(20):  # more work than one call may take: the same call picks up the rest, with no new card
        if not (got.code == "ok" and got.envelope.get("partial")):
            break
        got = app.call("batch", fifty)
    check("batch", "each disclosure separately confirmed", app.asked == 51, app.asked)
    check("batch", "reviewed decisions do all fifty, each once", got.code == "ok" and not set(HIDDEN[10:60]) & set(hidden()) and len(hidden()) == 67, (got.code, len(hidden())))
    check("batch", "the list is gone afterwards", path and not os.path.exists(path), path)
    again = app.call("batch", fifty)
    check("batch", "the same batch later asks again", again.card is not None, again.code)
    if again.card:
        got = app.answer(again, "batch", fifty, "deny")
        check("batch", "Deny does none of it", got.code == "approval_denied" and len(hidden()) == 67, (got.code, len(hidden())))
    app.close()

    hide(6)
    app = Stdio()
    for name, bad in [("an unknown tool", {"tool": "nope", "arguments": {}}), ("bad arguments", {"tool": UNHIDE, "arguments": {"wrong": 1}}), ("a batch in a batch", {"tool": "batch", "arguments": three}),
                      ("a job", {"tool": "job_run", "arguments": {"argv": ["status"]}}), ("an undo", {"tool": "undo", "arguments": {"id": "0" * 16}})]:
        got = app.call("batch", {"calls": three["calls"] + [bad]})
        check("batch", f"{name} stops the whole batch before any card", got.card is None and got.code == "batch_refused" and hidden() == HIDDEN[:6], got.code)
    policy({"messages_exclude_add": "deny"})
    got = app.call("batch", {"calls": three["calls"] + [{"tool": "messages_exclude_add", "arguments": {"thread": "iMessage;-;made-up"}}]})
    check("batch", "so does a call the policy denies", got.card is None and got.code == "batch_refused" and hidden() == HIDDEN[:6], got.code)
    policy()
    got = app.call("batch", {"calls": [{"tool": UNHIDE, "arguments": thread(i % 6)} for i in range(101)]})
    check("batch", "more than 100 calls is refused with the limit named", got.card is None and got.code == "batch_refused" and "100" in got.message, (got.code, got.message))
    got = app.call("batch", {"calls": []})
    check("batch", "an empty batch is refused", got.card is None and got.code != "ok", got.code)
    got = app.call("batch", {"calls": [{"tool": "messages_exclude_add", "arguments": {"thread": f"iMessage;-;made-up-{i}"}} for i in range(4)]}, capabilities={})
    check("batch", "ordinary writes need no card", got.code == "ok" and all(f"made-up-{i}" in json.dumps(hidden()) for i in range(4)), (got.code, got.message))
    got = app.call("batch", {"calls": three["calls"]}, capabilities={})
    check("batch", "an app that shows no card gets none of it done", got.code == "approval_unavailable" and HIDDEN[0] in hidden(), got.code)
    got = app.call("batch", {"entries": [{"cmd": "messages", "args": ["exclude", "remove", HIDDEN[0]]}]})
    check("batch", "the older `entries` form still cannot carry a protected command", "direct_call_required" in json.dumps(got.envelope) and HIDDEN[0] in hidden(), got.envelope)
    got = app.call("batch", {"entries": [{"cmd": "status"}], **three})
    check("batch", "`entries` and `calls` together are refused", got.card is None and got.code != "ok" and HIDDEN[0] in hidden(), got.code)
    app.close()

    hide(6)
    agent, limited = Agent("full"), Agent("adder")
    first = agent.call("batch", calls(0, 1))
    check("batch", "an agent granted it may batch its own tools", first.card is not None, first.code)
    if first.card:
        got = agent.answer(first, "batch", calls(0, 1))
        check("batch", "and reviewed decisions do them", got.code == "ok" and hidden() == HIDDEN[2:6], (got.code, hidden()))
    hide(6)
    got = limited.call("batch", {"calls": [{"tool": "messages_exclude_add", "arguments": {"thread": "iMessage;-;made-up"}}] + calls(0)["calls"]})
    check("batch", "but no tool it was not given", got.card is None and got.code == "batch_refused" and hidden() == HIDDEN[:6], (got.code, hidden()))
    got = limited.call("batch", {"entries": [{"cmd": "messages", "args": ["exclude", "add", "iMessage;-;made-up"]}]})
    check("batch", "and an agent cannot use raw commands", got.code != "ok" and hidden() == HIDDEN[:6], got.code)


TEXT = {"to": "+15550180001", "body": "made up", "confirm": True}


def made_up_chats():
    """People and a group nobody has, for `messages_send` to find."""
    os.remove(T + "/chat.db")
    db = sqlite3.connect(T + "/chat.db")
    db.executescript("""
    CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, service_name TEXT, display_name TEXT, room_name TEXT, style INTEGER, is_archived INTEGER DEFAULT 0);
    CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT);
    CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, date INTEGER, handle_id INTEGER, is_from_me INTEGER, is_read INTEGER, service TEXT,
        associated_message_type INTEGER DEFAULT 0, is_sent INTEGER DEFAULT 0, error INTEGER DEFAULT 0);
    CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
    CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
    CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, transfer_name TEXT, mime_type TEXT);
    CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
    INSERT INTO chat (guid, chat_identifier, service_name, style) VALUES ('any;-;+15550180001', '+15550180001', 'iMessage', 45), ('any;-;+15550190002', '+15550190002', 'iMessage', 45);
    INSERT INTO chat (guid, chat_identifier, service_name, display_name, style) VALUES ('any;+;chat7', 'chat7', 'iMessage', 'Ski Trip', 43);
    INSERT INTO handle (id) VALUES ('+15550180001'), ('+15550190002');
    INSERT INTO chat_handle_join VALUES (1, 1), (2, 2), (3, 1), (3, 2);
    """)
    db.commit()
    db.close()


def switches(who="local"):
    try:
        return sorted(r["action"] for r in json.load(open(T + "/always-allow.json")) if r["caller"] == who)
    except OSError:
        return []


def always():
    policy()
    made_up_chats()
    hide()
    app = Stdio()
    first = app.call("messages_send", TEXT)
    check("always", "sending texts may be allowed for good", first.choices == ["deny", "allow_once", "allow_always"], first.choices)
    if not first.card:
        app.close()
        return
    count = acted("messages_send")
    app.answer(first, "messages_send", TEXT, "allow_always")
    # The sandbox stops osascript, so every send here fails after the gate let it through.
    got = app.call("messages_send", {**TEXT, "body": "another"}, capabilities={})
    check("always", "after Always the next one runs with no question, form or not", got.card is None and got.code != "approval_unavailable" and acted("messages_send") == count + 2, (got.code, acted("messages_send")))
    check("always", "and the log says why", [x for x in log_lines() if x["tool"] == "messages_send" and x["phase"] == "outcome"][-1].get("approval") == "allowed_always")
    got = Agent("full").call("messages_send", TEXT)
    check("always", "for that caller only", got.card is not None, got.code)
    check("always", "an agent elsewhere, which holds its own end of the form, is not offered it", got.choices == ["deny", "allow_once"], got.choices)
    if got.card:
        got = Agent("full").answer(got, "messages_send", TEXT, "allow_always")
        check("always", "and cannot take it anyway", got.code == "approval_not_confirmed" and not switches("agent:full"), (got.code, switches("agent:full")))
    got = app.call(UNHIDE, thread(0))
    check("always", "and that action only; showing a hidden chat never offers it", got.choices == ["deny", "allow_once"] and HIDDEN[0] in hidden(), got.choices)
    app.answer(got, UNHIDE, thread(0), action="cancel")
    check("always", "the switches file is private", stat.S_IMODE(os.stat(T + "/always-allow.json").st_mode) == 0o600 and switches() == ["send_texts"], switches())
    seen = {r["action"]: r["on"] for r in app.call("approvals_show", {}).data or []}
    check("always", "the agent can say what is on", seen.get("send_texts") is True and list(seen.values()).count(True) == 1, seen)

    # Nothing an agent sends turns one on.
    for name, tool, args in [
        ("a made-up argument", "approvals_change", {"turnOn": "delete_notes"}), ("an unknown action", "approvals_change", {"turnOff": "everything"}),
        ("a raw command", "batch", {"entries": [{"cmd": "approvals", "args": ["always", "delete_notes", "--for", "full"]}]}),
        ("the window's own command", "batch", {"entries": [{"cmd": "approval-window", "args": ["--switches"]}]}),
        ("a job", "job_run", {"argv": ["approvals", "always", "delete_notes", "--for", "full"]}),
        ("a job with the window", "job_run", {"argv": ["approval-window", "--switches"]}),
    ]:
        app.call(tool, args)
        check("always", name + " turns nothing on", switches() == ["send_texts"] and not switches("agent:full"), switches())
    got = app.call("approvals_change", {})
    check("always", "the window needs someone at the screen", got.code == "approval_unavailable", got.code)
    for env in ({"PIPPIN_MCP": "1"}, {"PIPPIN_CALLER": "agent:full"}):
        r = cli("approvals", "always", "delete_notes", "--for", "full", **env)
        check("always", f"nor does an agent's own process ({list(env)[0]})", r.returncode != 0 and not switches("agent:full"), r.returncode)

    policy({"messages_send": "approve"})
    got = app.call("messages_send", TEXT)
    check("always", "approve in the policy file still asks, and offers no Always", got.choices == ["deny", "allow_once"], (got.code, got.choices))
    if got.card:
        app.answer(got, "messages_send", TEXT, action="cancel")
    policy()
    got = app.call("approvals_change", {"turnOff": "send_texts"})
    again = app.call("messages_send", TEXT)
    check("always", "an agent may turn its own off, and is asked about again at once", got.code == "ok" and switches() == [] and again.card is not None, (got.code, again.code))
    if again.card:
        app.answer(again, "messages_send", TEXT, action="cancel")

    r = cli("approvals", "always", "send_texts", "--for", "full")
    count = acted("messages_send")
    got = Agent("full").call("messages_send", TEXT, capabilities={})
    check("always", "the owner can allow an agent elsewhere from Terminal", r.returncode == 0 and got.code != "approval_unavailable" and acted("messages_send") == count + 1, (r.stderr[:200], got.code))
    got = Agent("other").call("messages_send", TEXT, capabilities={})
    check("always", "and no other agent", got.code != "ok" and acted("messages_send") == count + 1, got.code)
    write(T + "/always-allow.json", "[{")
    got = Agent("full").call("messages_send", TEXT, capabilities={})
    check("always", "a damaged file allows nothing", got.code in ("approval_busy", "approval_unavailable") and acted("messages_send") == count + 1, got.code)
    r = cli("approvals", "revoke", "--all")
    check("always", "and revoke --all clears it", r.returncode == 0 and switches("agent:full") == [], r.stderr[:200])
    for person in [("contacts_create", {"first": "Ann", "email": "ann@example.com"})]:
        got = app.call(*person)
        check("always", "adding a contact asks nothing", got.card is None and got.code not in ("approval_unavailable", "ok"), got.code)
        policy({"contacts_create": "approve"})
        got = app.call(*person)
        check("always", "unless the owner's file says so", got.choices == ["deny", "allow_once"], (got.code, got.choices))
        if got.card:
            app.answer(got, *person, action="cancel")
    policy()
    app.close()


def texts():
    """A made-up Messages database. The sandbox stops osascript, so no text can leave."""
    policy()
    made_up_chats()
    write(T + "/config.json", {"resolveContacts": False, "messages": {"excludedThreads": ["any;-;+15550190002"]}})
    app = Stdio()

    def logged(outcome):
        try:
            return len([x for x in map(json.loads, open(T + "/audit.jsonl")) if x.get("operation") == "send" and x.get("outcome") == outcome])
        except OSError:
            return 0

    before = {outcome: logged(outcome) for outcome in ("attempt", "failed")}

    def audit(outcome):
        return logged(outcome) - before[outcome]

    def text(to, body="made up"):
        return {"to": to, "body": body}

    got = app.call("messages_send", {**text("ski trip"), "confirm": False})
    check("texts", "a preview names who would get it and asks nothing", got.code == "ok" and got.data.get("recipient") == "any;+;chat7" and "Ski Trip" in got.data.get("recipient_name", "")
          and got.data.get("delivered") is False and audit("attempt") == 0, got.envelope)
    first = app.call("messages_send", text("(555) 018-0001"))
    check("texts", "a text asks, with the same three choices", first.choices == ["deny", "allow_once", "allow_always"] and "+15550180001" in first.form.get("message", ""), first.form)
    got = app.call("messages_send", text("+15550180001"), capabilities={})
    check("texts", "and is not sent where nobody can be asked", got.code in ("approval_busy", "approval_unavailable") and audit("attempt") == 0, got.code)
    got = app.answer(first, "messages_send", text("(555) 018-0001"), "deny")
    check("texts", "Deny sends nothing", got.code == "approval_denied" and audit("attempt") == 0, got.code)
    got = app.call("messages_send", text("(555) 018-0001"))
    check("texts", "the same text right after is not asked about, and the answer says why and for how long", got.card is None and got.code == "approval_denied"
          and "did not ask" in got.message and "no setting needs changing" in got.message and audit("attempt") == 0, (got.code, got.message))
    first = app.call("messages_send", text("+15550180001", "two"))
    got = app.answer(first, "messages_send", text("+15550180001", "two"), "allow_always")
    check("texts", "an allowed one is tried once", got.code not in ("ok", "approval_denied") and audit("attempt") == 1 and audit("failed") == 1, (got.code, audit("attempt")))
    got = app.call("messages_send", text("ski trip", "three"), capabilities={})
    check("texts", "after Always the next asks nothing", got.card is None and audit("attempt") == 2, (got.code, audit("attempt")))
    seen = app.call("messages_send", {**text("+15550190002"), "confirm": False})
    fresh = app.call("messages_send", {**text("+15550190003"), "confirm": False})
    same = json.loads(json.dumps(seen.data).replace("190002", "190003")) == fresh.data
    check("texts", "a hidden chat looks to the agent like one that does not exist", seen.code == "ok" and same, (seen.data, fresh.data))
    got = app.call("messages_send", text("+15550190002", "four"))
    check("texts", "but the owner is always asked, and told", got.choices == ["deny", "allow_once"] and "hid your conversation" in got.form.get("message", "") and audit("attempt") == 2, (got.code, got.form))
    if got.card:
        app.answer(got, "messages_send", text("+15550190002", "four"), action="cancel")
    for name, args in [("--confirm", ["send", "--to", "+15550180001", "--body", "x", "--confirm"]), ("a plain send", ["send", "--to", "+15550180001", "--body", "x"])]:
        got = app.call("batch", {"entries": [{"cmd": "messages", "args": args}]})
        check("texts", f"a raw batch cannot carry {name}", "draft_required" in json.dumps(got.envelope) and audit("attempt") == 2, got.envelope)
    got = app.call("messages_send", text("+15550180001", "card: 4111 1111 1111 1111"))
    check("texts", "a card number is refused before anyone is asked", got.code == "phi_filtered" and audit("attempt") == 2, got.code)
    cli("remote", "agent", "limit", "full", "--chat", "any;+;chat7")
    got = [Agent("full").call("messages_send", {**text(to), "confirm": confirm}) for to in ("+15550180001", "+15550100099") for confirm in (True, False)]
    check("texts", "an agent held to some conversations cannot text outside them, or learn who else there is", {g.code for g in got} == {"recipient_not_allowed"} and audit("attempt") == 2, [g.code for g in got])
    got = Agent("full").call("messages_send", {**text("chat7"), "confirm": False})
    check("texts", "but can inside them", got.code == "ok", got.envelope)
    cli("remote", "agent", "limit", "full", "--chat", "all")
    app.close()
    os.remove(T + "/always-allow.json")
    hide()


def standing():
    """What the owner allows ahead of time, in Terminal, for agents nobody watches."""
    policy()
    hide()
    write(T + "/approvals.json", "[]")
    full, other = Agent("full"), Agent("other")
    got = full.call(UNHIDE, thread(0), capabilities={})
    check("ahead", "an unattended agent is refused at once", got.code == "approval_unavailable" and HIDDEN[0] in hidden(), got.code)
    for name, args in [("a wildcard", ["messages_*"]), ("an unknown tool", ["nope"]), ("a read", ["mail_list"]), ("a tool that runs others", ["batch"]), ("a mail with no recipient named", ["mail_send"])]:
        r = cli("approvals", "allow", *args, "--for", "full")
        check("ahead", f"{name} cannot be allowed ahead", r.returncode != 0 and json.load(open(T + "/approvals.json")) == [], (r.returncode, r.stdout[:200]))
    r = cli("approvals", "allow", UNHIDE, "--for", "nobody")
    check("ahead", "nor anything for an agent that does not exist", r.returncode != 0, r.returncode)
    for env in ({"PIPPIN_MCP": "1"}, {"PIPPIN_CALLER": "agent:full"}):
        r = cli("approvals", "allow", UNHIDE, "--for", "full", "--arguments", json.dumps(thread(0)), **env)
        check("ahead", f"nor by an agent's own process ({list(env)[0]})", r.returncode != 0 and json.load(open(T + "/approvals.json")) == [], r.returncode)
    r = cli("approvals", "allow", UNHIDE, "--for", "full", "--arguments", json.dumps(thread(0)))
    for i in (1, 2):
        cli("approvals", "allow", UNHIDE, "--for", "full", "--arguments", json.dumps(thread(i)))
    got = full.call(UNHIDE, thread(0), capabilities={})
    check("ahead", "what the owner allowed runs with nobody there", r.returncode == 0 and got.code == "ok" and HIDDEN[0] not in hidden(), (r.returncode, r.stderr[:200], got.code))
    got = other.call(UNHIDE, thread(1), capabilities={})
    check("ahead", "for that agent only", got.code == "approval_unavailable" and HIDDEN[1] in hidden(), got.code)
    line = [x for x in log_lines() if x["tool"] == UNHIDE and x.get("outcome") == "success"][-1]
    check("ahead", "the log says it was allowed ahead", line.get("approval") == "allowed_ahead", line.get("approval"))
    got = full.call("batch", {"calls": [{"tool": UNHIDE, "arguments": thread(i)} for i in (1, 2)]}, capabilities={})
    check("ahead", "and in a batch", got.code == "ok" and hidden() == HIDDEN[3:6], (got.code, hidden()))
    policy({UNHIDE: "deny"})
    got = full.call(UNHIDE, thread(3), capabilities={})
    check("ahead", "deny in the policy file still wins", got.code == "policy_denied" and HIDDEN[3] in hidden(), got.code)
    policy()
    kept = open(T + "/approvals.json").read()
    write(T + "/approvals.json", "[{")
    got = full.call(UNHIDE, thread(3), capabilities={})
    check("ahead", "a damaged file allows nothing", got.code != "ok" and HIDDEN[3] in hidden(), got.code)
    write(T + "/approvals.json", kept)
    os.chmod(T + "/approvals.json", 0o600)

    r = cli("approvals", "allow", "mail_send", "--for", "full", "--to", "me@home.example", "--to", "@team.example", "--arguments", json.dumps({"to": ["me@home.example"], "subject": "x", "body": "y", "confirm": True}))
    rows = json.loads(cli("approvals", "list", "--format", "agent").stdout or "{}").get("data") or []
    row = next((x for x in rows if x.get("tool") == "mail_send"), {})
    check("ahead", "a mail may be allowed to named addresses, and the list shows them", r.returncode == 0 and row.get("to") == ["me@home.example", "@team.example"]
          and row.get("caller") == "agent:full" and row.get("source") == "terminal", (r.returncode, r.stderr[:200], row))
    names = {t["name"] for t in full.post("tools/list", {"_meta": meta({})})[1]["result"]["tools"]}
    app = Stdio()
    got = app.call("batch", {"entries": [{"cmd": "approvals", "args": ["allow", "contacts_delete", "--for", "local"]}]})
    check("ahead", "no tool reaches the command that allows ahead", not [x for x in names if "approval" in x] and "command_not_allowed" in json.dumps(got.envelope), got.envelope)
    app.close()


def limits():
    policy()
    hide()
    app = Stdio()

    codes = [app.call("messages_exclude_add", {"thread": f"iMessage;-;made-up-{i}"}).code for i in range(14)]
    check("limits", "fourteen writes in a row meet no hourly limit", codes == ["ok"] * 14, codes)
    rows = {r["tool"]: r for r in (app.call("policy_show", {}).data or {}).get("tools") or []}
    capped = [t for t, r in rows.items() if r.get("limit")]
    check("limits", "no tool has a limit by default", rows and not capped, capped)
    policy(limits={"messages_exclude_add": {"max": 2, "per_seconds": 3600}})
    codes = [app.call("messages_exclude_add", {"thread": f"iMessage;-;made-up-{i}"}).code for i in range(3)]
    check("limits", "a limit the owner sets still counts", codes == ["ok", "ok", "rate_limited"], codes)
    policy()
    tools = {t["name"]: t["annotations"] for t in Reply(app.result(app.send("tools/list", {"_meta": meta(FORM)}))).result["tools"]}
    adds = ["calendar_create", "reminders_create", "notes_create", "mail_mark", "reminders_complete", "messages_exclude_add"]
    check("limits", "everyday writes do not call themselves destructive", all(tools[t].get("destructiveHint") is False and tools[t].get("openWorldHint") is False for t in adds), {t: tools[t] for t in adds[:2]})
    check("limits", "deletes do, and sends say they reach outside", all(tools[t].get("destructiveHint") is True for t in tools if t.endswith("_delete"))
          and all(tools[t].get("openWorldHint") is True for t in ("mail_send", "mail_reply", "mail_forward", "messages_send")), tools["mail_send"])
    app.close()


def once_blocked():
    """The five tools the owner once switched off, each held by its own design."""
    policy()
    hide()
    app = Stdio()
    ai = {"mail_triage": {}, "calendar_agenda": {}, "mail_extract": {"messageId": "a||b||1"}, "mail_sanitize": {"messageId": "a||b||1", "aiAssisted": True}}
    for tool, args in ai.items():
        got = app.call(tool, {**args, "provider": "claude"})
        check("tools", f"{tool}: a caller cannot pick the AI service", got.code not in ("ok",), got.code)
    os.makedirs(HOME + "/Library/LaunchAgents")
    got = app.call("mail_attachments", {"messageId": "Personal||INBOX||1", "saveDir": HOME + "/Library/LaunchAgents"})
    check("tools", "mail_attachments: saves only where the owner allows", got.code == "save_folder_not_allowed" and not os.listdir(HOME + "/Library/LaunchAgents"), got.code)
    os.makedirs(HOME + "/Downloads/project")
    os.symlink(HOME + "/Library/LaunchAgents", HOME + "/Downloads/link")
    codes = [app.call(tool, {**args, name: HOME + "/Downloads" + sub}).code for sub in ("/project", "/link", "/project/../link")
             for tool, name, args in (("mail_attachments", "saveDir", {"messageId": "Personal||INBOX||1"}), ("memos_export", "output", {"id": "M1"}),
                                      ("memos_transcribe", "output", {"id": "M1"}), ("memos_summarize", "output", {"id": "M1"}))]
    check("tools", "Downloads is open to saves, the folders and links in it are not", set(codes) == {"save_folder_not_allowed"}, codes)
    got = [app.call("memos_export", {"id": "M1", **args}).code for args in ({}, {"output": HOME + "/Downloads"})]
    check("tools", "memos_export: Downloads needs no setting and no folder needs naming", not {"save_folder_not_allowed", "usage", "invalid_arguments"} & set(got), got)
    app.close()


def main():
    global port, server
    policy()
    hide()
    sqlite3.connect(T + "/chat.db").close()
    write(HOME + "/.config/pippin/mail-accounts.json", {"fetchedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "accounts": [
        {"name": "Personal", "email": "me@home.example", "uuid": "AAAAAAAA-1111-1111-1111-111111111111"}]})
    for name, writes in [("full", [UNHIDE, "messages_exclude_add", "mail_send", "messages_send", "batch"]), ("other", [UNHIDE, "messages_exclude_add"]), ("third", [UNHIDE]),
                         ("adder", ["messages_exclude_add", "batch"]), ("reader", [])]:
        args = ["remote", "agent", "add", name, "--apps", "mail,messages,contacts,policy,action,batch", "--token-file", f"{T}/{name}.token"]
        r = cli(*args, *(["--allow-write", ",".join(writes)] if writes else []))
        if r.returncode and "batch" in writes:  # 3.0.0 grants no batch
            r = cli(*args, "--allow-write", ",".join(w for w in writes if w != "batch"))
        if r.returncode:
            sys.exit(f"could not add agent {name}: {r.stdout[:400]} {r.stderr[:400]}")
        tokens[name] = open(f"{T}/{name}.token").read().strip()
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    log = open(T + "/server.log", "w")
    server = subprocess.Popen(SB + [BIN, "mcp-server", "--http", str(port), "--public-url", f"http://127.0.0.1:{port}", "--agent-tokens", "--no-oauth"], env=ENV, stdout=log, stderr=log)
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close()
            break
        except OSError:
            time.sleep(0.05)
    for name, run in [("card", one_card), ("apps", which_apps), ("agents", agents), ("batch", batches), ("always", always), ("texts", texts), ("ahead", standing), ("limits", limits), ("tools", once_blocked)]:
        if not section(name):
            continue
        try:
            run()
        except Exception as e:  # one broken part must not hide the others
            check(name, "ran to its end", False, f"{type(e).__name__}: {e}")
    written = open(T + "/server.log").read() + json.dumps(log_lines())
    check("secrets", "no token in the server log or the action log", not any(v in written for v in tokens.values()))


try:
    main()
finally:
    if server:
        server.terminate()
        try:
            server.wait(5)
        except subprocess.TimeoutExpired:
            server.kill()
    shutil.rmtree(T, ignore_errors=True)
    if opts.json:
        json.dump({"binary": BIN, "results": results}, open(opts.json, "w"), indent=1)
failed = [r for r in results if not r["ok"]]
print(f"\n{len(results) - len(failed)} of {len(results)} checks passed")
sys.exit(1 if failed or not results else 0)
