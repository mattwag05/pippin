# Build / CI / Worktree Gotchas

Load when CI is failing, `swiftformat` is misbehaving, `swift test` won't resolve, or you're juggling worktrees.

## SwiftFormat

**`swiftformat --lint` needs project root.** Run as:

```bash
cd ~/Projects/pippin && /opt/homebrew/bin/swiftformat --lint pippin/ Tests/
```

Running from a worktree or with absolute paths skips the `.swiftformat` config and reports "0 eligible files".

**Common CI failures:** trailing spaces in multiline string literals, `&&` vs `,` in conditions, modifier ordering (`public nonisolated(unsafe) static` not `public static nonisolated(unsafe)`).

**The PostToolUse auto-format hook does NOT fix the version-gated `redundant*` rules** (no `.swift-version` is set, so they're disabled in format mode), but `swiftformat --lint` in `make ci` still flags them. Strip these before push: `redundantThrows` (test funcs using only `try?` must drop `throws`), `redundantSendable` (non-public structs/enums must not declare `Sendable`), `redundantSelf`.

## `swift test` / XCTest module missing

If `xcode-select -p` points at `/Library/Developer/CommandLineTools`, `swift test` fails with `no such module 'XCTest'`. Fix:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test
# OR (persistent):
sudo xcode-select -s /Applications/Xcode.app
```

**`make test`/`make ci` do NOT inherit this**: since pippin-eby they self-heal via an SDK preflight, no `DEVELOPER_DIR` needed. It is the bare `xcrun --sdk macosx swift test` form (the one quoted in the CLAUDE.md Commands block) that fails. Reach for `make`, not the inner command.

## Testing error/exit-code paths without TCC

`.build/debug/pippin` isn't TCC-granted (grants key on `~/.local/bin/pippin`), but arg-parse / validation / error-code paths fail *before* touching an app, so they're verifiable there without a `make install`:

```bash
PIPPIN_NO_DISCLAIM=1 .build/debug/pippin mail list --limit 0 --format agent; echo $?   # → usage, exit 2
```

Every ArgumentParser failure (a `validate()`-thrown `ValidationError`, a bad `--format`, an unknown flag) surfaces as agent code `usage`, exit 2. Only live-app reads (mail/notes/calendar/etc. against the real app) need the granted `~/.local/bin/pippin` after `make install`: those return `access_denied`/exit 4 on the debug binary.

## Verifying a flaky-test fix

To confirm a probabilistic test is no longer flaky, build the bundle once and loop with `--skip-build` (avoids recompiling all ~1,700 tests each run):

```bash
xcrun --sdk macosx swift build --build-tests
for i in $(seq 1 100); do
  xcrun --sdk macosx swift test --skip-build --filter 'JobStoreTests/testJobIdGeneratesUniqueValues' \
    2>&1 | grep -q "with 0 failures" || echo "run $i: FAIL"
done
```

A single green `make ci` run does NOT prove a flake is fixed: a ~0.5% flake (e.g. the old `JobId` 20-bit-suffix birthday collision, pippin-84q) passes most runs. Loop it.

## Capturing `make ci` / `swift test` output

Redirecting `make ci` (or `swift test`) to a file (`> log 2>&1`) can yield a **truncated log missing the grand-total `Executed N tests` line**: the file looked like ~60 lines even though all ~1700 tests ran. **Trust the process exit code** (`make ci` exits 0 only if build + test + swiftformat + detach-lint all pass). To get the authoritative pass/fail count, run `xcrun --sdk macosx swift test` directly (unredirected) and grep `Executed [0-9]+ tests`. Beware: a trailing `grep` with no match returns exit 1, which can mask a successful `make ci` in a compound command.

**`tail` shows the wrong summary.** The XCTest grand-total (`Executed N tests, with 0 failures`) is followed by a separate **swift-testing** block that ends `Test run with 0 tests in 0 suites passed`, so `swift test 2>&1 | tail` shows the empty swift-testing summary, NOT the XCTest count. Don't chase the total; for a binary green check just confirm there are zero failure lines: `swift test 2>&1 | grep -cE 'Executed.*[1-9][0-9]* failure'` → `0` means all passed (the `grep -c` itself exits 1 when it prints `0`, so don't `&&`-chain it).

## Git worktree lifecycle

- **Cleanup order:** `git worktree remove <path>` first, then `git branch -d <branch>`. Reverse order fails: branch can't be deleted while worktree is using it.
- **Worktree blocks checkout:** If `git checkout <branch>` fails "already used by worktree at ...", run `git worktree remove --force .claude/worktrees/<name>` first.
- **Parallel fan-out → CHANGELOG conflicts *twice*.** When two worktree agents each add to `### [Unreleased]`, expect a conflict merging the second branch, and then again on `git pull --rebase` (it flattens the merge commits and re-applies the underlying branch commits over the same region). Resolution is the same both times: keep every entry, ordered Added → Fixed → Changed → Documentation. Code files usually auto-merge; the `[Unreleased]` block is the predictable collision.

## Beads in worktrees

- The `.beads/` dir in a linked worktree is empty (synced export, not the live DB). Run all `bd` commands from the main repo: `cd ~/Projects/pippin && bd ...`.
- **Root `issues.jsonl` is gated, not regenerated:** `.beads/config.yaml` sets `export.auto: false` and `export.path: "issues.jsonl"` (which resolves *inside* `.beads/`, so the canonical export is `.beads/issues.jsonl`). The stray repo-root `issues.jsonl` was an accidental early commit; it's gitignored (`/issues.jsonl`) and `git rm --cached issues.jsonl` now sticks (the hook no longer restages it).

## CI workflow pinning

- GitHub Actions in `.github/workflows/` are pinned to full commit SHAs (not `@v4` tags) for supply-chain security. Update SHAs when upgrading: don't revert to tag syntax.
- Forgejo (`.forgejo/workflows/`) is the primary CI: `ci.yaml`, `quality.yaml`, `release.yaml` on the self-hosted `macos-tart` runner, plus `gitleaks.yml`. The Forgejo jobs deliberately omit the Setup-Xcode step (the runner VM already has Xcode selected) and use the `data.forgejo.org` action registry where the GitHub registry is unavailable. Keep the local `make ci` gates in parity with `ci.yaml` when changing them. CI layout and the local gates: [../local-ci.md](../local-ci.md).
- **When bumping for a Node-runtime deprecation, verify `action.yml` `runs.using:`: don't trust the version number.** An action's latest *tag* may still be on the old runtime: e.g. `softprops/action-gh-release`'s latest v2 (v2.6.2) was still `node20`; upstream cut a separate major **v3.0.0** for Node 24. Check with: `gh api repos/<owner>/<repo>/contents/action.yml?ref=<sha> --jq '.content' | base64 -d | grep -i using`. (2026-06: checkout v4→v5.0.1, action-gh-release v2.5.0→v3.0.0, cache v4.3.0→v5.0.5; setup-xcode v1.7.0 + codeql-action v4.35.3 were already node24.)

## `gh run watch --exit-status` returns 0 on a *cancelled* run

`gh run watch <id> --exit-status` exits non-zero only for conclusion `failure`: a run that ends `cancelled` (e.g. a GitHub-hosted `macos-15` runner reclaimed/queued-out mid-step, common here) still exits **0**. Don't trust the exit code alone: after the watch returns, confirm `gh run view <id> --json conclusion` is `success` before declaring a release/CI green. A cancelled `release.yml` silently skips the "Create GitHub release" step, so the tag is live but no release/tarball is published (see the release skill's step 6: publish locally).

