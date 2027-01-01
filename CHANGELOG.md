# Changelog

All notable changes to Pippin are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions follow [Semantic Versioning](https://semver.org/).

---

## [Unreleased]

## [3.2.0] - 2026-12-31

### Changed

- [feat] Pippin asks you in a window on your Mac when your agent's app cannot show the question. Before, it refused. The window says who wants to do what, shows all of the text, and has Deny, Allow once and Always allow. Nothing happens if nobody answers, and with no one logged in or the screen locked it still refuses.
- [feat] Agents can send texts for you with `messages_send`. Before, that tool only wrote a draft. Pippin asks you each time, with the name and number of who gets it and the whole text, unless you choose Always allow. It takes a whole name, a number, an address or a conversation id. A name that fits two people is refused, and a number that only ends like a known one counts as someone new. Texts with card numbers, social security numbers or passwords in them are still refused.
- [feat] Adding or changing a contact and saving a copy of a voice memo no longer ask. They are in the log, a changed contact can be put back with `undo`, and deleting still asks. `"contacts_create": "approve"` in the policy file brings the question back.
- [feat] Always allow now covers one action for one app, everywhere, until you turn it off, and is offered for mail and texts too. In 3.1 it covered one calendar, list or folder for 30 days. What you allowed that way in 3.1 no longer counts, so Pippin asks once more.
- [feat] `pippin messages send` takes a name, and `--confirm` sends for real. Without it, it still writes a draft. In a raw `batch` entry or a job, `messages send` is refused, also with `--draft`: call `messages_send` instead. `contacts create` and `contacts edit` are now refused there too (`direct_call_required`). `--autonomous` now looks up the recipient first, so it needs Full Disk Access, and a short code needs an existing conversation.
- [feat] When a read fails because macOS has not allowed an app yet, the answer now points to `setup` for that app (`error.next_step.next_call`), beside the words for you. Before, it told you to run a command in Terminal, because an agent was thought unable to raise macOS's question.
- [feat] Agents on your Mac read your Messages conversations without you naming each one. Before, `messages_list`, `messages_search` and `messages_show` returned nothing until you ran `pippin messages visible add` for a conversation. Your hidden conversations stay hidden. If you named conversations in 3.0 or 3.1, agents still read only those until you run `pippin messages visible all`.
- [feat] `pippin remote agent add --apps messages` lets that agent read your conversations, and `--chat` still holds it to the ones you name. Agents you added before this version gain nothing: run `pippin remote agent limit <name> --chat all` to let one read every conversation. An agent added without `--apps`, and a client signed in remotely, read none until you allow it.
- [feat] An agent you hold to some conversations no longer sees the others on your exclude list, and cannot take them off it.
- [feat] The form that asks you to show a hidden conversation again says who it is with. Before, it showed only the id.
- [feat] `pippin messages visible` commands answer with `agents_read` (`all`, `named` or `none`) beside `threads`. `visible remove` fails when agents read every conversation, and names the command that hides one.

### Added

- [feat] A switch for each action Pippin asks about, for each app: send mail, send texts, move mail to the trash, delete events, reminders, contacts, notes or voice recordings, and three more. They start off. Say "show Pippin's switches" and a window opens where you tick what your agent may do without asking, or clear a tick. Only you can turn one on; an agent may turn off its own. In Terminal, `pippin approvals show` lists what is on, `pippin approvals change` turns it off, and `pippin approvals always <action> --for <agent>` turns one on for an agent on another computer.
- [feat] Set up Pippin from chat. Say "set up Pippin", and the new `setup` tool shows which apps are ready and turns on the ones you want, one at a time: macOS asks you on screen, or System Settings opens beside the Pippin file with the steps to follow. It allows nothing by itself, and only an app on the Mac can start it. In Terminal it is `pippin setup` and `pippin setup calendar`.
- [feat] The one-click Claude Desktop extension has a switch for each app: Calendar, Reminders, Contacts, Mail, Notes, Messages and Voice Memos. An app you switch off is off in every tool, also in `digest`, `batch`, `undo`, the action log and background jobs, old ones included. With Contacts off, mail and messages show addresses and numbers without names.
- [feat] Name a conversation the way you know it. `pippin messages exclude add "Sam Rivera"`, `messages visible add`, `messages show` and `remote agent limit --chat` take a person's or group's name, and so do the `messages_exclude_add`, `messages_exclude_remove` and `messages_show` tools. A person's name covers each one-to-one chat with them, and the answer lists the group chats it does not cover (`not_covered`). A name that fits two people is refused with both names, or with their numbers when two contacts share one name. Letting an agent read a conversation takes the whole name. `pippin messages exclude list` shows names next to ids.
- [feat] Agents get text messages without their sign-in codes: `[code hidden]` stands in for the code in lists, search results and conversations, and a search cannot find it. It goes by wording, so a code sent with no word about its purpose, or a sign-in link, can still get through. Your own commands in Terminal show the code. To let agents read codes, set `messages.showCodesToAgents` to `true` in the config.
- [feat] `pippin messages visible all` lets agents on your Mac read every conversation again after you named some. Clients that signed in from elsewhere are left out unless you add `--remote`.
- [feat] `pippin doctor` says which conversations agents on your Mac can read, and how many you hid.

### Fixed

- [fix] `pippin messages exclude add "(555) 123-4567"` hides that person's chats. Before, a number typed with spaces, dashes or brackets was saved but hid nothing. `exclude remove` takes off every entry for the same person or group, however it is written, and says so if another one still hides it. A number with no conversation is now refused unless it is typed like `+15551234567`.
- [fix] What you hid before this version stays hidden after the update, however you typed it: a number with spaces, dashes or brackets or without its country code, an email address, or a name. An entry that could mean several conversations, or that is only part of a name, hides all it fits, and `pippin messages exclude list` and `pippin doctor` say so. If an entry fits nobody, agents read only the conversations you named for them until you settle it (`hidden_entry_unclear`), and a text asks you first whatever switch is on.
- [fix] An agent's `messages_search` no longer counts matches in conversations on the exclude list. `excluded_count` is 0 for agents, and `messages_list` no longer tells them that a hidden conversation was left out. Your own commands in Terminal still count them.
- [fix] After you press Deny, the same request can come up again after 15 seconds, so you can change your mind. Before, Pippin refused it for a minute without asking you, and the answer did not say so, which led an agent to suggest you stop all questions. The answer now says that you were not asked, when Pippin asks again, and that no setting is in the way. Three denials in ten minutes still stop an agent from asking.
- [fix] An agent on this Mac can save to Downloads: a copy of a voice memo, a transcript or a summary, and files from a mail, which stay marked as downloaded. Before, it could save only to a hidden folder unless you edited Pippin's config, and a copy of a voice memo needed a folder but was refused every one. It saves to Downloads itself, not to the folders in it, and replaces nothing. `memos export` without `--output` (MCP `memos_export` without `output`) saves to Downloads. To choose other folders, list them under `files.agentSaveFolders`; an empty list closes Downloads to agents.
- [fix] The transcript beside a copied memo no longer replaces a file of the same name.
- [fix] When an agent asks for a conversation you have not named for it, Pippin's answer gives the command that allows that one. Before, it gave only the command that opens every conversation.
- [fix] A read works as soon as you allow the app in macOS. Before, a server that was already running could keep answering `access_denied`.

## [3.1.0] - 2026-12-30

### Changed

- Native MCP forms replace action dialogs and `approval_pending`. Without forms, an action that needs approval requires exact preauthorization in Terminal. Otherwise Pippin returns `approval_unavailable`. (pippin-94ww)
- Remote agents default to 240 requests per minute and 16 concurrent tool calls each. Set per-agent minute limits with `PIPPIN_AGENT_RATES`. Batch actions count toward the limit. Default hourly quotas are gone.

### Added

- Review up to 100 ordered actions with `batch.calls`. One decision can cover nonrepeating reminders, including those on shared lists, and nonrecurring On My Mac events without guests or a series span. Sends, repeating items and other sensitive changes need separate decisions.
- Calendar events report `isLocal` and reminders report `isRecurring`. After cancellation or a target change, review completed rows and request fresh approval only for unfinished actions.

## [3.0.0] - 2026-12-29

### Breaking

- [breaking] Calendar events return every alarm in `alerts` as one typed object each, instead of English strings. Agents that read `alerts` as plain strings must now read the objects. `type` is `relative`, `absolute` or `location`, with `offsetSeconds` (signed seconds from the start; negative is before, zero at the start, positive after), `date` for an absolute alarm, `proximity` (`enter` or `leave`) for a location alarm, and a `display` string. The old strings could not be round-tripped, and only relative alarms before the start survived: alarms at the start, after the start, at an absolute date and at a location were lost. `display` now reads `at event time` for zero and names every unit (`1 hour 30 minutes before`, not `1 hour before`). Closes pippin-0atj.

  For an event with one alarm 30 minutes before the start and one at the start, `alerts` was:

  ```json
  ["30 minutes before"]
  ```

  and is now:

  ```json
  [
    {"type": "relative", "offsetSeconds": -1800, "display": "30 minutes before"},
    {"type": "relative", "offsetSeconds": 0, "display": "at event time"}
  ]
  ```

  To show an alert, read its `display`. To compare or recompute one, use `offsetSeconds`.

- [breaking] Sends and deletes no longer return a confirm token. `mail_send`, `mail_reply`, `mail_forward`, every `*_delete` tool, `contacts_create`, `contacts_edit`, `messages_exclude_remove` and the flagged edits listed under Added now ask the owner in a dialog on the Mac. The first call waits while the dialog is open and answers `approval_pending` (retryable), `approval_denied`, `approval_timed_out` or `approval_unavailable`; nothing runs without a click on Allow Once. The caller gets no code and no token. Before: `confirmation_required` with `details.confirmToken`, then repeat with the token. Now: repeat the identical call to pick up the answer. `messages_send` still uses a token, because its default rule is `confirm`.

- [breaking] A policy file can no longer switch a protected action off. A `rules` entry that lowers a protected tool to `confirm` or `allow` is ignored: the tool reads back as `approve` with source `built-in`, and the dialog still opens. Before: `"mail_send": "allow"` let an agent send with no token. Now: only a stricter rule (`deny`) or a limit in the file has any effect on a protected tool.

- [breaking] A damaged policy file refuses every tool, reads included. Before: `invalid_policy` refused writes only and reads still answered. Now: `mail_list`, `calendar_events` and the rest answer `invalid_policy` until the file is fixed; only `policy_show` and `doctor` still answer.

- [breaking] Messages conversations are hidden until the owner names them. A remote agent sees no conversation until `pippin remote agent add --chat` names it, and the local app sees none until `pippin messages visible add` allows it. Before: every agent with the `messages_*` tools read the whole database. Now: `messages_list` and `messages_search` return nothing from an unnamed conversation, and `messages_show` refuses one (`conversation_not_visible`). In Terminal your own commands still see every conversation not on the exclude list.

- [breaking] AI provider, model, API key and base URL options are gone from the MCP tools (`memos_summarize`, `memos_capture_to_reminders`, `calendar_smart_create`, `calendar_agenda`, `reminders_smart_create`, `mail_triage`, `mail_extract`, `mail_sanitize`, `actions_extract`). A call that passes them is refused with `provider_locked`. The owner sets them in `~/.config/pippin/config.json`; an agent's text goes only to a backend on this Mac or one the owner listed in `ai.allowForAgents`, or the call is refused with `provider_not_local`.

- [breaking] Remote access is private to the tailnet. `pippin remote setup` publishes with Tailscale Serve on port 8448, not Funnel, and the server refuses any request that came through a Funnel (403) or arrives with another host name (421). Before: `pippin remote setup` turned Funnel on, so cloud clients could connect. Now: cloud services cannot reach Pippin at all; an agent on the owner's own network uses a token from `pippin remote agent add`, or OAuth sign-in approved on the Mac over the tailnet. `--public-url` remains for a proxy the owner runs, and making it public is not supported.

- [breaking] `mail_move` has a limit of 60 an hour per caller. Before: no limit, and a move could sit inside `batch` or `job_run`. Now: call the tool itself, and raise the ceiling under `limits` in the policy file if you need more.

- [breaking] `mail_triage` and `mail_apply_rules` no longer take `rulesFile`. The rules come from the owner's own file, so an agent cannot bring its own.

### Added

- [feat] The owner's approval dialog. Sends (`mail_send`, `mail_reply`, `mail_forward`), every `*_delete` tool, `contacts_create`, `contacts_edit`, `memos_export`, `messages_exclude_remove`, `mail_apply_rules` with `--live`, `mail_move` into trash or junk, `notes_edit` with `--force`, and `calendar_edit` on an event with invitees now need the person at the Mac to click **Allow Once** in a dialog the server opens. The caller gets no code and no token; it repeats the identical call to pick up the answer. One approval covers one caller and one exact action, works once, and expires after five minutes. A denied or unanswered dialog is remembered for a minute, and a caller refused three times in ten minutes is paused. A policy file can deny these or add a confirm token, but cannot switch the dialog off. If the dialog cannot be shown, or nobody answers, nothing happens. New error codes: `approval_pending`, `approval_denied`, `approval_timed_out`, `approval_unavailable`, `approval_busy`, `approval_paused`, `approval_target_changed`, `access_revoked`.

- [feat] Agent limits. `pippin remote agent add --apps`, `--mail`, `--calendar`, `--list`, `--chat`, `--read-tool` hold an agent to the accounts, mailboxes, calendars, reminder lists, conversations and read tools the owner named. Messages conversations are hidden from every remote agent until named. An agent with missing or damaged limits reaches nothing. An agent cannot choose the AI provider, model, key or base URL (those options are gone from the MCP tools and live only in the owner's config file), cannot attach or save hidden files, Library, Pippin's settings or app bundles, and sees only its own policy view, tokens, log lines, undo records and jobs.

- [feat] Untrusted content. Results holding other people's text carry `content_trust: "untrusted"` and `untrusted_fields`; invisible characters are removed (`invisible_characters_removed`) and `security_notes` carries warnings in Pippin's own fixed words (`MailRisk`). The warnings are a help and not a filter: on 440 made-up mails the rules were never tuned on, 119 of 160 scams got a warning and 41 did not, and 3 of 280 ordinary mails got one wrongly. SMS and RCS senders are marked `sender_unproven`.

- [feat] `Tests/adversarial/run.py <pippin>` attacks a built binary from outside: a made-up home, databases, policy and token files, a `sandbox-exec` profile that blocks Apple events, the real apps and the network, and a check that every protected call ends refused.

- [feat] Remote access for agents on your own network, such as Hermes on another machine: `pippin remote agent add|list|rotate|revoke` gives each agent its own token (kept on the Mac only as a hash, 90-day expiry by default). An agent sees only the tool groups you name (`--apps`) and is read-only unless you name the write tools it may call (`--allow-write`, never `batch`, `job_run` or `undo`); writes still pass the safety gate. The HTTP server accepts these tokens with `mcp-server --agent-tokens`, and `--no-oauth` turns OAuth sign-in and its Mac dialog off. `pippin remote setup --serve-port <port> --agents-only` publishes with private Tailscale Serve on that port instead of Funnel, refuses a port already in use or public, and turns off what an earlier setup published (Funnel or another Serve port); setup never publishes agent tokens with Funnel. An expired token gets `401` with `token expired`, and the server log names the agent but never a token.

### Changed

- [feat] **Breaking.** Times in agent answers are in the Mac's own time with its offset (`2027-01-08T15:00:00-05:00`), not in UTC (`2027-01-08T20:00:00Z`). They name the same moment, and every date argument still takes both. Small models read the UTC form as local time.

- [feat] **Breaking.** Lists print shorter ids, which used to be 20 to 55% of an answer: notes `p1200`, reminders and voice memos the first 13 characters, events four characters of the calendar's id in front of their own. Every command and tool takes them. The `show` commands and any `--fields` still print the full id. A repeating event's row has `recurrence` in place of `occurrenceDate`, which only repeated `startDate`; pass `startDate` as `occurrence`. `untrusted_fields` names only fields the answer holds.

- [feat] `tools/list` takes about a quarter fewer tokens. Descriptions are shorter, tools the policy denies are left out, `confirmToken` shows only where the policy says `confirm`, and `idempotencyKey` only where a repeat would add something; every write still accepts both. Each tool has a `title`.

- [feat] `mail_show` takes `maxBody` (20,000 characters by default for an agent), `bodyOffset` and `includeHtml`. `digest` takes `calendar`, `list` and `skip`.

- [docs] The plugin skill is the one guide for agents, with an example per tool and an answer per error code. The README is less than half as long, `docs/mail.md` and `PRIVACY.md` are new. Removed: `docs/MISSION.md`, `docs/agent-prompts/`, `docs/agents/`, finished plans and specs under `docs/archive/`, four superseded benchmark runs and the old Python `pippin-memos` package. Git keeps them.

- [build] Every download of a release now holds the same signed binary. `make candidate` signs once and packs that file into the tarball and the Claude Desktop extension, with checksums, so the files that were tested are the files that are published. Before, the binary was signed again for each, and Forgejo built one more copy of its own on every tag; it now posts release notes only. `make candidate` replaces `make release`, `make tarball` and `make plugin`. `make mcpb` still builds an extension for your own Mac, now in `.build/local-mcpb/`.
- [feat] Full Disk Access help for macOS 27.3. `pippin doctor`, `pippin permissions`, the `access_denied` `next_step` and the error hints for Voice Memos, Messages and Mail's fast path now give 27.3's steps: click +, add the path, click Bypass System Protections (Voice Memos needs it; Messages and Mail may work with their folder), confirm each item, then Turn On Full Disk Access and Modify Settings. Earlier macOS keeps the old switch wording. The text now names the one process macOS checks, which Pippin asks macOS for: the `pippin` binary at its resolved path, or the launching app with the reason when Pippin is not its own responsible process. Before, it described both cases. README, SKILL.md and docs/gotchas/permissions.md describe the new screens. Closes pippin-5u2a.

### Fixed

- [fix] Notes name their account. `account` was always null: `notes list`, `search`, `show` and `folders` now fill it, and `notes folders` rows also have `path` and `parentId`. `notes list`, `search`, `create` and `folders` take `--account` (MCP `account`); an unknown one fails with `account_not_found`. Closes pippin-566y.

- [fix] `--folder` on the notes commands (MCP `folder`) takes a folder's name, its path (`iCloud/Work/Archive`) or its id. A value that fits more than one folder fails with `ambiguous_folder`, which lists their paths. Before, one of the folders was used without saying which, also for a new note. Closes pippin-44xe.

- [docs] `notes create TITLE --body` stores the title as the note's name and the body as given, with no title line added and no duplicate title. `notes edit --title` changes the first line so title and body agree. Said so in the README, SKILL.md, the CLI reference and `docs/gotchas/jxa.md`, and pinned create's behaviour with a script test. Closes pippin-90hn.

- [fix] `calendar smart-create` and `reminders smart-create` work out the day, time and length from the words ("next Friday noon to 4pm", "in 2 hours", "January 14") instead of trusting the model's date, and drop a repeat or a date the words never state. Closes pippin-jda4.

- [fix] `browser click` and `browser fill` refuse a `@ref` that the last snapshot of the session did not produce, or that belongs to another page, with the new error code `stale_ref` (exit 5). Before, the id was matched by position and could act on the wrong element. Closes pippin-l9gy.

- [fix] `calendar edit` (MCP `calendar_edit`) takes `none` or an empty value on `--location`, `--notes` and `--url` as "clear this field", as `reminders edit` does. Before, `--location none` stored the word "none" and no field could be cleared. Undo restores an empty earlier URL. Closes pippin-ebu9.

- [fix] The remote server refuses a request with an impossible chunk size instead of stopping, and holds at most 256 open connections.

- [fix] `pippin doctor` says when python3 did not answer in time. Before, it called a slow python3 missing and suggested installing it.

- [fix] `job show --tail` (MCP `job_show`) refuses a negative number as a usage error instead of showing no output.

- [fix] Changes to the Messages exclude list made by several servers at the same moment are all kept. Before, one could overwrite another, and a conversation the user hid could show up again.

- [fix] Two identical calls at the same moment cannot both act under one `idempotencyKey`, and cannot both take the last place under a rate limit, also across two servers.

- [fix] `memos delete` (MCP `memos_delete`) moves the recording to Voice Memos' Recently Deleted, as the app's own Delete does, so it can be recovered there. Before, it removed the recording from Voice Memos and put only the audio file in the Trash. The change is now also recorded in the history that iCloud sync reads. The result has `movedTo: "Recently Deleted"` in place of `trashedTo`, and `audioPath` still exists after the delete. A recording already in Recently Deleted is refused with `memo_in_trash`; before, it was removed for good. Closes pippin-nx7d.
- [fix] `mail send`, `reply` and `forward` (MCP `mail_send`, `mail_reply`, `mail_forward`) with an unknown `--from` now fail with `account_not_found` (exit 3), naming the real accounts, as `--account` does on `mail list`. Before, they failed with `script_failed` (exit 5) and a raw `MAILBRIDGE_ERR_ACCT_NOT_FOUND` error. The account is checked before anything else, so a forward no longer saves the original's attachments first. Closes pippin-ce2x.
- [fix] The result of `mail reply`, its preview included, now says how the reply will go out: `fromAccount` (the `--from` account, or else the account that received the original), `sender` (the address, when `--from` chose it), `threaded: "true"` and `inReplyTo` (the original's Message-ID). `mail send` and `mail forward` show `fromAccount` and `sender` when `--from` is given. `action` is still `send`. Closes pippin-cr2j.
- [fix] `make e2e`: the raw `osascript` steps (the Notes attachment note under `E2E_RW=1`, and the count of Mail's outgoing messages) give up after 20 seconds and skip, instead of waiting forever on a macOS Automation prompt for the terminal app. `make ci` checks the time limit with `scripts/e2e-smoke.sh --self-test`. Closes pippin-45g4.
- [fix] `notes search` and `notes list` return each note once. Notes can report one note id twice in a bulk read, and the row loop keyed on the column position, so a repeated note came back twice and `--limit` counted it twice: a 100-row search on this Mac returned 85 distinct notes. Closes pippin-q19p.
- [fix] A `--url` that is not a URL is now a usage error instead of being stored percent-encoded. `calendar create --url "not a url"` and `calendar edit --url "example.com/event"` used to report `ok`: `URL(string:)` turns prose into `not%20a%20url` and a bare host into a relative link, so the event kept a URL that goes nowhere. The same value on `reminders create` and `reminders edit` was saved the same way. All four now reject a value that has no scheme (or, for `http`/`https`, no host). `reminders edit --url none` still clears the URL; the calendar commands have no way to clear one, so they refuse `none` too. Closes pippin-bw8f.
- [fix] `messages list`, `messages search` and `messages show` (MCP `messages_list`, `messages_search`, `messages_show`) now give every row the same keys for a name: `display_name` on participants and conversations, `from_display_name` on messages, as `null` when the name is unknown. Before, a participant with no contact match had no `display_name` key at all, so a `messages list --fields all --limit 60` run gave 9 of 33 participant rows without it. The other nullable keys still omit nil. Closes pippin-gprw.
- [fix] The published schema for `digest` (`docs/schemas/v4/tools/digest.output.schema.json`) no longer rejects valid output. It listed optional fields as required: `name` and `email` of an event's attendees, `latitude` and `longitude` of a reminder's location, and `savedPath` and `saveError` of a mail attachment. It now also accepts every kind of the new typed calendar alerts, where only `type` and `display` are always present. The output of `digest` itself has not changed. Closes pippin-dr6w.

## [2.3.1] - 2026-12-20

### Fixed

- [fix] `memos list` (MCP `memos_list`) no longer includes recordings in Voice Memos' Recently Deleted, so it matches the app's All Recordings. Before, they appeared as ordinary memos, and `isEvicted` was visible only with `--fields all`. `memos export --all`, `memos transcribe --all`, `summarize` and the `status` count skip them too; `memos info <id>` still finds one by its id. Closes pippin-m8ve.
- [fix] `calendar create --alert none` (MCP `calendar_create`) now creates the event with no alerts. Before, the calendar's default alert stayed, and `--alert 15m` was added next to it instead of replacing it. `calendar edit` already worked. Closes pippin-9t40.
- [fix] `calendar smart-create` keeps only the repeat details the description states. The on-device Apple model had copied the prompt's example, so "every Monday" became `weekly on mon,wed until 2026-06-30`. Weekdays, intervals, end dates and counts the description does not mention are now dropped, an end date before the start is dropped, "for 8 weeks" becomes an end date instead of 8 occurrences, phrasings such as "every mon" are accepted, `weekdays` is corrected when the description names other days, a location or note of "null" or "unknown" is treated as empty, and a location the description never mentions is dropped. Closes pippin-v7nt.
- [fix] Remote access: when the approval dialog cannot be shown on the Mac (for example AppleScript error -1713 under a background launch), the sign-in no longer counts as a denial. The client gets `temporarily_unavailable`, and the server logs `approval prompt unavailable:` with the cause, without the sign-in code or any token. The 30-second wait still applies. Closes pippin-xqu2.

## [2.3.0] - 2026-12-20

### Added

- [feat] Calendar events can repeat. `calendar create --repeat` and `calendar edit --repeat` (MCP `calendar_create` and `calendar_edit`: `repeat`) take the same rules as reminders, such as `weekly on mon,wed` or `every 2 weeks until 2027-06-30`, plus `for N times`. `--repeat none` stops a series. Changing the rule of a series needs `--span all`, or `--span future` with `--occurrence` to change it from one date on. `calendar smart-create` understands "every Monday" and similar phrases. Closes pippin-1rm7.
- [feat] `reminders lists create <name>` and `notes folders create <name> [--folder <parent>]` (MCP `reminders_lists_create` and `notes_folders_create`) make a Reminders list or a Notes folder. If one with that name exists, the command returns it with `created: "false"` and makes nothing. Both take `--dry-run`. Closes pippin-plxk.
- [feat] The `recurrence` field of events and reminders now gives the whole rule, such as `weekly on mon,wed for 5 times`. Before, an event said only `weekly`, and a reminder with a repeat count read as `custom (...)`. A rule Pippin cannot write still reads as `custom (...)`.

### Fixed

- [fix] `mail reply` (and MCP `mail_reply`) now threads: the reply carries `In-Reply-To` and `References`, so Mail and the recipient's client show it in the original conversation. Before, it went out as a new message with a "Re:" subject. It still goes only to the previewed recipients. Without `--from` it is now sent from the account that received the original, not Mail's default account. If the original can no longer be found, the command reports `message_not_found`. Closes pippin-0i7e.
- [fix] The plugin now says why its MCP server cannot start. In a Linux cloud session the harness shows "Pippin only runs on macOS", and on a Mac without the binary it shows the install command. Before, it showed only "Connection closed", or, with plugin copies older than 2.0.0, `Executable not found in $PATH: "stdio"`. Closes pippin-8atb.

## [2.2.2] - 2026-12-14

### Fixed

- [fix] `contacts edit` can change one phone or email without losing the others: `--add-phone`, `--remove-phone`, `--add-email` and `--remove-email` (MCP `addPhone`, `removePhone`, `addEmail`, `removeEmail`), all repeatable. `--phone` and `--email` still replace the whole list, and now warn when that drops entries, take several values, and clear the list with `none`. Values can carry a label (`home:555-010-0199`), also on `contacts create`; before, every phone was saved as mobile and every email as work. Undo restores the whole prior list with its labels. MCP `phone` and `email` are arrays now; a single string is still accepted. Closes pippin-2ze4.
- [fix] `notes edit --body` no longer deletes a note's images, files, scans and drawings without warning. Notes drops them from any body it is given, also on `--append`, so the edit is refused with `note_has_attachments` unless `--force` (MCP `force`) is passed, and `--dry-run` says how many would go. Tables survive an append and do not block one. An append to a note with lists warns that checklists lose their checkmarks and numbered lists their numbers. Closes pippin-ujfj.
- [fix] `mail forward` sends the original's attachments along. Before, only the quoted text went out and nothing said so. The preview and the result name them in `forwardedAttachments`; if one cannot be read the forward is refused with `forward_attachments_unavailable`. `--no-attachments` (MCP `noAttachments`) forwards only the text. Closes pippin-svht.
- [fix] `--attach` on `mail send`, `mail reply` and `mail forward` works again. Every call with an attachment failed with `script_failed` (AppleEvent -10000, seen on macOS 27), because Mail refuses the read pippin used to count the attachments.
- [fix] Previewing a `mail send`, `mail reply` or `mail forward` no longer leaves a copy in Drafts. Each preview, including the first call over MCP, made a hidden message that Mail then saved. An unknown `--from` account is now also refused before any message exists. Closes pippin-dbr6.
- [fix] MCP array arguments really do accept a single string as a one-item list. 2.2.1 said so, but the server's schema check still refused it with `wrong_type`, so a client sending `calendar_edit` the old `"alert": "15m"` failed. Closes pippin-lwsf.

## [2.2.1] - 2026-12-14

### Fixed

- [fix] `calendar create --alert` and `calendar edit --alert` are repeatable, and `--alert none` clears every alert: `--alert 15m --alert 1d` sets two alarms and an edit replaces the whole set. Before, a second `--alert` silently overwrote the first, and `calendar edit --alert 1d` deleted the event's other alerts. MCP `calendar_create` and `calendar_edit` now take `alert` as an array of strings (`["15m", "1d"]`); a single string is still accepted as a one-item list, so existing clients keep working. Read-back still shows one line per relative alarm; absolute-date and location alarms are not reported yet (pippin-0atj). Closes pippin-v8xx.
- [docs] The README names the `pippin` binary, not the terminal, as what needs Full Disk Access for Messages. The calendar and notes references cover repeated alerts and title edits, and docs/contract.md says when turning a string argument into an array is compatible.
- [fix] MCP array arguments accept a single string as a one-item list. Before, a string where the schema asked for an array was dropped without an error. Applies to every repeatable option.
- [fix] `messages show --fields` returns the projected message rows. Before, it returned empty `data` and warned that no row had the requested fields. Closes pippin-ic1c.
- [fix] `notes edit --title` (and MCP `notes_edit`) now changes the note's first line, which is where Notes takes the title from. Before, the old title came back at the next `--append`, and a title passed together with `--body` was lost at once. A note with attachments, a table or a bulleted list or checklist gets only its name changed, with a warning, because rewriting its body could lose content. The result reports `titleLineUpdated`, undo restores the old title line, and an empty `--title` is refused. Closes pippin-4phd.

## [2.2.0] - 2026-12-10

### Added

- [plugin] `plugin/` is a cross-harness plugin folder: the `pippin-cli` skill (moved here from the mw-plugins repo), a launcher that finds the installed `pippin` binary, and manifests for Claude Code, Cowork, Codex and ChatGPT desktop, Antigravity, Gemini CLI, OpenClaw, Hermes and Pi. Root `.claude-plugin/marketplace.json` and `.agents/plugins/marketplace.json` make the repo a self-hosted marketplace. `scripts/build-plugin.sh` packs release archives. See docs/plugin.md.
- [chore] `scripts/build-server-json.sh` builds the MCP Registry `server.json` artifact from the packed `.mcpb` sha256 (release step 9b), so the registry install points at the per-release server.json asset.

### Changed

- [chore] `scripts/check-version-sync.py` also checks `plugin/`: manifest versions, MCP configs pointing at the launcher, required files, no symlinks, and that every supported agent harness (Claude Code, Hermes, Codex, Gemini CLI, Antigravity, OpenClaw, OpenCode, Pi, T3 Code) has its files and is named in the README, docs/plugin.md, plugin/README.md and the release skill. The release skill gains a per-harness checklist (step 3b).

- [chore] `scripts/check-version-sync.py` runs in `make ci`, `make ci-vm` and the Forgejo CI and fails when the README's "What's new in" heading, a SKILL.md `version:`, a plugin or `.mcpb` manifest version, or the newest CHANGELOG section no longer matches `pippin/Version.swift`. The README was still on 2.0.0 after 2.1.1 shipped; release skill step 3 now covers every version reference. It also accepts the next MAJOR.MINOR "What's new" heading before the bump: the release-prep PR stages it, then release step 3 reconciles it against `pippin/Version.swift`.

- [docs] README "What's new" now covers 2.1 (reminders recurrence, alarms, time zones and the small-model docs pass) alongside 2.0, and gains a 2.2 section: the plugin folder and the nine supported agent harnesses, self-hosted marketplaces from the repo, release archives, and the version-sync harness guard in `make ci`.

- [docs] `plugin/README.md`'s privacy wording now matches the code: no network calls by default, optional AI features go to the provider you configure (local Ollama or Apple Foundation Models by default), and remote access is off unless set up.

- [docs] The release skill's step 9b builds and attaches the registry `server.json` asset.

### Fixed

- [fix] `plugin/.mcp.json` (Claude Code's project-scope MCP config) is tracked. The `.gitignore` `*.mcp.json`/`*.mcp.yaml` patterns for user-local files had been hiding it, so clones and archives were missing it.

## [2.1.1] - 2026-12-10

### Changed

- [docs] The consumer SKILL.md, docs/agent-integration.md and docs/gotchas/permissions.md now tell smaller models how to use Pippin: a "read this first" block, the fallback order (MCP, then CLI with `pippin doctor` on a denial, then osascript as a last resort), a common-mistakes table, defaults, a flag table for the 2.1.0 reminders options, a worked confirm-token example, and which edits can be undone.
- [docs] `pippin --help`, `reminders create --help`, `reminders edit --help` and `doctor --help` gain examples and rules in their discussion text (no option or abstract text changed, so the CLI reference and MCP schemas are unchanged).

## [2.1.0] - 2026-12-10

### Added

- [feat] `pippin reminders create/edit` support recurrence (`--repeat`: daily, weekly, biweekly, monthly, yearly, weekdays, weekends, every N days|weeks|months|years, optional until date; needs a due date; `none` clears), alarms (`--alert`: 15m, 2h or 1d before the due date, or a date and time; repeatable and replacing existing alerts; `none` clears), time zones (`--timezone`, IANA name for the due time), and location alerts (`--location` with `--latitude`, `--longitude`, `--radius`, `--on`). The Reminders app shows an alarm's time as the reminder's date; its Early Reminder setting cannot be set. `pippin reminders edit` also gains `--append-notes`, and reminders list, show, search and the digest expose the new fields (recurrence, alerts, timeZone, location). Closes pippin-fchv, pippin-inhj, pippin-84xs, pippin-dqz8, pippin-mh5s.

### Fixed

- [fix] `pippin doctor`'s Mail fast path row no longer claims "Mail.app never used on this Mac" when ~/Library/Mail exists but this binary lacks Full Disk Access. A Mail root that cannot be listed is an access problem, not an absence: doctor now reports the same Envelope-Index-unreadable skip with the FDA grant hint for the resolved binary path, and "never used" appears only when there is genuinely no Mail data. Closes pippin-25ay.

- [fix] A date-only `--due` (YYYY-MM-DD) creates an all-day reminder instead of a timed one at 12:00 AM. Closes pippin-dfrx.

- [fix] `--url` is also written into the notes, because the Reminders app never shows EventKit's URL field; and `pippin reminders edit` clears a due date, URL, recurrence or location with `none`. Closes pippin-ve97, pippin-o5r9.

- [fix] Full Disk Access remediation now names the resolved path of the running pippin binary (with the System Settings Cmd-Shift-G steps) instead of telling the user to grant "your terminal": since pippin re-execs as its own responsible process (pippin-0vr), the FDA grant for a bare binary is keyed on that path, so a grant to the Homebrew Cellar binary does not cover `~/.local/bin/pippin` or an `.mcpb` copy. Applies to the Messages and Voice Memos error hints, `next_step` text, the `access_denied` catalog entry, the Mail Envelope Index doctor detail, and docs/gotchas/permissions.md. Closes pippin-dbz9.

- [docs] Product name is written Pippin in prose; lowercase pippin stays for commands, paths and identifiers.

- [fix] The under-MCP script budget is per command, not per process. It used to subtract the Pippin process's uptime from the 55s budget, so after 55s of idle MCP-server uptime every in-process tool call (notes reads most visibly) failed instantly with `timeout` and the message "Notes automation timed out. Ensure Notes.app is running." before osascript even started. The budget is now measured from each `ScriptRunner.run` call, and the per-request deadlines (60s child kill, 25s in-process) remain the server's job. The rare pre-flight abort now reports `launchAborted`: agent code stays `timeout` with the same retry hint, but the message says nothing ran instead of blaming Notes.app. Closes pippin-nh3g.

- [docs] Release skill step 9c updates the installed Claude Desktop extension and the claude-plugins pippin plugin after a release; step 10 verifies both.

- [fix] `pippin doctor` reports an **Installed pippins** row: it names every installed copy (resolved path, inode, and signing identity, with the running copy marked) and fails when more than one copy is installed, because each copy holds its own TCC grants. Observed with a Homebrew and a `make install` copy of the same release holding opposite grant sets, where PATH decided which one a command hit and each doctor run was silent about the other binary. Closes pippin-yvtv.

## [2.0.0] - 2026-12-07

### Added

- [feat] The MCP server speaks protocol 2026-07-28: it answers `server/discover`, puts `resultType` and server identity on every result, adds cache hints to `tools/list`, and rejects an unsupported `_meta` protocol version with error -32022. Clients on 2024-11-05 through 2025-11-25 still use `initialize`, which now agrees on the client's version instead of always answering 2024-11-05. Closes pippin-d8tc.
- [feat] Claude Duet, cloud Cowork sessions and claude.ai can use Pippin on your Mac: `pippin remote setup` runs `pippin mcp-server --http` and publishes it with Tailscale Funnel (or your own tunnel with `--public-url`). Clients sign in with OAuth, and each sign-in needs the code from the browser typed into a dialog on the Mac. Only Claude's clients may sign in unless you pass `--client-hosts`, and remote clients get read-only tools unless you pass `--allow-writes`. `pippin remote status`, `list`, `revoke` and `disable` manage access. See docs/remote-access.md. Closes pippin-naii, pippin-pb15.
- [feat] Claude Desktop extension: `make mcpb` builds `pippin-<version>.mcpb`, which installs Pippin in Claude Desktop with a double-click. Closes pippin-qoxs.

### Breaking

- [breaking] Calling an unknown or hidden MCP tool now returns JSON-RPC error -32602 (invalid params), as the MCP spec requires, instead of -32601. Closes pippin-d8tc.
- [breaking] `pippin doctor` now exits 0 whenever the report was produced, even when checks fail; the failed checks stay in `warnings` where they have always been. Scripts that branched on the old exit 1 must pass `--fail-on-failable` to get it back. Closes pippin-ygdg (also audit finding pippin-i114, which flagged the then-undocumented exit 1).

### Changed

- [build] Release binaries are notarized by Apple, starting with v1.1.0 (notarized after publishing; the asset is unchanged). Closes pippin-zhv0.

### Fixed

- [fix] Every argument mistake (a removed `--format text|json`, an unknown flag, a missing argument, a failed validation) now reports `error.code` `usage`, matching its exit code 2, instead of `command_error` or `validation_error`. GitHub #28.
- [fix] Mail timeout messages now name only the narrowing flags the calling command accepts. The shared hint recommended `--after` to every caller, including `mail accounts`, which rejects it. Closes pippin-cmwj.
- [fix] `search_incomplete` now encodes `retryable: true` and exits 7, matching its own "narrow with --account, --mailbox, --after, or --before and retry" guidance, so an MCP client re-runs the narrowed query instead of stopping on a do-not-retry signal. Scripts that branched on exit 5 for it now see 7. Closes pippin-sgdx.
- [fix] Contacts scans that finish without their deadline but silently cover only part of the store now report partial instead of an authoritative empty or short result. `contacts search --email`, `--phone` and ungrouped `contacts list` audit the walk against an independent store recount, so an incomplete scan can no longer look like "no such contact" (a caller created a duplicate contact after one such false empty). Closes pippin-6lmu.
- [fix] `notes create` now reports the title Notes actually stored (Notes truncates long titles) instead of echoing the requested title back. Closes pippin-b1mg.

## [1.1.0] - 2026-11-10

### Added

- [feat] Mail scans on the Envelope Index path now record each sender's Message-ID domain in the sender baseline, so `mail list`/`search`/`activity` can flag a Message-ID domain change on a message you never opened. Existing baseline rows are never overwritten and a repeat scan writes nothing. Closes pippin-09ky.
- [feat] `pippin job schedule --every <dur>|--cron "<m h dom mon dow>" -- <argv>`, `job schedules` and `job unschedule <id>` run a Pippin command on a recurring schedule through one LaunchAgent per schedule. A fire that finds the previous one still running is recorded as a `skipped` job. `job run` gained `--wait` and `--schedule-id`. Closes pippin-jz1y.
- [feat] Experimental `apple` AI provider (`ai.provider: apple` or `--provider apple`) that runs Apple's on-device Foundation Models model. Triage, extract, injection scan, action extraction and smart-create get schema-guided JSON, so every reply parses and triage covers every message; a request over the model's 8,192-token context fails with `context_exceeded` naming the limit, and triage splits such a batch. `pippin doctor` reports whether the model can run. It stays experimental because its triage categories agreed with the OpenAI-compatible backend on 5 of 12 real messages. Closes pippin-npqt.

### Fixed

- [fix] Contacts scans that finish without their deadline but silently cover only part of the store now report partial instead of an authoritative empty or short result. `contacts search --email`, `--phone` and ungrouped `contacts list` audit the walk against an independent store recount, so an incomplete scan can no longer look like "no such contact" (a caller created a duplicate contact after one such false empty). Closes pippin-6lmu.
- [fix] Notes reads and the delete guard recognise the Recently Deleted folder in the system language (for example "Zuletzt gelöscht"), using the name Notes itself shows. On a non-English Mac trashed notes appeared in lists and searches. Closes pippin-nrrx.
- [fix] `calendar edit` and `calendar delete` on a recurring event without `--occurrence` now exit 2 (usage error) instead of 5. The `occurrence_required` error code is unchanged; only scripts that branch on exit 5 for it are affected. Closes pippin-4zv1.
- [fix] Running bare `pippin` starts the interactive shell again. It crashed with exit 1 and no output. Closes pippin-o190.
- [fix] A command run through the MCP server returns once its child exits, even when a grandchild still holds the output pipe open. It used to wait for the grandchild. Closes pippin-oqq9.
- [fix] JXA script bodies, which can contain mail and note text, go to `osascript` on stdin instead of argv, so they no longer show in process listings. pippin-xr89.
- [fix] Config, session, cache databases (WAL files included), the account cache and job logs are created owner-only (directories 0700, files 0600), and looser existing ones are tightened when opened. pippin-xr89.
- [fix] A script that exits 0 with output is no longer reported as failed because it also wrote to stderr. pippin-xr89.
- [fix] `messages search --fields` and the MCP `messages_search` `fields` argument trim the match rows. They used to drop every match. pippin-xr89.
- [fix] `mail list --cursor` no longer repeats or skips messages when new mail arrives between pages, on the Envelope Index path. Cursors issued by older versions still work. pippin-xr89.
- [fix] `--cursor` paging no longer repeats or skips rows when the list changes between pages, for `memos list`, `reminders list`, `calendar events`, `calendar upcoming`, `contacts search`, `notes list`, `mail search` (Envelope Index and metadata store paths, and `--semantic` while the last message served is still ranked), the action log and `mail list` on the mail metadata store and JXA fallback paths. Older cursors still work. pippin-hzuw.
- [fix] A Reminders fetch that times out returns an empty partial result and no longer reads a value the late callback may still be writing. pippin-xr89.
- [fix] `memos delete` works on a recording that is in a folder. The store's Core Data triggers made the delete fail with "no such function" (nothing was lost: the audio was moved back). Closes pippin-3ljg.
- [fix] The permissions report points a failed Mail or Notes Automation check at the Automation pane in System Settings. Closes pippin-qq4c.

### Performance

- [perf] The default MCP tool list is 3.5% smaller (22,617 to 21,829 harness tokens): the three safety arguments repeated on 34 tools have shorter descriptions. Closes pippin-hd99.

### Changed

- [build] `make install` and release binaries are signed with the hardened runtime and `scripts/pippin.entitlements` (Apple Events, Calendars, Contacts). Existing permission grants are kept. pippin-xr89.
- [refactor] Removed the unreachable "scan window did not reach `--before`" hint from `mail list`. Closes pippin-p813.
- [ci] The detach-blocking and paginated-emit lints and the fuzz and chaos suite script fail when they scan or run nothing, and `make ci-vm` runs the paginated-emit lint. pippin-xr89.
- [test] `make e2e` requests `receivedAt` for its two receipt-time checks, and the batch `mail show` check no longer skips when a message id contains a space.

## [1.0.1] - 2026-11-10

### Changed

- [refactor] The MCP tool registry is generated from the CLI: each tool is a short spec naming the CLI arguments it exposes, and its input schema (type, `enum`, required-ness, description, numeric default) and argv come from the ArgumentParser definitions. A handful of gates and special bindings keep a small closure. Internal only: `tools/list` output and every tool's argv are unchanged. Refs pippin-kkik.

### Performance

- [perf] Notes reads over MCP (`notes_list`, `notes_search`, `notes_show`, `notes_folders`) run inside the server, and the list and search scripts make 7 Apple Events instead of 11. In the benchmark VM, warm list went from 232 ms to 167 ms and search from 250 ms to 183 ms, which ties sweetrb/apple-notes-mcp under the tie rule ([result](bench/competitive/results/2026-11-10-notes/summary.md)). Test: `NotesScriptBehaviorTests.testTheDefaultListMakesSevenAppleEvents`. Closes pippin-ai5s.
- [perf] Mail reads over MCP (`mail_list`, `mail_search`, `mail_mailboxes`, `mail_accounts`) run inside the server unless they ask for bodies, semantic search or previews. `mail accounts` asks Mail for names only and takes email and id from the account cache when the names match it and it is under an hour old; an address changed without a name change can show the old address for up to that hour. In the benchmark VM, warm list went from 42.6 ms to 2.5 ms, search from 39.9 ms to 1.7 ms and accounts from 117.0 ms to 57.2 ms: Pippin now leads or ties every Mail read and scores 4 on Speed ([result](bench/competitive/results/2026-11-10-mail/summary.md)). Tests: `InProcessToolsTests.testSlowMailReadsDeclineTheInProcessPath`, `MailAccountsCacheTests.testCachedAccountsOnlyWhenMailReportsTheSameNames`. Closes pippin-k177.

### Fixed

- [fix] Voice Memos reads wait up to 5 seconds for a lock on the store instead of failing at once with a misleading `accessDenied`; one of 8 parallel `memos_list` calls failed this way in the clean benchmark run of `09fbc84` (run). Test: `MemosDeleteTests.testReadWaitsOutABriefLockOnTheStore`.
- [fix] `pippin doctor` no longer fails on a Mac where optional features are not set up. Voice Memos never used reports `skip`, and so does mlx-audio when it is not installed and `ai.transcription.provider` is unset, and Mail when it answers but has no account; all keep their remediation. A Voice Memos folder that cannot be read, or a configured mlx-audio that is missing, still fails. Tests: `DoctorTests.testVoiceMemosNeverUsedIsASkipButABlockedFolderFails`, `DoctorTests.testMissingMLXAudioIsASkipUnlessTheUserConfiguredIt`, `DoctorTests.testClassifyMailErrorNoAccountsIsASkip`. On the clean benchmark VM, doctor now exits 0 with no failed checks ([result](bench/competitive/results/2026-11-10-doctor/summary.md)).
- [fix] Thirteen output schemas under `docs/schemas/v4/tools/` no longer mark as required a field inside an optional object that can be absent, such as `remediation.shell_command` in `doctor`. A live run against fixture data found the doctor case.

### Added

- [docs] A full head-to-head run from a fresh clone of `3ec767f` scores Pippin 4 on every axis, Speed included, in one run: fastest on 15 of 19 warm reads and tied on 4, fastest on 16 of 19 cold and tied on 3 ([run](bench/competitive/results/2026-11-10-final/summary.md), [results](docs/competitive/results.md)). The clean run of `09fbc84` before it scored Reliability 3 from the Voice Memos lock fixed above (run).
- [docs] The head-to-head now measures Mail and Voice Memos (methodology Amendment 4: a local IMAP server and Mail account, and the Voice Memos store, in the VM). Pippin scores 4 on Coverage (7 apps), Correctness (54/54), Reliability, Safety and Operability, and 3 on Speed, tied at the top: it loses three warm Mail reads, since fixed (see Performance) ([results](docs/competitive/results.md)).
- [docs] Agent tasks rerun on 2026-11-10 with grader 2 (methodology Amendment 2): Pippin 9 of 9 in both modes, with the lowest median tokens on every task when scoped with `--apps` ([results](docs/competitive/results.md#agent-tasks)).
- [docs] The competitive results now score the Operability axis (install, self-check, docs, tests and CI, release hygiene, maintenance), under methodology Amendment 3. Pippin passes 13 of 13 checks and scores 4, tied with five other tools ([result](bench/competitive/results/2026-11-10-operability/summary.md)).
- [docs] `docs/cli-reference.md` lists every command with its help text. `CLIReferenceTests` generates it from the command definitions and fails when it is stale. Before it, 21 commands were documented nowhere.
- [test] `LiveConformanceTests` runs every read tool against real app data and validates each envelope and `data` against the published schemas. It runs only inside a VM and only with `PIPPIN_LIVE_CONFORMANCE=1` ([result](bench/competitive/results/2026-11-10-doctor/summary.md)).

## [1.0.0] - 2026-11-10

### Added

- [feat] MCP safety gate ([docs/safety-model.md](docs/safety-model.md)): every tool that changes something passes one chokepoint with a policy file (`~/.config/pippin/policy.json`: `allow`, `deny` or `confirm` per tool), single-use confirm tokens bound to the exact arguments, per-tool rate limits, an append-only action log and idempotency keys.
- [feat] `pippin undo`, `pippin log` and `pippin policy show`, with the MCP tools `undo`, `action_log` and `policy_show` (79 tools, was 76). Undo covers seven tools: `reminders_complete`, `reminders_edit`, `calendar_edit`, `contacts_edit`, `notes_edit`, `mail_mark` and `mail_move`, when the prior state could be captured; the log line says when it could not. Sends, creates and deletes cannot be undone.
- [feat] `dryRun` on every mutating MCP tool.
- [feat] MCP results that carry third-party text (mail, messages, notes, event and contact fields) are marked with `content_trust` and `untrusted_fields`, and `initialize` tells the client to treat them as data.
- [feat] `pippin mcp-server --apps calendar,reminders` exposes only the named tool groups, which cuts the tool definitions an agent carries on every turn.
- [feat] `reminders complete --incomplete`, `notes show --html`, `mail move --locate-by-message-id` (used by undo).
- [feat] `doctor` reports a policy file that does not parse.
- [feat] `docs/schemas/v4/`: the envelope schema, an input schema for every MCP tool, output schemas for 69 tools and an `index.json` that maps each tool to its CLI command. The files are generated from the tool registry and a test fails when they are stale.
- [docs] Competitive head-to-head harness (`bench/competitive/`, one command in a disposable VM) and results against eleven other open-source Apple automation tools (eight measured, three not run), losses included ([docs/competitive/results.md](docs/competitive/results.md)). New SECURITY.md threat model, CONTRIBUTING.md, [docs/architecture.md](docs/architecture.md) and [docs/agent-integration.md](docs/agent-integration.md).
- [feat] `docs/contract.md`: what counts as a breaking change, the semver guarantee and the deprecation policy.
- [test] The MCP tool registry is locked to the CLI by test: every tool's arguments are parsed by the real commands and checked against their definitions, and every tool is shown to return one schema-valid error envelope with a nonzero exit on a bad argument.

### Changed

- [breaking] Over MCP, `mail_send`, `mail_reply`, `mail_forward`, `messages_send` and every `*_delete` tool first answer `confirmation_required` with a token; `confirm: true` alone no longer acts. A policy rule of `allow` restores the old behavior for a tool.
- [breaking] Default MCP rate limits: 10 per hour per send tool, 30 per hour per delete tool.
- [breaking] `batch` and `job_run` refuse sends, deletes and `undo` over MCP (`direct_call_required`).
- [breaking] A mutating MCP call fails with `audit_log_unavailable` when the action log cannot be written, and with `invalid_policy` when a policy file exists but does not parse.
- [docs] `docs/mcp-server.md` no longer says destructive actions are not exposed over MCP, or that the exit code reaches MCP clients.

### Fixed

- [fix] MCP tool descriptions for sends, deletes and `mail_apply_rules` describe the confirm-token flow instead of telling agents to pass `confirm=true`.
- [fix] A zero-byte or foreign SQLite file in place of the Voice Memos database or the Mail Envelope Index is refused with a typed unsupported-schema error instead of a raw SQLite message.
- [fix] `pippin job run --help` prints help instead of starting a job whose argv is `--help`.
- [bug] MCP tool calls now reject unknown or wrongly typed arguments (`unexpected_argument`, `wrong_type`) before anything runs. A misspelled `dry_run`, or `dryRun` passed as a string, used to be dropped and the real write ran.
- [bug] `messages show` now honors the exclude list: an excluded thread is refused with `conversation_excluded` whether it is named by guid, bare handle or masked id. Closes pippin-2cdf.
- [bug] Exclude-list entries written as a bare handle, or with a different service prefix than the thread's current guid, now hide the thread in `messages list`, `search` and `show`.
- [bug] `messages show` with a masked id or bare handle that matches more than one thread now fails with `ambiguous_conversation` instead of opening an arbitrary one. `%` and `_` in an id are matched literally.
- [bug] A config.json that exists but does not parse now stops Messages reads, the exclude commands and AI provider setup with `invalid_config` naming the file, instead of running with an empty exclude list. Closes pippin-uy77.
- [bug] `messages exclude add/remove` no longer overwrite a config file they could not parse, and config saves are a single rename that leaves the file mode 0600.
- [bug] The Messages audit log now records every send attempt before it is made and its outcome after (`success`, `failed`, `outcome_unknown`, `refused`, `draft`). A send is refused with `audit_log_unavailable` when the attempt cannot be logged. The log is created mode 0600. Closes pippin-7k69.
- [bug] Messages `unread_count` no longer counts group renames, system rows, unsent or empty rows, and `messages show` no longer returns them as blank messages. Refs pippin-lzuv.
- [bug] `mail attachments --save-dir` no longer trusts attachment file names: names are reduced to a safe basename, existing files and same-named attachments are never overwritten (` (1)`, ` (2)` suffixes), and each attachment reports saved or failed (`saveError`) with no zero-byte leftovers. Closes pippin-rcoa.
- [bug] `mail mark`, `move`, `attachments`, `reply` and `forward` accept `--expect-message-id` (MCP `expectMessageId`) and fail with `message_identity_mismatch` before acting when the id now names a different message; list, search, activity and show rows expose `messageIdHeader`. Closes pippin-h8ro.
- [bug] `mail list` and `mail search` keep `next_cursor` for page sizes of 500 and above, and a request clamped at 500 rows or cut by the 5000-candidate index cap now returns a warning and `partial: true`. Closes pippin-dqbz.
- [bug] Header anomaly detection reads the receiving server's topmost `Authentication-Results` when a header repeats, not the sender-supplied one; the mail body cache is rebuilt once to pick this up. Closes pippin-x8wi.
- [bug] `pippin do` stops at the first failed step and returns the steps that ran, the failure, `partial: true` and exit status 5. Closes pippin-t4u0.
- [bug] `mail apply-rules` stops at the MCP time budget and returns its per-message report with `partial: true` and a warning. Refs pippin-qpt5.
- [bug] `doctor` names failed checks in `warnings`; the MCP `doctor` tool no longer reports a failed check as a tool error (the CLI still exits 1). Closes pippin-i114.
- [bug] `mail list` and `mail search` `--after` / `--before` are whole days in the local time zone, and `--before` includes its own day.
- [bug] Compound message ids accept only ASCII digits.
- [bug] `calendar edit`/`delete` on a recurring event now act on the occurrence you name with `--occurrence` (rows carry `isRecurring` and `occurrenceDate`) instead of the series' first occurrence, and refuse with `occurrence_required` when none is given; `--span all` targets the whole series. Closes pippin-t8iq.
- [feat] `calendar show` accepts `--occurrence` to show one occurrence of a recurring event.
- [bug] An ambiguous calendar ID prefix now returns `ambiguous_id` with the match count instead of `event_not_found`, and calendar edit/delete and reminders edit/complete/delete require the full ID or a unique prefix of at least 8 characters. Closes pippin-78y5.
- [bug] `notes edit --append` no longer replaces the note when reading its current body fails; the edit aborts with nothing written. Closes pippin-lwci.
- [feat] `notes edit --dry-run` reports the title, current body length and resulting body length without writing, and every edit result now includes `previousBodyLength` and `newBodyLength`.
- [bug] `notes edit` and `notes delete` refuse a note that is already in Recently Deleted (`note_in_trash`); a second delete used to purge it permanently. The check matches the English folder name only.
- [bug] `notes create --folder` with a folder that does not exist now fails with `folder_not_found` instead of silently using the default folder.
- [bug] Concurrent `notes create`/`edit`/`delete` calls from Pippin are serialized, so parallel appends no longer overwrite each other. Closes pippin-bm9s.
- [bug] `memos delete` moves the audio file to the Trash before removing the recording, refuses while Voice Memos is running, and no longer matches wildcard or empty IDs. Closes pippin-cdv0.
- [feat] `memos delete --dry-run` shows which recording an ID names without changing anything.
- [bug] An MCP write that hits the 60s cap now returns `outcome_unknown` (not retryable, with a call that checks state) instead of a retryable `child_timed_out`, and the timeout kills the whole child process group so a stray `osascript` can no longer finish a send afterwards. Closes pippin-psba.
- [feat] Every MCP tool now carries `readOnlyHint` / `destructiveHint` annotations.
- [bug] Notes create/edit/delete, `mail move` and attachment saves are no longer run twice after a timeout; they report `outcome_unknown`. An osascript crash is reported as `script_crashed`, not as a timeout. Closes pippin-z84j.
- [bug] A script timeout no longer doubles (launch of a closed app now happens inside the same deadline), and under MCP all scripts in one command share a 55s budget, including Notes and attachment calls. Closes pippin-yswv.
- [bug] MCP `batch` and `job_run` only run commands that have an MCP tool; nested batch/job run, `--autonomous` and `messages send` without `--draft` are refused with a typed per-entry error. `job_run` can no longer run `mail index`. The CLI `batch` and `job run` are unchanged. Closes pippin-fy00.
- [bug] MCP `batch` returns finished entries with `partial: true` and a warning when it runs out of time, instead of losing every result. Closes pippin-qpt5.
- [bug] A job whose runner process died is reported as `status: error` with `error_code: "runner_lost"`, and `job wait` returns instead of waiting out its timeout. Closes pippin-zc0i.
- [bug] `job` commands emit `started_at` / `ended_at` (and `job gc` `cutoff`, `memos summarize` `createdAt`) as ISO 8601 strings instead of seconds since 2001. Closes pippin-l4i8.
- [bug] A NUL character in an MCP argument or a `batch` entry returns `invalid_argument` instead of aborting the server. Closes pippin-l8d1.
- [bug] An MCP id that starts with `-` (such as `--version`) is refused instead of being parsed as a flag, and a fractional number for an integer MCP argument (`limit: 2.5`) is rejected instead of being truncated. Refs pippin-o190.
- [bug] `messages show` and `messages search` no longer report the recipient's handle as `from_handle` on messages you sent; it is omitted for outgoing messages. Closes pippin-py28.
- [bug] Script string escaping now works per Unicode scalar: a quote, backslash, backtick or line break directly before a combining mark was passed into Notes, Mail and Messages scripts unescaped, and a NUL before a digit changed the text. Found by the new fuzz tests.
- [bug] `--page` and `job gc --older-than` reject values that overflow instead of crashing the process.
- [test] Seeded fuzz tests (SchemaValidator, every tool's argument builder, the MCP request path, ids, cursors, date and duration parsers, the typedstream decoder, script escaping; replay with `PIPPIN_FUZZ_SEED`) and chaos tests (killed, stalled and half-written children; deleted, truncated, garbage and locked stores). CI runs both as named steps, and `scripts/sbom.sh` emits a CycloneDX SBOM.
- [bug] The `job_list` `status` schema lists its allowed values, and the `job_run` description names the `id` field it returns.

### Performance

- [perf] `messages_list`, `messages_search` and `messages_show` run inside the MCP server process instead of a child `pippin`, like the Calendar, Reminders and Contacts reads.
- [perf] `notes list`, `notes search` and `notes folders` read Notes in bulk: on one 50-note vault a default list went from about 12.8 s to 0.3 s, a no-match search from 22 s (partial) to 0.3 s (complete), and folders from 1.6 s to 0.2 s. Closes pippin-f8p6.
- [perf] `mail list`, `mail search` and `mail activity` read the Envelope Index snapshot ahead: a list went from 220 ms to 65 ms (median of 5 cold runs, [docs/performance.md](docs/performance.md)).
- [perf] `mail accounts` reads all accounts in 4 Apple Events instead of 3 per account: 344 ms to 200 ms.
- [perf] `doctor` runs its probes concurrently (797 ms to 260 ms), `digest` gathers its sections concurrently (883 ms to 419 ms), and `status` asks Mail and Notes once each (603 ms to 351 ms).
- [docs] `docs/performance.md`: latency baseline, targets and the script that reproduces them (`scripts/bench-latency.py`).

---

## [0.41.1] - 2026-11-08

### Fixed

- [fix] `LICENSE` is now the canonical Apache 2.0 text.
- [fix] Missing Apple on-device speech assets now report a typed transcription failure instead of a raw framework error.

---

## [0.41.0] - 2026-11-08

### Changed

- [breaking] Output is agent-only. The `text` and `json` formats were removed; every command, and every error including argument parsing, writes the compact JSON agent envelope. `--format agent` is still accepted as a no-op; `--format text` or `--format json` fails with a usage error (exit 2) naming the replacement. Scripts that read bare JSON now read `.data`; `pippin shell --format` is gone; exit code 64 no longer occurs. Closes pippin-xg3z.
- [breaking] Envelope v4: every error carries `error.next_step` with `retryable`, `retry_after_seconds`, `next_call` and `human_action`, authored per source. Codes no longer depend on Swift case names. `missing_api_key`, `malformed_ai_response` and `invalid_entries_json` replace their garbled forms. HTTP 429 is `rate_limited`, HTTP 5xx is `server_error`. MCP argument errors, child timeouts and crashes return error envelopes; a crash is `child_crashed` rather than a timeout. Closes pippin-pxz9.
- [breaking] List and search rows default to essential fields. `--fields all` returns whole rows, and a requested field that no row has produces a warning. MCP list and search tools gain `fields`, and paginated ones gain `cursor`, `pageSize` and `page`. Closes pippin-w5j3.
- [breaking] `mail send`, `reply` and `forward` preview unless `--confirm` is passed. Scripts that send must add it.
- [refactor] Commands return results instead of printing, so the CLI and in-process MCP tools share one implementation. An in-process tool that exceeds 25s moves to a child process for the session. Closes pippin-ql27.

### Added

- [feat] `pippin mail cache fill` builds a metadata index Pippin owns, in `~/.config/pippin/mail-meta.db`, so list and search get faster without Full Disk Access. Run it with `pippin job run -- mail cache fill`; it resumes by mailbox. Read state and message identity are still read live on every answer, and a reassigned id never returns another message. Set `PIPPIN_MAIL_STORE=0` to turn it off. Closes pippin-e154.
- [feat] Mail list, search and activity read each mailbox with bulk Apple Events and filter in memory, so without Full Disk Access they see the whole mailbox instead of a newest-N window. An unreadable mailbox or one that changes mid-read marks the answer partial rather than empty.
- [feat] The contact index caches progress when a scan runs out of time and resumes on the next call, so an address book too large for one call still ends up cached. A change to the address book discards partial work. Closes pippin-07tt.
- [feat] `mail index` and `mail search --semantic` can use embeddings from any OpenAI-compatible `/v1/embeddings` endpoint, selected with `ai.embeddings` or `--provider`. Ollama remains the default. Closes pippin-edjh.
- [feat] Memo transcription can use Apple's on-device SpeechAnalyzer, which needs macOS 26 or later and nothing installed, or any OpenAI-compatible `/v1/audio/transcriptions` endpoint, selected with `ai.transcription`. mlx-audio remains the default. Closes pippin-edjh.
- [feat] `PIPPIN_CONFIG` points Pippin at a different config file.

### Fixed

- [bug] Detached jobs no longer inherit the 55s MCP clamps, run in their own session so they survive their MCP server, and `job_wait` is capped under the tool-call limit. Closes part of pippin-07tt.
- [bug] A Mail or Messages send that timed out could be sent twice, because the script runner re-ran it after relaunching the app. Sends no longer auto-retry, and a timed-out send reports `send_outcome_unknown`.
- [bug] Semantic search no longer ranks messages embedded by a different model than the active one, and `mail index` re-embeds them after a backend change. Indexes built with Ollama stay current. Closes pippin-edjh.
- [bug] Ollama embeddings now use `ai.ollama.url` instead of always calling localhost. Closes pippin-edjh.
- [bug] `pippin doctor` reports the backend configured for AI features, embeddings, and transcription. It no longer says `mail triage` and `mail extract` need Ollama when another provider is configured. Closes pippin-edjh.
- [bug] When a remote Ollama endpoint is unreachable, `pippin doctor` names that endpoint without its credentials and no longer suggests installing Ollama on localhost. Closes pippin-c2zy.
- [bug] Blocking work (subprocess waits, synchronous network calls) now runs on its own threads instead of the Swift concurrency pool, so many concurrent `pippin mcp-server` or `batch` calls can no longer stall each other. Closes pippin-vb4a.

## [0.40.0] - 2026-10-18

### Added

- [feat] `pippin do` output now includes `dry_run` and `executed`, so callers can distinguish a plan from completed tool execution; `final_answer` remains a planning note rather than proof of action.
- [feat] `pippin do` now honors data exclusions. Exclusions stated in the intent ("do not access my mail") or passed with the new `--exclude-data` option remove every tool that accesses that data, including `status` and `doctor`, before planning and execution. The output reports them as `excluded_data`. Closes pippin-jhb3.
- [feat] Mail JSON now optionally includes `receivedAt` while retaining `date` as the sender-declared sent timestamp for compatibility.
- [feat] The `mail_search` MCP tool now accepts `fields`, the same comma-separated projection as `mail_list`, so agents can trim search results to fewer tokens. Closes pippin-ytt4.

### Changed

- [refactor] `pippin do` now plans at temperature 0, validates the entire plan before execution, preserves the original intent for one repair attempt, and invokes no tools for dry runs or invalid plans.

### Fixed

- [bug] `pippin do` plans now describe what the steps will do instead of claiming that work already happened, and an empty plan caused by an exclusion names the withheld tool. Closes pippin-jhb3.
- [ci] `make e2e` no longer aborts partway through when Full Disk Access is missing, and its search partial-flag check skips when the Envelope Index is unreadable. Closes pippin-ipmm.
- [ci] Headless Forgejo tests now skip the live Apple-app pagination sweep with a visible XCTest skip. A synthetic fixture checks its array and cursor output, while CLI subprocesses time out instead of hanging. TCC-granted runs retain the live sweep.
- [bug] OpenAI-compatible blank, reasoning-only, truncated, and filtered responses now fail as the typed non-retryable `incomplete_completion` error without exposing reasoning content.
- [bug] Mail newest-first ordering, date filters, CLI display, and rule age guards now use receipt time with a sent-time fallback across both JXA and Envelope Index paths. Closes pippin-wrdm and pippin-23bi.
- [bug] A body search that times out before finding a match now returns `search_incomplete` with narrowing guidance; nonempty timed-out searches continue to return useful partial results. Closes pippin-qeer.
- [bug] `mail show`, reply/forward quoting, `mail list`/`search`/`activity` previews, `digest`, and cached header anomalies no longer return a different, older message when Mail has reused a message id. Each cached body is checked against the message's current date before use, and a mismatched entry is evicted and refetched. Without Full Disk Access, `mail show` cannot check the date, so it reads live instead of serving from the cache. Closes pippin-pvak.
- [bug] `mail search --semantic` no longer returns a message as a match for a different message's content after Mail reuses its message id. Each embedding now records the message's date: search skips hits whose current message has a different date and backfills from lower-ranked matches, and `mail index` re-embeds those ids instead of skipping them. Embeddings indexed by earlier versions carry no date and stop appearing in results until you run `pippin mail index` again. Closes pippin-log5.
- [bug] Generic Mail `Application can't be found. (-2700)` failures are now diagnosed as automation-context or app-lookup failures rather than proof that Mail is not installed, while Envelope Index metadata access is reported separately. Closes pippin-v1ia.
- [bug] Without the Envelope Index fast path (for example, without Full Disk Access), `mail list --unread` and large `mail list --limit` requests on one account no longer fail with `timeout` after about 20 seconds. A slow scan now stops at its soft time limit and returns the rows it found, marked `partial` when incomplete. Closes pippin-zzdd and pippin-9rf0.
- [bug] `pippin doctor` now suggests `pippin mail accounts` to confirm Mail Automation. Unlike `pippin mail list`, which can succeed from the Envelope Index while Automation is broken, it always talks to Mail. Closes pippin-tu07.
- [bug] Calendar, Reminders and Contacts permission errors now say the grant belongs to Pippin itself at its installed path (grant it with `pippin permissions`). The launching app owns the grant only with `PIPPIN_NO_DISCLAIM=1` or when Pippin cannot relaunch as its own process. Closes pippin-ds6c.
- [bug] `pippin doctor`'s Playwright check no longer runs npx. Within a time limit, it checks that the browser runtime can load `playwright` and that the WebKit browser is installed, then says which one is missing and how to install it. Closes pippin-eru6.

### Documentation

- [docs] Mail sender-search guidance now favors the fast `from` filter without body scanning, and MCP setup documents reconnecting clients after an installed schema refresh.

## [0.39.0] - 2026-08-13

### Added

- [feat] Triage rules can now act on mail, not just label it. A rule's `action` accepts `moveTo` (destination mailbox) and `markRead`, and the new `pippin mail apply-rules` (MCP: `mail_apply_rules`) executes them, previously the rules engine could classify a message but every actual mailbox change still needed a human or an agent in the loop per message, so callers reimplemented the matching externally and shelled out to `mail move` one message at a time. `mail triage` stays read-only and ignores both fields, so adding actuation to a rules file never makes triage mutate. Guardrails, all default-on: dry run unless `--live`; `--min-age-days` (default 14) never touches newer mail and holds any message whose date won't parse; `--max-actions` (default 200) caps a run and acts oldest-first so a capped run drains the oldest backlog instead of skimming; and the plan prints grouped by sender rather than as a count, which is what makes an over-broad rule visible before it runs. `--skip-unread` spares unread mail. Closes pippin-8viw.

### Changed

- [ci] The CLI integration test helper now drains a child's stdout/stderr concurrently instead of reading them after `waitUntilExit()`. The old order deadlocked as soon as a child wrote more than the ~64KB pipe buffer (the child blocks writing, the parent blocks waiting), which is exactly what happened when `mcp-server --list-tools` crossed that threshold at 76 tools (66,752 bytes): `make ci` wedged indefinitely with no failure and no output, and the last flushed log line pointed at an unrelated suite. Production spawn paths (`MCPServerRuntime.runChild`, `AIProviderFactory`) already drained concurrently and were never affected.

## [0.38.1] - 2026-08-13

### Fixed

- [bug] `mail mailboxes` now reports the real unread count. It read Mail's own cached per-mailbox property, which under-reported by more than an order of magnitude on large mailboxes and always in the reassuring direction: Exchange Inbox showed 8 unread against 140 actual, Yahoo 34 against 468, Gmail INBOX 64 against 396, iCloud 30 against 315, so anything sizing triage or digest work off it was silently wrong. Counts now come from the per-message read flags via the Envelope Index and agree exactly with `mail list --unread` on every account; the command also drops from ~5.4s to ~0.25s. When the index is unavailable the command still answers from JXA, but now warns that those numbers under-report. Closes pippin-zxsq.

## [0.38.0] - 2026-08-12

### Added

- [feat] MCP tool surface reaches curated parity with the CLI: 27 new tools (48 → 75). Mail gains `mail_mark`, `mail_move` (archive/trash/file a message), `mail_send`, `mail_reply`, `mail_forward`, `mail_triage`, `mail_sanitize`, `mail_extract`; Calendar gains `show`, `edit`, `delete`, `smart_create`, `agenda`, `conflicts`; Reminders gains `edit`, `delete`, `smart_create`; plus `notes_delete`, `contacts_list`/`groups`/`create`/`edit`/`delete`, `memos_delete`, and `messages_exclude_list`/`add`/`remove`. Agents could previously read mail but not mark it read or file it. Closes pippin-9urs.
- [feat] MCP write safety: `mail_send`/`mail_reply`/`mail_forward` return a dry-run preview and send nothing unless `confirm: true`, and every delete tool fails the call outright without `confirm: true`. The delete gate is enforced before the child process spawns: `contacts delete` blocks on an interactive prompt without `--force`, which would otherwise hang the tool call until the 60s timeout. Closes pippin-9urs.

### Changed

- **BREAKING (envelope v3):** [bug] The agent envelope's `data` no longer changes TYPE under pagination. `--page`/`--page-size`/`--cursor` previously switched `data` from `[…]` to `{items, next_cursor}` while `v` stayed `2`, so a consumer doing the documented `for m in payload["data"]` iterated the dict's KEYS and silently yielded the string `"items"`: no exception, no error status, just wrong data. `data` is now the payload array in both cases and the cursor moves to a top-level `next_cursor` (omitted, not null, when exhausted), where transport metadata belongs. `AGENT_SCHEMA_VERSION` is `3`. `--format json` is unchanged. Migration: read `.next_cursor` instead of `.data.next_cursor`, and drop any `.data.items` unwrapping. Closes pippin-37az.
- [ci] Every MCP tool's generated argv is now asserted to parse as a real CLI command. Nothing previously verified that a tool's subcommand name or flags existed, so a typo reached agents at runtime instead of failing the suite. Closes pippin-9urs.

### Fixed

- [bug] Gmail-family accounts no longer report an empty inbox. `mail list`/`search`/`activity` returned `status: ok` with zero rows for `INBOX`, `Important`, `Starred` and every custom label on Gmail accounts, because Mail's Envelope Index stores those as label *views* over `[Gmail]/All Mail` rather than as mailboxes: 5,422 real inbox messages across three accounts were invisible, and an unreachable inbox was indistinguishable from an empty one. Label membership is now read from the index's `labels` table, so Gmail inboxes and labels list, search, and show activity at full fast-path speed (176 ms vs 1.3 s via the fallback) with ids naming the requested mailbox. Closes pippin-z0f6.

## [0.37.0] - 2026-07-31

### Added

- [feat] Agent envelopes now carry `partial: true` (omitted when complete) whenever a scan soft-timed-out or under-reached, so a timed-out empty `mail search`/`list`/`activity` is machine-distinguishable from a genuine zero-match, previously both returned the identical `{"data": []}` shape. Closes pippin-1son.
- [feat] When the Envelope Index fast path fails and a mail scan silently falls back to the slow JXA path (seconds instead of milliseconds), the reason now surfaces as a `warnings` entry in agent mode (stderr `Warning:` in text/json): e.g. missing Full Disk Access or an unreadable index no longer look like Mail being slow. Closes pippin-1son.
- [feat] Mail soft-timeout hints now list the configured account names inline (from the on-disk accounts cache, zero Apple Events), so "narrow with --account" is actionable without a follow-up `mail accounts` call. Closes pippin-1son.
- [feat] `mail search --body` hits matched via the body now return a `bodyPreview` snippet: the body was already fetched for the match test and was previously discarded (`body: null`), forcing a `mail show` round-trip per hit. Closes pippin-1son.
- [feat] `mail search --preview N` (and a `preview` param on the `mail_search` MCP tool) inlines a body snippet on every hit via the cache-first batch assembly used by `mail list --preview` (cached body > body-match snippet > opt-in index summary > one batched fetch, write-through cache). Closes pippin-1son.
- [feat] `mail show` accepts multiple message IDs: bodies for cache misses are fetched in ONE batched Mail pass and the output becomes an array (single-ID calls keep the original single-object shape). The `mail_show` MCP tool gains a `messageIds` array param. Closes pippin-1son.

### Changed

- [feat] `mail_activity` MCP tool now defaults to `preview: 0` (metadata-only, sub-second via the Envelope Index) instead of 200 (~30-40s of per-message body fetches); pass `preview > 0` explicitly for snippets. The CLI `mail activity` default is unchanged (200). Closes pippin-1son.

### Documentation

- [docs] Gotcha docs updated for pippin-1son: envelope `partial` field + `extraWarnings` emit path and the "MCP schema `default:` is advisory" trap (docs/gotchas/mcp.md); fast-path fallback no longer silent (docs/gotchas/envelope-index.md); measured pippin-17rq result: concurrent osascripts into Mail.app parallelize (concurrent ≈ max, not sum) but per-account fan-out isn't worth building (docs/gotchas/jxa.md).

## [0.36.1] - 2026-07-28

### Added

- [feat] `mail verify` now parses the message's raw RFC822 source into a full auth chain (`authChain` in agent/JSON output; a summary block in text output): every Received hop, every Authentication-Results instance, ARC set, and DKIM signatures: sets the flat last-wins header dict destroyed. Failures found in ANY chain instance (including ARC-Authentication-Results) and a broken ARC chain (`cv=fail`) now count toward the SUSPICIOUS verdict. Degrades gracefully (chain omitted) when Mail can't produce the source. Closes pippin-fwa.
- [feat] `mail list`/`search`/`activity` now surface `headerAnomalies` for messages whose headers are already cached from a prior `mail show`/preview fetch: stateless checks plus a compare-only baseline check, at zero Apple-Event cost (uncached rows stay unflagged; the baseline store is never mutated from scan paths). Text list tables mark flagged rows with `⚠` on the subject. Closes pippin-fwa.
- [feat] Opt-in `mail.previewFromIndex` config key: `mail list --preview`/`mail activity` fill snippets from the Envelope Index `summaries` table (Mail's own preview text) where available, skipping the JXA body fetch for those messages entirely; messages without a summary row (~3 in 4) still use the batch body fetch. OFF by default: the summary is Mail's semantic snippet, not the body's first N chars, and summary-served previews bypass the body-cache write-through. Closes pippin-521.

## [0.36.0] - 2026-07-28

### Added

- [feat] Per-sender header baselining (pippin-0pk phase 2): `mail show` now also flags deviations from the sender's OWN history: DKIM signing domain/selector, Message-ID domain, Date TZ offset, and SPF/DKIM/DMARC results are fingerprinted into `~/.config/pippin/mail-baseline.db` on every read, and a value diverging from an invariant baseline (≥3 prior messages) adds a `headerAnomalies` warning. Catches what absolute rules can't: the 2026-07-27 phish passed every auth check but diverged on TZ offset (-0500 vs the contact's invariant -0400). New `mail verify <id>` command + `mail_verify` MCP tool report the full per-dimension baseline comparison with a verdict. Closes pippin-ml9 (deep raw-source auth-chain parse and list/search surfacing remain follow-ons).

- [feat] `mail show` now surfaces structural header anomalies in a `headerAnomalies` field (agent/JSON) and a `⚠ Anomalies` card line (text): Reply-To on a different domain than the sender, hidden recipients (undisclosed-recipients / Bcc delivery), and explicit SPF/DKIM/DMARC failures. Auth passes never suppress a warning: a compromised account signs its phish with valid DKIM (real 2026-07-27 incident). Flows to the `mail_show` MCP tool automatically. Closes pippin-0pk (stateless checks; per-contact baselining tracked separately).

### Changed

- [build] `make test` XCTest preflight now probes the SDK platform dir directly (the `xcrun --find xctest` probe gave false results under Command Line Tools) and falls back to any `/Applications/Xcode*.app` (e.g. `Xcode-beta.app`), not just `Xcode.app`; `make ci` routes through `make test` so the release gate gets the same preflight. Closes pippin-eby.

### Documentation

- [docs] README documents `mail verify` and the `headerAnomalies` phishing signals surfaced by `mail show`; its MCP tool count is corrected to 48.

## [0.35.0] - 2026-07-25

### Changed

- [refactor] Repo-wide over-engineering cleanup (ponytail audit): removed never-written REPL session-context tracking (`shell`'s `context` now shows account + history only; `session.json` drops the always-null mailbox/last-id fields), dead API (`EmbeddingStore.get`/`needsReindex`, `VoiceMemosDB.checkAccess`/`defaultRecordingsDir`, never-thrown `TranscriberError` cases, never-constructed MCP error cases), and deduplicated shared helpers (bridge JSON decode, projected-envelope frame, cache DB open, injection-scanner rule table, redundant ISO8601 formatter options). No behavior change outside the REPL `context` display.
- [ci] Deleted the disabled GitHub `ci.yml`/`release.yml` workflows: superseded by Forgejo Tart CI and the local release procedure since 2026-06; CodeQL and unicode-scan remain on the GitHub mirror.
- [ci] Added the shared-workflows gitleaks full-history secret scan (test fixtures allowlisted); repo sanitized of personal/homelab references ahead of public visibility.

### Documentation

- [docs] README now documents the `openai` provider (any OpenAI-compatible Chat Completions endpoint) alongside Ollama and Claude in the AI Configuration section.
- [docs] Gotcha docs: jxa.md gains the Mail scan-window direction probe invariant (GitHub #23/#24); swift.md gains OpenAI-compat native JSON (`jsonMode`/`response_format`) per-provider behavior and the Qwen thinking-suppression verification notes.

## [0.34.0] - 2026-07-17

### Added

- [feat] BREAKING (envelope v2, `AGENT_SCHEMA_VERSION` 1 → 2): a full-module E2E audit drove four `--format agent` payload-shape changes. `messages list` returns a bare `data:[…]` array (was `data:{excluded_count, conversations}`; the excluded count moved to `warnings`); notes `creationDate`/`modificationDate` renamed `createdAt`/`modifiedAt`; all-day calendar events and date-only reminder due dates serialize as `YYYY-MM-DD` (local day) instead of a misleading UTC instant; memos dates gained `.000Z` fractional seconds. The envelope frame is otherwise identical to v1. Consumers that iterate `messages` `.data.conversations` or read the old notes date keys must adapt. Closes pippin-a2a.
- [feat] `contacts search --phone <number>` finds contacts by phone number: digits-only match with a last-10-digit fallback (a bare 10-digit query matches a stored `+1…` number), reusing the same normalization as mail/messages contact resolution. Exposed as `phone` on the `contacts_search` MCP tool. Closes pippin-wom.
- [feat] `calendar events`/`search`/`conflicts` accept `--after`/`--before` as canonical cross-module aliases for `--from`/`--to` (dates); `calendar search` now takes a positional `<query>` like every other search command (`--query` still works). Closes pippin-xoi.
- [feat] `messages show`/`search` now include attachment metadata (`attachments: [{filename, mime_type}]`) on message rows, so attachment-only messages are no longer empty; `memos list`/`info` surface `hasTranscript` and `isEvicted`, and `memos info` returns the cached transcript text. Closes pippin-4ke, pippin-wom.
- [perf] `mail list`/`search`/`activity` now read Mail's on-disk Envelope Index SQLite directly for metadata (~1000x: cross-account list 360 ms vs a 60 s JXA budget, search 74 ms vs 45 to 95 s, warm activity 90 ms), and search scans the FULL index, finding old matches the JXA newest-N window physically cannot reach. Message ids are unchanged (`account||mailbox||id`: Mail's AppleScript id IS the index ROWID), so `show`/`mark`/`move` and the body cache work identically across paths. Requires Full Disk Access; without it (or on an unknown macOS schema version) every command falls back to the JXA path silently: zero regression for Automation-only setups. `pippin doctor` reports fast-path availability; disable via `mail.fastPath: false` in config or `PIPPIN_MAIL_FASTPATH=0`. Bodies, previews-on-cache-miss, and all writes stay on JXA. Closes pippin-60x.

- [feat] `mail search --from <sender>` filters results by sender address/name substring, mirroring the existing `--to` recipient filter: no more imprecise positional-query matching for sender searches. Exposed as `from` on the `mail_search` MCP tool. Closes GitHub #21.
- [feat] `mail list --after/--before` date filters, matching `mail search`'s existing flags, so a date-bounded listing no longer requires going through search. Applied on the cached `--preview` path too. Exposed on the `mail_list` MCP tool. Closes GitHub #25.
- [feat] `notes create`/`notes edit` gained an `--html` flag to pass raw HTML through to the note body unconverted (for callers that already produce Notes-style HTML). Closes GitHub #26.
- [feat] New `notes_create` and `notes_edit` MCP tools (with `html`, `folder`, `append` args) give MCP clients the note write surface the CLI already had, previously the notes MCP surface was read-only. Tool count 45 → 47. Closes pippin-6k7.
- [feat] Numbered `--page N` pagination now works on every list command (`calendar events`/`upcoming`, `reminders list`, `notes list`, `memos list`, `contacts search`), not just `mail`: it's now a field of the shared `--cursor`/`--page-size` option group, computing the offset as `(N-1)*page-size`. A `--cursor` still wins when both are given. BREAKING for `mail`: `mail list`/`search --page N` previously returned a flat `data:[…]` array; it now switches to the cursor response shape `data:{items, next_cursor}` like the other paginated flags (a plain `mail list` with no pagination flag is unchanged). `--page` range (≥1) is now validated at request time rather than parse time. Closes pippin-77t.
- [feat] `pippin templates …` is now a top-level command (still also reachable as `pippin memos templates …`): summarization templates aren't memo-specific. Closes pippin-77t.

### Fixed

- [bug] Not-found errors on JXA-backed bridges are now typed: `notes show`/`edit`/`delete` and `mail show`/`mark`/`move`/`attachments` on a missing item return `note_not_found`/`message_not_found` (exit 3) instead of a generic `script_failed` (exit 5), and mail drops the raw doubled "Error: Error: … (-2700)" JXA dump for a clean message. Closes pippin-83x.
- [bug] `calendar events --calendar-name` misses now exit 3 (`calendar_not_found`) and ambiguous matches exit 2 (`invalid_calendar_name`) instead of the generic exit 5, on both the CLI and the in-process MCP path; an exact case-insensitive name is preferred over substring, so a calendar named "Family" is reachable when "Family Calendar" also exists. Closes pippin-xoi.
- [bug] `mail list/search/activity --account <unknown>` now fail with `account_not_found` (exit 3) listing the real account names, instead of an empty-ok result indistinguishable from an empty mailbox: identical on the Envelope Index fast path and JXA. `mail list`/`search` also reject `--limit 0` (previously silently returned one message). Closes pippin-1qw.
- [bug] `messages list`/`show`/`search` no longer surface tapback reactions ("Loved …", "Liked …") as ordinary messages: previews, unread counts, threads, and search all skip them; `messages show` reports the conversation's real unread count instead of a hardcoded 0. Closes pippin-4ke.
- [bug] Error-mode `--format agent` envelopes now report the true `duration_ms` instead of always 0 (the top-level error path had no start time to measure from). Closes pippin-83x.
- [bug] A bogus `--provider` now fails as a usage/config error (exit 2) rather than a retryable `network_error` (exit 5); an OpenAI-compatible model-not-found (HTTP 404) surfaces as a typed `model_not_found` with a "set ai.openai.model / curl …/models" remediation, mirroring the Ollama path, instead of a raw `api_error`. Closes pippin-83x.
- [bug] memos `filePath` is now the resolved absolute path to the recording instead of the bare database filename. Closes pippin-wom.
- [bug] `calendar events` and `calendar conflicts` no longer silently drop events on wide date ranges. `EKEventStore.predicateForEvents` returns incomplete results for windows spanning more than a few years: non-recurring and weekly/daily-recurring events vanished first, with no error or `timedOut` warning, leaving only some yearly-recurring events at the widest ranges. Both commands now split the requested range into ≤366-day chunks internally and merge the results, deduping recurring occurrences at chunk boundaries. Closes pippin-5nj.
- [bug] `notes create`/`notes edit --body` no longer collapse all formatting: plain-text bodies are now converted to Notes-style HTML (`&<>` escaped, lines wrapped in `<div>`, blank lines as `<div><br></div>`) before assignment to `note.body`, which Notes.app renders as HTML, previously every newline flattened to a space. Closes GitHub #26.
- [bug] Mail scan windows (`mail list`, `mail search`, `mail activity`) no longer assume `mailbox.messages()` is index-ordered oldest-first. Each script now probes the collection's actual direction (two cheap `dateSent()` reads) and walks the true newest-N window newest→oldest: on accounts where the assumption was inverted, `mail activity` returned the oldest mail first (GitHub #24) and date-filtered searches over large mailboxes returned empty (part of GitHub #23).
- [bug] `mail search --body` date filters now bound the scan instead of merely filtering results: `--after` early-breaks once the walk passes the cutoff (everything further is older), and `--before` binary-searches `dateSent()` probes (no body fetches) to shift the scan window into the requested range instead of pinning it to the newest 500. A `windowsShifted` count surfaces in `--verbose`. Closes GitHub #23, #24.
- [bug] Ollama model-not-found (HTTP 404) now surfaces as a typed error with remediation: `ollama pull <model>`, the `ai.ollama.model` config key, and the models actually available on the server (fetched best-effort from `/api/tags`), instead of a bare "API error 404". Applies to every Ollama consumer (`do`, `memos summarize`, `actions extract`, mail triage). Closes GitHub #22.
- [bug] `OllamaEmbeddingProvider` (mail semantic-search embeddings) now throws the same typed model-not-found error with `ollama pull` remediation as the completion provider, instead of a generic "HTTP 404": parity with the GitHub #22 fix. Closes pippin-050.
- [bug] `mail list --before <date>` now emits a "scan window did not reach <date>" advisory when an empty result is caused by the newest-N scan window bottoming out before reaching the cutoff (rather than a genuine no-match). The hint names how far back the scan actually got and suggests a larger `--limit` or `mail search --before`, so an empty result is no longer ambiguous. `--after` is exempt (newest-first scanning makes an empty `--after` a true no-match). Closes pippin-xz6.
- [bug] Contacts commands no longer hang indefinitely in non-interactive contexts (MCP server, background agents) when Contacts permission is undetermined: the contactsd XPC connection can block forever instead of failing there. `ContactsBridge` now fails fast with `access_denied` when no user can answer the prompt, matching Calendar/Reminders' existing pippin-0vr behavior; interactive first-use prompting is unchanged.
- [bug] `notes delete` now actually removes a note from `notes list`/`show`/`search`. Apple Notes' `delete` only moves a note to the "Recently Deleted" folder (there is no scriptable hard-delete), but Pippin enumerated every folder including trash, so a "deleted" note still resolved and still listed. The Recently Deleted folder is now excluded from list/show/search (and from `notes folders`); the note stays in trash and auto-purges after 30 days, exactly like the Notes UI. Closes pippin-cxd.
- [bug] The full `swift test` suite runs again: `CLIIntegrationTests`/`JobE2ETests` located the built binary by invoking a nested `swift build` that deadlocked on (or crashed against) the SwiftPM workspace lock held by the outer `swift test`, and a bare `ContactResolutionOptions()` init in a test fatalError'd the whole test binary on ArgumentParser property access, hiding every later suite. Binaries are now located lock-free via the xctest bundle's products dir (override: `PIPPIN_TEST_BINARY`), and the test constructs options via the parser. Closes pippin-eai.

### Changed

- [perf] `notes list`/`search` no longer fetch each note's HTML body or resolve the folder container twice per note (search also reuses the reads from its match test), dropping a large-vault `notes list` from ~14 s / 560 MB peak RSS to metadata speed. The agent/JSON list output is now body-less (`plainText` only; use `notes show <id>` for HTML) and honors the soft-timeout partial-results warning in every format. Closes pippin-jum.
- [perf] `pippin status` reads per-account mailbox counts from the Envelope Index in one SQLite scan (fast path, with silent per-account JXA fallback) instead of N serial Apple Events, cutting the dominant cost of a `status` call when Full Disk Access is available. Closes pippin-je1.
- [docs] `mail` `--limit` help documents the 500-row cap; `mail activity` help and the `mail_activity` MCP tool description note that the default `--preview 200` costs ~30 to 40 s (per-message body fetch) versus sub-second `--preview 0`. The `64` argument-parse exit code is now documented in `agent-info` and `docs/mcp-server.md`; README tool count corrected 45 → 47 and the `audio`/`browser` examples now show they need `PIPPIN_EXPERIMENTAL=1`. Closes pippin-1qw.
- [perf] `messages list` resolves each conversation's last-message preview with one indexed seek plus a primary-key join instead of two separate correlated subqueries that each re-found the same row to pull `text` and `attributedBody` independently; the `MAX`/`GROUP BY` collapse out too. No behavior change. Closes pippin-77t.
- [perf] `pippin do` runs its planner call off the cooperative thread pool (`detachBlocking`), matching the execution loop: a slow/blocking provider request during planning no longer ties up a cooperative thread. Closes pippin-77t.
- [test] `scripts/e2e-smoke.sh` gained an `mcp-server` stdio smoke (initialize → tools/list → read tools/call → unknown-tool `-32601`), typed not-found/usage exit-code assertions, an error-envelope `duration_ms > 0` check, and body-less-notes-list / no-tapback-messages regression checks. Closes pippin-c6r.
- [perf] Contact name resolution now caches the address-book index (GRDB, `~/.config/pippin/contact-index.db`) keyed on `CNContactStore.currentHistoryToken`: the full `CNContactStore` enumeration only re-runs when contacts actually changed, instead of once per `mail`/`messages` command. Fan-out workflows (morning briefing) drop their N+1 enumerations; partial (timed-out) enumerations are never cached. Closes pippin-wi9.
- [perf] `pippin mcp-server` now dispatches the 12 read-only EventKit/Contacts tools (calendar_*, reminders_ reads, contacts_search/show) in-process instead of spawning a `pippin` child per call: same envelope-v1 output byte-for-byte, minus a process spawn and cold-store init per call. JXA-backed and write tools stay on the child path for subprocess isolation. `PIPPIN_MCP=1` budget clamps now apply in-process too. Closes pippin-dd3.
- [build] Pinned swiftformat lint behavior with a committed `.swiftformat` (disables rules newer releases enable by default) and reformatted the drift that accumulated while the lint gate was silently skipped (swiftformat missing post-wipe, `make lint` falls back to a no-op). Whitespace/brace-level only.
- [build] `make lint` now fails loudly (exit 1) when swiftformat isn't installed instead of silently no-opping: a missing formatter can no longer let format drift pass the `make ci` gate unnoticed. Closes pippin-9j4.
- [build] `make install` now signs `~/.local/bin/pippin` with a stable code-signing identity, falling back to the everyday **Apple Development** cert when no Developer ID Application cert is present (`scripts/sign.sh`). This gives a content-independent Designated Requirement (`identifier + team`), so a TCC permission grant given once survives rebuilds instead of orphaning on every `make install` (ad-hoc signatures key TCC on the ever-changing CDHash). Closes pippin-ink.

### Documentation

- [docs] README now advises pairing `mail search --from`/`--body` with `--account` (or a date filter) on large multi-account mailboxes: an unscoped cross-account scan can hit the soft timeout and return partial/empty results. Documents the existing honest-timeout behavior. Closes pippin-kgt.
- [docs] README's code-signing persistence note now spells out the identity tiers: a **Developer ID Application** cert (team-based requirement, survives cert renewal) is preferred over an **Apple Development** cert (leaf-pinned, resets grants on renewal), both over ad-hoc, plus the one-time `pippin permissions` re-grant needed after any identity switch. Refreshed the `graphify-out/` knowledge graph (5854 nodes) for the session's code changes.

## [0.33.0] - 2026-06-12

### Added

- [feat] AI provider calls (Ollama / Claude / OpenAI-compatible) now retry transient failures, HTTP 429 + 5xx and connection-level network blips, up to twice with short backoff, instead of failing on the first hiccup. Retries share the original request's time budget (so total wall-clock stays under the MCP 60s child cap) and each attempt gets the remaining budget as its timeout; timeouts and non-transient errors (4xx, bad API key, unreachable server, unparseable body) are never retried. Closes pippin-cfg.
- [feat] The JSON-extraction AI features (`actions extract`, `do`, mail triage / data-extract / injection-scan, calendar & reminders `smart-create`) now request **native JSON output** where the backend supports it: Ollama gets `format: "json"` (on by default: safe for the default `gemma4`), and the OpenAI-compatible path sends `response_format: {"type":"json_object"}` only when you opt in via the new `ai.openai.structuredOutputs: true` config key **and** the prompt mentions "json" (OpenAI 400s otherwise). The opt-in defaults OFF because `response_format` support varies across OpenAI-compatible servers (older vLLM/llama.cpp and similar local servers): enable it only against a backend you've verified. Claude is unchanged (no native JSON mode; the existing prompt-based extraction + fence-stripping already handle it). Closes pippin-us2.
- [feat] New `resolveContacts` config key (top-level in `~/.config/pippin/config.json`) sets a global default for Apple Contacts name resolution on `mail`/`messages` output. Set it to `false` to skip the per-command address-book enumeration everywhere: useful for fan-out callers like the morning briefing (which runs `mail list` per account + `messages list`) that would otherwise pay an N+1 `CNContactStore` enumeration per command. A new per-command `--contacts` flag force-enables resolution over a disabling config; precedence is `--no-contacts`/`--contacts` flag > `resolveContacts` config > built-in default (ON, unchanged). Closes pippin-1jm.

### Fixed

- [bug] `messages search` now surfaces a `scan_truncated` flag (plus `scanned_attributed_cap`) in the agent envelope, so a rich-text-only message older than the most-recent 1500 scanned isn't mistaken for "no match", when `scan_truncated` is true, an empty/partial result is not authoritative. Fields are additive (non-breaking). Closes pippin-wve.
- [bug] `--fields` now projects on **every** command that emits structured output, not just the list/search commands that wired it explicitly. It was accepted everywhere (it lives in the shared `OutputOptions`) but silently ignored at direct-`printAgent` sites like `mail accounts`, `mail mailboxes`, `reminders lists`, `contacts groups`, `calendar list`, `job list`, and `agent-info`. `OutputOptions.printAgent`/`emit` now default the projection list to the parsed `--fields`, so `pippin agent-info --format agent --fields version` returns just `{version}` instead of the full payload. Closes pippin-sq6.

### Changed

- [refactor] De-duplicated two sets of byte-identical code (from `/ponytail-audit`, no behavior change): the six per-bridge `*ActionResult` structs (Mail/Notes/Reminders/Calendar/Contacts/Memos: all `{success, action, details}`) collapse into one `BridgeActionResult`, and the three copies of the JXA-escaping `jsEscape`/`jsEscapeOptional` helpers become shared free functions in `Scripting/JSEscape.swift`. Agent JSON output is unchanged (same fields). Net −71 lines. Closes pippin-c7f.
- [refactor] The `--no-contacts` / `--contacts` flags are now declared once in a shared `ContactResolutionOptions` group (mirroring `OutputOptions`/`PaginationOptions`) instead of being copy-pasted across all six `mail`/`messages` subcommands, and the resolution-precedence rule now lives with them. No behavior change: the flags parse identically; their `--help` text is now a single consistent line ("…resolve handles to Apple Contacts names"). Closes pippin-wyn.

### Documentation

- [docs] Documented the phone-number matching heuristic: handles are matched on digits only with a last-10-digit fallback (drops a leading country code), so two numbers sharing the same last 10 digits collide: resolved first-write-wins and shown as a confident contact name with no fuzzy-match signal. README § Contact Name Resolution. Closes pippin-1jm.

## [0.32.1] - 2026-06-10

### Added

- [feat] New MCP tool `actions_extract` surfaces `pippin actions extract` to agents: scan recent Sent mail and recently-modified Notes for commitments you made and emit draft reminders with confidence scores (or, with `create=true`, create them in a list). The AI extraction pass is now budget-aware (`BatchBudget`): under MCP it's bounded to ~50s and returns partial results with a `timedOut` warning instead of being SIGKILLed at the 60s child cap, so a large scan degrades gracefully rather than failing. CLI behavior is unchanged (unbounded, fail-fast on a malformed AI response). Closes pippin-hzg.

### Fixed

- [bug] Calendar event fetches are now bounded by a 15s wall-clock cap and surface a partial-results advisory, closing the last bridge that could hang indefinitely. `store.events(matching:)` is synchronous and could block forever on a wedged EventKit store; `calendar events/today/remaining/upcoming/agenda/search/conflicts` (and the digest's calendar section + smart-create conflict check) now run it on a bounded worker and, on timeout, return what they have plus a `Warning:` line (text/json) or envelope `warnings` entry (agent), matching the Reminders/Notes/Contacts/Mail soft-timeout pattern. Closes pippin-mgg.
- [bug] Mail/Notes/Messages automation commands now fast-fail with `access_denied` (exit 4) instead of blocking to the soft-timeout when Pippin isn't authorized to control the app via Automation. After Pippin disclaims TCC responsibility it runs Apple Events under its own identity, so an un-granted MCP/background call previously hung ~22s per command (CLIIntegrationTests jumped 5s→94s). Pippin now pre-checks `AEDeterminePermissionToAutomateTarget` before launching `osascript`: denied (or undetermined-and-unpromptable) returns immediately with a remediation pointing at the Automation pane, while an interactive terminal still surfaces the OS prompt on first call (self-healing). Closes pippin-qjf.

## [0.32.0] - 2026-06-09

### Added

- [feat] Messages and Mail now tie senders to Apple Contacts automatically. `messages list/show/search` populate `from_display_name` and participant `display_name` from Contacts (a 1:1 thread now shows the contact's name instead of a bare phone number), and `mail list/search/activity/show` add a `fromContact` field with the sender's Contacts name. Resolution uses a one-pass Contacts reverse index (phone numbers normalized to digits + last-10 so E.164 handles match free-form stored numbers; emails matched case-insensitively, unwrapping `Name <addr>` headers). Best-effort: silently skipped when Contacts isn't authorized, never prompting or failing the command. Opt out per command with `--no-contacts`. Closes pippin-2nv.

### Changed

- [build] `make install` now removes the target binary before copying. Overwriting a signed binary in place reused its inode and left macOS AMFI's cached code signature stale, SIGKILLing the next launch ("Killed: 9") despite an on-disk-valid signature; a fresh inode avoids it.

### Fixed

- [bug] `messages show`/`messages search` now return message body text. Modern macOS leaves the `message.text` column NULL and stores the body in `attributedBody` as a typedstream (NSArchiver) blob, which Pippin wasn't decoding, so `messages show` returned metadata with no text and `search` couldn't match recent messages. Pippin now decodes `attributedBody` (via `NSUnarchiver` in a crash-safe ObjC shim) when `text` is empty, and `search` decode-scans recent attributedBody-only messages. Conversation last-message previews are decoded too. Closes pippin-cc1.

## [0.31.0] - 2026-06-09

### Changed

- [feat] **Pippin now runs as its own macOS TCC "responsible process."** At startup it re-execs itself disclaimed (via `responsibility_spawnattrs_setdisclaim`), so Reminders/Calendar/Contacts/Automation consent keys on Pippin's own signed identity instead of whichever app launched it (Terminal, an agent gateway, launchd). This fixes agent/background callers being denied even though the same binary worked from a terminal: grant Pippin **once** (interactively, `pippin permissions`) and it works under every launcher. **One-time migration:** because grants now attach to Pippin's identity, existing permissions must be re-granted once after upgrading: run `pippin permissions` from a terminal and approve the prompts. Opt out with `PIPPIN_NO_DISCLAIM=1`. Closes pippin-0vr.

### Fixed

- [bug] Reminders/Calendar commands no longer hang when access is `not_determined` in a non-interactive/background context: Pippin only blocks on the TCC prompt when a user can actually answer it (interactive TTY, not MCP), otherwise it fails fast with `access_denied` + remediation. (pippin-0vr)

## [0.30.0] - 2026-06-08

### Added

- [feat] `--fields` is now a universal option on every structured command. It was lifted into the shared output option group, so commands that previously lacked field projection (**`mail search`**, **`mail activity`**, and **`calendar search`**) now support `--fields` for projecting JSON/agent output to just the requested keys (e.g. `pippin mail search invoice --fields id,subject --format agent`). Existing per-command `--fields` behavior and output formatting are unchanged. Closes pippin-yux.

### Changed

- [refactor] Audio and browser bridges no longer hand-roll the `temporaryDirectory + UUID + defer cleanup` pattern; temp-file lifetime now lives in a shared `withTemporaryFile`/`temporaryFileURL` helper. No user-visible behavior change. Closes pippin-u39.

### Fixed

- [perf] `pippin status` no longer times out on multi-account setups. The dashboard's seven sections (Mail, Calendar, Reminders, Voice Memos, Notes, Contacts, Permissions) were gathered sequentially with no overall deadline, so their times summed: on a multi-account Mail setup the N+1 mailbox enumeration alone could push the total past the 60s MCP `runChild` cap and the whole call was SIGKILLed (works fine with narrow queries). The sections now run concurrently (total cost ≈ the single slowest section) under a wall-clock budget (50s under MCP, unbounded in CLI); a section that exceeds the budget is dropped to `nil` and the report's new top-level `timedOut` flag marks the dashboard partial instead of returning nothing. Closes pippin-0nk.

## [0.29.0] - 2026-06-08

### Added

- [build] Stable-identity code signing so macOS TCC permission grants persist across rebuilds/upgrades. SwiftPM ad-hoc/linker-signs by default: the code identity is the CDHash, which changes every build, so TCC orphaned the prior grant on every `make install` / `brew upgrade` (and the two install paths got separate grants). `make install`/`make release` and the Homebrew formula now run `scripts/sign.sh`, which signs with a Developer ID Application identity + a fixed `com.mattwag05.pippin` identifier (guarded: ad-hoc fallback when no identity is present, so CI/other machines still build). `pippin doctor` gained a **Code signing** row reporting whether grants will persist. Notarization is not required for TCC (only for distributing downloaded binaries to other Macs; `PIPPIN_SIGN_HARDENED=1` enables it). Closes pippin-xzu.
- [feat] New `pippin permissions` command + proactive permission priming during `pippin init`, so each app integration's macOS privacy permission is resolved once (interactively) instead of being deferred to "first use", which silently fails when first use is a background agent (e.g. an agent LaunchAgent) that can't show a TCC dialog. Run interactively, `pippin permissions` triggers each promptable prompt up front (EventKit Reminders/Calendar, Contacts, and the Mail/Notes Automation prompt), then reports the status of all seven integrations including the two Full Disk Access ones (Voice Memos, Messages) that have no prompt and must be granted manually. Priming is automatically skipped when nothing can answer a dialog (under MCP, `--format agent|json`, a non-TTY pipe, or `--status`) where it's a pure read-only report (`[{integration, mechanism, state, promptable, detail, remediation?}]`). Re-runnable any time (e.g. after a macOS upgrade or reinstall resets TCC). Closes pippin-uu3, pippin-dkf.
- [build] The Pippin binary now embeds an Info.plist (`__TEXT,__info_plist`) with the EventKit/Contacts/AppleEvents usage-description strings and a stable bundle identifier. Without these, `requestFullAccess*` is unreliable (or crashes) outside an interactive terminal: the root cause behind background launches hitting unexpected/silent permission failures. Closes pippin-1zv.

### Fixed

- [bug] `pippin doctor` now checks **Messages** (Full Disk Access) access, which was previously uncovered, and the Calendar/Reminders/Contacts "not determined" rows now point at `pippin permissions` (the interactive grant) with full remediation instead of the misleading "grant on first use", which is exactly the path that silently fails for background agents. Closes pippin-0jx.

- [bug] The Reminders/Calendar/Contacts permission remediation fix above now also applies in **human (non-agent) CLI mode**, not just `--format agent`. The interactive error path resolved its hint via the code-only catalog lookup, so `pippin reminders create …` with denied access still printed the Voice Memos "Full Disk Access" guidance under the (correct) Reminders error header. Agent and human paths now share one `RemediationCatalog.resolve(for:)` resolver: a regression test asserts they can't diverge again. Closes pippin-oxy.
- [bug] Foreign/bridged errors (`NSError`, `URLError`, `CocoaError`) that reach the agent-mode envelope no longer emit a junk `error.code`. The code was derived by snake-casing `String(describing: error)`, which for these turns the whole error *sentence* into a per-instance string like `error _domain=_n_s_u_r_l_error_domain _code=-1001 "…"` in a field agents/MCP clients branch on. Such errors now collapse to a stable, classifiable `unknown_error` (exit code 5), while the human-readable detail is preserved in `error.message`. Typed Pippin error codes are unchanged. Closes pippin-2tg.
- [bug] Permission-denied errors for **Reminders**, **Calendar**, and **Contacts** now return the correct fix-it guidance. All three (and Voice Memos) derive the same agent error code `access_denied`, and the structured `remediation.human_hint` was looked up purely by that code, so a Reminders/Calendar/Contacts permission failure (e.g. an MCP `reminders_create` call from a background agent) was told to "grant **Full Disk Access** for **Voice Memos**", the wrong System Settings pane and wrong permission entirely. Each error now carries its own permission-specific remediation pointing at the right pane (Privacy & Security > Reminders/Calendars/Contacts), explaining that the grant attaches to the launching app (terminal or MCP/agent client) rather than the Pippin binary, and noting that a background agent that can't show the first-use prompt should run `pippin <area> list` once interactively. The `access_denied` code is unchanged, so exit-code classification and MCP branching are unaffected. The `doctor` Calendar/Reminders/Contacts hints were updated to match. Closes pippin-ci2.

## [0.28.0] - 2026-06-03

### Added

- [feat] Calendar date options now accept a **space** between date and time, not just strict `T`-separated ISO 8601. `calendar create --start '2026-06-04 14:30'` (and `--end`, plus `agenda`/`list`'s `--from`/`--to`) parse the natural `'YYYY-MM-DD HH:MM'` / `'YYYY-MM-DD HH:MM:SS'` forms agents and humans reach for, interpreting them at local time: the same instant as the `T`-separated form. Minute-precision `T` forms (`2026-06-04T14:30`, previously rejected for lacking seconds) now parse too. Strict ISO stays canonical; date-only and timezone-qualified inputs are unchanged. Closes pippin-3gp.

### Changed

- [refactor] `AudioBridge.STTEntry` now carries its mlx-audio argument contract as a typed `STTContract` (`.generate`/`.legacy`) enum, set once by `resolveSTTEntry` where the entry point is chosen. `buildSTTArgs`/`transcribe` branch on `entry.contract` instead of re-deriving it by string-matching the executable path and prefix args at each call site: removing the duplicated string-match and making a future third contract a compile-checked change. No behavior change. Closes pippin-dzf.
- [build] `doctor`'s mlx-audio probe now validates the STT CLI's argument contract, not just that it's importable and responds to `--help`. It captures `mlx_audio.stt.generate --help` and asserts every flag Pippin will actually pass (`--model`, `--audio`, `--output-path`, `--format`) is advertised, failing with a named-flag remediation when one is missing. Previously the probe only checked `--help` exit 0, so a version skew that renamed or dropped a required flag (the class of break behind pippin-8ik) reported all-green while `memos transcribe`/`summarize`/`capture` failed. The expected-flag list is derived from the same `buildSTTArgs` the real invocation uses, so the probe and the call path can't drift. Closes pippin-xua.

### Fixed

- [bug] In `--format agent` mode, argument validation and parse failures (a malformed `--start`, a missing required flag, an unknown flag) now exit `2` (usage / bad input) instead of `5` (tool/bridge failure), so an agent branching on the exit class can tell "fix my arguments and retry" apart from "the tool broke." Outside agent mode, ArgumentParser keeps its own `64` so its formatted usage help is preserved. Closes pippin-3sy.
- [bug] `--format agent` (and therefore every MCP tool call) now surfaces ArgumentParser validation messages instead of an opaque envelope. A malformed flag like `calendar create --start "2026-06-04 12:00"` returned `error.message: "The operation couldn’t be completed. (ArgumentParser.CommandError error 1.)"` in agent mode while default (human) mode showed the actionable "`--start must be in YYYY-MM-DD or ISO 8601 format.`" The agent error path now recovers ArgumentParser's real text via the root command's `message(for:)`, so agents/MCP clients get the same guidance humans do (covers validation errors, missing required args, and unknown flags). Closes pippin-kzi.
- [bug] `notes list` / `notes search` no longer return zero results on large Notes libraries. The newest-first sort materialized each note's `modificationDate` with one Apple Event *per note*: O(n) round-trips that, on a big vault, spent the entire 22s soft-timeout before the sort, so the page came back empty (only `--folder <name>` worked, because that collection was small enough to scan in time). The dates are now bulk-fetched off the collection specifier in a single Apple Event, so the sort loop fires zero Apple Events and the default listing returns a non-empty newest-first prefix that agents can chain `notes show` from. Closes pippin-mo7.

## [0.27.0] - 2026-06-03

### Added

- [feat] Configurable OpenAI-compatible AI backend. A new `openai` provider talks to any OpenAI-compatible Chat Completions endpoint (`POST {baseURL}/chat/completions`): OpenAI, OpenRouter, a self-hosted OpenAI-compatible gateway, vLLM, LM Studio, llama.cpp's server, or Ollama's own `/v1` shim. Configure via `ai.provider: "openai"` + `ai.openai.{baseURL, model, apiKey}` in `~/.config/pippin/config.json`, or per-command with `--provider openai --model <m> --api-key <k>`. The API key is optional (local endpoints that don't authenticate send no `Authorization` header). Lets `memos summarize`/`capture`, `calendar`/`reminders smart-create`, `actions`, `do`, and `mail --ai-assisted` run against any reachable model server instead of being tied to local Ollama. (Mail semantic-search embeddings remain Ollama-only.)

## [0.26.0] - 2026-06-03

### Fixed

- [bug] Voice Memos transcription now works with mlx-audio 0.4.2. `memos transcribe`, `memos summarize`, and `memos capture` previously failed with an opaque `mlx_audio.stt.generate` usage error: Pippin passed the pre-0.4.2 CLI shape (positional audio file, `--format text`, short model alias) but 0.4.2 requires a named `--audio` flag, a `--output-path` (the transcript is written there, not to stdout), `--format json`, and a full Hugging Face model id. Pippin now builds the correct 0.4.2 argument vector, maps the `parakeet` alias to `mlx-community/parakeet-tdt-0.6b-v2`, reads the transcript from the output file, and treats a missing/empty output file as failure (0.4.2 exits 0 even on error). The legacy `mlx_audio.stt` path is preserved for pre-0.4.2 installs. Closes pippin-8ik.

### Added

- [feat] `mail list --preview N` now reads/writes through the local mail body cache (the same `~/.config/pippin/mail-cache.db` used by `mail show`/`mail index`). Previews are assembled in two passes: a cheap metadata-only enumeration, then a single batch osascript that fetches bodies only for cache misses and writes them through. A warm cache skips the expensive per-message `msg.content()` IMAP download entirely; a cold cache adds just one extra metadata pass. Read/unread and all other metadata stay live (only the body preview comes from the cache). Always-on; new `mail list --no-cache` forces live fetches. Closes pippin-8fq. (`mail search --body` remains deferred: tracked as pippin-1wy.)

## [0.25.0] - 2026-06-03

### Added

- [feat] Local mail body cache. `mail show` and `mail index` now read message bodies through a SQLite cache (`~/.config/pippin/mail-cache.db`) keyed by compound id, so the expensive per-message `msg.content()` IMAP download happens once. Repeat reads are ~75× faster (≈1.3s → ≈17ms in local testing) and `mail index` re-runs skip already-fetched bodies. New `mail cache stats|clear|warm` subcommands (`warm` pre-fetches recent bodies; `clear --older-than-days N` prunes) and a `mail show --no-cache` escape hatch. Read/unread state is never cached: `mail list`/`search` stay live. Closes pippin-e6m. (The bulk `list --preview` / `search --body` timeout path fetches bodies inside the JXA loop and needs a separate restructure: tracked as a follow-up.)
- [feat] `mail list` now accepts `--fields` (and the `mail_list` MCP tool a `fields` arg) to project the output to chosen JSON keys, trimming agent token usage. Closes pippin-1k0.
- [feat] `pippin agent-info`: a capability-probe command for orchestrating agents. One call returns Pippin's contract as structured data (envelope v1): version, `schema_version`, output `formats`, the typed `exit_codes` map, `global_flags`, experimental-gate status, MCP `tool_count` (sourced from the tool registry so it can't drift from `mcp-server --list-tools`), and the visible top-level `commands`. Complements `mcp-server --list-tools`. Closes pippin-zgs.
- [feat] Typed process exit codes. On failure `pippin` now sets a distinct exit code derived from the envelope's `error.code` so a calling shell or agent can branch on the failure *class* without parsing JSON: `3` not-found, `4` auth/permission/config, `5` tool/bridge failure (default), `7` timeout/rate-limit, `2` usage/bad-input. Argument-parsing failures keep ArgumentParser's `64`. Applies in `--format agent` mode and to catalogued errors in text/json mode; the MCP server passes the code through verbatim. Documented in SKILL.md and docs/mcp-server.md. Closes pippin-y7y.

### Fixed

- [bug] `--fields` projection now works in `--format agent`, not just `--format json`. It was previously silent in agent mode, the exact format AI agents/MCP clients use, so `notes`/`calendar`/`reminders` list/search calls returned full objects despite `--fields`. Projection now applies inside the envelope's `data` (leaving `v`/`status`/`duration_ms`/`warnings` intact) and preserves `next_cursor` on paginated output. The three duplicated field-filter implementations (ReminderModels/CalendarModels `jsonData`, NotesCommand `filteredNoteDicts`) were consolidated onto one shared `FieldProjection` helper so json- and agent-mode stay in lockstep. Closes pippin-1k0.

## [0.24.3] - 2026-06-03

### Added

- [feat] `reminders list` and `reminders search` now surface a partial-results advisory when the underlying EventKit fetch hits its 15s wall-clock cap (store hang / permission edge). Previously the timeout signal was discarded after a lone stderr line; MCP/agent clients now get a structured `warnings` entry in the envelope (and JSON/text parity), mirroring the Mail/Contacts soft-timeout pattern. `reminders` is also reflected in the `digest` reminders-section warnings. Lighter, ship-now alternative to the still-deferred generic async-timeout helper (pippin-91n). Closes pippin-w3y.

### Changed

- [ci] Bump Node-20 GitHub/Forgejo actions to their Node-24 releases ahead of GitHub's 2026-06-16 forced-migration / 2026-09-16 removal deadline: `actions/checkout` v4→v5.0.1, `softprops/action-gh-release` v2.5.0→v3.0.0, `actions/cache` v4.3.0→v5.0.5 (all re-pinned to full SHAs). `maxim-lobanov/setup-xcode` v1.7.0 and `github/codeql-action` v4.35.3 already run on Node 24, so they're unchanged. Closes pippin-e3x.

## [0.24.2] - 2026-06-02

### Fixed

- [bug] Make `JobStoreTests.testJobIdGeneratesUniqueValues` deterministic. It generated 100 job IDs within a single millisecond and asserted uniqueness on the 20-bit random suffix, flaking ~0.5% of runs on a birthday collision. The test now spaces generations past the 1 ms boundary (exercising the timestamp prefix that makes real spawns unique) and adds a constant-suffix guard. No change to `JobId.generate()`. Closes pippin-84q.

## [0.24.1] - 2026-06-02

### Documentation

- [docs] Refresh `SKILL.md` to current state: bump to 0.24.0, document the `messages`, `digest`, `actions`, `job`, `do`, `batch`, and `mcp-server` command groups, mark `audio`/`browser` as experimental (`PIPPIN_EXPERIMENTAL=1`), fix `completions` to positional-arg syntax, and replace the pre-envelope agent-output examples with envelope v1 + pagination guidance.
- [docs] Add a graphify knowledge graph under `graphify-out/` for repo onboarding and register `/graphify` for the various coding agents used on this repo.
- [docs] Repo-wide doc drift sweep: fix `reminders list`/`create` (`--list` takes an ID, title is positional) and `calendar events --calendar-name` examples in `README.md`; rewrite the stale `.github/copilot-instructions.md` (was v0.1.0 / 5 subcommands / wrong deps); remove the dead SwiftLint section and correct the `.forgejo` "retired" note in `docs/gotchas/build.md`; fix the release skill's "wait for CI" step (GitHub CI is disabled: gate is local `make ci`); correct the `gastownhall/beads` URL and CHANGELOG pointer in `docs/ROADMAP.md`; fix the single-account `--body` search timeout (75s) and add the MCP-clamp note in `TIMEOUT_ANALYSIS.md`; de-hardcode stale test counts.
- [docs] Reduce `AGENTS.md` to a thin pointer to `CLAUDE.md` (the single source of truth).
- [build] Untrack the stray repo-root `issues.jsonl` (accidental early commit; gitignored, no longer regenerated since `export.auto: false`).
- [ci] Bring the Forgejo workflows into parity with GitHub: add the detach-blocking lint to `.forgejo/workflows/ci.yaml`, and fix `release.yaml` to use the self-hosted `macos` runner label (was `macos-15`) with a SHA-pinned checkout.
- [ci] Remove the GitHub Copilot automatic CI-troubleshooting workflow (`.github/workflows/copilot-ci-fix.yml`), no longer in use, and strip its references from `CLAUDE.md` / `copilot-instructions.md`. The Copilot coding agent (manual `@copilot`) and its `copilot-setup-steps.yml` env remain.

## [0.24.0] - 2026-06-02

### Added

- [feat] `detachBlocking` helper (`pippin/DetachBlocking.swift`): single-purpose wrapper that hops sync, thread-blocking work to a detached `Task` so async commands no longer stall the cooperative pool when invoking subprocess waits, `DispatchSemaphore.wait`, or `sendSynchronousRequest`. Throwing and non-throwing overloads. Documented at `docs/gotchas/swift.md` § Cooperative-thread blocking.
- [feat] `pippin doctor --latency`: opt-in Mail bridge latency probes (list/activity/search) with classifyLatency thresholds (<20s ok, 20 to 55s warn, ≥55s fail with remediation hint). Self-bounded inside the bridge (softTimeoutMs=20000) so the whole `--latency` pass is bounded around 60s. Closes pippin-11e.
- [feat] `pippin doctor`: Ollama check now also verifies the configured model is actually pulled (`/api/tags` lookup with base-name fuzzy match). When missing, the failure detail names the model and the remediation lists `ollama pull <model>` plus a sample of what's available so the user can pick. Closes pippin-n5p.
- [feat] `NotesBridge.countNotes(folder:)`: single-Apple-Event count helper for dashboards/digests that need `noteCount` without iterating bodies. Adopted by `StatusCommand.gatherNotesStatus`. Closes pippin-9s6.
- [feat] `BatchBudget` (`pippin/BatchBudget.swift`): wall-clock budget for parallel batch operations. `forCurrentContext()` picks 50s under MCP (PIPPIN_MCP=1) and unlimited in CLI. Wired into `memos export --all --transcribe` and `memos transcribe --all` so MCP clients see a partial-results warning instead of mid-batch SIGKILL. Closes pippin-55e.
- [feat] `pippin/AIProvider/AIProvider.swift`: `isMCPContext()` / `aiRequestTimeoutSeconds()` helpers. `OllamaProvider` runs a 2s `GET /api/version` preflight before completion calls; failures surface as new `AIProviderError.providerUnreachable` with a "start it with `ollama serve`" hint. Both providers shorten the request budget to 50s under MCP (vs 120s CLI) so the JSON-RPC client sees a typed AI error rather than the runChild SIGKILL. Closes pippin-5et.
- [feat] `MCPServerRuntime.runChild` sets `PIPPIN_MCP=1` in child env so AI providers and `BatchBudget` can detect MCP context.
- [feat] `StatusReport.NotesStatus.timedOut`: new optional field (defaults to false; backward-compat init) populated from `listFolders` + `listNotes` outcomes. Text mode appends "(partial: Notes scan timed out)". Closes pippin-53p.
- [feat] `pippin notes list` native offset pushdown for deep pagination: `buildListScript`/`listNotes` take an `offset` so `--page-size`/`--cursor` walks past the old 500-note ceiling without re-fetching from the top (mirrors the MailCommand pushdown path). Closes pippin-m3y.
- [feat] `pippin doctor --latency` fourth probe: a Mail.app ready-poll latency probe (`MailBridge.probeReady()`, runs `jsMailReadyPoll` only, no mailbox scan) wired as the first probe, so a slow Mail.app startup/sync is distinguishable from a slow query. Closes pippin-11e.
- [test] 26 new tests across `DetachBlocking`, `BatchBudget`, `DoctorTests` (latency classifier + Ollama model matcher), `AIProviderTests` (preflight + MCP context), `NotesBridgeSoftTimeoutTests` (pre-sort budget check + countNotes script shape), `StatusCommandTests` (Notes timedOut Codable). DoctorTests caches `runAllChecks()` once per suite: full suite wall time 22s → 19s. Test count 1632 → 1658.

### Fixed

- [bug] Async commands no longer stall the Swift 6 cooperative thread pool. Wrapped sync blocking work in `detachBlocking` at the async boundary across DoctorCommand, InitCommand, AudioCommand (4 sites), MailCommand semantic-search paths, StatusCommand, BrowserCommand (8 sites) + BrowserRetry, SummarizeCommand, MemosCaptureCommand, ActionsCommand, CalendarCommand smart-create + briefing, RemindersCommand smart-create, MailCommand list --summarize / show --sanitize. Closes pippin-3re, pippin-f1n, pippin-ka7, pippin-zwn, pippin-8l6.
- [bug] `NotesBridge.buildListScript` / `buildSearchScript`: large vaults could spend the entire 22s soft-cap budget on `app.notes()` and the modificationDate-comparing sort alone, busting the ScriptRunner 30s hard cap before the loop ran. Now skips the sort when over budget and emits unsorted notes (capped to limit) with `timedOut=true`. ScriptRunner default 30→35s on read-only Notes paths. Closes pippin-4as.
- [bug] `AudioConverter.swift`: silenced Swift 6.3 Sendable warnings via `@preconcurrency import AVFoundation` and `nonisolated(unsafe) var fed` (the converter callback runs synchronously). Closes pippin-srt.
- [bug] `runConcurrently<Input, Output>` now requires `Input: Sendable, Output: Sendable` so the `@Sendable` closure capture is well-typed. All callers already pass Sendable types. Closes pippin-69y.
- [bug] `MailBridge.timedOut` and `NotesBridge.timedOut` no longer silently dropped by callers that need the signal. `DigestCommand` notes section + `MailAICommand` index/triage + `StatusReport.NotesStatus` now surface partial-results warnings. Closes pippin-6tg, pippin-53p.
- [bug] `MessagesCommand.swift`: removed five `try?` wrappers around the non-throwing `MessagesAuditLog.record`. Adjacent `StatusCommand.swift` cleanup: dropped dead `?? ""` on non-optional `account.email`, replaced four deprecated `EKAuthorizationStatus.authorized` comparisons with `.fullAccess` (we target macOS 15+). Closes pippin-7xn.
- [perf] `pippin status` no longer hangs ~84s on Notes count: `gatherNotesStatus` switched from `listNotes(limit: 500)` (which iterates every note's body+plainText) to the new `NotesBridge.countNotes()` single Apple Event. End-to-end status duration on a 440-note vault: 84s → 12.8s. Closes pippin-9s6.
- [bug] `parseRange("today+N")` (calendar `--range`) and `MessagesDatabase.appleNanos` no longer crash on out-of-range input. `today+<huge N>` overflow-trapped on `n + 1` and force-unwrapped `Calendar.date(byAdding:)`; `appleNanos` trapped on `Int64(Double)` for far-future dates. Now caps N at ~10 years with guard-lets, and clamps the nanosecond value to Int64 bounds. Closes pippin-dr7.
- [bug] Voice Memos with NULL Core Data columns no longer crash `memos list`/`getMemo`. `VoiceMemo.init(row:)` force-decoded `ZUNIQUEID`/`ZDURATION`/`ZDATE`/`ZPATH`, and GRDB traps on a NULL: common for an iCloud recording not yet downloaded. Now decodes optionally with fallbacks. `deleteMemo` also force-decoded `ZPATH` and an empty path would have made `appendingPathComponent("")` target (and delete) the whole recordings directory: guarded. Closes pippin-hgo.
- [bug] `OllamaEmbeddingProvider` (semantic search / triage) now honors MCP timeout budgets. It hardcoded 120s/300s and ignored `isMCPContext()`, so under `PIPPIN_MCP=1` a slow embedding server blew past the 60s child cap and was SIGKILLed (misreported as a protocol error). New `requestTimeout(batch:)` clamps to the MCP-aware budget (50s) under MCP, keeping the generous CLI budget otherwise. Closes pippin-754.
- [bug] `messages list/search/show --limit` no longer crashes or over-fetches on pathological input. A negative limit made SQLite treat `LIMIT -1` as unbounded (whole-DB fetch into memory); a near-`Int.max` limit overflow-trapped `limit + 1` / `limit + excluded.count`. New `MessagesDatabase.clampLimit` normalizes to `[0, 100000]` at all three query entry points. Closes pippin-fvg.
- [bug] Pagination no longer overflow-traps on a huge `--page-size` or crafted cursor. `Cursor.paginate`'s `safeOffset + pageSize` and `pageFromPushdown`'s `offset + pageSize` could trap; `resolve()` now caps `pageSize` at 100000, `paginate` computes the slice end from a remaining-bounded count, and pushdown uses `addingReportingOverflow`. Closes pippin-69k.
- [bug] `SessionManager` (REPL session state) no longer loses concurrent updates. Mutators released the lock, then `save()` re-snapshotted under a separate lock and wrote atomically outside it, so two concurrent mutators' writes were unordered: an older snapshot could land last and revert a sibling field on disk. Persistence now happens inside the mutation's lock. Closes pippin-ym2.
- [bug] `memos export --all --format agent`/`json` no longer hides per-item failures. They were only printed to stdout in non-structured mode, so an all-failed batch returned an empty result set with status `ok` and exit 0. Failures and batch-budget exhaustion now surface as envelope `warnings` (agent) / stderr (json/plain). Closes pippin-290.
- [bug] Date parsing/formatting no longer misbehaves under a non-Gregorian device calendar. `parseDateString` (`memos`/`summarize --since`) lacked `locale = en_US_POSIX` on its fixed `yyyy-MM-dd` formatter, and `TextFormatter.compactDate` used `Calendar.current`: a Buddhist/Japanese-era calendar would misparse the `--since` window or render the wrong year (e.g. 2567 for 2024). Both now pin Gregorian (timezone stays local). Closes pippin-ope.
- [bug] MCP tool calls no longer fail when an argument value starts with `-`. Option values were passed as two argv tokens (`["--flag", value]`), so a value like a search body `-19%` or a markdown-bullet reminder title `- item` was misparsed by ArgumentParser as a stray flag. Option values now bind as `--flag=value`, and free-form positionals (search queries, reminder titles) are appended last behind a `--` separator. Closes pippin-xbm, pippin-bhn.
- [bug] `JSONValue.intValue` (MCP argument extraction) no longer crashes the child on a huge number. A JSON number larger than Int64 decodes as `.double`, and `Int64(value)` traps on an out-of-range/non-finite double, so an arg like `{"limit": 1e19}` crashed the tool call. It now coerces only finite, in-range doubles and returns nil (treated as absent) otherwise. Closes pippin-8y0.
- [bug] `calendar show/edit/delete <prefix>` now works for recurring events. `CalendarBridge.findEventByPrefix` returned nil for every repeating event: its occurrences are separate `EKEvent`s sharing one `calendarItemIdentifier`, so the old `matches.count == 1` check always saw N>1 and bailed. Now dedupes by distinct identifier (extracted to the testable `isUnambiguousPrefixMatch`).
- [bug] `notes list` pagination past the 500-note fetch ceiling no longer silently hides notes 501+. A window beyond the fetch cap sliced a truncated result into an empty page with no cursor and a false "done"; it now throws a clear `ValidationError` when the window exceeds `maxListLimit`.
- [bug] `contacts search --limit` is now honored in the non-paginated path (it previously emitted the full result set; `--limit` only applied as the page size). `contacts search --email` now forces the matched address into output, so `--fields id,fullName` no longer hides the very email that matched.
- [bug] Mail cross-account scans no longer get SIGKILLed under MCP. The list/activity/search hard caps scale up for cross-account scans (to 95s search / 115s activity), above the 60s MCP `runChild` cap, so a wedged osascript was killed ungracefully instead of self-reaping with partial results. New `MailBridge.clampHardTimeout` clamps every hard cap to 55s under `PIPPIN_MCP` (CLI keeps the full scaled values); the 22s soft cap still fires first in normal operation.
- [bug] Claude API-key resolution no longer hangs. `AIProviderFactory.tryGetSecret` left `stderr` as an undrained `Pipe()`, so a `get-secret` emitting >64KB of stderr blocked on a full pipe buffer and never exited. It now discards stderr at the OS level, drains stdout concurrently, and bounds the wait with a 10s SIGTERM→SIGKILL. Separately, `AudioCommand`'s `isAvailable()` subprocess probe is now hopped off the cooperative pool at all four sites.
- [bug] `RemindersBridge.fetchRemindersSync` no longer hangs forever when EventKit's `fetchReminders` callback never fires (store hang / permission edge): the bare `semaphore.wait()` is now bounded at 15s, returning partial results with a stderr warning. `DoCommand`'s serial `runChild` loop is hopped off the cooperative pool via `detachBlocking`.
- [bug] `reminders list --due-before`/`--due-after` no longer include reminders that have no due date. They were treated as passing (so an undated reminder showed up in both `--due-before X` and `--due-after X`); an undated reminder now fails any due filter, matching the `--created-after`/`--modified-after` behavior. Closes pippin-cbr.
- [bug] `pippin digest --calendar-days N` now covers the full N days beyond today. The upcoming window was anchored to start-of-today, so it spanned only N−1 days (the default 7 dropped the 7th day's events). `--calendar-days` is also now bounded to 1 to 366 so a huge value can't overflow the date arithmetic. Closes pippin-921.
- [bug] The always-on prompt-injection rule scanner (`PromptInjectionScanner`) no longer misses phrases that are obfuscated with extra whitespace. Patterns like "ignore previous instructions" used literal substring matching, so `"ignore  previous\ninstructions"` (padded or line-broken) slipped past the rule pass. The systemPromptOverride / dataExfiltration / roleHijacking phrases now match with whitespace-tolerant regex (`word\s+word`), and `sanitize()` still redacts the real matched text. Closes pippin-z3c.

### Changed

- [refactor] Unified `MailBridge.SearchMeta` / `ListMeta` / `ActivityMeta` (three byte-identical Decodable structs with the same custom init), `SearchResponse` / `ListResponse` / `ActivityResponse`, and `SearchOutcome` / `ListOutcome` / `ActivityOutcome` into `ScanMeta` / `ScanResponse` / `ScanOutcome`. Legacy names kept as typealiases so existing callers compile unchanged. ~80 lines of duplication removed. Closes pippin-660.
- [build] `Makefile`: `make build` and `make test` now invoke `xcrun --sdk macosx swift {build,test}` so they route through `xcode-select`. CLT-only macOS 26 hosts get a clear hint to install Xcode or set `DEVELOPER_DIR`. Closes pippin-ncr.
- [refactor] Lifted the duplicated per-bridge `Outcome<T>` (NotesBridge + ContactsBridge) into a shared `pippin/Formatting/BridgeOutcome.swift`, resolving the Decodable/pure-Swift mismatch via conditional conformance (`extension BridgeOutcome: Decodable where T: Decodable`). `MailBridge.ScanOutcome` stays separate by design. Closes pippin-a9v.
- [ci] `scripts/lint-detach-blocking.py`: async-aware brace-stack analyzer that flags `async` commands calling blocking bridge work without `detachBlocking` (strips comments/strings, handles same-line wraps, `// detach-lint:allow` suppression, `--self-test`); wired into the CI gates. It found and fixed 16 cooperative-pool gaps across Mail/Notes/Contacts. Closes pippin-avc, pippin-8aa.
- [build] Local CI moved off GitHub-hosted runners. `make ci` runs the full gates natively (build + test + swiftformat + detach-lint); `make ci-vm` runs them in an ephemeral, isolated macOS VM via Tart (`scripts/ci-vm.sh` clones a fresh image, rsyncs the tree, runs the gates, destroys the VM). The GitHub `ci.yml` workflow is disabled: `make ci`/`ci-vm` is now the pre-push gate.

### Documentation

- [docs] `docs/ROADMAP.md` rewritten: every one of the previous file's 13 listed roadmap items had landed and closed. Restructured into Deferred (3 explicitly-deferred beads) and Shipped (v0.16 → v0.22) sections.
- [docs] `docs/mcp-server.md`: tool count refreshed (33 → 44, added the messages_*, mail_activity, memos_capture_to_reminders, digest tools). Known-consumers section updated: the agent gateway now drives Pippin natively over stdio MCP rather than shelling out.
- [docs] `README.md`: install URL no longer pin-points v0.14.2 specifically; replaced with a generic vX.Y.Z placeholder pointing at the Releases page.
- [docs] `docs/agent-prompts/{review-and-ship,autonomous-audit}.md`: retired the Forgejo PR-creation flow (Forgejo retired 2026-04-17 in favor of GitHub canonical); replaced with `gh pr create`. Test-count baseline 831 → ~1648. Audit checklist gained a Concurrency section and codified envelope v1 + outcome.timedOut surfacing as AX contracts.
- [docs] `docs/gotchas/swift.md`, new "Cooperative-thread blocking, use `detachBlocking`" section covering where the blocking lives, the mechanical fix, and the two recurring traps (mutable struct self-capture, captured-var test counters).
- [docs] Toolchain/CI/dependency drift cleanup: README Swift toolchain floor aligned to 6.0 (matches `Package.swift`); `copilot-setup-steps.yml` `setup-xcode` pin normalized to match ci/codeql/release (with a note on why Forgejo CI omitted it); the `.upToNextMinor` + `Package.resolved` revision-pin dependency policy documented in `Package.swift`. Closes pippin-7gb, pippin-n7q, pippin-9vh.
- [docs] `docs/local-ci.md` + CLAUDE.md document the Tart `make ci-vm` / native `make ci` flow and that the GitHub `ci.yml` is disabled.

---

## [0.23.0] - 2026-05-19

### Added

- [feat] MailBridge cross-account timeout scaling (`listMessages`, `listActivity`, `searchMessages`). When no `--account` filter is set (cross-account scan across all configured accounts), the ScriptRunner hard cap is auto-increased so commands no longer hard-timeout before JXA finishes: `list` 10s→60s, `list --preview` 50s→100s, `activity` 50s→75s (115s with preview), `search` 30s→50s, `search --body` 45s→95s. Single-account calls are unaffected. Closes pippin-j3g.

### Fixed

- [bug] `pippin mail list` (no `--account`) no longer hard-times out on multi-account setups: cross-account INBOX scan across 5+ accounts now gets 60s (was 10s). Partial results via the 22s soft timeout surface quickly; full scan finishes within the hard cap. Closes pippin-j3g.
- [bug] `pippin mail search <query> --body` (no `--account`/`--mailbox`) no longer hard-times out: cross-account body search now gets 95s (was 30s). Searches across 5 accounts × ~30 mailboxes with per-message IMAP body fetches complete successfully.
- [bug] `pippin mail activity` (no `--account`) no longer hard-times out: cross-account activity scan now gets 75s (was 50s), 115s with preview (was 90s). Scans 5 accounts × INBOX + Sent within the cap.

### Changed

- [refactor] `MailBridge.listMessages`, `listActivity`, `searchMessages` now auto-detect cross-account via `crossAccount = (account == nil)` (and `&& (mailbox == nil)` for search) and apply the appropriate timeout multiplier. No API surface change: all existing callers work unchanged.

---

## [0.22.0] - 2026-04-24

### Added

- [feat] `pippin messages` subcommand: read and send access to Apple Messages (`~/Library/Messages/chat.db` via GRDB). Read subcommands: `list` (recent conversations, most-recent first), `search <query>` (substring match over message bodies), `show <conversation-id>` (thread view by GUID), `exclude {list,add,remove} <thread>` (per-thread opt-out stored in config). Handles both the post-macOS-10.13 nanosecond date column and the legacy seconds format. Agent/JSON output obeys envelope v1. Audit log at `~/.local/share/pippin/messages-audit.jsonl` records every read/send op (no message bodies persisted). MCP tools: `messages_list`, `messages_search`, `messages_show`, `messages_send` (draft-only via MCP). Requires Full Disk Access for the invoking terminal.
- [feat] `pippin messages send --to <handle> --body <text>`: defaults to `--draft` (log-only, no delivery). Autonomous delivery (`--autonomous`) is triple-gated: env var `PIPPIN_AUTONOMOUS_MESSAGES=1` AND recipient in `config.messages.autonomousAllowlist` AND explicit `--autonomous` flag. PHI filter (SSN, credit card, API key, PEM, password mention) blocks send and records category names in the audit log.

---

## [0.21.0] - 2026-04-25

### Added

- [feat] `pippin memos capture --to-reminders`: transcribe the most recent voice memo (or `--memo <id>`), extract action items via the configured LLM, and create Reminders in one shot. Chains existing `VoiceMemosDB`/`TranscriptCache`/`MLXAudioTranscriber` → `AIProvider` → `RemindersBridge`; no new infrastructure. Supports `--list <name>` (default: Inbox), `--dry-run` (auto-on for TTY text output; commits by default for `--format json` / `--format agent`). MCP tool: `memos_capture_to_reminders`. New built-in template `capture-action-items` enforces JSON shape `{items: [{title, due_hint, notes}]}`.

---

## [0.20.3] - 2026-04-24

### Deprecated

- [deprecation] `pippin audio` and `pippin browser` subcommands are now hidden by default. Set `PIPPIN_EXPERIMENTAL=1` to re-enable them: existing scripts with the env var continue to work unchanged. These commands will be **removed in the next major release (v1.0.0)** unless an issue is filed against `github.com/mattwag05/pippin` requesting otherwise. Rationale: they're rarely used and carry outsized maintenance cost (mlx-audio Python subprocess, Playwright WebKit bundle). Code and tests remain in place so re-enabling requires no rebuild.

---

## [0.20.2] - 2026-04-23

### Fixed

- [fix] `contacts list` (no `--group`) and `contacts search --email` now return partial results with a `warnings` entry rather than hanging MCP clients when the Contacts store is large. Wall-clock soft timeout defaults to 22s, clamped `[1s, 5min]`, matching the mail/notes pattern. Group-filtered list and name search are unaffected (they use bounded Contacts predicates).

### Changed

- [refactor] Extracted the `clampSoftTimeoutMs` helper and 22s default into a shared `SoftTimeout` enum. NotesBridge and ContactsBridge callers now share a single definition; the JXA-side inline clamps stay put (different language) but agree on the same bounds.

---

## [0.20.1] - 2026-04-23

### Fixed

- [fix] `mail_search` and `notes_{list,search,folders}` now return partial results with a `warnings` entry rather than hanging MCP clients when Mail.app / Notes.app is slow (default soft timeout: 22s, clamp `[1s, 5min]`, configurable via `--soft-timeout-ms`). Legacy `{results}` payloads continue to decode.
- [refactor] Consolidated timeout-warning emission across Mail + MCP runtime into a shared `OutputOptions.emit(..., timedOut:, timedOutHint:)` helper; hardens a small race where the warning could be emitted twice.

---

## [0.20.0] - 2026-04-21

### Breaking

- [agent] Envelope v1: every `--format agent` response is now wrapped in `{"v":1,"status":"ok","duration_ms":N,"data":<payload>}` (or `{"v":1,"status":"error",…,"error":{…}}`). The previous raw payload lives unchanged under `.data`, so single-field extractions like `.error.code` keep working; iterations like `jq 'length'` must be rewritten as `jq '.data | length'`. Canonical constant: `AGENT_SCHEMA_VERSION` in `pippin/Formatting/AgentOutput.swift`. Morning-briefing scheduled task already migrated. Consumer migration notes in `docs/mcp-server.md`.

### Added

- [feat] `pippin do "<intent>"`: LLM-planned sub-command execution. Reads the MCP tool registry as the tool schema, prompts the active AIProvider for a JSON plan (with one self-repair retry), validates step args against each tool's `inputSchema`, then executes via `pippin batch`. `--dry-run` stops before execution; `--max-steps N` caps plan size.
- [feat] `pippin job run/show/list/wait/logs/gc`: detached-child jobs subsystem. State under `~/.cache/pippin/jobs/<ulid>/{status.json,stdout.log,stderr.log}`. Matching MCP tools `job_run`, `job_show`, `job_list`, `job_wait` so agents can fire long-running work without blocking the tools/call channel.
- [feat] `pippin batch`: reads a JSON array of `{cmd,args}` on stdin, runs each entry concurrently (subprocess per entry, `--concurrency` default 4), returns an enveloped array of per-item envelopes. MCP companion tool `batch` registered: a single `tools/call` can parallelize N things.
- [feat] `pippin mail watch`: polls configured accounts and emits newline-delimited JSON events for new messages. Options: `--account`, `--mailbox`, `--interval`.
- [feat] `pippin contacts create/edit/delete`: write support on top of the existing read-only bridge. Uses `CNMutableContact` + `CNSaveRequest`. `--force` required for destructive ops.
- [feat] `pippin mail triage` rules engine: persistent per-user rules at `~/.config/pippin/triage-rules.json` apply before (or instead of) the AI pass, covering auto-label, auto-archive, and priority overrides by sender/subject/keywords. Cuts tokens spent on predictable traffic.
- [feat] Browser retry flags: `pippin browser open/fetch/snapshot` gained `--retry N`, `--expect-field <json.path>`, `--retry-delay-ms <ms>`. Response envelope adds `data._attempts` whenever `--retry > 0` is passed.
- [feat] Pagination cursors: `--cursor <token>` + `--page-size N` on `mail list`, `mail search`, `memos list`, `reminders list`, `notes list`, `calendar events`, `calendar upcoming`, `contacts search`. When either flag is set, `envelope.data` becomes `{items, next_cursor}`; bare-array shape preserved otherwise. Cursor is `base64url(json({offset, filter_hash}))` with SHA-256 filter hash to reject cross-query reuse.
- [feat] REPL tab completion: command names, subcommands, flag names, and contextual values (mail account names, reminder list names).

### Changed

- [ops] Jobs / MCP tool table refreshed in `docs/mcp-server.md`.

### Fixed

- [fix] REPL flag suggestions now honor command-specific flag sets; `mail triage` shows triage-specific flags in suggestions.
- [fix] `pippin mail watch`: hoist `WatchEvent`, fix an overflow on long-poll runs, surface encoder errors instead of swallowing them.
- [chore] Remove stray backup file from the tree; sync beads interactions log.

---

## [0.19.0] - 2026-04-20

### Added

- [feat] `pippin actions extract`: scans recent Sent mail and recently-modified Notes for first-person commitments ("I'll send Q3 numbers by Friday") and emits a structured list of draft reminders. Batches items 10 per AI call, 4 concurrent (mirrors `TriageEngine`). `--create` flag chains into `RemindersBridge` to write reminders directly. Supports `--days`, `--no-mail`, `--no-notes`, `--account`, `--limit`, `--min-confidence`, `--provider`, `--model`, `--list`, and `--format text|json|agent`.

---

## [0.18.0] - 2026-04-18

### Added

- [feat] `ErrorCategory` enum: closed set of snake_case error codes backs `RemediationCatalog`, so a typo fails to compile instead of silently returning `nil`. Agent JSON shape is unchanged.
- [feat] mlx-audio STT three-tier entry resolution: prefers the pipx-installed `mlx_audio.stt.generate` binary, falls back to `-m mlx_audio.stt.generate` (0.4.2+), then `-m mlx_audio.stt` (legacy). Pinned version `0.4.2` lives in `AudioBridge.pinnedMLXAudioVersion`. `AudioBridgeError.versionMismatch` surfaces skew with install-vs-pinned remediation.
- [feat] `pippin doctor` mlx-audio check now reports installed version via `importlib.metadata`, runs a dry `--help` invocation, and calls out version mismatches with an exact `pipx install 'mlx-audio==<pinned>' --force` remediation.
- [feat] 5 new MCP tools: `memos_list`, `memos_info`, `memos_export`, `memos_transcribe`, `memos_summarize`. Brings the registry to 31 tools. `docs/mcp-server.md` updated.
- [feat] `AudioConverter`: AVFoundation-based transcoder that normalizes non-native audio formats to 16 kHz mono PCM WAV before STT. `memos transcribe --keep-converted` preserves the temp WAV and prints its path for debugging. `.wav` and `.m4a` (Voice Memos native) skip conversion.
- [feat] Homebrew formula `post_install` runs `pipx install mlx-audio==<pinned>` when `pipx` is on PATH (falls back with a hint otherwise). Homebrew-pipx venv path added to `AudioBridge`'s candidate list.

### Changed

- [refactor] `DiagnosticCheck.remediation` is now `Remediation?` (was `String?`). `pippin doctor --format json` emits structured `{human_hint, doctor_check, shell_command}` instead of a free-form string. Text rendering still groups the hint prose with a `$ <cmd>` suffix line, so non-JSON output reads the same or better.
- [refactor] All FDA remediation text unified into one catalog entry in `Remediation.swift`, previously duplicated across three Doctor branches + the catalog. Grep `Full Disk Access` across `pippin/` now returns the single canonical home plus docstring references.

---

## [0.17.0] - 2026-04-12

### Added

- [feat] `pippin mcp-server`: expose Pippin as a Model Context Protocol server over stdio so Claude Code, Claude Desktop, Cursor, and other MCP-compatible clients can attach directly instead of shelling out to the CLI. Ships with 26 tools covering mail, calendar, reminders, contacts, notes, status, and doctor. Each `tools/call` spawns `pippin <cmd> --format agent` as a child process so the MCP path has perfect parity with the existing CLI path. See `docs/mcp-server.md` for wiring details.

---

## [0.16.0] - 2026-04-10

### Added

- [feat] `pippin status`: system dashboard showing mail accounts, calendar events, reminders, voice memos, notes, contacts, and TCC permission status; supports `--format text|json|agent`
- [feat] Session state persistence: REPL sessions persist active account, last-used IDs, and command history to `~/.config/pippin/session.json`; built-in commands: `use <account>`, `context`, `history`
- [feat] `pippin init --format json|agent`: structured output for the init/doctor guided setup
- [feat] `SKILL.md`: agent discovery manifest with YAML frontmatter and full command reference
- [feat] `runConcurrently<Input, Output>()`: generic concurrent dispatch helper with optional rate limiting and fail-fast support (`ConcurrencyUtils.swift`)
- [ci] GitHub Copilot coding agent: `.github/copilot-setup-steps.yml` environment + `.github/workflows/copilot-ci-fix.yml` auto-creates issues on CI failure for Copilot to fix

### Changed

- [refactor] `TriageEngine`: replaced private `runBatchesConcurrently` (~30 lines) with `runConcurrently(batches, maxConcurrent: 4, failFast: true)`
- [refactor] `SemanticSearch`: replaced inline DispatchGroup+NSLock pattern with `runConcurrently`
- [docs] `CLAUDE.md`: added session state, status command, Copilot CI-fix workflow, and lint tips
- [docs] `AGENTS.md`: added Copilot coding agent section with failure patterns and quality gates

### Added (Tests)

- `StatusCommandTests`: 7 tests covering status report building and output formats
- `ConcurrencyUtilsTests`: 7 tests covering concurrent dispatch, rate limiting, fail-fast, empty input
- `InitCommandTests`: 8 tests covering init report structure and format options
- `SessionStateTests`: 11 tests covering persistence, thread safety, atomic writes, history capping
- 914 → 1049 tests, 0 failures

---

## [0.15.0] - 2026-04-10

### Added

- [feat] ShellCommand: interactive REPL mode: `pippin shell` or bare `pippin` with no subcommand drops into a session where commands are entered without the `pippin` prefix
- [feat] Session-wide `--format` flag: `pippin shell --format json` injects format into all commands
- [feat] Non-interactive pipe mode: `echo "calendar agenda" | pippin shell --format agent` for scripting
- [feat] Quote-aware argument splitting (`shellSplit`) for command lines with quoted strings
- [test] ShellCommandTests: 13 new tests covering argument splitting and command parsing

### Changed

- [ux] Bare `pippin` now defaults to REPL instead of printing help
- [docs] README: added Interactive Shell section, REPL sample workflows, architecture table entry
- [docs] CLAUDE.md: documented REPL shell architecture and parser injection pattern

---

## [0.14.3] - 2026-04-10

### Fixed

- [fix] vault-scan: tighten Basic Auth URL regex to prevent false positives on Google Fonts URLs with @ in query parameters
- [fix] vault-serve: fix a typo in the Vaultwarden item name used for the Claude API key lookup

### Changed

- [perf] EmbeddingStore: use Accelerate/vDSP for vectorized cosine similarity (replaces manual loop)
- [perf] EmbeddingProvider: add `embedBatch` protocol method with native Ollama batch implementation (single HTTP request per batch)
- [perf] MailAICommand: refactor indexing from individual concurrent embeds to batched embedding (32 per batch, fewer HTTP round-trips)
- [perf] SemanticSearch: load matched messages concurrently via DispatchGroup instead of sequential JXA calls
- [perf] TriageEngine: check firstError before each rate-limiter wait to abort dispatch loop early on failure

### Added

- [docs] README.md: rebrand with logo, badges, and streamlined copy
- [tooling] beads issue tracking initialized

---

## [0.14.2] - 2026-04-03

### Added

- [docs] CLAUDE.md: AI Provider Configuration section with model comparison table (Gemma 4 vs Qwen 3.5 vs Claude Sonnet 4.6), config resolution order, Claude API key resolution chain, and known agent consumers
- [docs] README.md: AI Configuration section with provider setup, config.json format, and per-command override syntax
- [docs] README.md: updated memos summarize examples to show Ollama model selection

---

## [0.14.1] - 2026-03-23

### Changed

- [quality] MemosCommand.swift: replace 8 verbose `!outputOptions.isJSON, !outputOptions.isAgent` progress guards with the canonical `!outputOptions.isStructured`: consistent with `SummarizeCommand` and the documented pattern
- [quality] CalendarCommand.swift: refactor `SmartBriefing` output block from combined `if isJSON || isAgent {}` to the standard three-way `if isJSON / else if isAgent / else` pattern

---

## [0.14.0] - 2026-03-21

### Fixed

- [ax] MemosCommand.swift: `memos export` had a hidden `--format` collision: the sidecar transcript format option (`txt`, `srt`, `markdown`, `rtf`) shadowed the `OutputOptions --format` flag, causing ArgumentParser to fatal-error whenever `--format` was used; renamed to `--sidecar-format` (matching the `AudioCommand.Transcribe` fix in v0.13.0)

### Changed

- [ax] BrowserCommand.swift: `browser screenshot`, `click`, `fill`, `scroll`, `close` now support `--format text|json|agent`; action commands return `BrowserActionResult{success,action,details}` in structured modes
- [ax] MemosCommand.swift: `memos delete` now supports `--format text|json|agent`; returns `MemosActionResult{success,action,details}` in structured modes
- [quality] AgentOutput.swift: fix opening brace spacing (SwiftLint `opening_brace` warning)
- [quality] TemplateManager.swift: replace for-loop with `first(where:)` to satisfy SwiftLint `for_where` rule

### Added

- [test] BrowserCommandTests.swift: 13 new tests covering `--format agent/json/text` parsing for Screenshot, Click, Fill, Scroll, Close + `BrowserActionResult` encoding
- [test] MemosCommandTests.swift: 55 new tests covering all 5 MemosCommand subcommands (List, Info, Export, Transcribe, Delete): argument parsing, validation, and format options
- [test] CalendarCommandTests.swift: 15 new tests for `calendar today`, `calendar remaining`, `calendar upcoming` subcommands: argument parsing and format options
- 844 → 914 tests, 0 failures

---

## [0.13.0] - 2026-03-15

### Added

- Structured agent error output: when `--format agent` is active, unhandled errors emit `{"error":{"code":"snake_case_code","message":"..."}}`  to stdout (via `AgentError` + `printAgentError()` in `AgentOutput.swift`)
- `BrowserCommandTests`: parse/validate tests for all 9 browser subcommands + `BrowserBridgeError` descriptions
- `AudioCommandTests`: parse/validate tests for all 4 audio subcommands + `AudioBridgeError` descriptions
- `ContactsCommandTests`: parse/validate tests for all 4 contacts subcommands

### Changed

- `MailBridge.swift` split into four focused files: `MailBridgeScripts.swift`, `MailBridgeHelpers.swift`, `MailBridgeRunner.swift` (core API methods remain in `MailBridge.swift`); removes `swiftlint:disable file_length`
- `MailBridgeError` moved to `MailModels.swift` (public, `Sendable`)
- `AudioBridgeError` moved from `AudioBridge.swift` to `AudioModels.swift` (public, `Sendable`)
- `BrowserBridgeError.actionFailed(String)` replaced with typed cases: `scriptFailed(String)`, `decodingFailed(String)`, `timeout`: matching Mail/Notes pattern
- `AudioCommand.Transcribe` renames `--format` to `--transcription-format` (was colliding with `OutputOptions --format`)
- 703 → 819 tests, 0 failures

---

## [0.12.0] - 2026-03-13

### Added

- `pippin doctor --format agent`: compact JSON output for AI agent consumption
- `pippin doctor` now checks Python 3 availability as a separate named check
- `pippin doctor` Notes.app pre-check via `pgrep`: faster fail when Notes is not running
- `classifyMailError()` and `classifyPython3Output()` extracted as testable public helpers
- `DoctorTests`: unit tests for mail error classification, python3 detection, and permission-denied remediation format

### Fixed

- Doctor command remediation strings unified: agent-runnable commands use `$` prefix, human-only instructions have no `$` prefix
- Notes.app timeout remediation simplified to `$ open -a Notes && sleep 2`
- Node.js remediation updated to `$ brew install node`
- Playwright remediation updated to `$ npx playwright install webkit`
- Transcription unified on `mlx-audio` (AudioBridge): removes separate `parakeet-mlx` binary dependency
- `pippin memos transcribe` and `pippin memos export --transcribe` now read/write transcript cache (no more redundant transcription)
- `pippin doctor` no longer checks `parakeet-mlx` or Speech Recognition; `mlx-audio` check promoted from optional to required
- `MLXAudioTranscriber` replaces `ParakeetTranscriber`/`SpeechFrameworkTranscriber`/`TranscriberFactory` (dead code removed)

### Changed

- `pippin memos transcribe`, `pippin memos export`, and `pippin memos summarize` support `--jobs N` for parallel batch processing (default: 2)
- `pippin memos transcribe` gains `--force` flag to bypass transcript cache
- `pippin memos export` gains `--force-transcribe` flag to bypass transcript cache

---

## [0.11.0] - 2026-03-10

### Added

- `--format agent` output mode across all commands: compact (non-pretty-printed) JSON for AI agent consumption
- `OutputFormat.agent` case added to `OutputFormat` enum (alongside `text` and `json`)
- `OutputOptions.isAgent` computed property for command dispatch
- `printAgentJSON<T: Encodable>()` helper in `AgentOutput.swift`: uses `JSONEncoder` with no formatting options (compact by default)
- Agent mode for action results (create/edit/delete/complete/send/move/mark): same as `json` (already compact)
- Agent mode for `notes show` uses `NoteAgentView`: excludes large HTML body, includes `plainText`, reducing token usage
- Claude Code plugin at `~/.claude/plugins/pippin/`: skill that teaches Claude to use Pippin for Apple app automation

---

## [0.10.0] - 2026-03-10

### Added

- `pippin notes` subcommand: `list`, `show`, `search`, `folders`, `create`, `edit`, `delete`
- JXA (JavaScript for Automation) subprocess bridge for Notes.app automation
- Notes sorted by modification date (newest first)
- `--folder` filter for `list` and `search` subcommands
- `--append` flag on `edit` to append body content instead of replacing
- `--force` required for `delete` to prevent accidental note removal
- `--fields` JSON field filtering for `list` and `search` (JSON output only)
- `pippin doctor` now reports Notes.app automation TCC permission status

---

## [0.9.0] - 2026-03-10

### Added

- `pippin reminders` subcommand: `lists`, `list`, `show`, `create`, `edit`, `complete`, `delete`, `search`
- EventKit-based Reminders bridge using EKEventStore with `.reminder` entity type
- Priority filtering and display (high/medium/low/none mapping to EKReminder priority values 1/5/9/0)
- Due date filtering via `--due-before` and `--due-after` flags
- `pippin doctor` now reports Reminders TCC permission status

---

## [0.8.0] - 2026-03-10

### Added

- `pippin browser` subcommand: `open`, `snapshot`, `screenshot`, `click`, `fill`, `scroll`, `tabs`, `close`, `fetch`
- Playwright WebKit subprocess bridge with persistent session support
- Accessibility tree parsing with @ref IDs for AI agent interaction
- `pippin doctor` now reports Node.js and Playwright availability (optional dependencies)

---

## [0.7.0] - 2026-03-10

### Added

- `pippin calendar events --fields`: comma-separated JSON field filtering
- `pippin calendar events --range`: date shorthands (`today`, `today+N`, `week`, `month`)
- `pippin calendar events --type`: filter by calendar type (calDAV, exchange, local, etc.)
- `pippin calendar list --type`: filter calendars by type
- New subcommands: `today`, `remaining`, `upcoming` (convenience aliases)

---

## [0.6.0] - 2026-03-10

### Added

- `pippin contacts` subcommand: `list`, `search`, `show`, `groups`
- CNContactStore-based contacts access (read-only)
- `--fields` flag for token-efficient field filtering on list/search
- `pippin doctor` now reports Contacts TCC permission status

---

## [0.5.0] - 2026-03-10

### Added

- `pippin audio` subcommand: `speak`, `transcribe`, `voices`, `models`
- Python mlx-audio subprocess bridge (TTS via Kokoro, STT via Parakeet/Whisper)
- `pippin doctor` now reports mlx-audio availability (optional dependency)

---

## [0.4.0] - 2026-03-09

### Fixed

- `mail search` now scans **newest messages first** (was oldest-first, causing recent emails to be missed in large mailboxes)
- Per-mailbox scan limit raised from 50 to 200 messages
- Error messages include actionable suggestions (e.g., timeout now says "try --account or --after")
- `to:` field is now populated in `mail search` results (was always empty `[]`)

### Added

- `--after YYYY-MM-DD`: only include messages on or after this date
- `--before YYYY-MM-DD`: only include messages on or before this date
- `--to <email>`: filter search results by recipient address
- `--verbose`: print search diagnostics to stderr (accounts/mailboxes scanned, messages examined, body search status)

---

## [0.3.1] - 2026-03-09

### Added

- `pippin mail reply <id> --body "..."`: reply to a message; optional `--to` to override recipient
- `pippin mail forward <id> --to <addr>`: forward a message; optional `--body` for additional text
- `pippin mail attachments <id>`: list attachments; `--save-dir <path>` to save to disk
- `--bcc` flag on `mail send`, `mail reply`, `mail forward`
- `--to`, `--cc`, `--bcc`, `--attach` are now repeatable (accept multiple values)

### Changed

- Email address and attachment path validation extracted to shared helpers (DRY)
- Reply/forward quoting built in Swift (`buildReplyQuote`, `buildForwardPrefix`) before JXA execution
- `buildSaveAttachmentsScript` uses `resolveMailbox` helper for alias support

---

## [0.3.0] - 2026-03-06

### Added

- `pippin calendar`: new command group for Apple Calendar automation using EventKit
- `pippin calendar list`: list all calendars (NAME, TYPE, ACCOUNT, COLOR columns)
- `pippin calendar events`: list events; `--from`, `--to`, `--calendar`, `--limit 50`; defaults to today
- `pippin calendar show <id>`: full event card with attendees, recurrence, notes, URL
- `pippin calendar create --title --start`: create event; `--end` (default: +1h), `--location`, `--notes`, `--all-day`, `--url`, `--calendar`
- `pippin calendar edit <id>`: update any field on an existing event
- `pippin calendar delete <id> --force`: delete an event (requires `--force`)
- `pippin calendar smart-create "<description>"`: AI parses natural language → creates event; `--dry-run` to preview parsed JSON
- `pippin calendar agenda`: AI-generated daily/weekly briefing; `--days 1` (max 7)
- `pippin doctor` now checks Calendar TCC permission and reports ok/skip/fail
- 2 built-in AI templates: `smart-create-calendar`, `calendar-briefing`
- Event IDs use `calendarItemIdentifier` (stable UUID); prefix matching (8+ chars) supported
- All `pippin calendar` subcommands accept `--format json`

---

## [0.2.1] - 2026-03-06

### Fixed

- `mail move --to Trash` (and `Deleted`, `Junk`, `Spam`, `Sent`, `Drafts`, `Bin`) now resolves the correct provider mailbox via JXA special accessors (`acct.trash()`, `acct.junk()`, `acct.sent()`, `acct.drafts()`), fixing failures on Gmail, iCloud, and Exchange accounts where the folder name varies by provider (fixes #4)
- `mail list --mailbox <alias>` and `mail search --mailbox <alias>` use the same alias resolver, so `--mailbox Trash` works regardless of provider naming
- `mail show` now fetches plain-text content first to trigger the IMAP body download before attempting `htmlContent()`, and retries once after 500 ms if `htmlBody` is still null: fixes `htmlBody: null` on undownloaded IMAP messages (fixes #3)

---

## [0.2.0] - 2026-03-05

### Added

- `memos summarize <id>`: AI-powered summarization of voice memo transcripts; saves Markdown summary to output directory
- `memos templates`: list and manage summarization prompt templates (5 built-in + user-defined)
- `memos delete <id> --force`: permanently delete a voice memo from the Voice Memos database
- AI provider layer: Ollama (local) and Claude (Anthropic) backends; configurable via `pippin init` or `--provider`
- Transcript cache: transcripts saved alongside audio exports, reused on subsequent summarize calls
- `--format` flag for `memos export` output (text/json, consistent with other subcommands)
- 34 new tests (228 total, 0 failures)

### Fixed

- `createdAt` timestamp now used correctly for summary filename (was using file modification date)
- `builtIn` field in template JSON now encodes as boolean (was encoding as integer)

### Changed

- Reduced duplication in `MailBridge`, `DoctorCommand`, and memos commands

---

## [0.1.0] - 2026-03-05

### Added

- `pippin completions <shell>`: generate shell completion scripts (`zsh`, `bash`, `fish`); `make completions` installs to `~/.zfunc/_pippin`
- `pippin mail mailboxes`: list all mailboxes for an account; `--account` filter
- `pippin mail list`: `--page` flag for paginated browsing, `--has-attachment` filter
- `pippin mail show`: enriched output with `htmlBody`, `headers`, and `attachments[]` (name, mimeType, size)
- `pippin memos info`: prefix ID matching (first 8 chars of UUID)
- GitHub Actions CI (`.github/workflows/ci.yaml`): build, test, lint on GitHub push and PR
- Forgejo Actions CI enforces `swiftformat --lint` across all three source dirs

### Changed

- `pippin mail search`: timeout increased from 10 s to 30 s; fixes timeouts on large IMAP mailboxes
- All source migrated to Swift 6 strict concurrency (`swiftLanguageMode(.v6)`); all `Sendable` conformances and `nonisolated(unsafe)` patterns applied
- macOS platform minimum set to macOS 15+

### Fixed

- `pippin memos` prefix ID matching now resolves correctly against GRDB UUID column

---

## [0.1.0-beta] - 2026-03-02

Initial beta release. Single arm64 binary, human-readable text output, guided setup.

### Added

**Core**
- `pippin --version`: print version string
- `pippin doctor`: check macOS version, Mail TCC, Voice Memos DB access, parakeet-mlx, Speech Recognition; exits 1 on critical failure; `--format json` for scripting
- `pippin init`: guided first-run setup with step-by-step remediation for each failed check
- `--format text|json` on every subcommand (default: text)

**Mail**
- `pippin mail accounts`: list configured Mail accounts
- `pippin mail list`: list inbox messages (limit 20, `--unread`, `--mailbox`, `--account`)
- `pippin mail search <query>`: search by subject, sender, or body (limit 10)
- `pippin mail show <id>`: show full message; `--subject` shortcut to search-then-show
- `pippin mail mark <id> --read|--unread`: mark message read status (`--dry-run`)
- `pippin mail move <id> --to <mailbox>`: move message to another mailbox (`--dry-run`)
- `pippin mail send --to --subject --body`: send email; optional `--cc`, `--from`, `--attach`, `--dry-run`
- `pippin mail read`: hidden alias for `show` (backward compat)

**Memos**
- `pippin memos list`: list recordings as text table; `--since YYYY-MM-DD`, `--limit`
- `pippin memos info <id>`: full metadata card for a recording
- `pippin memos export <id|--all> --output <dir>`: copy audio file(s) to directory; `--transcribe` for transcript sidecar

**Infrastructure**
- GRDB.swift 7.0 dependency: read-only SQLite access to Voice Memos database (replaces Python subprocess)
- `TextFormatter`: 80-column table/card/truncate/duration/date formatting for all text output
- Apache 2.0 LICENSE
- `Makefile` with `build`, `test`, `lint`, `install`, `version`, `release`, `clean` targets
- Forgejo Actions CI (`.forgejo/workflows/ci.yaml`): build, test, lint on every push and PR

### Changed

- `pippin mail read` renamed to `pippin mail show` (`read` kept as hidden alias)
- `pippin mail list` default limit: 50 → 20
- `pippin memos` rewritten in Swift with GRDB (was Python subprocess via `pippin-memos`)
- Default output format changed from JSON to human-readable text (`--format json` for scripting)

### Removed

- Python `pippin-memos` package (archived to `archive/pippin-memos/` until 3.0.0)
- `pippin memos delete`: dropped from v0.1 scope (sandboxing concerns)
- Xcode project (`pippin.xcodeproj`): SPM is the build system
- `make install-memos` and `make install-all` targets (no Python)

---

<!-- Comparison links. Eight versions intentionally have no entry here:

       - 0.3.0, 0.5.0, 0.6.0, 0.7.0, 0.20.3, 0.21.0, 0.22.0 were never tagged,
         so a compare link would reference a tag that doesn't exist and 404.
         Their successors bridge the gap to the nearest earlier tag instead
         (0.8.0 compares against v0.4.0; 0.23.0 against v0.20.2).
       - 0.1.0-beta is tagged, but it's the first release: nothing precedes it.

     A version with no link renders as plain bracketed text, not a broken link,
     so this is a stable end state, not a backlog item. Don't "fix" it by
     inventing links: check `git tag -l` for both endpoints first. -->

[Unreleased]: https://github.com/mattwag05/pippin/compare/v3.2.0...HEAD
[3.2.0]: https://github.com/mattwag05/pippin/compare/v3.1.0...v3.2.0
[3.1.0]: https://github.com/mattwag05/pippin/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/mattwag05/pippin/compare/v2.3.1...v3.0.0
[2.3.1]: https://github.com/mattwag05/pippin/compare/v2.3.0...v2.3.1
[2.3.0]: https://github.com/mattwag05/pippin/compare/v2.2.2...v2.3.0
[2.2.2]: https://github.com/mattwag05/pippin/compare/v2.2.1...v2.2.2
[2.2.1]: https://github.com/mattwag05/pippin/compare/v2.2.0...v2.2.1
[2.2.0]: https://github.com/mattwag05/pippin/compare/v2.1.1...v2.2.0
[2.1.1]: https://github.com/mattwag05/pippin/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/mattwag05/pippin/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/mattwag05/pippin/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/mattwag05/pippin/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/mattwag05/pippin/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/mattwag05/pippin/compare/v0.41.1...v1.0.0
[0.41.1]: https://github.com/mattwag05/pippin/compare/v0.41.0...v0.41.1
[0.41.0]: https://github.com/mattwag05/pippin/compare/v0.40.0...v0.41.0
[0.40.0]: https://github.com/mattwag05/pippin/compare/v0.39.0...v0.40.0
[0.39.0]: https://github.com/mattwag05/pippin/compare/v0.38.1...v0.39.0
[0.38.1]: https://github.com/mattwag05/pippin/compare/v0.38.0...v0.38.1
[0.38.0]: https://github.com/mattwag05/pippin/compare/v0.37.0...v0.38.0
[0.37.0]: https://github.com/mattwag05/pippin/compare/v0.36.1...v0.37.0
[0.36.1]: https://github.com/mattwag05/pippin/compare/v0.36.0...v0.36.1
[0.36.0]: https://github.com/mattwag05/pippin/compare/v0.35.0...v0.36.0
[0.35.0]: https://github.com/mattwag05/pippin/compare/v0.34.0...v0.35.0
[0.34.0]: https://github.com/mattwag05/pippin/compare/v0.33.0...v0.34.0
[0.33.0]: https://github.com/mattwag05/pippin/compare/v0.32.1...v0.33.0
[0.32.1]: https://github.com/mattwag05/pippin/compare/v0.32.0...v0.32.1
[0.32.0]: https://github.com/mattwag05/pippin/compare/v0.31.0...v0.32.0
[0.31.0]: https://github.com/mattwag05/pippin/compare/v0.30.0...v0.31.0
[0.30.0]: https://github.com/mattwag05/pippin/compare/v0.29.0...v0.30.0
[0.29.0]: https://github.com/mattwag05/pippin/compare/v0.28.0...v0.29.0
[0.28.0]: https://github.com/mattwag05/pippin/compare/v0.27.0...v0.28.0
[0.27.0]: https://github.com/mattwag05/pippin/compare/v0.26.0...v0.27.0
[0.26.0]: https://github.com/mattwag05/pippin/compare/v0.25.0...v0.26.0
[0.25.0]: https://github.com/mattwag05/pippin/compare/v0.24.3...v0.25.0
[0.24.3]: https://github.com/mattwag05/pippin/compare/v0.24.2...v0.24.3
[0.24.2]: https://github.com/mattwag05/pippin/compare/v0.24.1...v0.24.2
[0.24.1]: https://github.com/mattwag05/pippin/compare/v0.24.0...v0.24.1
[0.24.0]: https://github.com/mattwag05/pippin/compare/v0.23.0...v0.24.0
[0.23.0]: https://github.com/mattwag05/pippin/compare/v0.20.2...v0.23.0
[0.20.2]: https://github.com/mattwag05/pippin/compare/v0.20.1...v0.20.2
[0.20.1]: https://github.com/mattwag05/pippin/compare/v0.20.0...v0.20.1
[0.20.0]: https://github.com/mattwag05/pippin/compare/v0.19.0...v0.20.0
[0.19.0]: https://github.com/mattwag05/pippin/compare/v0.18.0...v0.19.0
[0.18.0]: https://github.com/mattwag05/pippin/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/mattwag05/pippin/compare/v0.16.0...v0.17.0
[0.16.0]: https://github.com/mattwag05/pippin/compare/v0.15.0...v0.16.0
[0.15.0]: https://github.com/mattwag05/pippin/compare/v0.14.3...v0.15.0
[0.14.3]: https://github.com/mattwag05/pippin/compare/v0.14.2...v0.14.3
[0.14.2]: https://github.com/mattwag05/pippin/compare/v0.14.1...v0.14.2
[0.14.1]: https://github.com/mattwag05/pippin/compare/v0.14.0...v0.14.1
[0.14.0]: https://github.com/mattwag05/pippin/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/mattwag05/pippin/compare/v0.12.0...v0.13.0
[0.12.0]: https://github.com/mattwag05/pippin/compare/v0.11.0...v0.12.0
[0.11.0]: https://github.com/mattwag05/pippin/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/mattwag05/pippin/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/mattwag05/pippin/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/mattwag05/pippin/compare/v0.4.0...v0.8.0
[0.4.0]: https://github.com/mattwag05/pippin/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/mattwag05/pippin/compare/v0.2.1...v0.3.1
[0.2.1]: https://github.com/mattwag05/pippin/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/mattwag05/pippin/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/mattwag05/pippin/compare/v0.1.0-beta...v0.1.0
[0.1.0-beta]: https://github.com/mattwag05/pippin/releases/tag/v0.1.0-beta
