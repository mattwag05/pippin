# MCP Server Patterns

Load when editing `pippin/MCP/`, `McpServerCommand.swift`, or `ToolRegistry.swift`. For usage and wiring, see [mcp-server.md](../mcp-server.md).

## Never `print()` inside the mcp-server command

stdout is reserved for JSON-RPC framing: any stray print corrupts the transport. Diagnostics go to stderr via `MCPStdioWriter.log()`.

## Tool argv must always include `--format agent`

The child `pippin` process produces compact agent JSON that the server wraps verbatim as `content[0].text`. A lint test (`testAllArgvEndWithFormatAgent`) enforces this across the registry.

## Exit-code-to-error mapping

When the child exits non-zero, stdout contains the error envelope (`{"v":4,"status":"error","duration_ms":N,"error":{"code":"snake_case","message":"...","next_step":{...}}}`) from `printAgentError`. The server passes this through as the tool result text with `isError: true`. Do NOT convert it to a JSON-RPC-level `-326xx` error: those are reserved for protocol-level failures (unknown method, malformed request, launch failure).

## ArgumentParser error messages in agent mode (pippin-kzi)

ArgumentParser wraps thrown `ValidationError`s in non-public `CommandError`/`ValidationError` whose `localizedDescription` is the opaque "(ArgumentParser.CommandError error 1.)", so `--format agent` (and every MCP tool call) lost the actionable text humans see. `AgentError.from` recovers it via `AgentError.argumentParserMessage`, an injected `{ Pippin.message(for: $0) }` hook set in `Pippin.main()` (same injection pattern as `ShellCommand.parser`), gated on `String(reflecting: type(of: error)).hasPrefix("ArgumentParser.")`. Don't replace the hook with `error.localizedDescription`: it regresses to the opaque form.

## Binary path resolution

`MCPServerRuntime.resolvePippinPath()` uses `CommandLine.arguments[0]` + `realpath` so the child is the exact same binary as the parent, not whatever `pippin` resolves to on `$PATH`. This matters when Pippin is run via a symlink (Homebrew shim).

## Hard timeout in `runChild` (60s default)

`MCPServerRuntime.runChild` enforces a hard timeout (`defaultChildTimeoutSeconds = 60`) using SIGTERM → SIGKILL+2s, mirroring `ScriptRunner.run`. Without it, a wedged child (e.g. `osascript` stuck on an unresponsive Mail.app) blocks the JSON-RPC loop forever. On expiry the runtime throws `MCPServerRuntimeError.childTimedOut(seconds:)`, and the dispatcher surfaces it as an `isError: true` MCPToolCallResult (tool-level failure, not protocol-level).

**Bridge tools must self-bound well below 60s.** Search uses a 22s JXA-loop soft cap (`softTimeoutMs`) and a 30s ScriptRunner cap; on soft-timeout it returns partial results plus `meta.timedOut=true` and an envelope-level `warnings: [...]` advisory. The MCP hard timeout exists only as a last-resort failsafe.

### What the timeout kills, and what it tells the caller

`runChild` uses `posix_spawn`, not `Foundation.Process`, because only that can put the child in its own process group. The MCP dispatcher (and `batch` under MCP) pass `ownProcessGroup: true`, and the timeout signals the group, so the `osascript` a bridge spawned dies with its parent. Terminal callers (`pippin do`, CLI `batch`) keep the child in the foreground group so Ctrl-C still reaches it.

Every tool declares `effect:` (`.readOnly` or `.mutating(verifyWith:)`); `ToolEffectTests` pins the mutating set and fails on an unclassified tool. A timeout on a mutating tool is `outcome_unknown`, not retryable, with a `next_call` to the verify tool. Only read-only tools get the retryable `child_timed_out`. The same field feeds the `readOnlyHint` / `destructiveHint` annotations in `tools/list`.

## Every mutating tool call goes through `SafetyGate`

`MCPDispatcher.makeToolCallResponse` hands any tool whose `effect` is not `.readOnly` to `SafetyGate.run` (`pippin/Safety/`): policy, the owner's dialog, confirm token, rate limit, action log, undo record, idempotency key, and `dryRun` for tools with no dry run of their own. Put shared write behavior there, not in a tool. It strips `confirmToken` and `idempotencyKey` before `SchemaValidator` runs and adds them (and `dryRun`) to the schema in `MCPTool.descriptor`, so no tool declares them; the golden input schemas are generated from the descriptor. `tools/list` leaves out denied tools and shows `confirmToken` only under a `confirm` rule (`SafetyGate.listed`). The gate sets the tool's own `confirm: true` once the owner said yes or a token is valid. A dry run is recognized by `--dry-run` in the built argv. Tests that reach the dispatcher without injecting a gate write under a temp directory (`SafetyPaths`), never the real log. Claims and their tests: [safety-model.md](../safety-model.md).

