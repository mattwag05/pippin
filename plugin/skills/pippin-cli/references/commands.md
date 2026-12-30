# Pippin CLI: command reference

Binary: `~/.local/bin/pippin` (the TCC-granted stable copy; check `pippin --version`). All commands write
envelope v4 JSON, and list commands take `--fields a,b,c|all` projection: see
`../SKILL.md` and `output-formats.md`. TCC grants key on pippin's binary path, not the
launcher; see the Permissions section of `../SKILL.md`.

---

## mail

Interact with Apple Mail via JXA automation. **Mail.app must be open.**

```bash
pippin mail accounts
# Lists all configured accounts: name, email

pippin mail mailboxes [--account NAME]
# Lists mailboxes per account with message/unread counts

pippin mail list [--account NAME] [--mailbox INBOX] [--unread] [--limit 20] [--page 1]
# List messages, newest first. Compound ID format: account||mailbox||numericId

pippin mail search <query> [--account NAME] [--mailbox NAME] [--body] [--after YYYY-MM-DD] [--before YYYY-MM-DD] [--to EMAIL] [--verbose] [--limit 10] [--page 1]
# Search by subject/sender. --body searches body content (slower).

pippin mail show <id>
pippin mail show --subject <query>
# Show full message details including body, attachments

pippin mail mark <id> --read | --unread [--dry-run]
# Mark message read/unread

pippin mail move <id> --to <mailbox> [--dry-run]
# Move message to another mailbox. Mailbox aliases: Trash, Junk, Sent, Drafts

pippin mail apply-rules [--account NAME] [--mailbox INBOX] [--scan-limit 500] [--max-actions 200] [--min-age-days 14] [--skip-unread] [--live] [--rules-file PATH]
# Execute the moveTo/markRead actions in ~/.config/pippin/triage-rules.json.
# PREVIEWS ONLY unless --live — prints the plan grouped by sender and changes nothing.
# Guardrails default-on: never touches mail newer than --min-age-days (a message
# whose date won't parse is held, not moved); --max-actions caps each run and acts
# oldest-first. A run that plans 0 is usually the age floor working, not a failure —
# check the `matched` and `held*` counts before concluding nothing matched.
# `mail triage` ignores moveTo/markRead entirely and stays read-only.

pippin mail send --to <email> [--to <email>] --subject <subj> --body <text> [--cc <email>] [--bcc <email>] [--from NAME] [--attach <path>] [--dry-run] [--confirm]
# Send email. --to is repeatable. Previews unless --confirm is passed.

pippin mail reply <id> --body <text> [--to <email>] [--cc <email>] [--from NAME] [--attach <path>] [--dry-run] [--confirm]
# Reply to a message. Previews unless --confirm is passed.

pippin mail forward <id> --to <email> [--body <text>] [--cc <email>] [--no-attachments] [--dry-run] [--confirm]
# The original's attachments go along. The preview names them in details.forwardedAttachments.
# Forward a message. Previews unless --confirm is passed.

pippin mail attachments <id> [--save-dir <path>]
# List (and optionally save) attachments from a message.
```

---

## memos

Interact with Voice Memos via GRDB SQLite access (no app required).

```bash
pippin memos list [--since YYYY-MM-DD] [--limit 20]
# List recordings, newest first.

pippin memos info <id>
# Full metadata for a single recording (UUID prefix OK).

pippin memos export <id> | --all --output <dir> [--transcribe] [--format txt|srt|markdown|rtf]
# Copy recording(s) to a directory.

pippin memos transcribe <id> | --all [--output <dir>]
# Transcribe audio to text using parakeet-mlx or SFSpeechRecognizer.

pippin memos delete <id> --force [--dry-run]
# Move memo to Recently Deleted. Recover it in the Voice Memos app. Quit Voice Memos first.

pippin memos templates
# List built-in summarization prompt templates.

pippin memos summarize <id> [--template <name>] [--provider ollama|claude] [--model <name>]
# AI-powered memo summarization.
```

---

## calendar

Interact with Apple Calendar via EventKit.

