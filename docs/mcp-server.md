# MCP Server Mode

`pippin mcp-server` runs Pippin as a [Model Context Protocol](https://modelcontextprotocol.io) server over stdio, so MCP-compatible clients (Claude Code, Claude Desktop, Cursor, and anything else that speaks MCP) can call Pippin's features as tools instead of running shell commands.

It speaks MCP 2026-07-28 (stateless, with `server/discover` and per-request `_meta`) and still answers the `initialize` handshake for clients on 2024-11-05 through 2025-11-25. For agents on another machine in your own tailnet, `pippin mcp-server --http` serves the same tools over Streamable HTTP, published to the tailnet only with Tailscale Serve, with a token per agent (`--agent-tokens`) or OAuth sign-in approved on the Mac. See [remote-access.md](remote-access.md).

## What you get

84 tools, at curated parity with the CLI:

| Area | Tools |
|---|---|
| Mail | `mail_accounts`, `mail_mailboxes`, `mail_list`, `mail_activity`, `mail_show`, `mail_verify`, `mail_search`, `mail_attachments`, `mail_mark`, `mail_move`, `mail_send`, `mail_reply`, `mail_forward`, `mail_triage`, `mail_apply_rules`, `mail_sanitize`, `mail_extract` |
| Calendar | `calendar_list`, `calendar_events`, `calendar_today`, `calendar_remaining`, `calendar_upcoming`, `calendar_search`, `calendar_show`, `calendar_create`, `calendar_smart_create`, `calendar_edit`, `calendar_delete`, `calendar_agenda`, `calendar_conflicts` |
| Reminders | `reminders_lists`, `reminders_lists_create`, `reminders_list`, `reminders_show`, `reminders_search`, `reminders_create`, `reminders_smart_create`, `reminders_edit`, `reminders_complete`, `reminders_delete` |
| Contacts | `contacts_search`, `contacts_show`, `contacts_list`, `contacts_groups`, `contacts_create`, `contacts_edit`, `contacts_delete` |
| Notes | `notes_list`, `notes_search`, `notes_show`, `notes_folders`, `notes_folders_create`, `notes_create`, `notes_edit`, `notes_delete` |
| Messages | `messages_list`, `messages_search`, `messages_show`, `messages_send` (gated: see [README § Messages](../README.md#messages)), `messages_exclude_list`, `messages_exclude_add`, `messages_exclude_remove` |
| Memos | `memos_list`, `memos_info`, `memos_export`, `memos_transcribe`, `memos_capture_to_reminders`, `memos_summarize`, `memos_delete` |
| Actions | `actions_extract`: scan Sent mail + Notes for commitments → draft (or create) reminders |
| System | `status`, `doctor`, `digest`, `setup` (turn one app on, with the user at the screen) |
| Jobs  | `job_run`, `job_show`, `job_list`, `job_wait`: detach long-running work (see below) |
| Batch | `batch`: fan out N Pippin commands concurrently in one tool call (see below) |
| Safety | `policy_show` (the effective allow, deny, confirm rule and rate limit per tool), `action_log` (what the server ran or refused), `undo` (reverse one logged action). See [safety-model.md](safety-model.md) |

For a sender, call `mail_search` with `from` and without `body`: searching message text is slower.
The arguments of every tool are in `docs/schemas/v4/tools/<tool>.input.schema.json`.

An agent cannot name an AI provider, model or key, or another rules file. Those arguments are gone, and
a call that passes one is refused. The owner sets them in the config file ([ai-providers.md](ai-providers.md)).

Deliberately **not** exposed: `mail watch` (a long-running NDJSON stream, wrong shape for
request/response), `init` and `permissions` (every macOS question at once,
for a terminal; agents use `setup`, one app at a time), `messages visible` and `remote` (only the owner decides what an agent may see),
`mail cache`/`mail index`/`templates`/`job logs`/`job gc`/`job schedule` (local plumbing an agent has no reason to drive), `do` (it plans *from* this registry: a tool for it
would recurse), and the `PIPPIN_EXPERIMENTAL` `audio`/`browser` trees.

### Exposing fewer tools (`--apps`)

`pippin mcp-server --apps calendar,reminders` lists and accepts only the named groups. A group is a
tool name up to its first underscore (`mail_send` is in `mail`; `action_log` is in `action`;
`policy_show` is in `policy`). Fewer tools means less context per agent turn. An unknown group is a
usage error at startup, and a call to a hidden tool is a JSON-RPC `-32602`. `batch` and `job` can run
any command that has a tool, so list them only if you want that. Tests:
`AppFilterTests.testListShowsOnlyTheNamedGroups`, `AppFilterTests.testAHiddenToolCannotBeCalled`.
For wiring a client end to end, see [agent-integration.md](agent-integration.md).

### What an agent does not see

`tools/list` leaves out the tools the policy file denies, and shows a `confirmToken` argument only on
a tool whose rule is `confirm` (none, unless the file says so). Test:
`SafetyDispatcherTests.testToolsListFollowsThePolicy`.

The `messages_*` tools read every conversation for a client on this Mac, except the ones the owner hid
(`messages_exclude_add`, or `pippin messages exclude add "Sam Rivera"`) and unless the owner named the only ones
to read with `pippin messages visible add "Sam Rivera"`. An agent with its own token reads them if the owner named
`messages` in `--apps`, or as `--chat` says. Sign-in codes come as `[code hidden]`.
An agent with its own token can also be held to named accounts, mailboxes, calendars, reminder lists and
read tools ([safety-model.md section 8](safety-model.md#8-agent-limits)).

### Writes

Every tool that changes something passes through one gate. [safety-model.md](safety-model.md) describes
it with the test behind each claim, and [agent-integration.md](agent-integration.md#writes-under-the-default-policy)
shows each answer a client can get. In short:

| Kind of write | What happens |
| --- | --- |
| Protected writes: sends (mail and texts), deletes, changes to events with guests | The owner is asked: in the client's own form, or in a window on the Mac when the client shows none. They choose Deny, Allow once or Always allow. See [asking the owner](safety-model.md#2-asking-the-owner). |
| Any other write | Runs, and is logged. Most edits can be reversed with `undo`. |
| Any write with `dryRun: true` | Only a preview. No card, no token. |

The delete tools also need `confirm: true` in the call. That argument alone deletes nothing; the click
does. On the send tools `confirm: false` asks for a preview. `mail_apply_rules` returns its plan
unless `confirm` is `true`, and then asks the person too.

None of this applies to the plain CLI.

### Results, cancellation and limits per caller

- A tool result carries the envelope as text and in `structuredContent`. A result that holds other
  people's text also carries `content_trust`, `untrusted_fields` and, where Pippin noticed something,
  `security_notes` ([safety-model.md section 9](safety-model.md#9-untrusted-content)).
- Under MCP 2026-07-28 a client can cancel a call with `notifications/cancelled`, and hanging up also
  stops the work. The child process and anything it started are killed. A cancelled write answers with
  `outcome_unknown`, because it may have changed something before it stopped.
- On stdio, `tools/call` runs in turn. Cancelling one call drops only that call.
- On the HTTP endpoint, one remote caller may have at most 16 calls running at once and by default 240 calls a
  minute. Past either, the call is refused with `rate_limited`.

### `job_*`: background Pippin subprocesses

`tools/call` is synchronous, and a call that runs longer than 60 seconds is stopped. For slow work (`memos summarize --all`, `actions extract`) use a job. `job_run` forks a detached child, writes state to `~/.cache/pippin/jobs/<id>/status.json`, and returns `{id, pid, status:"running", ...}` immediately. The caller then polls `job_show` or blocks on `job_wait`.

Typical flow:

```
job_run    argv=["actions","extract"]         → { "id": "01a3…", "status": "running" }
job_wait   id="01a3"                        → { "status": "done", "duration_ms": 47230 }
job_show   id="01a3"                       → { "status":"done", "stdout_tail":"…" }
```

IDs are 16-char hex (millisecond timestamp + 20-bit random), and `job_show` / `job_wait` accept any unambiguous prefix: pass the first 6 to 8 chars to save tokens. `job_wait` waits 50 seconds at most, so call it again while the job runs. Status values and the command-line side are in [jobs.md](jobs.md).

### Ordered batches

Pass `{"calls":[{"tool":"contacts_create","arguments":{"first":"Example"}}]}` to `batch`. Use 1 to 100 calls, each with its own arguments. Keep the list identical through review. Sensitive actions require separate decisions. Check each row for success or error. Resume only when the warning explicitly allows it. After cancellation or a changed target, review the results and submit only unfinished actions for fresh approval. Routine reminder and local single-event deletes without invitees share one list decision.

### Parallel local entries

Under MCP a batch entry (and a `job_run` argv) cannot run a command that has no MCP tool
(`command_not_allowed`), another `batch`, `job_run` or `undo` (`nested_dispatch_not_allowed`),
`--autonomous` (`autonomous_not_allowed`), `messages send` without `--draft` (`draft_required`),
or a write the safety policy denies, confirms, approves or rate limits, a protected action,
`calendar_edit`, `contacts_create` or `contacts_edit` (`direct_call_required`). A `--dry-run` entry is allowed. Call the gated tool
itself instead.

`batch` runs several commands side by side in one call, for example mail, calendar and reminders for a briefing. On stdio it is the only way to do that, because calls run in turn.

Input shape:

```json
{
  "entries": [
    {"cmd": "mail",      "args": ["list", "--account", "icloud", "--limit", "5"]},
    {"cmd": "calendar",  "args": ["today"]},
    {"cmd": "reminders", "args": ["lists"]}
  ],
  "concurrency": 4
}
```

Output is an envelope whose `data` is an array of per-entry envelopes (each child runs with `--format agent`, so each entry has its own `{v, status, duration_ms, data|error}`). Order matches the input array.

Same shape is available from the CLI: pipe a JSON array into `pippin batch`:

```bash
echo '[{"cmd":"calendar","args":["today"]},{"cmd":"reminders","args":["lists"]}]' \
  | pippin batch --format agent --concurrency 2
```

Every tool carries `readOnlyHint` and `destructiveHint` annotations in `tools/list`.

### `messages_search`: scan-cap truncation

Modern macOS stores most message bodies only in a `attributedBody` typedstream blob, not the searchable `text` column. SQLite can't `LIKE` into the blob, so `messages_search` decodes + substring-matches it in Swift, but only for the **most-recent `scanned_attributed_cap` (1500)** blob-only messages, to bound the work. Messages on the `text` column are matched across all history; blob-only messages older than that window are **not** searched.

The `data` payload therefore carries two extra fields so a caller can tell "definitely absent" from "outside the scanned window":

- `scan_truncated` (bool): `true` when the blob decode-scan hit its cap (more blob-only messages existed than were scanned). **When `true`, an empty or partial match set is NOT authoritative**: older matches may exist beyond the scanned window. Narrow with `sinceHours` (it bounds both query paths) or treat "no match" as inconclusive.
- `scanned_attributed_cap` (int): the cap that bounded the scan (the number of most-recent blob-only messages examined).

## How it works

Quick reads of Mail, Calendar, Reminders, Contacts, Messages and Notes run inside the server, with the same code the CLI runs and a 25 second deadline ([the list](architecture.md#in-process-tools)). Everything else starts `pippin <subcommand>` as a child process and returns its JSON as the tool result. Either way the result is the same envelope the CLI writes.

- Successful tool call → `{"content":[{"type":"text","text":"<agent JSON>"}],"structuredContent":<agent JSON>,"isError":false}`
- Tool failure (bad ID, permission denied, etc.) → same shape with `isError:true` and the Pippin `AgentError` JSON as text
- Missing required argument → same shape with `isError:true` and a descriptive message
- Unknown tool name → JSON-RPC `-32602 invalid params` (an unknown *method* stays `-32601 method not found`)

Diagnostics (startup banner, warnings) go to stderr and do not pollute the JSON-RPC transport.

## Without MCP

The CLI runs the same commands and prints the same envelope: the tool `mail_list` is `pippin mail list`. How an agent should choose is in [agent-integration.md](agent-integration.md#fallback-order). The envelope, its version history and the exit codes are in [contract.md](contract.md).

An agent should call one fixed path, `~/.local/bin/pippin`, which is where `make install` puts the binary. macOS ties a grant to the binary's path as well as its signature. A Homebrew install gets a new path with each version, so run `pippin permissions` again after `brew upgrade` ([gotchas/permissions.md](gotchas/permissions.md)).

## Wire into Claude Code

Create or edit a `.mcp.json` file in the project root (machine-local, gitignored):

```json
{
  "mcpServers": {
    "pippin": {
      "type": "stdio",
      "command": "/Users/<you>/.local/bin/pippin",
      "args": ["mcp-server"]
    }
  }
}
```

Restart Claude Code (`/exit` then relaunch): MCP servers load at session start. Verify with:

```bash
claude mcp list
```

Pippin should appear with its tool count. Then ask Claude something like _"What's on my calendar today?"_: it should call the `calendar_today` tool directly rather than running `pippin calendar today` through Bash.

## Wire into Claude Desktop

Edit `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "pippin": {
      "command": "/opt/homebrew/bin/pippin",
      "args": ["mcp-server"]
    }
  }
}
```

Restart Claude Desktop.

### Claude Desktop extension

Each release ships `pippin-<version>.mcpb`, a Claude Desktop extension that bundles the Pippin binary. Download it from the release page and double-click it, or open Settings > Extensions and drop it in. There is no config file to edit.

- **Permissions.** Say "set up Pippin". The `setup` tool shows what is ready and turns on one app at a time: macOS asks you on screen, or System Settings opens beside the Pippin file, with the steps. The bundled binary holds its own grants, separate from any other install.
- **Apps.** The extension's settings have a switch for each app: Calendar, Reminders, Contacts, Mail, Notes, Messages and Voice Memos. All are on at first. An app you switch off is off in every tool, also in `digest`, `batch`, `undo`, `action_log` and background jobs, old ones included. While any app is off, the output of a job that gathers from several, like `digest`, cannot be read. With Contacts off, Mail and Messages show addresses and numbers without names. The switches reach the server as `PIPPIN_USE_MAIL=false` and so on. `ChosenAppsTests.testAnAppThatIsOffIsOffInToolsThatRunOthers`, `ChosenAppsTests.testAnAppThatIsOffIsOffInTheLogInUndoAndInOldJobs`, `UndoTests.testAnAppThatIsOffIsNotTouchedByUndo`
- Updating means installing the newer `.mcpb`. A Homebrew install is updated with `brew upgrade`; run `pippin permissions` again afterwards.
- Build it yourself with `make mcpb`. The output is `.build/local-mcpb/pippin-<version>.mcpb`.

## Debugging

Dump the tool registry without running the server:

```bash
pippin mcp-server --list-tools | jq '.tools[].name'
```

MCP clients cache `tools/list` for the lifetime of a connection. After
installing a new Pippin binary, disconnect and reconnect the MCP server, or
start a new client session, before diagnosing a missing argument. No gateway
restart is required when the client can reconnect its stdio session. Verify the
installed schema directly with:

```bash
pippin mcp-server --list-tools \
  | jq '.tools[] | select(.name == "mail_search") | .inputSchema.properties | keys'
```

Drive the server manually from the shell to test individual messages:

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}' \
  | pippin mcp-server
```

Each response comes back as a single line of newline-delimited JSON on stdout.
