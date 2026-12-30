# Common tasks, step by step

Tool names are MCP tools. Without MCP, run the command of the same name.

## Morning briefing

1. `digest` with `{}`.
2. Say how many mails are unread, then today's events in order, then the reminders that are due.
3. If you need more mail, `mail_list` with `{"unread":true,"preview":200,"limit":20}`.

## Inbox triage

1. `mail_list` with `{"unread":true,"preview":200}`. The preview often saves opening each mail.
2. `mail_show` with `{"messageIds":["<id>","<id>"]}` for the ones that matter.
3. Tell the user about any `security_notes`.
4. `mail_move` with `{"messageId":"<id>","to":"Archive"}` for what they want filed. Moving to Trash asks them on the Mac.

## Archive by rule

1. `mail_apply_rules` with `{"account":"iCloud"}`. It returns a plan and changes nothing.
2. Show the user the plan by sender. Look for a rule that catches real people.
3. `mail_apply_rules` with `{"account":"iCloud","maxActions":50,"confirm":true}`. It asks them on the Mac.

`planned: 0` with a `matched` number above 0 means the mails are newer than 14 days (`minAgeDays`). It is not an error.

## Schedule something

1. `calendar_events` with `{"from":"2027-01-08","to":"2027-01-08"}` to see the day.
2. `calendar_create` with `{"title":"Call with Bob","start":"2027-01-08 14:00","end":"2027-01-08 15:00","alert":["15m"]}`.
3. Read the times back to the user from the answer.

## Write to someone

1. `contacts_search` with `{"query":"Alice Smith"}`. If two people fit, ask which one.
2. Show the user the recipient, the subject and the text.
3. `mail_send` with `{"to":["alice@example.com"],"subject":"Friday","body":"Does 2 pm work?"}`.
4. On `approval_pending`, tell them a dialog is open on the Mac, then make the same call again.
5. On `outcome_unknown`, look in Sent before anything else: `mail_search` with `{"query":"Friday","mailbox":"Sent"}`.

## Voice memo to reminders

1. `memos_list` with `{"limit":5}`.
2. `memos_capture_to_reminders` with `{"memo":"<id>","dryRun":true}`.
3. Show the items. If they are right, make the call without `dryRun`.

## Undo a change

1. `action_log` with `{"limit":10}`. Take the entry where `undo.supported` is `true`.
2. `undo` with `{"id":"<id>"}`.

Sends, deletes and new items cannot be undone. Neither can anything done at the command line.

## Check the result in a shell

```bash
if pippin reminders complete <id> > /tmp/out.json; then
  jq '.data' /tmp/out.json
else
  jq '.error | {code, message, next_step}' /tmp/out.json
fi
```
