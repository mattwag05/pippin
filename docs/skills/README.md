# Skills

Skills live here so they're version-controlled and reviewable. Claude Code discovers skills from `.claude/skills/`, which is gitignored, so each clone needs to symlink them into place once.

The skills here are for **maintaining** Pippin and need a checkout. The skill that teaches an agent to **use** Pippin is [`plugin/skills/pippin-cli`](../../plugin/skills/pippin-cli/SKILL.md), which ships in the plugin ([docs/plugin.md](../plugin.md)). The root [SKILL.md](../../SKILL.md) is a short pointer to it.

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
