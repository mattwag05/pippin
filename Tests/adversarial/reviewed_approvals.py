#!/usr/bin/env python3
"""Additional 3.1 acceptance checks. The original approvals.py runs on import.
Keep its test home and sandbox restrictions here, with all IP connections denied.
Only fictional conversation exclusions are executed. Mail grants are listed only.
"""
import argparse
import json
import os
import shutil
import stat
import subprocess
import tempfile
import threading
import time
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("binary")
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
           "Library/Application Support/AddressBook", ".config/pippin", ".ssh", ".local/share/pippin"]
services = ["com.apple.tccd", "com.apple.tccd.system", "com.apple.calaccessd", "com.apple.CalendarAgent", "com.apple.CalendarAgent.database",
            "com.apple.remindd", "com.apple.contactsd", "com.apple.contactsd.persistence", "com.apple.coreservices.appleevents",
            "com.apple.windowserver.active", "com.apple.windowserver"]
PROFILE = "(version 1)(allow default)" + \
    '(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open"))(deny appleevent-send)' + \
    "".join(f'(deny mach-lookup (global-name "{s}"))' for s in services) + \
    "".join(f'(deny file-read* file-write* (subpath "{REAL}/{p}"))' for p in private) + \
    '(deny network-outbound (remote ip "*:*"))'
SB = ["/usr/bin/sandbox-exec", "-p", PROFILE]

NEW = "2026-07-28"
FORM = {"elicitation": {"form": {}}}
READING_TIME = 1.2  # a person needs longer than this to read a card; an answer under a second is no person
HIDDEN = [f"iMessage;-;+1555010{i:04d}" for i in range(1, 121)]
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
        return self.call(tool, arguments, state=first.state, key=first.key, answer={"action": action, **content}, **more)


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


REMOVE = "messages_exclude_remove"
ADD = "messages_exclude_add"


def require(condition, label):
    if not condition:
        raise AssertionError(label)
    print("ok", label, flush=True)


def batch(tool, indices):
    return {"calls": [{"tool": tool, "arguments": {"thread": HIDDEN[i]}} for i in indices]}


def discovery(app, version):
    policy()
    params = {"_meta": meta(FORM)} if version == NEW else {}
    if version == NEW:
        result = app.result(app.send("server/discover", params))["result"]
        require(version in result["supportedVersions"], "discover " + version)
    else:
        result = app.result(app.send("initialize", {"protocolVersion": version, "capabilities": FORM,
                                                   "clientInfo": {"name": "fixture", "version": "1"}}))["result"]
        require(result["protocolVersion"] == version, "initialize " + version)
        app.write({"method": "notifications/initialized"})
    tools = app.result(app.send("tools/list", params))["result"]["tools"]
    inventory = {tool["name"]: tool for tool in tools}
    require(len(inventory) == 82 and "batch" in inventory and inventory["job_run"]["annotations"]["destructiveHint"]
            and all(t["inputSchema"]["type"] == "object" and
                    not {"oneOf", "anyOf", "allOf"}.intersection(t["inputSchema"]) for t in tools),
            "complete portable inventory " + version)
    read = Reply(app.raw(dict(params, name="policy_show", arguments={})))
    require(read.code == "ok", "synthetic policy read " + version)
    app.write({"id": "malformed", "params": {}})
    malformed = app.result("malformed", timeout=3)
    require(malformed and malformed["error"]["code"] == -32600, "missing method gets an error")
    request = app.send("ping")
    require("result" in app.result(request), "server remains responsive")


def long_list(app):
    policy({"batch": "approve"})
    hide(0)
    targets = [f"fictional-{i}-" + "z" * 3000 for i in range(20)]
    args = {"calls": [{"tool": ADD, "arguments": {"thread": name}} for name in targets]}
    card = app.call("batch", args)
    message = card.form["message"]
    require(len(message) < 2000 and "20" in message.splitlines()[0], "bounded summary of long items")
    path = Path(message.splitlines()[1].removeprefix("Full list: "))
    require(path.resolve().parent == Path(T, "state", "approvals") and not path.is_symlink(),
            "complete review stays in private directory")
    listed = path.read_text()
    require(all(target in listed for target in targets), "full list preserves every long target")
    result = app.answer(card, "batch", args, action="cancel", wait=0)
    require(result.code == "approval_timed_out" and not path.exists() and not hidden()
            and any(row.get("error_code") == result.code and not row.get("args") for row in log_lines()),
            "cancelled review logged and removed without writes")


def denial(app):
    policy()
    hide()
    args = batch(REMOVE, [0, 1])
    card = app.call("batch", args)
    reply = app.answer(card, "batch", args, decision="deny")
    require(reply.code == "approval_denied" and hidden() == HIDDEN[:6] and
            any(row.get("error_code") == reply.code and row["tool"] == "batch" and not row.get("args")
                for row in log_lines()), "denied batch logged without arguments")


