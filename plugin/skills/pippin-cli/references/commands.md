# Pippin commands

The commands an agent uses most, with their main flags. `pippin <command> --help` prints the rest. The MCP tool has the same name with underscores (`pippin mail apply-rules` is `mail_apply_rules`), and its arguments are the flags in camelCase (`--add-phone` is `addPhone`).

Every command prints one JSON envelope. List commands take `--fields a,b` or `--fields all`.

## mail

An id is `account||mailbox||number`. Copy it whole.

```bash
pippin mail accounts
pippin mail mailboxes --account Work
pippin mail list --account Work --unread --limit 20 --preview 200
pippin mail search "invoice" --from billing@vendor.com --after 2027-01-01   # --body also searches the text, slowly
pippin mail activity --since 2027-01-04               # several mailboxes at once: INBOX and Sent
pippin mail show <id>                                 # several ids read several mails
pippin mail verify <id>                               # compare the headers with the sender's history
pippin mail attachments <id> --save-dir ~/Downloads
pippin mail mark <id> --read                          # or --unread
pippin mail move <id> --to Archive                    # also Trash, Junk, Sent, Drafts
pippin mail send --to sam@example.com --subject "Hi" --body "Hello" --attach ~/Documents/plan.pdf --confirm
pippin mail reply <id> --body "Thanks" --confirm      # stays in the thread
pippin mail forward <id> --to sam@example.com --confirm   # attachments go along; --no-attachments leaves them out
pippin mail triage --limit 20                         # sorts by urgency with AI; subject, sender and date only
pippin mail apply-rules --max-actions 50              # shows the plan; --live moves and marks
pippin mail extract <id>                              # dates, amounts, contacts, action items, with AI
pippin mail sanitize <id>                             # looks for text that gives orders to an AI
```

Without `--confirm`, `send`, `reply` and `forward` only preview. `--from` picks the sending account.

## calendar

```bash
pippin calendar list
pippin calendar today
pippin calendar remaining                             # from now to midnight
pippin calendar upcoming                              # the next 7 days
pippin calendar events --from 2027-01-04 --to 2027-01-08 --calendar-name "Work"
pippin calendar search "standup" --from 2027-01-01 --to 2027-01-31
pippin calendar conflicts --range week
pippin calendar show <id>
pippin calendar create --title "Dentist" --start "2027-01-08 09:00" --end "2027-01-08 10:00" --alert 1d --alert 1h
pippin calendar create --title "Standup" --start "2027-01-04 09:00" --repeat "weekly on mon,wed for 10 times"
pippin calendar smart-create "Lunch with Sam next Friday at noon" --dry-run
pippin calendar edit <id> --start "2027-01-08 11:00" --end "2027-01-08 12:00"
pippin calendar edit <id> --occurrence 2027-01-11 --location "Room 2"      # one date of a series
pippin calendar edit <id> --repeat none --span future --occurrence 2027-03-01
pippin calendar delete <id> --force
pippin calendar agenda --days 3                       # a written summary, with AI
```

- `--end` defaults to one hour after `--start`.
- `--alert` takes `15m`, `1h` or `2d` before the start. It can be repeated and replaces every alert. `none` clears them.
- `--repeat` takes `daily`, `weekdays`, `weekly on mon,thu`, `monthly`, `yearly` or `every 2 weeks`, with `until 2027-06-30` or `for 10 times` at the end.
- `none` clears `--location`, `--notes` and `--url` in `edit`.

## reminders

```bash
pippin reminders lists
pippin reminders lists create "Groceries"             # returns the list if it exists
pippin reminders list --list "Home" --due-before 2027-01-31
pippin reminders list --completed
pippin reminders search "report"
pippin reminders show <id>
pippin reminders create "Pay rent" --due 2027-01-01 --repeat monthly --list "Home"
pippin reminders create "Call Tokyo" --due "2027-01-04 09:00" --timezone Asia/Tokyo --alert 1d
pippin reminders create "Return book" --location "Library" --latitude 39.33 --longitude -82.10 --on arrive
pippin reminders smart-create "call the dentist Friday at 9am"
pippin reminders edit <id> --due none --append-notes "bring the form"
pippin reminders complete <id>
pippin reminders delete <id> --force
```

