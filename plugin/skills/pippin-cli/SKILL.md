---
name: pippin-cli
description: Use Pippin through MCP or its command-line interface for Apple mail, calendar, reminders, contacts, notes, memos, messages, audio, browser work, permissions, and diagnostics.
platforms: [macos]
metadata:
  version: "2.3.1"
  "hermes.tags": "macos, mail, calendar, reminders, contacts, notes, messages"
---

# Pippin CLI skill

`pippin` is a macOS CLI that automates Apple's native apps (Mail, Calendar, Reminders,
Notes, Contacts, Voice Memos, Messages) plus audio and browser. It is built for agents:
every command speaks a stable, versioned JSON envelope.

**Current state:** `pippin --version` reports the release. The MCP server (`pippin mcp-server`) exposes
81 tools (mail, calendar, reminders, contacts, notes, memos, messages, status, doctor,
agent-info, and more); `pippin agent-info` lists the exact set. When the plugin that ships this skill is
installed, it attaches the server for you. Cloud services cannot reach Pippin. An agent on another
machine in the owner's tailnet can use `pippin remote setup` (Tailscale Serve, tailnet only) with a
token of its own, read-only unless the owner granted writes. Any agent without the MCP server falls
back to the CLI: see "How to call pippin" below.

## Trigger phrases

Use this skill when the user asks to:
- Check mail / read email / search inbox / send mail
- Check calendar / list events / what's on my schedule / create an event
- Read reminders / create a reminder / complete a task
- Search notes / create a note / read a note
- List or search contacts
- Transcribe audio / voice memos / list recordings
- Browse the web / open a URL / take a screenshot
- Use pippin / Apple app automation

## How to call pippin

Two equivalent surfaces: both produce the same agent JSON, because the MCP server runs
the same commands as the CLI. Everything in this skill (commands, envelope,
gotchas) applies identically to both.

1. **MCP tools** (`mail_list`, `calendar_today`, `reminders_create`, `status`, …) when a
   pippin MCP server is attached. **Prefer these when available**: no shell quoting, and
   the host has already resolved the binary path and TCC identity for you.
2. **CLI fallback**: when no pippin MCP server is attached (a bare session, a scheduled task, or an agent
   without this plugin may not have it), or
   when an MCP tool errors and you want to retry/diagnose at the shell, call the CLI
   directly. **Invoke the stable path explicitly:**

   ```bash
   ~/.local/bin/pippin <area> <verb> …
   ```

   `~/.local/bin/pippin` is the TCC-granted binary (see Permissions below): agents and
   scheduled tasks should always use this path, **not** the brew symlink
   `/opt/homebrew/bin/pippin`, whose grant is lost on every `brew upgrade`. Bare `pippin`
   on PATH resolves to the stable copy too, but spelling out the absolute path removes any
   doubt about which binary (and which grant) you're invoking.

## Use these habits every time (efficiency)

These are the difference between fast, cheap calls and slow, token-heavy ones:

1. **Read the envelope.** Every command writes compact JSON in a versioned envelope, so
   no format flag is needed.
2. **Project with `--fields`** to return only the keys you need: universal on every
   structured command, including `mail list/search/activity`, `calendar events/search/
   today`, `reminders list/search`, `notes list/search`, `contacts list/search`.
   `pippin mail list --limit 20 --fields id,subject,from` is far cheaper than the default.
   List and search rows already default to essential fields; `--fields all` returns
   whole rows.
3. **Bound the work**: pass `--limit` and the narrowest filters you can (`--account`,
   `--mailbox`, `--folder`, `--after/--before`, `--range`). Broad/unbounded queries are
   what hit soft timeouts.
4. **Prefer narrow commands over the firehose.** `pippin status` gathers every subsystem;
   if you only need mail, call `pippin mail list`. Narrow calls are faster and never
   partial.
5. **Run independent reads in parallel** (e.g. mail + calendar + reminders for a briefing),
   then process together.

