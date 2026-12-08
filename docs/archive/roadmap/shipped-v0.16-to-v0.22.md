# Shipped: v0.16.0 to v0.22.0

> Archived 2026-12-08 from docs/ROADMAP.md. [`CHANGELOG.md`](../../../CHANGELOG.md) is the authoritative shipped record for v0.23.0 onward; this per-version log is kept only for the v0.16 to v0.22 era.

### v0.22.x: Concurrency & MCP polish

- Cooperative-thread fixes (`pippin-3re`, `pippin-f1n`, `pippin-ka7`), `process.waitUntilExit`, `DispatchSemaphore.wait`, and `sendSynchronousRequest` no longer stall the cooperative pool when called from async commands. New `detachBlocking` helper.
- MCP-aware AI request budget (`pippin-5et`): Ollama 2s preflight, `PIPPIN_MCP=1` shortens AI timeouts to 50s under MCP.
- Mail bridge soft-timeout fixes (`pippin-kis`, `pippin-tl8`): `mail_list` and `mail_activity` no longer time out under MCP clients.
- Notes JXA pre-loop budget guard (`pippin-4as`): large vaults emit `timedOut: true` partial results instead of busting the ScriptRunner cap.
- BatchBudget (`pippin-55e`): `memos export/transcribe --all` bound to 50s under MCP; partial results + warning instead of mid-batch SIGKILL.
- Unified `MailBridge.ScanMeta`/`ScanResponse`/`ScanOutcome` (`pippin-660`).
- `pippin doctor --latency` Mail bridge probes (`pippin-11e`).
- Surfaced previously-silent `outcome.timedOut` in DigestCommand, MailAICommand, StatusCommand (`pippin-6tg`, `pippin-53p`).

### v0.20.x: Bridge & agent envelope

- Agent-mode envelope v1: every `--format agent` response carries `{v, status, duration_ms, data|error}`.
- ContactsBridge with `Outcome<T>` soft-timeout pattern.
- `pippin do`: natural-language plan-and-execute over the MCP tool registry.
- `pippin job`: detached background subprocesses with status/poll/wait.
- `pippin batch`: parallel sub-command dispatch in one call.

### v0.18.x: Apple app coverage

- Mail watch mode (`pippin-lhh`): newline-delimited JSON event stream.
- Mail triage rules engine (`pippin-ace`): persistent rules in `~/.config/pippin/triage-rules.json`.
- Calendar smart-create + conflict detection (`pippin-arr`).
- Reminders smart-create (`pippin-mfe`).
- REPL tab completion (`pippin-ypg`).
- Contacts read support: `search`, `show`, `groups` (write deferred, `pippin-83z`).

### v0.16.0

- SKILL.md agent discovery manifest (`pippin-7rd`)
- `pippin status` introspection command (`pippin-4eg`)
- `runConcurrently` refactor (`pippin-jgq`)
- Universal `--json` / `--format agent` on all commands (`pippin-6k6`)
- Session state persistence (`pippin-mqt`)
