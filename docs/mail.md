# Mail

What the mail commands do beyond list, show and send: speed, scam checks, archiving by rule, and the AI commands. Every command and flag is in [cli-reference.md](cli-reference.md); `pippin mail <command> --help` prints the details.

## Speed

With Full Disk Access, `mail list`, `mail search`, `mail activity` and `mail mailboxes` read Mail's own on-disk index in milliseconds. `pippin doctor` shows whether that works. Without it, Pippin can build an index of its own:

```bash
pippin job run -- mail cache fill
```

Read state still comes from Mail on every call. A mailbox the index has not finished is read from Mail directly, which can hit a time limit on large mailboxes. Add `--account` or a date range. A scan that times out with matches returns them with `partial: true`. One that times out with no matches fails as `search_incomplete`, so an unfinished search never looks like an empty one.

- `--body` also searches message text and is slower. Hits found in the text carry a `bodyPreview`. For a sender, use `--from` without `--body`.
- `mail show` keeps message bodies in `~/.config/pippin/mail-cache.db`, so a second read is fast. `--no-cache` reads from Mail again. `pippin mail cache warm --limit 50` fetches recent bodies ahead of time.
- An agent gets the first 20,000 characters of a body and no HTML. `maxBody` changes the limit, `bodyOffset` reads on from there, and `includeHtml` adds the HTML (`--max-body`, `--body-offset` and `--include-html` at the command line, where nothing is cut by default).
- Previews from Mail's index are opt-in: set `"mail": { "previewFromIndex": true }` in `~/.config/pippin/config.json`. They are Mail's own summary and not the start of the body, which is why this is off by default.

`date` is the time the sender declared. A row can also have `receivedAt`. Date filters, sorting and the age check of `apply-rules` use `receivedAt` when it exists, so a wrong sender date changes neither.

## Scam and header checks

`mail show` lists structural warning signs in `headerAnomalies`: a Reply-To on another domain, hidden recipients, SPF, DKIM or DMARC failures, and a change from the sender's history. A passing check never hides a warning, because a hijacked account signs its mail correctly. List, search and activity show these only for messages whose headers are already cached, so a row without one has not necessarily been checked.

`mail verify` also reads the raw message into `authChain`: every Received hop, Authentication-Results entry, ARC set and DKIM signature. Failures in older entries and a broken ARC chain (`cv=fail`) count toward the verdict.

Over MCP, `security_notes` beside `data` carries warnings about likely scams. How often they are right, and wrong, is in [safety-model.md](safety-model.md#security-notes).

## Archiving by rule

`~/.config/pippin/triage-rules.json` holds your rules. `mail triage` uses them to classify. `mail apply-rules` carries out their `moveTo` and `markRead`.

```json
[
  { "id": "delta", "name": "Delta receipts", "enabled": true, "conditionOperator": "and",
    "conditions": [{ "field": "sender", "operator": "contains", "value": "@t.delta.com" }],
    "action": { "moveTo": "Archive", "markRead": true } }
]
```

```bash
pippin mail apply-rules                          # prints the plan and changes nothing
pippin mail apply-rules --live                   # moves and marks
pippin mail apply-rules --account Work --min-age-days 30 --max-actions 50
```

- `--min-age-days` (default 14) leaves newer mail alone. A message with an unreadable date stays put.
- `--max-actions` (default 200) caps a run, oldest first, so repeated runs clear a backlog.
- `--skip-unread` spares unread mail. A rule with `skip: true` never acts.
- The plan groups messages by sender. Read it first: that is how you see a rule that reaches too far.
- A message that cannot be reached is recorded as a failure and the run continues.

Over MCP, `mail_apply_rules` returns the plan. With `confirm: true` it asks the person at the Mac first.

## AI commands

The model comes from [ai-providers.md](ai-providers.md). Over MCP the owner's config file chooses it, and an agent cannot.

| Command | MCP tool | What the model sees |
| --- | --- | --- |
| `mail triage` | `mail_triage` | Subject, sender and date of each message. Never a body. |
| `mail extract <id>` | `mail_extract` | One message's text. Returns dates, amounts, contacts and action items. |
| `mail sanitize <id>` | `mail_sanitize` | Nothing: fixed patterns look for text that gives orders to an AI. With `--ai-assisted`, one message's text. |
| `mail index` | none | Subject, sender and date of each message, turned into vectors. The body is read only to notice a change. |
| `mail search --semantic` | `mail_search` with `semantic` | Your query, turned into a vector. |

`mail triage` runs your rules first and sends the model only what they leave open. `--no-rules` skips them, and `--rules-file` names another file. The categories are `urgent`, `actionRequired`, `informational`, `promotional` and `automated`, each with an urgency number.

Semantic search needs `mail index` first. An empty index fails as `empty_embedding_index`. Vectors from different models cannot be compared, so after changing the model run `mail index` again; until then the search reports `no_embeddings_for_model`. The embedding provider is `ollama` or `openai`, with `nomic-embed-text` as the default model for `ollama`.