```bash
pippin calendar list [--type local|calDAV|exchange|subscription|birthday]
# List all calendars.

pippin calendar events [--from YYYY-MM-DD] [--to YYYY-MM-DD] [--range today|today+N|week|month] [--calendar ID] [--calendar-name NAME] [--limit 50] [--type TYPE] [--fields title,startDate,...]
# List events. Defaults to today.

pippin calendar today [--fields title,startDate,...]
# Events for today.

pippin calendar remaining [--fields title,startDate,...]
# Events from now until end of today.

pippin calendar upcoming [--fields title,startDate,...]
# Events for the next 7 days.

pippin calendar show <id>
# Full event details by ID or prefix.

pippin calendar create --title <t> --start <YYYY-MM-DD|ISO8601> [--end <date>] [--calendar ID] [--location <l>] [--notes <n>] [--all-day] [--url <u>] [--alert 15m|1h|2d]... [--repeat RULE]
# Create a new event. Repeat --alert for several alerts.
# RULE is the reminders --repeat grammar plus `for N times`: 'weekly on mon,wed for 10 times', 'every 2 weeks until 2027-06-30'.

pippin calendar edit <id> [--title <t>] [--start <date>] [--end <date>] [--location <l>] [--notes <n>] [--alert OFFSET|none]... [--repeat RULE|none] [--span this|future|all] [--occurrence DATE]
# Edit an event. --alert is repeatable and replaces every existing alert; `none` clears them.
# --repeat on a series needs --span all, or --span future --occurrence DATE to change it from that date on.

pippin calendar delete <id> --force [--span this|future]
# Delete an event. --force required.

pippin calendar search --query <q> [--from <date>] [--to <date>] [--calendar-name NAME] [--limit 50]
# Search events by title, notes, or location.

pippin calendar smart-create <description> [--provider ollama|claude] [--calendar ID] [--dry-run]
# Natural language event creation using AI.

pippin calendar agenda [--days 1-7] [--provider ollama|claude]
# AI-generated briefing of upcoming events.
```

---

## contacts

Interact with Apple Contacts via CNContactStore.

```bash
pippin contacts list [--group NAME] [--fields id,fullName,emails,...]
# List all contacts.

pippin contacts search <query> [--email] [--fields id,fullName,...]
# Search by name (default) or email (--email flag).

pippin contacts show <identifier>
# Full contact details by ID.

pippin contacts groups
# List contact groups with member count.

pippin contacts create [--first F] [--last L] [--phone [LABEL:]NUMBER]... [--email [LABEL:]ADDRESS]... [--organization O] [--job-title T]
# Labels: home, work, mobile, iphone, main, other, or your own. Default: mobile for phones, work for emails.

pippin contacts edit <identifier> [--add-phone [LABEL:]NUMBER]... [--remove-phone NUMBER]... [--add-email ...] [--remove-email ...]
#   [--phone [LABEL:]NUMBER|none]... [--email [LABEL:]ADDRESS|none]... [--first F] [--last L] [--organization O] [--job-title T]
# --add-* and --remove-* keep the other values. --phone and --email replace the WHOLE list.
```

---

## reminders

Interact with Apple Reminders via EventKit.

```bash
pippin reminders lists
# List all reminder lists.

pippin reminders lists create <name> [--dry-run]
# Create a list. An existing list with that name is returned with created "false".

pippin reminders list [--list ID] [--completed] [--due-before YYYY-MM-DD] [--due-after YYYY-MM-DD] [--priority high|medium|low|none] [--limit 50] [--fields id,title,dueDate,...]
# List reminders. Defaults to incomplete.

pippin reminders show <id>
# Full reminder details by ID or prefix.

pippin reminders create <title> [--list ID] [--due YYYY-MM-DD|ISO8601] [--priority high|medium|low|none] [--notes <n>] [--url <u>]
#   [--repeat 'monthly'|'every 2 weeks'|'weekly on mon,thu [until YYYY-MM-DD]'] [--alert 1d|DATETIME] [--timezone ZONE]
#   [--location <name> --latitude N --longitude N [--radius M] [--on arrive|leave]]
# Create a reminder. A date-only --due is all day. --url is also added to the notes (the app hides the URL field).

pippin reminders edit <id> [--title <t>] [--due <date>] [--priority <p>] [--notes <n>] [--append-notes <n>] [--url <u>] [--list ID] [create's --repeat/--alert/--timezone/--location]
# Edit a reminder. `none` clears --due, --url, --alert, --repeat, --location.
# The app shows an alert time as the reminder date. No flag, tags, subtasks, sections, images or assignment (no public API).

Reminders flags (create and edit):

| Flag | Accepts | Notes |
|---|---|---|
| `--due` | date or ISO 8601 date-time, `none` clears | Date alone = all-day reminder. |
| `--repeat` | daily, weekly, biweekly, monthly, yearly, weekdays, weekends, `every N days\|weeks\|months\|years`, optional `until DATE`, `none` clears | Needs a due date. |
| `--alert` | `15m`/`2h`/`1d` before due, or a date-time, `none` clears | Repeatable; replaces all existing alerts. |
| `--timezone` | IANA name | Applies to the due time. |
| `--location` | name plus `--latitude`/`--longitude` (required), `--radius` meters, `--on arrive\|leave`, `none` clears | |
| `--url` | URL, `none` clears | Also copied into the notes. |
| `--notes` / `--append-notes` | text | `--notes` replaces; `--append-notes` adds a line (edit only). |

pippin reminders complete <id>
# Mark reminder as completed.

pippin reminders delete <id> --force
# Delete a reminder. --force required.

pippin reminders search <query> [--list ID] [--completed] [--limit 50] [--fields id,title,...]
# Search reminders by title and notes.
```