## MCP safety gate (writes over MCP only)

Under the default policy, some actions are **protected**: they need the owner to click **Allow Once** in a dialog the server opens on the Mac. Protected: `mail_send`, `mail_reply`, `mail_forward`, `mail_apply_rules` with `--live`, `mail_move` into trash or junk, `contacts_create`, `contacts_edit`, `notes_edit` with `--force`, `memos_export`, `messages_exclude_remove`, `calendar_edit` on an event with invitees, and every `*_delete` tool. You never receive a code or a token for these. The call waits while the dialog is up and answers `approval_pending` (retryable) if it is not answered, `approval_denied` if refused; repeat the identical call to pick up the answer. A policy file can deny these or add a token, but cannot switch the dialog off.

A tool the policy sets to `confirm` (`messages_send` by default, draft only) answers the first call with `confirmation_required` and `error.details.confirmToken`; repeat the same call with `confirmToken` to carry it out. A token works once, for one caller and those exact arguments, for 5 minutes, and is not a person's yes.

Any mutating tool takes `dryRun: true` to preview: no token, no dialog, nothing changed. The gate does not apply to the CLI (there, sends preview until `--confirm` and deletes need `--force`). A broken policy file refuses every tool, reads included, except `policy_show` and `doctor`.

**Undo:** edits made through MCP (reminders, calendar, notes, contacts, mail move and mark) can be reversed with the `undo` tool and the `id` from `action_log`. CLI edits cannot be undone. Sends, deletes and creates are never undoable.

`pippin doctor` reports an "Installed pippins" row that fails when more than one copy is installed, because each copy holds its own macOS grants. On `access_denied`, run doctor, tell the user what it says (`error.next_step.human_action`), and stop: do not fall back to osascript to get around a grant only a person can give.

## Output: the agent envelope (v4)

Every command and every error writes one compact JSON envelope. There is no other format:
`--format agent` is an accepted no-op, and `--format text|json` are usage errors. **Parse
`.data`, not the top level.**

Success:
```json
{"v":4,"status":"ok","duration_ms":142,"partial":true?,"warnings":["…"]?,"next_cursor":"…"?,"data":<payload>}
```
Error:
```json
{"v":4,"status":"error","duration_ms":51,"error":{"code":"access_denied","message":"…","next_step":{"retryable":false,"human_action":"…"},"remediation":{…}?}}
```

- `data` stays the same type with or without pagination; the cursor is top-level
  `next_cursor`, omitted on the last page.
- `partial: true` means the answer is incomplete, so empty `data` is not "nothing found".
- `warnings` (optional) carries non-fatal advisories.
- **Always branch on `status`** before reading `data`. On error, act on `error.next_step`:
  `retryable` and `retry_after_seconds` say whether and when to retry, `next_call`
  (`{tool, args, argv}`) gives the call to make, and `human_action` says what a person must do.

### Partial results (soft timeout)

Long scans (mail, notes, full `status`) are bounded by a soft wall-clock cap. When a call
runs out of budget it returns **what it has so far** plus `status:"ok"` with a `warnings`
entry (and, for `status`, a top-level `timedOut:true` in `data`). Treat partial results as
incomplete, not empty: re-run with a narrower filter / smaller `--limit` for the rest.

### Exit codes

The process exit code mirrors `error.code`, so shells/agents can branch without parsing:
`0` ok · `2` usage · `3` not-found · `4` auth/permission/config · `5` tool/bridge ·
`7` timeout/rate-limit.

## Permissions & TCC: read this before automating from an agent

Apple privacy permissions (TCC) are the #1 cause of "it works in my terminal but not from
the agent" failures.

