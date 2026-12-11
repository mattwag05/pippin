---
name: pippin-release
description: Cut a new Pippin release: bump version, tag, push, build and notarize the tarball, publish releases with the .mcpb asset, update the Homebrew tap, verify both installs. Use when the user says "release vX.Y.Z", "ship Pippin", "cut a release", or "bump Pippin".
---

# Pippin Release

Prescriptive end-to-end release procedure. Every step matters; skipping the tap update or the dual-install verify leaves users on a stale binary.

## When to invoke

User says: "release Pippin", "ship vX.Y.Z", "cut a release", "bump Pippin to X.Y.Z", or anything equivalent. Confirm the target version with the user before starting if not specified.

## Preconditions

- Working tree is clean on `main` (`git status` shows nothing).
- All beads issues for the release are closed (`bd ready` shows no in-progress release work).
- `swift test` passed locally.
- A signing identity is in the keychain: `security find-identity -v -p codesigning` lists a `Developer ID Application` identity. `scripts/sign.sh` falls back to an ad-hoc signature with only a warning, and the formula's `test do` rejects an ad-hoc asset, so check before tagging.
- You are in the main checkout, not a worktree (the Homebrew tap is at `/opt/homebrew/...`, accessible from anywhere, but releases should land on `main`).

## Steps

### 1. Bump version

Edit `pippin/Version.swift`: bump the version constant. Semantic versioning: patch for fixes, minor for new commands/features, major for breaking CLI/agent-JSON changes.

### 2. Update CHANGELOG.md

- Add a new `## [X.Y.Z] - YYYY-MM-DD` section with the changes.
- Update the `[Unreleased]` comparison link's base to the new version tag.
- Add a new comparison link entry at the bottom: `[X.Y.Z]: https://github.com/mattwag05/pippin/compare/vPREV...vX.Y.Z`.
- **Avoid duplicate version entries** in the comparison link table: these go stale silently.

### 3. Update README.md and every other version reference

`pippin/Version.swift` is the source of truth; nothing else follows it on its own, which is how the README was left saying 2.0.0 after 2.1.1 shipped.

- README.md: change the "What's new in X.Y" heading and bullets to the release being cut (a patch release can keep the MAJOR.MINOR heading), and add any new commands or subcommands to the command table or examples.
- Root `SKILL.md`: set the frontmatter `version:` to the new version (and update the body if the CLI surface changed).
- Every manifest under `plugin/` (`.claude-plugin/plugin.json`, `plugin.json`, `gemini-extension.json`, `package.json`) must be the new version, and `plugin/skills/pippin-cli/SKILL.md`'s `metadata.version` too. `mcpb/manifest.json` must be the new version or the `0.0.0` placeholder (`scripts/build-mcpb.sh` stamps the real version at pack time). Update the plugin skill body if the CLI or MCP surface changed.
- Run `python3 scripts/check-version-sync.py`. It must print ✅ before you commit; `make ci` and the Forgejo CI run it too, so a stale reference fails the build. It checks only current references: leave old versions in CHANGELOG sections, archive docs and "since vX" prose alone.

### 3b. Walk the harness checklist

Pippin supports these agent harnesses first-class. `check-version-sync.py` enforces the files and doc mentions, but it cannot tell you a manifest still works, so confirm each row for any release that touched the CLI or MCP surface, the skill, or the launcher. The source of truth for the list is the `HARNESSES` table in `scripts/check-version-sync.py`; add a row there, its files under `plugin/`, and a mention in README.md, docs/plugin.md, plugin/README.md and this skill when a new harness is added. Never ship a release that updates one harness and skips the others.