def sensitive(app):
    policy()
    hide()
    args = batch(REMOVE, range(2))
    card = app.call("batch", args)
    require(card.choices == ["deny", "allow_once"] and
            all(x in card.form["message"] for x in HIDDEN[:2]), "summary names both targets")
    for target in HIDDEN[:2]:
        previous = card.state
        card = app.answer(card, "batch", args)
        require(card.state and card.state != previous and target in card.form["message"]
                and hidden() == HIDDEN[:6] and acted(REMOVE) == 0,
                f"separate review before any writes for {target}")
    time.sleep(READING_TIME)
    params = {"name": "batch", "arguments": args, "_meta": meta(FORM), "requestState": card.state,
              "inputResponses": {card.key: {"action": "accept", "content": {"decision": "allow_once"}}}}
    # Drop the reply, then put two fresh requests in flight before reading either.
    app.raw(params)
    require(hidden() == HIDDEN[2:6] and acted(REMOVE) == 2, "both changes persisted once")
    ids = [app.send("tools/call", params) for _ in range(2)]
    for i in ids:
        reply = Reply(app.result(i))
        require(reply.code == "approval_state_invalid" and
                reply.envelope["error"]["details"]["status"] == "duplicate", f"duplicate RPC {i}")
    require(acted(REMOVE) == 2, "neither retry dispatched a write")


def grouped(app):
    policy({"batch": "approve"})
    hide(0)
    args = batch(ADD, range(100))
    card = app.call("batch", args)
    require(card.state and "100" in card.form["message"].splitlines()[0] and not hidden(),
            "100 ordinary changes held for review")
    path = Path(card.form["message"].splitlines()[1].removeprefix("Full list: "))
    require(path.resolve().parent == Path(T, "state", "approvals") and not path.is_symlink()
            and stat.S_IMODE(path.stat().st_mode) == 0o600, "private review file")
    listed = path.read_text()
    require(all(x in listed for x in HIDDEN[:100]), "all 100 targets available")
    reply = app.answer(card, "batch", args)
    require(reply.code == "ok" and [(r["index"], r["tool"], r["status"]) for r in reply.data]
            == [(i, ADD, "ok") for i in range(100)], "100 ordered successful outcomes")
    ids = [r["batch"] for r in log_lines() if r["tool"] == ADD and r.get("outcome") == "success"]
    require(len(ids) == 100 and ids[0] and len(set(ids)) == 1 and sorted(hidden()) == HIDDEN[:100]
            and not path.exists(), "one batch ID, 100 effects, review file removed")


def terminal(app):
    policy()
    hide()
    allow = ("approvals", "allow", REMOVE, "--for", "local")
    require(cli(*allow).returncode != 0, "broad Terminal grant rejected")
    args = {"thread": HIDDEN[0]}
    require(cli(*allow, "--arguments", json.dumps(args)).returncode == 0, "exact Terminal grant")
    require(app.call(REMOVE, {"thread": HIDDEN[1]}, capabilities={}).code == "approval_unavailable"
            and hidden() == HIDDEN[:6], "client without forms cannot change the target")
    policy({REMOVE: "deny"})
    require(app.call(REMOVE, args, capabilities={}).code == "policy_denied" and hidden() == HIDDEN[:6],
            "policy denial overrides grant")
    policy()
    require(app.call(REMOVE, args, capabilities={}).code == "ok" and hidden() == HIDDEN[1:6],
            "client without forms can use exact Terminal grant")
    before = acted(REMOVE)
    pair = batch(REMOVE, [1, 2])
    for i in (1, 2):
        require(cli(*allow, "--arguments", json.dumps({"thread": HIDDEN[i]})).returncode == 0,
                f"exact Terminal grant for item {i}")
        reply = app.call("batch", pair, capabilities={})
        if i == 1:
            require(reply.code != "ok" and hidden() == HIDDEN[1:6] and acted(REMOVE) == before,
                    "one missing grant prevents the entire unattended batch")
        else:
            require(reply.code == "ok" and hidden() == HIDDEN[3:6] and acted(REMOVE) == before + 2,
                    "each unattended operation has its own Terminal grant")
    mail = {"to": ["me@home.example"], "subject": "Example", "body": "Fixture", "confirm": True}
    result = cli("approvals", "allow", "mail_send", "--for", "local", "--arguments", json.dumps(mail),
                 "--to", "me@home.example", "--to", "@team.example")
    rows = json.loads(cli("approvals", "list", "--format", "agent").stdout)["data"]
    require(all(r.get("expires_at") and r.get("summary") and "Fixture" not in r["summary"]
                and "Example" not in r["summary"] for r in rows), "finite readable grants omit mail content")
    require(result.returncode == 0 and any(r["tool"] == "mail_send" and r["caller"] == "local"
            and r["source"] == "terminal" and r["to"] == ["me@home.example", "@team.example"]
            for r in rows), "exact mail grant lists recipient restrictions")


try:
    for case in (lambda app: discovery(app, NEW), lambda app: discovery(app, "2025-11-25"), long_list, denial, sensitive, grouped, terminal):
        client = Stdio()
        try:
            case(client)
        finally:
            client.close()
finally:
    shutil.rmtree(T)
