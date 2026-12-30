# Pippin plugin for agent harnesses

The `plugin/` folder packages Pippin for AI agent harnesses: one skill (`pippin-cli`) plus an MCP server entry that starts `pippin mcp-server`. It does not contain the binary. Install Pippin first (`brew install mattwag05/tap/pippin`, macOS 15+, Apple Silicon).

Pippin is macOS-only and local-only, so the plugin only works in harnesses that run on your Mac and can start a local stdio server. Cloud surfaces (ChatGPT chat, cloud Cowork, Gemini Minis) cannot reach Pippin at all. An agent on another machine in your own tailnet can use the HTTP endpoint instead, which is opt-in and documented in [remote-access.md](remote-access.md).

In a Linux cloud session the launcher answers the client with "Pippin only runs on macOS", and the server shows as failed with that reason. If Claude Code reports `Executable not found in $PATH: "stdio"` instead, the session has a plugin copy from before 2.0.0, whose command was plain `pippin`. Claude Code prints the transport name where the missing command belongs. Update that copy.

## Layout and why it lives in this repo

The plugin is a subfolder of this repository, not a separate repo. GitHub's and Sentry's MCP servers keep their plugin in the server repo, and Stripe keeps its plugins in a `providers/` subfolder of its agent repo. Supabase, which syncs skills into a separate plugin repo, is the notable exception. The directories we target accept a plugin path inside a repo. One source of truth also means `scripts/check-version-sync.py` covers the plugin: a release cannot ship with a stale manifest or skill.

| File | Harness |
|---|---|
| `plugin/.claude-plugin/plugin.json`, `plugin/.mcp.json` | Claude Code, Cowork, Claude directory |
| `plugin/plugin.json`, `plugin/mcp.json` | Agent Plugins format: Codex, ChatGPT desktop, OpenClaw, Antigravity, Hermes |
| `plugin/mcp_config.json` | Antigravity |
| `plugin/gemini-extension.json`, `plugin/GEMINI.md` | Gemini CLI |
| `plugin/package.json` (`pi` key) | Pi |
| `plugin/skills/pippin-cli/` | all (open `SKILL.md` format, with `references/`) |
| `plugin/scripts/pippin-mcp.sh` | all: finds `~/.local/bin/pippin`, Homebrew, or `PATH`, then execs `pippin mcp-server` |
| `.claude-plugin/marketplace.json` (repo root) | Claude Code self-hosted marketplace |
| `.agents/plugins/marketplace.json` (repo root) | Codex and ChatGPT desktop self-hosted marketplace |

`plugin/skills/pippin-cli` is the skill, and the one place where Pippin's use is taught to an agent. The root `SKILL.md` is a short pointer for tools that read a skill from a repository's root, such as `npx skills add mattwag05/pippin`. Both are version-checked.

## Install by harness

Status key: **self-host** works from this repo today with no review. **Listing** means a public directory, which needs the maintainer's approval before anyone submits.

| Harness | Install from this repo | Public listing |
|---|---|---|
| Claude Code | `claude plugin marketplace add mattwag05/pippin` then `claude plugin install pippin@pippin` | Claude plugin directory (submit `plugin/` at claude.ai/directory/manage) |
| Cowork | Customize > Plugins > Upload plugin with `pippin-plugin-X.Y.Z.zip` (on each GitHub release). Works when the session runs on your Mac. | same listing as above |
| Codex, ChatGPT desktop | `codex plugin marketplace add mattwag05/pippin` | OpenAI desktop-only path, limited to approved partners |
| Gemini CLI | Download the release asset `pippin-plugin-X.Y.Z.tar.gz` and install it as a local extension. (`gemini extensions install <repo url>` would not find the manifest, which lives in `plugin/`.) | geminicli.com gallery (needs a root manifest or release archive) |
| Antigravity | `agy plugin install ./plugin` from a checkout | Marketplace partner intake form |
| OpenClaw | `clawhub` install of the published skill or package | ClawHub |
| Hermes (first-class) | Copy or link `plugin/` to `~/.hermes/plugins/pippin` (or unpack `pippin-plugin-X.Y.Z.tar.gz` there), then `hermes plugins enable pippin`. Hermes loads the skill as `pippin:pippin-cli` and starts the MCP server from `mcp.json`. Or skip the plugin and use the config snippet below. | Plugin Catalog (PR with a pinned SHA and `subdir: plugin`), Skills Hub |
| OpenCode | Copy `plugin/skills/pippin-cli` to `.opencode/skills/` and add the MCP snippet below | ecosystem page PR |
| Pi | `pi install git:github.com/mattwag05/pippin` (skills only; Pi calls the `pippin` CLI) | pi.dev/packages via npm |
| T3 Code | Uses the plugin of whichever agent it drives (Claude Code, Codex, OpenCode, Antigravity, Pi). Nothing extra to install. | none |