`batch` and `job_run` skip the dispatcher, so `MCPCommandPolicy.check` refuses a command whose tool the policy gates (`direct_call_required`).

A new tool must also be classified in `UntrustedContent` (`fields` or `noExternalText`): the dispatcher adds `content_trust` and `untrusted_fields` to every result of a tool listed in `fields`.

## `batch` and `job_run` only reach commands that have a tool

Under MCP both resolve their raw argv through `MCPCommandPolicy.check`: the argv must start with a registered tool's command path, `batch` and `job run` cannot be nested, `--autonomous` is refused and `messages send` needs `--draft`. A new tool whose CLI path is not `<group> <rest-with-dashes>` needs a `pathOverrides` entry (`testCommandPathIsThePrefixOfEveryToolsArgv` says so). `batch` entries share the 50s `BatchBudget`; entries that run out of time carry their own error and the envelope is `partial`.

## Arguments that cannot reach argv

A NUL in any string argument is refused (`SchemaValidator`, and again in `runChild`): argv cannot hold one. A bare positional id that starts with `-` is refused by the `.positional` binding (`ArgHelpers.notFlagLike`), because ids sit before the options where `--` cannot go.

## Optional `warnings` + `partial` in agent envelope

`AgentOkEnvelope` carries an optional top-level `warnings: [String]?` and, since pippin-1son (2026-07-30), an optional `partial: Bool?`. Both are omitted when empty or false, so consumers reading only `.data` are unaffected and no schema bump was needed. `output.emit(timedOut:)` sets `partial: true` automatically; `emit(extraWarnings:)` merges non-timeout advisories such as fast-path fallback reasons into `warnings`. A timed-out search with nonempty results remains partial success. A timed-out search with an empty result or page throws `MailBridgeError.searchIncomplete`, yielding `status:error` and code `search_incomplete` so an agent cannot mistake incomplete coverage for no matches. Its `next_step` is retryable (`retryable: true`): the guidance says to narrow and re-run, and the narrowed query is the same call.

## Schema `default:` is advisory: it never reaches argv

An MCP arg the client omits is simply absent from `buildArgs`' input; the child then applies the **CLI** default, whatever the schema's `default:` claims. When the MCP-facing default must differ from the CLI default, `buildArgs` has to inject the flag explicitly: e.g. `mail_activity` emits `--preview=0` when `preview` is omitted (MCP default 0, CLI default 200). Test the omitted-arg case in `ToolRegistryTests`, not just the explicit one.

## Installed schema changes require a client reconnect

The registry is evaluated by the installed binary, but MCP clients commonly
cache `tools/list` until the stdio connection ends. After `make install`, verify
the binary with `pippin mcp-server --list-tools`, then reconnect the client or
start a new session. Do not reimplement an apparently missing flag until the
fresh installed schema and a fresh MCP connection both disagree with source.

## ToolRegistry argv must be ArgumentParser-safe

A spec's `.arg("name", "--flag")` binds the value as `--flag=value`. Give free text (search queries, titles) the `.trailing` binding, which puts it last behind a `--` separator. A value starting with `-` (search body `-19%`, markdown-bullet title `- item`) otherwise trips ArgumentParser and fails the whole tool call. `JSONValue.intValue` clamps out-of-range doubles to nil so a huge `{"limit": 1e19}` can't crash the child.

## Slow / AI-scan tools must be BatchBudget-aware

The MCP layer SIGKILLs any child exceeding ~60s. A tool whose command runs per-item AI calls (e.g. `actions extract`) must bound its work with `BatchBudget.forCurrentContext()` (50s under MCP) and return partial results + a `timedOut` warning, or it dies mid-scan. See `ActionExtractor.extract(budget:)` + `runConcurrentlyWithBudget`. Docs also steer such commands to `job_run`.

## Adding a tool: one test hardcodes the count, three don't

`JSONRPCTests` and `CLIIntegrationTests` compare against `MCPToolRegistry.tools.count` (no edit needed), but **`InProcessToolsTests.testRegistryToolCount` hardcodes the literal**: it is the one that fails, and it is not in the MCP test file you'd think to check. Also update `docs/mcp-server.md` (the "N tools" line + tool table), `README.md`, and your local (gitignored) `CLAUDE.md` if you keep one. Do NOT touch `AgentInfoCommandTests.testEnvelopeEncodesSnakeCaseKeys`: its `toolCount: 44` is a snake_case *encoding fixture*, not the real count.