---

## notes

Interact with Apple Notes via JXA automation.

```bash
pippin notes list [--folder NAME|PATH|ID] [--account NAME] [--limit 50] [--fields id,title,folder,...]
# List notes, newest first. PATH is Account/Folder/Sub, or Folder/Sub. A value that fits several folders
# fails with ambiguous_folder, and the message lists their paths.

pippin notes show <id>
# Full note details (id, title, body HTML, plainText, folder, dates).
# Returns plainText instead of the HTML body.

pippin notes search <query> [--folder NAME|PATH|ID] [--account NAME] [--limit 50] [--fields id,title,...]
# Search by title or body.

pippin notes folders [--account NAME]
# List all Notes folders with their account, path and parentId.

pippin notes folders create <name> [--folder PARENT] [--dry-run]
# Create a folder, inside PARENT if given. An existing folder with that name is returned with created "false".

pippin notes create <title> [--body <text>] [--folder NAME|PATH|ID] [--account NAME]
# Create a new note. The title is the note's name; the body is stored as given, with no title
# line added and no duplicate title.

pippin notes edit <id> [--title <t>] [--body <text>] [--append]
# Edit a note. --append appends body instead of replacing. --title also changes the note's first line;
# a note with attachments, a table or a list gets only its name changed, with a warning.
# --body, also with --append, is refused (note_has_attachments) when it would delete images, files or drawings;
# --force deletes them. --dry-run reports the count.

pippin notes delete <id> --force
# Move note to Recently Deleted. --force required.
```

---

## audio

Text-to-speech and speech-to-text via mlx-audio Python subprocess.

```bash
pippin audio speak <text> [--model kokoro] [--voice af_heart] [--output-file path.wav]
# Synthesize speech. Plays via system audio if no --output-file.

pippin audio transcribe <file> [--model parakeet] [--format text|srt|json]
# Transcribe an audio file to text.

pippin audio voices [--model kokoro]
# List available TTS voices.

pippin audio models
# List available STT/TTS models.
```

Note: mlx-audio must be installed: `pip install mlx-audio`

---

## browser

Control a headless WebKit browser via Playwright.

```bash
pippin browser open <url> [--session-dir PATH]
# Open a URL, return page info (url, title, status).

pippin browser snapshot [--session-dir PATH]
# Take an accessibility tree snapshot — returns interactive elements with @ref IDs.

pippin browser screenshot [--file screenshot.png] [--session-dir PATH]
# Save a screenshot.

pippin browser click <ref> [--session-dir PATH]
# Click element by @ref ID from snapshot.

pippin browser fill <ref> <value> [--session-dir PATH]
# Fill an input by @ref ID.

pippin browser scroll <up|down|left|right> [--session-dir PATH]
# Scroll the page.

pippin browser tabs [--session-dir PATH]
# List all open tabs.

pippin browser close [--session-dir PATH]
# Close the browser session.

pippin browser fetch <url>
# HTTP fetch (no browser required) — returns raw content.
```

---

## Other commands

```bash
pippin doctor
# Check all permissions, dependencies, and required apps.

pippin init
# Guided first-run setup.

pippin completions [--shell zsh|bash|fish]
# Generate shell completions.

pippin --version
# Print current version.
```
