<p align="center">
  <a href="https://pippin.wagnerclinical.com"><img src="docs/images/social-preview.png" alt="Pippin for macOS: your Mac's apps, for your AI agent. A bird carries an apple beside the names of the seven apps." width="830" /></a>
</p>

# Pippin for macOS

**An MCP server and command-line tool that lets an AI agent use Mail, Calendar, Reminders, Notes, Contacts, Messages and Voice Memos on your Mac. Sends and deletes wait for your click.**

[Website](https://pippin.wagnerclinical.com) · [Quickstart](#quickstart) · [What each app supports](#what-each-app-supports) · [Safety](#safety) · [Docs](docs/README.md)

<p align="center">
  <img src="docs/images/demo-inbox.gif" alt="An agent lists a made-up inbox. Pippin warns about a look-alike sender with new bank details and a message aimed at AI assistants." width="720" />
</p>

<p align="center">
  <a href="https://github.com/mattwag05/pippin/releases/latest"><img src="https://img.shields.io/github/v/release/mattwag05/pippin?style=flat-square&color=orange" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/mattwag05/pippin?style=flat-square&cacheSeconds=3600" alt="License" /></a>
  <img src="https://img.shields.io/badge/platform-macOS_15%2B-blue?style=flat-square" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/arch-arm64-lightgrey?style=flat-square" alt="arm64" />
  <a href="https://modelcontextprotocol.io"><img src="https://img.shields.io/badge/protocol-MCP-black?style=flat-square" alt="MCP" /></a>
  <a href="https://github.com/mattwag05/pippin/actions/workflows/codeql.yml"><img src="https://github.com/mattwag05/pippin/actions/workflows/codeql.yml/badge.svg" alt="CodeQL" /></a>
  <a href="https://github.com/mattwag05/pippin/actions/workflows/codeql-swift.yml"><img src="https://github.com/mattwag05/pippin/actions/workflows/codeql-swift.yml/badge.svg" alt="CodeQL Swift" /></a>
</p>

- **Review protected changes in your app.** Pippin checks each answer against the exact request.
- **You choose what each agent sees.** Limit an agent to some apps, accounts, calendars or lists. Messages stay hidden until you name a conversation.
- **It runs on your Mac.** One local program, no account and no telemetry. What your agent reads does go to the model your agent uses. Optional summaries and transcripts use models on your Mac unless you set up an outside service. [What Pippin keeps](PRIVACY.md).
- **Suspicious mail gets a warning.** Pippin flags look-alike senders, payment tricks and text aimed at AI assistants. It misses some, so treat it as help and not as a filter.

The approvals cover agents that use the MCP server. An agent with its own shell can run the command directly and skip them ([security model](SECURITY.md#threat-model)).

## Set it up without Terminal

For Claude Desktop on your Mac:

1. Download `pippin-<version>.mcpb` from the [latest release](https://github.com/mattwag05/pippin/releases/latest) and double-click it.
2. Click **Install**, and switch off any app you want Claude to leave alone.
3. Say "set up Pippin". Claude goes through the permissions with you, one app at a time.

## Quickstart

```bash
brew install mattwag05/tap/pippin
pippin permissions                      # answer the macOS prompts once, or say "set up Pippin" to your agent
claude mcp add --scope user pippin -- pippin mcp-server --apps calendar,reminders,setup
```

Then ask your agent "what's on my calendar tomorrow?".

| Client | Setup |
| --- | --- |
| Claude Code, or any MCP client | `claude mcp add --scope user pippin -- pippin mcp-server --apps calendar,reminders,setup`, or the [JSON form](docs/agent-integration.md#60-second-setup) |
| Claude Desktop | Download `pippin-<version>.mcpb` from the latest release and double-click it ([details](docs/mcp-server.md#claude-desktop-extension)) |
| An agent on another machine in your tailnet | `pippin remote setup --agent-tokens --agents-only`, then a token from `pippin remote agent add` ([details](docs/remote-access.md#agents-on-your-own-network)) |

`--apps` offers only the tool groups you name. That matters for small models and small contexts: the tool list of one app costs roughly 600 to 2,800 tokens per turn, all 84 tools roughly 11,300.

## What's new in 3.2

- **Set up from chat.** Say "set up Pippin", and macOS asks you on screen, one app at a time.
- **It asks you first.** Before a send or a delete, Pippin asks in your agent's app, or in a window on your Mac when the app cannot. Choose Deny, Allow once or Always allow. Always allow covers one action for one app: in Terminal, that is every agent you start there. To see or change what it no longer asks about, say "show Pippin's switches". See [asking the owner](docs/safety-model.md#2-asking-the-owner).
- **Texts and people by name.** Your agent can read your Messages without extra steps, except the conversations you hide, and send texts when you allow it.

## Install

**Homebrew** (recommended): `brew install mattwag05/tap/pippin`. The formula prints how to install the default transcription backend, which it does not include.

**Pre-built binary** (arm64, macOS 15 or later). Replace X.Y.Z with the version from the Releases page:

```bash
curl -LO https://github.com/mattwag05/pippin/releases/download/vX.Y.Z/pippin-X.Y.Z-arm64-macos.tar.gz
tar xzf pippin-*.tar.gz && mv pippin-*-arm64-macos ~/.local/bin/pippin
```

**From source** (Xcode 16 and Swift 6.0 or later):

```bash
git clone https://github.com/mattwag05/pippin.git && cd pippin
make install
```

**As a plugin.** The [`plugin/`](plugin/) folder holds a skill and an MCP server entry for Claude Code and Cowork, Hermes, Codex and ChatGPT desktop, Gemini CLI, Antigravity, OpenClaw, OpenCode, Pi and T3 Code. Install the binary first. For Claude Code:

```bash
claude plugin marketplace add mattwag05/pippin
claude plugin install pippin@pippin
```

The other harnesses are in [docs/plugin.md](docs/plugin.md).

## Permissions

macOS asks for a separate permission for each app.

```bash
pippin permissions  # answer every prompt in one pass, from a terminal
pippin doctor       # check everything, with the steps for what is missing
```

Without a terminal, say "set up Pippin" to your agent. It turns on the apps you name, one at a time, and macOS asks you on screen. If your agent starts Pippin with a list of `--apps`, that list needs `setup`, as above.

| Permission | Used by | How to grant |
|---|---|---|
| Reminders, Calendars, Contacts | those apps | `pippin permissions`, or ask your agent to set up Pippin |
| Automation | Mail, Notes | the same |
| Full Disk Access | Voice Memos, Messages, and fast Mail reads (optional) | System Settings, by hand |

**Full Disk Access.** The grant goes on the `pippin` binary, not on your terminal or agent app. `pippin doctor` prints its path. On macOS 27.3 and later:

1. Open System Settings > Privacy & Security > Full Disk Access and click **+**.
2. Press Cmd-Shift-G, enter the path from `pippin doctor`, and click **Open**.
3. Click **Bypass System Protections** and confirm each item. Voice Memos needs this. For Messages or Mail alone, choosing the `~/Library/Messages` or `~/Library/Mail` folder may be enough.
4. Click **Turn On Full Disk Access**, enter your password, and click **Modify Settings**.

On earlier macOS, add the path with **+** and turn its switch on.

**After an update.** macOS ties a grant to the binary's signature and path. `make install` keeps one path and signs with your own certificate, so grants last. Without a certificate macOS asks again after every build. Homebrew puts each version at a new path, so run `pippin permissions` again after `brew upgrade` and add Full Disk Access again. Keep one installed copy: each has its own grants. More in [docs/gotchas/permissions.md](docs/gotchas/permissions.md).

## What each app supports

"Asks you" means that over MCP the call waits for your answer, unless you chose Always allow for that action.

| App | Read | Write | Tools |
| --- | --- | --- | --- |
| Mail | accounts, mailboxes, list, search, show, verify, attachments, activity, triage, sanitize, extract | send, reply, forward (ask you); mark; move (trash or junk asks you); apply rules (asks you) | 17 |
| Calendar | calendars, events, today, remaining, upcoming, search, show, conflicts, agenda | create, smart create, edit (asks you when others are invited), delete (asks you) | 13 |
| Reminders | lists, list, show, search | create, smart create, edit, complete, delete (asks you), create lists | 10 |
| Contacts | list, search, show, groups | create, edit, delete (asks you) | 7 |
| Notes | folders, list, search, show | create, edit (`force` asks you), delete (asks you), create folders | 8 |
| Messages | list, search, show | send (asks you); hide a conversation; show it again (asks you) | 7 |
| Voice Memos | list, info, transcribe, summarize | export, delete (asks you); action items to reminders | 7 |

Plus `digest`, `status`, `doctor`, `actions_extract`, `batch`, the `job_*` tools, `setup`, `policy_show`, `action_log` and `undo`: 84 in all, listed in [docs/mcp-server.md](docs/mcp-server.md).

## Safety

Changes made over MCP pass one gate. [docs/safety-model.md](docs/safety-model.md) has the test behind each line.

- **Allow once** covers one caller and one exact action for up to five minutes. A batch can require additional decisions for sensitive actions.
- **A policy file**, `~/.config/pippin/policy.json`, sets each tool to `allow`, `deny`, `confirm` or `approve`. A broken file refuses every tool.
- **Limits.** You can set per-tool limits. Remote callers default to 240 calls a minute and 16 concurrent calls.
- **A log and undo.** `pippin log` shows every write an agent asked for over MCP. `pippin undo <id>` reverses most edits. Sends, deletes and creates cannot be undone.
- **Untrusted text.** Other people's text is marked, invisible characters are removed, and likely scams get a note in Pippin's own words. On 440 made-up mails that the rules were never tuned on, they warned about 119 of 160 scams and wrongly about 3 of 280 ordinary mails. Some scams get no note, so no note does not mean safe.

The gate covers MCP only. An agent with a shell can run the CLI directly, which has `--confirm` on sends and `--force` on deletes, and nothing else. What Pippin does not defend against is in [SECURITY.md](SECURITY.md#threat-model).

## Command line

The CLI runs the same commands and prints the same JSON. Every command is in [docs/cli-reference.md](docs/cli-reference.md), and `pippin <command> --help` shows its options. These change nothing:

```bash
pippin doctor --fields name,status     # which apps are ready
pippin mail show nope                  # an error, with its next_step
pippin mail send --to you@example.com --subject Hello --body "Hi" --dry-run
```

### Mail

```bash
pippin mail list --unread --limit 5
pippin mail search "invoice" --from billing@vendor.com --after 2026-01-01
pippin mail show "acct||INBOX||12345"
pippin mail move "acct||INBOX||12345" --to Archive
pippin mail reply "acct||INBOX||12345" --body "Thanks!" --confirm   # without --confirm it only previews
```

Speed, scam checks, archiving by rule and the AI commands are in [docs/mail.md](docs/mail.md).

### Calendar and reminders

```bash
pippin calendar events --from 2027-01-04 --to 2027-01-08 --calendar-name "Work"
pippin calendar create --title "Standup" --start "2027-01-04 09:00" --alert 15m --repeat "weekly on mon,wed"
pippin calendar edit <id> --repeat none --span future --occurrence 2027-03-01   # stop from that date
pippin calendar smart-create "Coffee with Alice next Tuesday at 2pm" --dry-run
pippin reminders create "Pay rent" --due 2027-01-01 --repeat monthly --list "Home"
pippin reminders edit <id> --due none --append-notes "bring the form"           # none clears a field
```

`smart-create` works out the day, time and length from your words. The model only finds the title and details. The Reminders app has no public API for flags, tags, subtasks, sections or images, so Pippin does not read or write them.

### Notes and contacts

```bash
pippin notes list --account "iCloud" --folder "Work"           # a name, a path or an id
pippin notes create "My note" --body "Content here" --folder "iCloud/Work/Archive"
pippin notes edit <id> --body "Extra line" --append
pippin contacts search "Alice" --fields fullName,emails
pippin contacts edit <id> --add-phone home:555-010-0199        # keeps the other numbers
```

### Messages

Reads `~/Library/Messages/chat.db` and needs Full Disk Access. An agent with the Messages tools on this Mac can then read your conversations. It gets them without sign-in codes. To keep one private, ask your agent to hide it, or use `messages exclude add`.

```bash
pippin messages list --since-hours 48
pippin messages show "iMessage;-;+15551234567"
pippin messages exclude add "Sam Rivera"                # hide it from every read, yours included
pippin messages visible add "Ski Trip"                  # or: let agents read only the ones you name
pippin messages send --to "Sam Rivera" --body "Running 10 min late" --confirm   # without --confirm: a draft, not sent
```

Your agent can send texts too, and Pippin asks you each time unless you choose Always allow. It takes the whole name, a number or an address, and refuses a name that fits two people. Texts with a card number, a social security number or a password in them are not sent. A script with nobody there needs all three: `PIPPIN_AUTONOMOUS_MESSAGES=1`, the recipient in `messages.autonomousAllowlist` in the config, and `--autonomous`. Each read and send attempt is added to `~/.local/share/pippin/messages-audit.jsonl` with a hash of the body, never the body.

### Voice Memos

```bash
pippin memos list --since 2026-01-01
pippin memos export <id> --output ~/Desktop/memos --transcribe
pippin memos summarize <id> --template meeting-notes     # `pippin templates list` shows the others
pippin memos capture --to-reminders --dry-run            # action items of the newest memo
```

### Across apps

```bash
pippin digest                                    # unread mail, today's events, due reminders, recent notes
pippin actions extract --days 14                 # promises you made in sent mail and notes
pippin do "what's on my calendar today?"         # a model plans the calls: docs/do-command.md
pippin job run -- mail index                     # slow work in the background: docs/jobs.md
pippin                                           # an interactive shell
```

### Output

Every command prints one JSON envelope: `{v, status, duration_ms, data}`, or `error` in place of `data`. List rows hold the essential fields and a short id that every command accepts. `--fields id,subject` picks keys and `--fields all` returns whole rows. `--page-size` and `--cursor` walk a long list. Exit codes, error codes and what may change are in [docs/contract.md](docs/contract.md). `pippin agent-info` prints a summary for a program.

## How it compares

A test against the most-used open-source Apple automation tools ran in a disposable VM in November 2026, on Pippin 1.0.0, with the method committed first. Pippin covered 7 apps (the next widest covered 4), passed 54 of 54 correctness and 65 of 65 reliability checks, and was fastest or tied on all 19 reads. On three agent tasks it needed the fewest tokens of all tools with `--apps`, and several times more than most without it. The [results](docs/competitive/results.md) start with [where Pippin trails](docs/competitive/results.md#where-pippin-trails).

## Requirements

- macOS 15 or later on Apple Silicon.
- For AI features, a model: [Ollama](https://ollama.com) by default, or Claude, any OpenAI-compatible endpoint, or Apple's on-device model on macOS 26 or later (experimental). See [docs/ai-providers.md](docs/ai-providers.md).
- For memo transcription, `mlx-audio` by default, or `apple` or `openai` in `ai.transcription.provider`.

The `audio` and `browser` commands are experimental and off unless `PIPPIN_EXPERIMENTAL=1` ([docs/experimental.md](docs/experimental.md)).

## Development

```bash
make build      # release build
make test       # run the tests
make ci         # build, tests, format and the repo's own checks
make install    # build, sign and install to ~/.local/bin
```

Start with [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/architecture.md](docs/architecture.md). The index of all pages is [docs/README.md](docs/README.md).

## License

Apache 2.0. See [LICENSE](LICENSE).
