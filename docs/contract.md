# The Pippin contract

What an agent or script may rely on, how it is versioned, and which test holds each statement. The tests named here live in `Tests/PippinTests/Contract/` unless a path says otherwise. A statement with no test is listed under "Not enforced by a test" at the end.

## Approval round trips

An MCP `input_required` result precedes the completed tool envelope. Repeat with a new JSON-RPC id, identical arguments, `requestState` and `inputResponses`. A spent or mismatched state returns `approval_state_invalid`. A missing or unoffered choice returns `approval_not_confirmed`. `batch_refused` reports preflight failures in `details.calls`. See `BatchApprovalTests.testConcurrentLostReply`.

## What is covered

- The JSON envelope every command writes to stdout: `docs/schemas/v4/envelope.schema.json`.
- The MCP tools: their names, arguments and effect. One file per tool, `docs/schemas/v4/tools/<tool>.input.schema.json`.
- The shape of `data` for the tools that have an `output_schema` in `docs/schemas/v4/index.json` (73 of 82).
- Error codes (`error.code`) and process exit codes.

`docs/schemas/v4/index.json` lists every tool with its CLI command, effect, schemas, and which CLI argument each tool argument sets.

## One definition for the CLI and MCP

The ArgumentParser command structs under `pippin/Commands/` are the source. `pippin/MCP/ToolRegistry.swift` names the arguments each tool exposes, the schemas are generated from the command definitions, and `CLIMCPDriftTests` fails when the two disagree. The tests run every tool's `buildArgs` and read ArgumentParser's help dump (the data behind `--experimental-dump-help`).

| Statement | Test |
| --- | --- |
| Every tool runs a real CLI command. | `testEveryToolMapsToACLICommand` |
| The argv a tool builds parses with the real command, for the smallest call and for each argument in turn. | `testBuildArgsParsesWithTheRealCommands` |
| Every tool argument sets a CLI argument that the command defines. | `testEverySchemaPropertySetsACLIArgument` |
| A boolean argument sets a flag, an array a repeating argument, an integer or number an argument the parser refuses text for. | `testSchemaTypesMatchCLIArgumentKinds` |
| An argument the CLI requires is required in the tool schema. | `testRequiredCLIArgumentsAreRequiredInTheSchema` |
| An argument with a fixed set of CLI values lists the same set as its `enum`. | `testEnumsMatchCLIAllowedValues` |
| A CLI argument is either reachable from the tool or listed in `CLIMCPDriftTests.cliOnly` with a reason. | `testEveryCLIArgumentIsExposedOrAllowlisted` |
| The allowlists hold no entry that is no longer needed. | `testAllowlistHasNoStaleEntries` |

Two limits. The help dump carries no Swift types, so types are checked by asking the parser to refuse a wrong value, not by reading the declaration. Values the CLI checks in `validate()` (a `--span` of `this`, `future` or `all`) are not in the dump, so the tests cannot compare them with a schema `enum`.

## The envelope

Every command writes exactly one JSON document, the envelope, and a newline to stdout. On failure the envelope has `status: "error"` and the process exits non-zero.

| Statement | Test |
| --- | --- |
| A bad argument to any tool's command gives one schema-valid error envelope and a non-zero exit. Runs the built binary for all tools. | `ConformanceTests.testEveryToolAnswersABadArgumentWithOneErrorEnvelope` |
| A tool call refused before any command runs (a missing argument) gives a schema-valid error envelope. | `ConformanceTests.testEveryToolRefusesMissingArgumentsWithAValidEnvelope` |
| A successful call gives one schema-valid envelope, and `data` fits the tool's output schema. Runs the tools that need no Apple app: `job_list`, `job_run`, `job_wait`, `job_show`, `messages_exclude_list`, `batch`. | `ConformanceTests.testHermeticToolsSucceedWithOneValidEnvelope` |
| The schema accepts every envelope the encoders produce, with and without `warnings`, `partial`, `next_cursor`, `remediation` and each kind of `next_step`. | `SchemaGoldenTests.testEnvelopeSchemaAcceptsEveryEnvelopeShape` |
| The schema refuses a wrong `v`, a missing `data` or `next_step`, `partial: false`, an empty `warnings` and a code that is not snake_case. | `SchemaGoldenTests.testEnvelopeSchemaRejectsBrokenEnvelopes` |
| Exit codes map from error codes as `pippin agent-info` reports them. | `Tests/PippinTests/PippinExitCodeTests.swift` |