## Local CI in a macOS VM (`make ci-vm`)

CI is Forgejo-primary (`.forgejo/workflows/` on the `macos-tart` runner); `make ci-vm` reproduces its gates locally in a Tart VM, and `make ci` runs them natively. Full guide: [../local-ci.md](../local-ci.md). Three VM gotchas, all already handled in `scripts/ci-vm.sh`:

Forgejo's headless Tart jobs set `PIPPIN_HEADLESS_CI=1` for `swift test`. This makes the live Mail, Notes and other Apple-app pagination sweep an explicit XCTest skip because a fresh guest has no interactive TCC grants. A synthetic `emitPage` test still checks the array and cursor contract. Run the unflagged sweep and `make e2e` on a TCC-granted Mac when changing a live app command; a green headless job does not verify those app integrations. The CLI test subprocess helper fails an unexpected child timeout after 30 seconds and also bounds output-pipe draining, so a permission prompt cannot hold the CI runner indefinitely.

1. **Homebrew missing in the VM.** Non-interactive ssh skips `~/.zprofile` → minimal `PATH` without `/opt/homebrew/bin`, so `brew`/`swiftformat` aren't found. The script `export`s the Homebrew path in the remote command.
2. **SwiftFormat `--lint` path parsing.** `swiftformat --lint pippin` (no trailing slash) errors `--lint argument does not expect a value` on SwiftFormat 0.61. Use trailing slashes: `pippin/ pippin-entry/ Tests/`.
3. **ssh `MaxAuthTries`.** sshpass offers agent keys first and trips the VM sshd ("Too many authentication failures"). Force password-only auth: `-o PreferredAuthentications=password -o PubkeyAuthentication=no -o IdentitiesOnly=yes`.

**SourceKit "no member" diagnostics go stale:** right after you add a new symbol (a helper, a static func), SourceKit may report `Type 'X' has no member 'Y'` while `swift build`/`swift test` compile and pass fine. Trust the build, not the in-editor diagnostic: it catches up after a reindex.

## `make install` over an existing signed binary → "Killed: 9" (fixed: rm before cp)

`cp` over an existing `~/.local/bin/pippin` reuses the file's inode. macOS AMFI caches
a code signature per vnode, so overwriting a *signed* binary in place leaves a stale
cached signature → the next launch is **SIGKILLed (exit 137, "Killed: 9")** even though
`codesign --verify` reports the on-disk binary valid. Symptom: every invocation
(including `pippin --version`) dies instantly with no output. It's intermittent, only
bites when the kernel has the old binary's signature cached (i.e. it was recently run).
Fix: `rm -f` the target before `cp` (a fresh inode has no stale cache): the `install`
target does this. If you hand-copy a signed Pippin, `rm` first.

## swiftformat `hoistTry`: `try` goes at the start of the expression

`make ci`'s `swiftformat --lint` enforces `hoistTry`: write `try foo(bar(baz()))`, NOT
`foo(bar(try baz()))`. A `try` buried inside a call expression fails lint even though it
compiles (e.g. `try slot.set(.success(extractBatch(...)))`, not `...(try extractBatch(...))`).

## rtk truncates `make` logs: re-run the failing gate directly

The rtk Bash hook wraps `make ci` and truncates the captured output even with `> file 2>&1`.
When `make ci` exits non-zero but the redirected log shows no error, don't trust the log ,
re-run gates individually to find the culprit: `swiftformat --lint pippin/ pippin-entry/ Tests/`,
`python3 scripts/lint-detach-blocking.py`, then
`xcrun --sdk macosx swift test 2>&1 | grep -E "failed \(|error:"`.