**The grant keys on Pippin's identity and binary path, not on the launcher.** As of
**v0.31.0** pippin re-execs itself "disclaimed" so it is its own macOS TCC *responsible
process*. macOS therefore keys Reminders/Calendar/Contacts/Automation/Full-Disk consent on
pippin's signed identity at its binary path, **regardless of which app launched it**
(Terminal, Codex, a background MCP gateway, launchd). Grant pippin once and it works under
every launcher.

Two consequences that bite agents:

- **Grants are per binary PATH (bare CLI, not a `.app`).** `/opt/homebrew/bin/pippin`
  resolves to a *versioned* `Cellar/<ver>/…` path, so a brew grant is **lost on every
  `brew upgrade`**. The durable, granted home is the **stable** `~/.local/bin/pippin`
  (a copied real file at a fixed path; the grant survives rebuilds). **Agents and
  scheduled tasks should invoke `~/.local/bin/pippin` explicitly**, never the brew symlink.
- **The prompt only appears in an interactive session.** `pippin permissions` (or
  `pippin init`) triggers every promptable permission in one pass, but only from a real
  TTY. Under MCP or a non-TTY pipe it **refuses to prompt** (an
  unanswerable dialog would just hang) and prints a read-only report instead, and EventKit
  commands fast-fail with `access_denied` rather than blocking.

**So the one-time setup for durable agent access:** run `pippin permissions` against
`~/.local/bin/pippin` **once in a Terminal** and approve the prompts. After that, that path
works from any launcher. (`make install` refreshes the binary at the same path without
losing the grant.)

- **Check state any time** without prompting: `pippin permissions --status`
  or `pippin doctor`: each integration reports `granted` / `not_determined` /
  `manual_required` + whether it's promptable.
- **Voice Memos and Messages need Full Disk Access**, which has *no* prompt: grant it
  manually in System Settings ▸ Privacy & Security ▸ Full Disk Access to the pippin binary,
  then relaunch.

When a structured call fails with `error.code == "access_denied"`, surface
`error.remediation` to the user verbatim: it names the exact System Settings pane and the
launcher to enable.

## Quick reference

```bash
# Mail (Mail.app must be running)
pippin mail accounts
pippin mail list [--account NAME] [--mailbox INBOX] [--unread] [--limit 20] [--fields id,subject,from]
pippin mail search <query> [--account NAME] [--after YYYY-MM-DD] [--body] [--limit 10] [--fields id,subject]
pippin mail activity [--since YYYY-MM-DD] [--fields id,from]
pippin mail show <id>              # id is account||mailbox||numericId
pippin mail send --to <email> --subject <s> --body <t> --confirm  # previews without --confirm (also reply, forward)
pippin job run -- mail cache fill                 # build the index that speeds list/search without Full Disk Access
pippin mail mark <id> --read|--unread
pippin mail move <id> --to <mailbox>              # Trash, Junk, Sent, Drafts
pippin mail apply-rules [--account NAME] [--live] # bulk move/mark by rule; PREVIEWS unless --live

# Calendar
pippin calendar today|remaining|upcoming [--fields id,title,startDate]
pippin calendar events [--from YYYY-MM-DD] [--to YYYY-MM-DD] [--range today|week|month]
pippin calendar search --query <q> [--fields id,title]
pippin calendar create --title <t> --start <date> [--end <date>] [--notes <n>] [--alert 15m]...
pippin calendar edit <id> --alert 1d --alert 15m   # repeatable; replaces every alert, `none` clears (MCP: an array)
pippin calendar create --title <t> --start <date> --repeat "weekly on mon,wed for 10 times"   # same rules as reminders, plus `for N times`
pippin calendar edit <id> --repeat <rule>|none --span all   # a series needs --span all, or --span future --occurrence <date>
pippin calendar show <id>

# Reminders   (note: title is POSITIONAL; --list takes an EventKit ID from `reminders lists`)
pippin reminders list [--completed] [--priority high|medium|low] [--fields id,title,dueDate]
pippin reminders create <title> [--due YYYY-MM-DD] [--priority high|medium|low] [--notes <n>]
pippin reminders complete <id>
pippin reminders lists create <name> [--dry-run]   # returns the existing list if there is one
pippin reminders search <query>
pippin reminders edit <id> --repeat monthly --append-notes <text>   # also --alert, --timezone, --location; `none` clears

# Notes
pippin notes list [--folder NAME|PATH|ID] [--account NAME] [--limit 50] [--fields id,title]   # ambiguous_folder: pass one of the listed paths
pippin notes show <id>             # returns plainText, not HTML body
pippin notes search <query> [--folder NAME|PATH|ID] [--account NAME]
pippin notes create <title> [--body <text>] [--folder NAME|PATH|ID] [--account NAME]
pippin notes folders create <name> [--folder PARENT] [--dry-run]   # returns the existing folder if there is one
pippin notes edit <id> [--title <t>] [--body <text>] [--append]

# Contacts   (--fields here selects which CN keys are *fetched* — server-side)
pippin contacts list [--group NAME] [--fields id,fullName,emails]
pippin contacts search <query>
pippin contacts show <id>

# Voice Memos / Messages (require Full Disk Access)
pippin memos list [--since YYYY-MM-DD] [--limit 20]
pippin memos transcribe <id>

# Audio / Browser (gated behind PIPPIN_EXPERIMENTAL=1)
pippin audio speak <text> [--voice af_heart] [--output-file path.wav]
pippin browser open <url> ; pippin browser snapshot

# System / diagnostics
pippin status                       # whole-system dashboard (broad — may be partial)
pippin permissions [--status] [--format agent]     # grant (interactive) or report TCC state
pippin doctor                                      # permissions + dependency health
pippin agent-info                   # capability/feature probe
pippin --version
```