**Version history.** `v` is `4` today. The frame is `{"v":4,"status":"ok"|"error","duration_ms":<int>,...}`; ok adds `data`, error adds `error`.

- **v4 (2026-11-08)** adds `error.next_step`. It is always present on an error: `retryable` says whether the same call can work again, `retry_after_seconds` how long to wait, `next_call` (`{tool, args, argv}`) a call to make instead, and `human_action` what only a person can do.
- **v3 (2026-08-12, pippin-37az)** fixes pagination shape: `data` stays the item array and the cursor moved to the top-level `next_cursor`. Previously `--page`/`--page-size`/`--cursor` switched `data` from `[...]` to `{items, next_cursor}` while `v` stayed `2`, so a consumer doing the documented `for m in payload["data"]` iterated the dict's keys and yielded the string `"items"`: no exception, no error status, just wrong data.
- **v2 (2026-07-15)** keeps the frame and marks four payload changes. `messages list` returns a bare `data:[...]` array (previously `data:{excluded_count, conversations:[...]}`; the excluded count moved to `warnings` when non-zero). Notes `creationDate`/`modificationDate` were renamed `createdAt`/`modifiedAt`. All-day calendar events serialize `startDate`/`endDate` as date-only `YYYY-MM-DD` (previously a misleading UTC instant). Memos dates gained `.000Z` fractional seconds.
- **v1 (2026-04-20, pippin-xy0)** introduced the enveloped shape: one JSON document per command, `data` for the payload, `error` nested instead of top level.

Rows from list and search tools default to essential fields. `fields` selects keys or `all` for whole rows; paginated tools also take `cursor`, `pageSize` and `page`. `partial` (additive since 2026-07-30) is `true` only when a result set is incomplete, and omitted on complete results. `warnings` are non-fatal advisories, omitted when empty. `next_cursor` is present only when a pagination flag was passed and more results remain; its absence is the end-of-results signal.

**Ids.** Rows of a list or search carry a short id: a note `p1200`, a reminder or a voice memo the first 13 characters, an event four characters of its calendar's id, a colon and its own id. Every command and tool takes the short form and the full one. The `show` commands print the full id, and so does a list when you pass `--fields`. Treat every id as opaque and pass it on unchanged.

**Times.** A time is local time with its offset from UTC, for example `2027-01-08T15:00:00-05:00`. An all-day event has dates only (`2027-01-08`).

**Migration for v0 consumers:** iterate `.data`, not the top level.

| Before envelope v1 | After envelope v1 |
|---|---|
| `jq '.' <output>` → array/object | `jq '.data' <output>` → same array/object |
| `jq '.error.code' <output>` | Same path: `error` is still the child key, just nested in the envelope |
| `jq 'length'` on a list command | `jq '.data | length'` |
| Parser asserts top-level array | Parse top-level object, then read `.data` |

The envelope schema allows fields it does not name. Consumers must ignore fields they do not know.

## Exit codes

On failure the `pippin` process exits with a typed code derived from `error.code`, so a shell or orchestrator can branch on the failure class without parsing JSON:

| Code | Meaning | Retryable | Example `error.code` |
|------|---------|-----------|----------------------|
| `0` | success | n/a | n/a |
| `2` | usage / bad input | no | `usage`, `invalid_cursor`, `invalid_json`, `missing_required` |
| `3` | resource not found | no | `event_not_found`, `memo_not_found`, `job_not_found` |
| `4` | auth / permission / config | no | `access_denied`, `missing_api_key`, `not_available` |
| `5` | tool / bridge failure (default) | maybe | `script_failed`, `database_error` |
| `7` | timeout / rate-limit | yes | `timed_out`, `rate_limited` |

Argument validation and parse failures (a bad `--start`, a missing required flag, an unknown subcommand) map to `2` with an error envelope. The mapping is tested by `Tests/PippinTests/PippinExitCodeTests.swift` and lives in [`pippin/Formatting/PippinExitCode.swift`](../pippin/Formatting/PippinExitCode.swift). Changing which code an error maps to is breaking (see Semantic versioning below).

The MCP server does not forward the exit code: an MCP client sees `isError` and the same error envelope, whose `error.code` carries the class.

## Schemas and the envelope version

`v` in the envelope is `AGENT_SCHEMA_VERSION` in `pippin/Formatting/AgentOutput.swift`. The schemas for version N live in `docs/schemas/vN/`. The test helpers read the directory name from the constant, so raising the constant fails every golden test until `docs/schemas/v<N+1>/` exists. `SchemaGoldenTests.testEnvelopeSchemaAcceptsEveryEnvelopeShape` also names the current version, as a reminder to keep the old directory as published.

