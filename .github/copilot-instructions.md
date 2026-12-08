# Pippin

Pippin is a macOS CLI that bridges Apple's apps to automation: Mail, Calendar, Reminders, Contacts, Notes, Messages, Voice Memos, plus background jobs, a daily digest and an MCP server. One Swift 6 binary (arm64), macOS 15+, SPM.

Read these instead of this file:

- [README.md](../README.md): what pippin is, install, quick start.
- [docs/architecture.md](../docs/architecture.md): how the parts fit, generated MCP surface, envelope.
- [docs/cli-reference.md](../docs/cli-reference.md): every public command.
- [docs/mcp-server.md](../docs/mcp-server.md): MCP wiring; pins the tool count.
- [CONTRIBUTING.md](../CONTRIBUTING.md): build, test and lint gates.

## Ground rules for any coding agent here

1. `make ci` before every push. It runs the release build, `swift test`, `swiftformat --lint` and both lint scripts.
2. Every command answers with one JSON envelope (`--format agent` is the only format). Envelope changes are breaking; see [docs/contract.md](../docs/contract.md).
3. Blocking work must hop off Swift's cooperative pool via `detachBlocking`; `scripts/lint-detach-blocking.py` enforces it.
4. Never read, print or commit secrets, and never touch `.cowork/secrets/`.

The MCP tool surface is generated from `pippin/MCP/ToolRegistry.swift`; the count lives in [docs/mcp-server.md](../docs/mcp-server.md) and is pinned by a test.
