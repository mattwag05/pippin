# Workflow bindings

Follow your agent runtime's core work loop when it defines one. Contributor-specific machine paths, server addresses and local tool wiring belong in your own local instructions, not in this repo. Otherwise follow this repository's contribution, verification and publication rules.

- Default branch: `main`. Fetch and verify its ref before creating a worktree; preserve the current branch and existing worktrees.
- Canonical remote: `origin`. Confirm its configured URL before publication; do not push a mirror.
- Issue tracker: Beads. Read `docs/agents/issue-tracker.md`.
- Verification: `./verify` (runs `make ci` and a secret scan); `make e2e` for changed Apple-app behavior, subject to the signing and TCC requirements in [gotchas/permissions.md](../gotchas/permissions.md).
- Durable documentation: README.md; CHANGELOG.md; docs/gotchas/

Read the skill your runtime names for the task. Apply `unslop` to authored prose and use your close-out routine to finish. Preserve existing secret checks. Missing tools or unavailable verification are open gates, not successful checks.

Background coding remains opt-in. These bindings alone do not enable it or authorize pushes, PR changes, merges, or deployments. Follow the current user's publication authority. Historical specs under directories named for older skills retain their design evidence; they do not select the current workflow.