| File | Source | Test |
| --- | --- | --- |
| `envelope.schema.json` | Written by hand. | the two envelope tests above |
| `tools/<tool>.input.schema.json` | Generated from `MCPToolRegistry`. | `SchemaGoldenTests.testInputSchemasMatchRegistry` |
| `tools/<tool>.output.schema.json` | Generated from the payload model: the real encoder's output for a value with every optional field set, and for one with the optional fields unset from each nesting level down. | `SchemaGoldenTests.testOutputSchemasMatchModels`, `testSamplesUnsetOptionalsAtEveryDepth`, `testRealEncoderOutputValidatesAgainstCheckedInSchemas`, `DigestSchemaTests` |
| `index.json` | Generated from the registry and the drift probe. | `SchemaGoldenTests.testIndexMatchesRegistry` |

`testEveryToolHasAnOutputSchemaOrAReason` requires each tool to have an output schema or a written reason for lacking one; the reason is in `index.json`. `testNoOrphanSchemaFiles` fails on a schema file whose tool is gone.

Reading an output schema:

- A property in `required` is always present. Any other property may be absent.
- Rows of a tool that takes `fields` have no `required` list. Those tools return a default subset of keys unless `fields` is `all`, and `fields` can drop any key.
- An enum-valued field is typed `string`; its values are not listed.
- A dictionary-valued field is typed `object` with no properties listed.

### Regenerating

```
PIPPIN_UPDATE_SCHEMAS=1 make test
make test
```

The first run rewrites the generated files, the second confirms they are stable. Commit the result with the change that caused it. `envelope.schema.json` is edited by hand.

## Semantic versioning

Pippin follows semver for everything under "What is covered".

Breaking, so it needs a major release, and for the envelope a new `v` and schema directory:

- removing or renaming a tool, a tool argument, a CLI command or option that a tool uses, an envelope field, a `data` field that an output schema lists, or an error code;
- changing the JSON type of any of those, or the meaning of an existing value;
- making an optional argument required, or narrowing what an argument accepts (a smaller `enum`, a tighter range or format);
- removing a field from a tool's default row keys;
- changing a tool's effect from read to write;
- changing which exit code an error code maps to.

Additive, so a minor release:

- a new tool, a new optional argument, a new `enum` value for an argument;
- turning a string argument into an array of strings, as long as a single string is still accepted as a one-item list;
- a new optional envelope field or `data` field;
- a new error code for a failure that had none, or that was `unknown_error`;
- a new entry in `warnings`.

Not part of the contract: the wording of `error.message`, `description` text, `warnings` text, `duration_ms` values, the order of object keys, and the content of opaque values (`next_cursor`, ids).

Every change of the first two kinds alters a file under `docs/schemas/`, and the golden tests fail until that file is regenerated. The diff under `docs/schemas/` in a change is therefore the complete list of contract changes it makes: a removed or retyped line is breaking (except the string-to-array case above), an added optional one is additive.

## Deprecation

1. Announce it in `CHANGELOG.md` under `Deprecated`, naming the replacement.
2. Mark it: put "Deprecated" and the replacement in the argument's description and set `"deprecated": true` in its schema. `SchemaGoldenTests.testDeprecatedPropertiesAreAnnotated` requires the two together.
3. Keep it working for at least one minor release after the release that announces it. Each call that uses it returns a `warnings` entry naming the replacement.
4. Remove it in a major release.

Nothing is deprecated today.

## Not enforced by a test

- The success path of the tools that need Mail, Messages, Notes, Calendar, Reminders, Contacts, Voice Memos or an AI provider. The tests never start those apps, so for these tools the envelope is checked on the error path only, and their output schemas are checked against the model's encoder, not against a live run.
- The nine tools without an output schema (`output_schema: null` in `index.json`, which gives each reason): `mail_show`, `calendar_smart_create`, `calendar_agenda`, `reminders_smart_create`, `memos_summarize`, `actions_extract`, `batch`, `action_log` and `undo`.
- The list of error codes. No test fails when a code is renamed.
- The deprecation warning in step 3. No argument is deprecated, so no code emits it yet; the first deprecation has to add the warning and a test for it.
- That a breaking change gets a major version. The tests make the change visible as a schema diff; the version number is a release decision.