| Flag | Takes | Note |
|---|---|---|
| `--due` | `2027-01-04` or `2027-01-04 09:00` | A date alone is all day. |
| `--repeat` | `daily`, `weekdays`, `weekly on mon,thu`, `monthly`, `yearly`, `every 2 weeks`, with `until 2027-06-30` at the end | Needs `--due`. |
| `--alert` | `15m`, `2h`, `1d` before, or a date and time | Can be repeated. Replaces every alert. |
| `--timezone` | `Asia/Tokyo` | For the due time. |
| `--location` | a name, with `--latitude` and `--longitude` | `--radius` in meters, `--on arrive` or `leave`. |
| `--priority` | `high`, `medium`, `low`, `none` | |
| `--url` | `https://example.com` | Also copied into the notes, where the app shows it. |
| `--append-notes` | text | `edit` only. `--notes` replaces. |

In `edit`, `none` clears `--due`, `--repeat`, `--alert`, `--location` and `--url`. The title is not a flag in `create`: `reminders create "Pay rent"`. Pippin cannot read or write flags, tags, subtasks, sections or images.

## notes

```bash
pippin notes folders                                  # account, path and id of each folder
pippin notes folders create "2027" --folder "Work"    # inside Work
pippin notes list --folder "iCloud/Work/Archive" --limit 20
pippin notes search "kickoff" --account "iCloud"
pippin notes show <id>
pippin notes create "Kickoff" --body "Three points." --folder "Work"
pippin notes edit <id> --body "One more point." --append
pippin notes edit <id> --title "New title"
pippin notes delete <id> --force                      # goes to Recently Deleted
```

- `--folder` takes a name, a path or an id. If a name fits several folders, the error `ambiguous_folder` lists their paths.
- `--body` without `--append` replaces the whole text.
- `note_has_attachments` means the edit would delete images or files. Write a new note instead. `--force` deletes them.

## contacts

```bash
pippin contacts search "Alice"                        # --email or --phone search those instead of the name
pippin contacts show <id>
pippin contacts list --group "Family"
pippin contacts groups
pippin contacts create --first Alice --last Smith --phone mobile:555-010-0199 --email work:alice@example.com
pippin contacts edit <id> --add-phone home:555-010-0142 --remove-email old@example.com
pippin contacts delete <id> --force
```

`--add-` and `--remove-` keep the other entries. `--phone` and `--email` in `edit` replace the whole list.

## messages

```bash
pippin messages list --since-hours 48
pippin messages search "lunch"
pippin messages show <id>
pippin messages send --to "Sam Rivera" --body "Running late" --confirm   # without --confirm: a draft, not sent
pippin messages exclude list                          # conversations hidden from every read
```

An agent on this Mac reads every conversation the user did not hide. If the user allowed only some or none, a warning says so and gives the command that changes it. Sign-in codes come as `[code hidden]`. If `scan_truncated` is `true`, older messages were not searched: add `--since-hours` or say so.

## memos

```bash
pippin memos list --since 2027-01-01
pippin memos info <id>
pippin memos transcribe <id>
pippin memos summarize <id> --template meeting-notes
pippin memos export <id> --output ~/Desktop --transcribe --sidecar-format txt
pippin memos capture --to-reminders --dry-run         # action items of the newest memo; tool memos_capture_to_reminders
pippin memos delete <id> --force                      # goes to Recently Deleted; Voice Memos must be closed
```

## The rest

```bash
pippin digest --skip notes                            # unread mail, today's events, due reminders, recent notes
pippin actions extract --days 14                      # promises in sent mail and notes; --create adds reminders
pippin batch --entries '[{"cmd":"mail","args":["accounts"]},{"cmd":"calendar","args":["today"]}]'
pippin job run -- memos summarize --all               # then: pippin job wait <id>, pippin job show <id>
pippin status                                         # an overview of every app; slower than one app's list
pippin doctor                                         # permissions and setup, with what to do
pippin policy show                                    # which tools are allowed, denied or ask
pippin log --limit 20                                 # what agents changed over MCP
pippin undo <id>                                      # reverse one of them
```
