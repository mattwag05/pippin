# What Pippin returns

One JSON document per call. There is no other format.

```json
{"v":4,"status":"ok","duration_ms":138,"data":[{"id":"7C2F:4E1A90B2","title":"Team standup","startDate":"2027-01-08T09:00:00-05:00","endDate":"2027-01-08T09:15:00-05:00","isAllDay":false,"calendarTitle":"Work"}]}
```

```json
{"v":4,"status":"error","duration_ms":44,"error":{"code":"access_denied","message":"...","next_step":{"retryable":false,"human_action":"..."}}}
```

| Field | Meaning |
|---|---|
| `status` | `ok` or `error`. Read it first. |
| `data` | The answer. A list is always an array. |
| `partial` | `true` when the answer is incomplete. |
| `warnings` | Remarks that do not stop the call. |
| `next_cursor` | There is another page. Pass it as `cursor` with the same filters. |
| `content_trust`, `untrusted_fields` | Which fields hold other people's text (MCP only). |
| `security_notes` | Pippin's own warnings about that text: `kind`, `note` and `message_id`. |
| `error.code` | A fixed name. Decide by this, not by `message`. |
| `error.next_step` | `retryable`, and perhaps `retry_after_seconds`, `next_call` (make this call instead) or `human_action` (tell the user). |

- List rows hold the main fields and a short id. `fields` picks others, and `all` returns every field.
- A calendar alert is an object: `{"type":"relative","offsetSeconds":-1800,"display":"30 minutes before"}`. Show `display`.
- An all-day event has dates without a time.
- A create, edit, delete or send returns `success`, `action` and `details`.

Exit codes at the command line: 0 ok, 2 bad input, 3 not found, 4 permission or setup, 5 failure, 7 timeout or rate limit.