## Every tool's argv is parsed against its real command group

`ToolRegistryTests.testAllArgvParseAsRealCLICommands` runs each built argv through its group's `parseAsRoot` (the root `Pippin` lives in the executable target and can't be imported by tests). This catches a typo'd subcommand, a renamed flag, or a `validate()` precondition the tool fails to satisfy: none of which any test caught before. A new top-level command must be added to its `groups` map.

`sampleArgs` is ONE permissive superset object, not a per-tool switch: add a case only when a key genuinely conflicts. Two do: **`to` means three different things** (recipient array for `mail_send`/`reply`/`forward`, message handle for `messages_send`, destination mailbox for `mail_move`).

## Write-safety gates live in `buildArgs`, before the child spawns

`ArgHelpers.dryRunUnlessConfirmed` (the argv of a send previews unless `confirm` is true, which the safety gate sets after the owner's yes) and `ArgHelpers.forceFromConfirm` (deletes throw without `confirm: true`). The delete gate must stay pre-spawn: `contacts delete` blocks on `readLine()` without `--force`, so letting the omission through hangs the tool call for the full 60s child timeout instead of erroring. Verified by timing in `e2e-smoke.sh`, not by exit code.

## In-process tools run the CLI command, with a deadline

23 read tools run in-process (`MCPInProcessTools`); [architecture.md](../architecture.md#in-process-tools) lists them. The Mail ones move to a child when they ask for bodies, semantic search or previews. They parse the same argv a child would get and call the same `AgentCommand.execute()`, so the two paths cannot drift. A blocking framework call can only be abandoned, not killed, so each gets a 25s deadline; on expiry the tool routes through a child for the rest of the session. Other JXA, AI, browser, audio and every write stay in children, where a hard kill exists.

## The script budget is per command, never per process

The under-MCP script budget is 55s measured from each `ScriptRunner.run` call. It is not process uptime: the stdio server is long-lived, and before pippin-nh3g the budget subtracted `ProcessTable.startTime(of: getpid())`, so after 55s of server idle every in-process call computed a negative budget and failed instantly with `timeout` before osascript started. The per-request deadlines are the runtime's job: 60s child kill, 25s in-process deadline with demote. `ScriptRunnerError.launchAborted` covers the rare pre-flight abort (budget already spent before the script starts); it keeps agent code `timeout` and `retry_after_seconds: 5`, but its message says nothing ran, instead of blaming Notes.app.

## Remote HTTP transport (`mcp-server --http`, `pippin remote`)

- Tailscale Serve publishes a whole port, not a path. `pippin remote setup` asks Tailscale to serve the chosen private port (8448 by default) and refuses when that port is busy, already forwarded, or published with Funnel. It also tears down a Funnel left by a server before 3.0. A port that already serves something else fails with `serve_port_in_use` and is never shared.
- A sign-in dialog must not be "compare and click". Anyone who guesses the URL can start a sign-in, and the Mac dialog then shows a genuine client name. The browser shows the code and the Mac asks for it, so only the person at that browser can finish. A `--client-hosts` entry (default `claude.ai` and `claude.com`) must match the client id's host, and the remote handler answers 403 to anything else.
- Requests that came through a Funnel are refused with 403, and a `Host` that is not the public origin is refused with 421. `RemoteSetupTests.testServeSetupRefusesAPortInUseOrPublic` and `testServeSetupPublishesOnlyTheChosenPrivatePort` cover the serve side; `RemoteHandlerTests` covers the request side.
- Claude follows MCP auth specs up to 2025-11-25 and still sends `initialize`; keep the handshake path working when changing the stateless one.
- Claude refreshes tokens both on a 401 and up to five minutes early, so two refreshes can race with one token. Refresh reuse revokes the grant only outside a 30-second window for the most recently spent token.
- The LaunchAgent must hold the invoked path (`stablePippinPath`), not the realpath: a Homebrew realpath is the versioned Cellar path that `brew upgrade` deletes.
- When a JSON-RPC error code or an envelope field changes, grep `scripts/e2e-smoke.sh` for the old value before merging: the e2e expectations outlived the `-32601` → `-32602` change (and, separately, `command_error` → `usage`) and passed stale assertions both times.