Reminders flags on `create` and `edit` (v2.1.0):

| Flag | Accepts | Notes |
|---|---|---|
| `--due` | date or ISO 8601 date-time, `none` clears | Date alone = all-day reminder. |
| `--repeat` | daily, weekly, biweekly, monthly, yearly, weekdays, weekends, `every N days\|weeks\|months\|years`, optional `until DATE`, `none` clears | Needs a due date. |
| `--alert` | `15m`/`2h`/`1d` before due, or a date-time, `none` clears | Repeatable; replaces all existing alerts. The app shows the alert time as the reminder's date. |
| `--timezone` | IANA name | Applies to the due time. |
| `--location` | name plus `--latitude`/`--longitude` (required), `--radius` meters, `--on arrive\|leave`, `none` clears | |
| `--url` | URL, `none` clears | Also copied into the notes (the app hides the URL field). |
| `--notes` / `--append-notes` | text | `--notes` replaces; `--append-notes` adds a line (edit only). |

## Critical gotchas

1. **Mail.app must be open** for any `pippin mail` command: `open -a Mail && sleep 4`.
2. **Locked screen blocks all GUI automation** (pippin, osascript, screencapture). Check
   idle: `ioreg -n IOHIDSystem | grep HIDIdleTime` (÷ 1e9 for seconds).
3. **Compound mail IDs** use `account||mailbox||numericId`. Always pass the full ID to
   `show`/`mark`/`move`.
4. **Reminders/Calendar flag footguns**: `reminders create`'s title is *positional*;
   `reminders --list` / `calendar create --calendar` take EventKit **IDs** (from
   `reminders lists` / `calendar list`), not names. Filter calendar events by name with
   `--calendar-name`.
5. **Permissions**: see the TCC section above: most "denied from the agent" issues are the
   launcher/responsible-process mismatch, not a pippin bug.
6. **Audio/browser are experimental**: hidden unless `PIPPIN_EXPERIMENTAL=1`; require
   mlx-audio / node respectively (`pippin doctor` checks).

## References

- Full command syntax: `references/commands.md`
- Output envelope & formats: `references/output-formats.md`
- Multi-step workflow patterns: `references/agent-patterns.md`
