# Agent instructions

Pippin is a macOS command line tool that automates Apple's apps for AI agents: Mail, Calendar, Reminders, Contacts, Notes, Voice Memos and Messages. One CLI and one MCP server sit behind a strict JSON contract and a safety model that gates every write.

## Read first

- [README.md](README.md): the product, the 60-second setup, the current release headlines.
- [docs/README.md](docs/README.md): the full docs index, one row per page.
- [docs/MISSION.md](docs/MISSION.md): what this project is for and how work is tracked.
- [CONTRIBUTING.md](CONTRIBUTING.md): build, test and release expectations.

## Ground rules

- Verify every claim against the code before you write it down. The docs are meant to be load-bearing.
- [docs/contract.md](docs/contract.md) owns the wire format: envelope, exit codes and error codes. Link to it, never restate it.
- [docs/safety-model.md](docs/safety-model.md) owns the safety story. A new write path needs a gate there and a test that proves the gate.
- [docs/gotchas/README.md](docs/gotchas/README.md) holds the traps. When you hit one, add the row.
- Superseded material moves under [docs/archive/](docs/archive/README.md) with a dated banner. Nothing is deleted silently.

## Commands

| What | Command |
| --- | --- |
| Everything CI runs | `make ci` (`./verify` adds a secret scan) |
| Tests only | `make test` |
| End to end, against the installed binary | `make e2e` |
| Format check (reports, does not rewrite) | `make lint` |
| MCP bundle | `make mcpb` |

You need an arm64 Mac on macOS 15 or later and Xcode 16 or later. To iterate on one test: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun --sdk macosx swift test --filter <name>`.

## Working in this repo

Work one item at a time: reproduce, fix, check, commit. Issues are tracked with Beads (`bd ready`, `bd create`); see "Issue tracking with Beads" in [CONTRIBUTING.md](CONTRIBUTING.md) and mention the bead id in the commit or CHANGELOG line.

Agents calling Pippin as an MCP client should read [docs/agent-integration.md](docs/agent-integration.md). Agents working on the code should also read [docs/agents/workflow-bindings.md](docs/agents/workflow-bindings.md).