| Harness | Files | Check after a release |
|---|---|---|
| Claude Code, Cowork | `plugin/.claude-plugin/plugin.json`, `plugin/.mcp.json`, root `.claude-plugin/marketplace.json` | `claude plugin validate ./plugin` passes. If listed in the Claude directory, the Versions tab shows the new version and it is published. |
| Hermes | `plugin/plugin.json` (the Agent Plugins manifest), `plugin/mcp.json`, skill frontmatter (`platforms`, `metadata`) | `hermes plugins validate ./plugin --install-deps` and `hermes plugins doctor ./plugin --ci` pass. If listed in the Plugin Catalog, a PR bumps the pinned SHA. |
| Codex, ChatGPT desktop | `plugin/plugin.json`, `plugin/mcp.json`, root `.agents/plugins/marketplace.json` | `codex plugin marketplace upgrade` picks up the new version. |
| Gemini CLI | `plugin/gemini-extension.json`, `plugin/GEMINI.md`, `pippin-plugin-X.Y.Z.tar.gz` release asset | The archive is attached to the release (step 9b) and its manifest version matches the tag. |
| Antigravity | `plugin/plugin.json`, `plugin/mcp_config.json` | `agy plugin validate ./plugin` passes. |
| OpenClaw | `plugin/plugin.json`, `plugin/mcp.json`, `plugin/skills/` | If published on ClawHub, `clawhub package validate` then publish the new version. |
| OpenCode | docs only (MCP snippet in docs/plugin.md) | The snippet still matches `plugin/scripts/pippin-mcp.sh`. |
| Pi | `plugin/package.json` | If published to npm, publish the new version (Matthew approves). |
| T3 Code | none (uses the driven agent's plugin) | Nothing to do unless docs/plugin.md's claim changed. |

Public listings (directories, registries, npm) are never submitted or updated without Matt's explicit approval; this step only prepares them.

### 4. Run tests

```bash
make test
```

Must pass with 0 failures. If anything red, stop and fix before continuing.

### 5. Commit and tag

```bash
git add pippin/Version.swift CHANGELOG.md README.md SKILL.md plugin/ docs/plugin.md
git commit -m "chore: bump to vX.Y.Z"
git tag -a vX.Y.Z -m "vX.Y.Z"
```

The annotated tag (`-a`) is **required**: bare `git tag vX.Y.Z` fails with "no tag message" in the Homebrew tap update step.

### 6. Push commit + tag

Stop and obtain Matt's explicit approval for this exact Git push. Local commits and tags do not need approval, but remote Git writes do.

```bash
git push origin main --tags
```

**Before tagging**, run `make ci` (or `make ci-vm`) locally and confirm green: there is no GitHub build/test workflow (`ci.yml` deleted), so nothing on push catches build/test failures.

There is **no GitHub `release.yml` workflow** (disabled pippin-6qi, its `macos-15` runner kept cancelling, then deleted). The tag push fires the self-hosted **`.forgejo/workflows/release.yaml`** (publishes to the tailnet Forgejo), but the **GitHub release is published locally**: do it now:

`gh release create --verify-tag` needs the tag on **GitHub**, which only gets it via the Forgejo push-mirror. Confirm sync first (it propagated within seconds on v0.37.0, but a lagging mirror fails the create): `gh api repos/mattwag05/pippin/git/refs/tags/vX.Y.Z --jq '.ref'`: retry after a short wait if 404.

```bash
make tarball   # → .build/release-artifacts/pippin-X.Y.Z-arm64-macos.tar.gz
awk "/^## \[X.Y.Z\]/{f=1;next} f&&/^## \[/{exit} f{print}" CHANGELOG.md > /tmp/notes.md
gh release create vX.Y.Z --title "vX.Y.Z: pippin" --notes-file /tmp/notes.md --verify-tag \
  .build/release-artifacts/pippin-X.Y.Z-arm64-macos.tar.gz
```

Before `gh release create`, confirm the asset is Developer ID signed: `codesign -dvv .build/release-artifacts/pippin-X.Y.Z-arm64-macos 2>&1 | grep Authority` must print `Authority=Developer ID Application: …`. If it doesn't, stop; do not upload an ad-hoc asset.

Then notarize the same binary (pippin-zhv0). Codesign gives a Developer ID signature a secure timestamp by default, and the hardened runtime is always on, so `make tarball` output is ready as built. Notarizing changes no bytes, so the asset and the formula `sha256` stay valid:

```bash
cd .build/release-artifacts
ditto -c -k --keepParent pippin-X.Y.Z-arm64-macos pippin-X.Y.Z.zip
xcrun notarytool submit pippin-X.Y.Z.zip --keychain-profile pippin-notary --wait
```

It must end with `status: Accepted`; on `Invalid`, read `xcrun notarytool log <id> --keychain-profile pippin-notary` and fix before uploading. A bare Mach-O cannot be stapled, so Gatekeeper checks the ticket online. The `pippin-notary` profile is an App Store Connect team API key (Developer role) in the login keychain, stored once with `xcrun notarytool store-credentials pippin-notary`; it is not on the Forgejo runner, so this step stays local. If the profile is lost, rebuild it from the maintainer's vault backup, which holds the `.p8`, Key ID and Issuer ID. Write the `.p8` to a mode-600 temp file ending in a newline, pass it with `--key`, `--key-id` and `--issuer`, then delete it.

This reproduces exactly what the old `release.yml` produced (title, changelog body, arm64 asset, not a pre-release). Verify with `gh release view vX.Y.Z`.

### 7. Update the Homebrew tap formula

If `/opt/homebrew/Library/Taps/mattwag05/homebrew-tap` does not exist (fresh machine, or after a Mac reset), run `brew tap mattwag05/tap` first. It clones the GitHub-primary tap repo.

The formula installs the **pre-signed release tarball** (not a from-source build) so brew binaries carry a stable Developer ID signature. **Step 6 must have run first**: the asset has to exist on the GitHub release before the formula points at it. Edit `/opt/homebrew/Library/Taps/mattwag05/homebrew-tap/Formula/pippin.rb` and update:

> **Note (pippin-6sf, corrects pippin-jt9):** the signature gives a stable code identity, but **brew TCC grants do NOT persist across upgrades**: macOS keys a bare-CLI grant on the binary's resolved path, and brew's path is the versioned `Cellar/<ver>/bin/pippin`, so each upgrade re-prompts. The durable, TCC-granted home is `~/.local/bin/pippin` (stable copied path via `make install`: step 10). Agents/scheduled tasks point there, not at brew.
- `url` → `https://github.com/mattwag05/pippin/releases/download/vX.Y.Z/pippin-X.Y.Z-arm64-macos.tar.gz`
- `version` → `X.Y.Z`
- `sha256` → `shasum -a 256 .build/release-artifacts/pippin-X.Y.Z-arm64-macos.tar.gz` (must match the uploaded asset)
- `assert_match` version string → the new version

Then lint: `brew style mattwag05/tap/pippin` (must be clean, apart from the known `FormulaAudit/InstallSteps` offense tracked in pippin-s8d4). The `test do` block asserts both the version and a `Developer ID Application` signature, so an ad-hoc asset fails the formula test by design.

### 8. Commit and push the tap

Create the local tap commit without waiting. Obtain Matt's explicit approval before pushing it.

```bash
cd /opt/homebrew/Library/Taps/mattwag05/homebrew-tap
git add Formula/pippin.rb
git commit -m "pippin vX.Y.Z"
git push
```

### 9. Verify the upgrade

```bash
brew upgrade pippin && pippin --version
```

Expected: prints the new version.

### 9b. Build and attach the Claude Desktop extension

```bash
make mcpb    # .build/release-artifacts/pippin-X.Y.Z.mcpb, validated
```

Also build the plugin archives (`scripts/build-plugin.sh X.Y.Z .build/release-artifacts`, produces `pippin-plugin-X.Y.Z.tar.gz` and `.zip`). Also build the MCP Registry manifest: `scripts/build-server-json.sh X.Y.Z .build/release-artifacts` writes `server.json` with the `.mcpb`'s sha256 (it is a build artifact, not committed). Attach `pippin-X.Y.Z.mcpb`, both plugin archives and `server.json` to the GitHub release (`gh release upload vX.Y.Z <files> -R mattwag05/pippin`) and to the Forgejo release. Requires explicit approval, like any release upload.

### 9c. Update the installed Claude Desktop extension and check the plugin listings

Steps 9b and 10 build and refresh the artifacts, but nothing installs them. The installed extension goes stale on its own; on 2026-12-08, after the 2.0.0 release, Claude Desktop was still running the 1.1.0 extension binary.

**Claude Desktop extension.** Compare the installed extension against the release:

```bash
PIPPIN_EXT="$HOME/Library/Application Support/Claude/Claude Extensions/local.mcpb.matthew-wagner.pippin/server/pippin"
"$PIPPIN_EXT" --version 2>/dev/null || echo "extension not installed"
```

- If the release changed the bundle and the printed version is older, ask Matt to install the new `pippin-X.Y.Z.mcpb` in Claude Desktop (double-click the .mcpb from step 9b); it needs his hand.
- If the Pippin plugin (`plugin/`) already provides the server, recommend removing the extension instead: installed together they duplicate every tool.
- The extension binary is its own path and needs its own Full Disk Access grant (grants are keyed per binary path, see pippin-dbz9). Without a grant the extension copy cannot read chat.db even when `~/.local/bin/pippin` can.

**Plugin and directory listings.** The plugin now lives in this repo (`plugin/`), so step 3 already bumped it. Directories that track a branch or tag (the Claude directory, the Gemini gallery) pick up the release by themselves once listed: check the portal's Versions tab after the push, and publish the new version if the listing is set to manual publish. Listings that pin a commit (Hermes Plugin Catalog) need a follow-up PR with the new SHA. Also tell the mw-plugins repo to drop or redirect its `plugins/pippin` copy if it has not yet.

### 10. Resolve dual-install shadow

If this machine has both `/opt/homebrew/bin/pippin` and `~/.local/bin/pippin` (from `make install`), `~/.local/bin` sits earlier on PATH and shadows brew. `brew upgrade pippin` alone leaves `which pippin` pointing at the stale local copy.

```bash
which pippin && pippin --version
```

If `which` returns `~/.local/bin/pippin`, also run:

```bash
make install
# Restart any launchd services that spawn `pippin mcp-server` so their children pick up the new inode:
launchctl kickstart -k gui/$(id -u)/<agent-gateway-label>
# Trust-but-verify: every live MCP child should be on the new binary's inode.
for p in $(pgrep -f "pippin mcp-server"); do lsof -p "$p" | awk '/txt.*pippin/{print $(NF-1)}'; done | sort -u
stat -f %i ~/.local/bin/pippin   # each inode above should equal this
```

`kickstart -k` restarts only the Hermes gateway. Other hosts keep their own `pippin mcp-server` children on the old inode until they restart: Hermes Desktop (its `hermes serve` backend), the Claude desktop app, and every Claude Code session it hosts. Quit and reopen those apps, then rerun the inode loop above (2026-10-18: six servers across these four hosts, all moved only after the restarts).

The plugin's launcher (`plugin/scripts/pippin-mcp.sh`) prefers `~/.local/bin/pippin`, then Homebrew, so the shadowed version is what an agent actually spawns as the MCP server: both must be current. If more than one launchd-managed service spawns `pippin mcp-server` children, restart all of them or the stragglers stay on the stale binary inode.

Step 10's verification also covers the step 9c installs: the extension binary from `$PIPPIN_EXT` runs the released X.Y.Z (or the extension has been removed), and `python3 scripts/check-version-sync.py` still passes.

## Failure recovery

- **GitHub release missing after a tag push**: there is no GitHub `release.yml` workflow (disabled pippin-6qi, then deleted), so a tag push never auto-creates the GitHub release. This is expected: publishing it locally is **step 6**, not a recovery action. If you skipped it, run the `make tarball` + `gh release create` recipe in step 6.
- **Tap push rejected**: someone else updated the tap. `cd /opt/homebrew/Library/Taps/mattwag05/homebrew-tap && git pull --rebase && git push`.
- **`brew upgrade` says "already up to date"**: `brew update` first, then retry.
- **`brew upgrade`/`reinstall` fails `build.rb ... exited with 1` (Homebrew 6.0.x tap-trust)**: Homebrew 6.0 added a global tap-trust gate whose in-sandbox check fails the build (with no log) when *any* tap is untrusted, and on 6.0.1 it **still fails even after `brew trust`ing every tap** (verified 2026-06-12: trusting cleared the *warning* but not the build error). Do **NOT** waste time on `brew trust mattwag05/tap/pippin`: Pippin's tap is already trusted; that's never the culprit. The reliable workaround is the env-var bypass: `HOMEBREW_NO_REQUIRE_TAP_TRUST=1 brew upgrade pippin` (or set it in your shell rc until Homebrew fixes the gate). The release artifacts are unaffected: the checksum verifies and the binary installs fine under the bypass. Since agents run `~/.local/bin/pippin` (step 10's `make install`), a brew-path hiccup doesn't block the release.
- **`pippin --version` still shows old version**: see step 10: almost always the dual-install shadow.

## After release

- File a beads issue if anything in this procedure was wrong/stale and update this skill.
- Don't `bd close` the release issue until step 10 is verified green.
