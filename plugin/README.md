# Pippin plugin

This plugin connects an AI agent to Pippin, a local macOS tool that reads and writes Apple Mail, Calendar, Reminders, Contacts, Notes, Messages and Voice Memos. It bundles one skill, `pippin-cli`, that teaches the agent how to call Pippin safely, and an MCP server entry that starts `pippin mcp-server` on your Mac.

## Requirements

- A Mac on macOS 15 or later with Apple Silicon.
- The `pippin` binary, installed first: `brew install mattwag05/tap/pippin` (or `make install` from a checkout). This plugin does not contain the binary.
- macOS privacy permissions for the apps you want to use. Run `pippin doctor` to see what is missing and `pippin permissions` to grant it. Voice Memos and Messages need Full Disk Access for the `pippin` binary.

## What it does and what leaves your Mac

- The MCP server runs locally over stdio, started by `scripts/pippin-mcp.sh`, which looks for `~/.local/bin/pippin`, then Homebrew, then your `PATH`. The plugin and the server make no network calls by default. Pippin's optional AI features (`pippin do`, the `smart-create` and `agenda` commands, memos `summarize`/`capture`, `actions extract` and the mail AI commands) send the text you choose to the provider you configure, and that defaults to local Ollama or on-device Apple Foundation Models; only a remote `claude` or `openai` endpoint sends prompts off the Mac. Remote access (`pippin remote setup`) is off unless you set it up, and then it publishes only inside your own tailnet with Tailscale Serve, never to the internet.
- Your agent host decides where tool results go. If the host is a cloud model, the mail, events, notes or messages the agent reads are sent to that model, so connect only agents you trust with that data.
- Writes go through Pippin's safety gate: previews first, a yes from the person at the Mac in a dialog for sends, deletes and a few other protected actions, single-use confirmation tokens for tools a policy sets to `confirm`, rate limits, an action log, and undo for most edits. Messages are only drafted over MCP. See [docs/safety-model.md](../docs/safety-model.md).
- Pippin treats mail, note and message text as untrusted data and flags those fields so the agent does not follow instructions found inside them.

## Install

Claude Code: `claude plugin marketplace add mattwag05/pippin` then `claude plugin install pippin@pippin`.
Hermes: copy this folder to `~/.hermes/plugins/pippin` and run `hermes plugins enable pippin`.
Other harnesses (Codex, Gemini CLI, Antigravity, OpenClaw, OpenCode, Pi): see [docs/plugin.md](../docs/plugin.md). T3 Code needs nothing extra: it uses the plugin of the agent it drives.

## Layout

| Path | Used by |
|---|---|
| `.claude-plugin/plugin.json`, `.mcp.json` | Claude Code, Cowork, the Claude directory |
| `plugin.json`, `mcp.json` | Agent Plugins format: Codex, ChatGPT desktop, OpenClaw, Antigravity, Hermes |
| `mcp_config.json` | Antigravity |
| `gemini-extension.json`, `GEMINI.md` | Gemini CLI |
| `package.json` | Pi (`pi-package`) |
| `skills/pippin-cli/` | every harness (open `SKILL.md` format) |
| `scripts/pippin-mcp.sh` | every harness: finds the binary and starts the server |

Licensed under Apache-2.0, like Pippin.
