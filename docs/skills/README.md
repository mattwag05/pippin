# Skills

Skills live here so they're version-controlled and reviewable. Claude Code discovers skills from `.claude/skills/`, which is gitignored, so each clone needs to symlink them into place once.

Two kinds of skill mention Pippin. The skills here are **maintainer skills**: procedures for working on this repo (the release procedure, and anything else that needs the checkout). The repo root's [SKILL.md](../../SKILL.md) is the **consumer skill**: the agent-discovery manifest for anyone using Pippin as a tool. It documents the CLI surface; these document the work on it. The plugin skill, [`plugin/skills/pippin-cli`](../../plugin/skills/pippin-cli/SKILL.md), is the compact version that ships in the cross-harness plugin (see [docs/plugin.md](../plugin.md)). It lives in this repo and is version-checked with the root SKILL.md; the old copy in the mw-plugins repo is retired.

## One-time setup

```bash
make link-skills
```

(or manually: `mkdir -p .claude/skills && ln -sfn ../../docs/skills/release .claude/skills/release`)

## Available skills

| Skill | Trigger | Purpose |
|-------|---------|---------|
| [release](release/SKILL.md) | "release Pippin", "ship vX.Y.Z", "bump Pippin" | End-to-end release: bump version, walk the harness checklist (Claude Code, Hermes, Codex, Gemini CLI, Antigravity, OpenClaw, OpenCode, Pi, T3 Code), tag, push, build and notarize the tarball, publish the GitHub and Forgejo releases with the `.mcpb` and plugin assets, update the Homebrew tap, verify both installs. |

## Adding a new skill

1. Create `docs/skills/<name>/SKILL.md` with frontmatter (`name`, `description`: the description is what Claude uses to decide when to invoke).
2. Run `make link-skills` (or add a manual symlink line if the Makefile target needs extending).
3. Commit the skill directory; the symlink is local-only.
