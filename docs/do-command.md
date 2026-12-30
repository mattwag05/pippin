# `pippin do`: plan and execute

`pippin do "<intent>"` hands the AI provider the MCP tool registry and the natural-language intent, gets a plan, checks it, then executes it. There is one planning round. An invalid plan gets one repair attempt that keeps the original intent. Each planned step runs as a `pippin <cmd> --format agent` subprocess; the result is merged back into the response.

```bash
pippin do "what's on my calendar today and any overdue reminders?"
pippin do "list my icloud inbox" --dry-run
```

## Options

| Option | Meaning |
| --- | --- |
| `--provider` | `ollama`, `claude`, `openai` or `apple`; overrides the config file ([ai-providers.md](ai-providers.md)). |
| `--model` | Model name for the chosen provider. |
| `--api-key` | API key for the Claude provider; overrides env and Vaultwarden. |
| `--max-steps` | Maximum plan length, default 5, range 1 to 20. |
| `--dry-run` | Plan only. Prints the plan as `.data` and executes nothing. |
| `--exclude-data` | Comma-separated personal data the plan must not touch: `mail`, `messages`, `notes`, `contacts`, `calendar`, `reminders`, `memos`. Merged with exclusions stated in the intent. |

An unknown `--exclude-data` kind is refused with the valid list.

## How it decides

The planner ([pippin/Planner/](../pippin/Planner/)) picks tools by the registry's own metadata, so every step is a command Pippin itself exposes. A step that would read data you excluded is refused at planning time: each tool maps to the personal-data kinds it can touch, and a plan step is rejected when it needs a kind on the exclusion list.

Exclusions also come from the intent itself: a short model call reads which data it rules out ("don't touch my email"). That is best effort, while `--exclude-data` is enforced. Both are merged and reported as `excluded_data`. A tool that opens several apps counts for each: `status` and `doctor` open Mail, Notes, Calendar and the rest, and `job_*` and `batch` count as touching everything.

## What comes back

The answer holds `dry_run`, `executed`, the steps and `final_answer`. `executed` is `true` only when at least one tool ran. `final_answer` is the planner's note, not evidence that anything happened. A request Pippin cannot carry out comes back as no steps and an explanation. A blank, cut-off or filtered model reply fails as `incomplete_completion`.

## What it does not do

`do` does not give the planner the MCP safety gate's powers. Each step runs as a plain CLI subprocess (`pippin <cmd> --format agent`). The plain CLI does not pass through the MCP policy gate: no policy rules, no confirm tokens, no rate limits, no action log, no undo for its steps ([safety-model.md](safety-model.md), "Scope: MCP only").

The CLI's own gates still apply, so a planned write does not silently go through. `mail send` previews without sending unless `--confirm` is passed. `messages send` defaults to `--draft`; autonomous delivery needs the triple gate. Deletes need `--force`. The Messages audit log still records Messages reads and sends. A step that fails stops the plan: later steps were planned on the assumption it worked, and the steps that did run are returned with the failure.

## Related

- The MCP server exposes the same tool registry; see [mcp-server.md](mcp-server.md).
- The planner's tool-data map and schema validation live in [pippin/Planner/](../pippin/Planner/): `IntentPlanner.swift`, `SchemaValidator.swift`, `ToolDataAccess.swift`.