Commands above come from each harness's public docs and have not all been run against this plugin. Treat the install column as the intended path and report any that fail.

### MCP snippet for harnesses without plugin support

OpenCode (`opencode.json`):

```json
{ "mcp": { "pippin": { "type": "local", "command": ["/bin/sh", "/path/to/pippin/plugin/scripts/pippin-mcp.sh"] } } }
```

Hermes (`~/.hermes/config.yaml`, if you prefer config over the plugin; a `config.yaml` server with the same name overrides the plugin's):

```yaml
mcp_servers:
  pippin:
    command: /bin/sh
    args: ["/path/to/pippin/plugin/scripts/pippin-mcp.sh"]
```

Any other MCP client: run `pippin mcp-server` over stdio. See [mcp-server.md](mcp-server.md).

## Supported harnesses and keeping them current

The list is enforced, not just documented: the `HARNESSES` table in `scripts/check-version-sync.py` names each harness, the files it needs, and the docs that must mention it (README.md, this page, `plugin/README.md`, the release skill). `make ci` fails if one is missing. The release skill's step 3b is the per-release checklist for what a script cannot verify. To add a harness: add a table row, its files under `plugin/`, a row in the install table above, and a mention in each doc.

## Release procedure

The plugin versions with Pippin. `pippin/Version.swift` is the source of truth, and the release skill's step 3 bumps every manifest under `plugin/`. `make candidate` builds `pippin-plugin-X.Y.Z.tar.gz` and `.zip`, attached to the GitHub release next to the `.mcpb`. Directories that track a branch or tag (Claude, Gemini) pick up the change on the next push or tag.

## Local checks before submitting anywhere

- `python3 scripts/check-version-sync.py` (also in `make ci`).
- `claude plugin validate ./plugin`, then the portal's Validate step.
- `agy plugin validate ./plugin` for Antigravity.
- `hermes plugins validate ./plugin --install-deps` for Hermes, then `hermes plugins doctor ./plugin --ci`. Portable loading (skills plus `mcp.json`, no Python code) requires Hermes 1.0.0 or newer.
- Expect a reviewer hold on the Claude directory: the MCP server starts a Homebrew-installed binary through a shell launcher rather than a file shipped in the plugin. The README discloses this.

## Hermes notes

Hermes treats a folder with `plugin.json`, `skills/` and `mcp.json` as a portable Agent Plugin: installed disabled, enabled by an explicit step, with the skill read-only and namespaced `pippin:pippin-cli`. Enabling a package grants it full trust; `mcp.json` can mark a server `untrusted` through Hermes-specific settings if you want per-call approval, which this plugin does not set because Pippin has its own gate: the owner's approval dialog and confirm tokens. The skill declares `platforms: [macos]`, so Hermes hides it on other systems. Listing in the Hermes Plugin Catalog needs a public repo at a pinned 40-character commit, passes `hermes plugins validate`, and a maintainer review; do not open that PR until a release contains `plugin/`.
