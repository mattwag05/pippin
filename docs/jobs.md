# Jobs and schedules

`pippin job` runs Pippin commands in the background and on a schedule. Each job is a detached process. Its record and logs live under `~/.cache/pippin/jobs/<id>/`: `status.json`, `stdout.log` and `stderr.log`. The logs can tail mail and note text, so they are written owner-only (mode 0600), and the status file is replaced by an atomic rename so an interrupted write never leaves a half-written record.

## Commands

| Command | What it does |
| --- | --- |
| `pippin job run -- <argv>` | Fork a detached Pippin sub-command and return a job_id immediately. |
| `pippin job run --wait -- <argv>` | Stay in the foreground until the job ends, then print its final record. |
| `pippin job show <id> [--tail <bytes>]` | Status plus stdout and stderr tails (default 4096 bytes). The id resolves by unambiguous prefix. |
| `pippin job list [--limit N] [--status <s>]` | Recent jobs, default 20, filtered by `running`, `done`, `error`, `killed` or `skipped`. |
| `pippin job wait <id> [--timeout <s>]` | Block until a terminal state, then print it. Default timeout 300 s, 0 means unbounded. `--poll-ms` sets the poll interval (default 200). |
| `pippin job logs <id> [--stream] [--stderr]` | Print the job's output, or follow it until the job ends. |
| `pippin job gc [--older-than <age>]` | Delete finished jobs older than this (default 7d). |
| `pippin job schedule ...` | Run a command on a recurring schedule. See below. |
| `pippin job schedules` | List recurring schedules with the status of their last run. |
| `pippin job unschedule <id>` | Remove a schedule: unloads and deletes its LaunchAgent. |

## Schedules

A schedule is a LaunchAgent that starts `pippin job run` on a timer. Exactly one of `--every` or `--cron`:

```bash
pippin job schedule --every 6h -- mail index
pippin job schedule --cron "30 7 * * 1,2,3,4,5" -- digest
```

`--every` takes an interval such as 15m, 6h or 1d; the minimum is 1m. `--cron` takes five fields, minute hour day-of-month month day-of-week. Each field is a number, `*` or a comma list; ranges and steps are refused, so an accepted schedule is easy to read in `job schedules`.

A fire is skipped while the previous job from the same schedule is still running: the skipped fire is recorded with status `skipped` and error_code `overlap`. Long jobs never pile up.

A schedule runs the binary path that was current when you made it. If you move the binary, make the schedule again. MCP has no tool for schedules.

## Status

`running`, `done` (exit 0), `error` (any other exit), `killed` (ended by a signal) and `skipped`. An id is 16 hex characters, and every command takes the first few as long as they are unambiguous.

## Under MCP

The MCP tools are `job_run`, `job_list`, `job_show` and `job_wait`. `job_run` forks a subprocess, so it is a mutating tool: remote clients in the default read-only mode do not see it ([remote-access.md](remote-access.md)). The other three are read-only. `job_show` and `job_wait` tails are marked untrusted downstream ([safety-model.md](safety-model.md)).

A job belongs to the caller that started it. `job_list`, `job_show` and `job_wait` show only your own jobs, so one agent cannot see, wait on or read another caller's job. A job also keeps the limits of the caller that started it, so a job an agent starts stays inside that agent's accounts, mailboxes and read tools. `AgentAccessTests.testOneCallersJobsAreAbsentToAnother`, `AgentAccessTests.testAJobKeepsItsCallersLimitsAndLosesOnlyTheClamp`

What a job may run is limited: the argv must be a command that has an MCP tool of its own (`command_not_allowed`), `batch`, `job_run` and `undo` cannot be nested (`nested_dispatch_not_allowed`), `--autonomous` needs the owner (`autonomous_not_allowed`), `messages send` cannot run without `--draft` (`draft_required`), and a command the safety policy denies, confirms, approves or rate limits, a protected command, `calendar_edit` or a limited write returns `direct_call_required`. That is `MCPCommandPolicy`; call the tool directly or use `batch` with `calls` for reviewed changes.

`job run` itself starts the job through the hidden `job-runner-internal` command. It exists for the runner; do not call it directly.
