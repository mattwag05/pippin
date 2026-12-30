# Pippin plugin

This plugin connects an AI agent to Pippin, a local macOS tool that reads and writes Apple Mail, Calendar, Reminders, Contacts, Notes, Messages and Voice Memos. It bundles one skill, `pippin-cli`, that shows the agent which tool to use and what to do on an error, and an MCP server entry that starts `pippin mcp-server` on your Mac.

## Requirements

- A Mac on macOS 15 or later with Apple Silicon.
- The `pippin` binary, installed first: `brew install mattwag05/tap/pippin` (or `make install` from a checkout). This plugin does not contain the binary.
- macOS privacy permissions for the apps you want to use. Run `pippin doctor` to see what is missing and `pippin permissions` to grant it. Voice Memos and Messages need Full Disk Access for the `pippin` binary.

## What it does and what leaves your Mac

- The MCP server runs on your Mac over stdio. `scripts/pippin-mcp.sh` starts it: it looks for `~/.local/bin/pippin`, then Homebrew, then your `PATH`.
- The plugin and the server make no network calls by default. Pippin's AI features (`calendar_smart_create`, `memos_summarize`, `mail_triage` and a few more) use a model on your Mac. An agent cannot pick another one. Its text goes to a remote provider only if you set one up and list it under `ai.allowForAgents` in Pippin's config.
- Remote access is off unless you run `pippin remote setup`, and then it is published only inside your own tailnet, never to the internet.
- Your agent host decides where tool results go. If the host is a cloud model, the mail, events, notes or messages the agent reads are sent to that model, so connect only agents you trust with that data.
- Sends, deletes, contact changes and a few other actions wait for your click on **Allow Once** in a dialog on the Mac. Other changes run and are logged, and most edits can be undone. Text messages are only drafted. See [docs/safety-model.md](../docs/safety-model.md).
- Pippin marks text that other people wrote, so the agent can treat it as data, and warns about mail that looks like a scam. The warnings miss some.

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
