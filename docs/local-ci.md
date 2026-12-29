# CI and local gates

CI runs on Forgejo. Every push to `main` and every PR runs four workflows from `.forgejo/workflows/` on the self-hosted `macos-tart` runner (a headless Tart macOS VM with Xcode already selected):

| Workflow | Jobs |
| --- | --- |
| `ci.yaml` | Build and Test: `swift build`, `PIPPIN_HEADLESS_CI=1 swift test`, release build, `swiftformat --lint`, both lint scripts (each with a `--self-test` first). |
| `quality.yaml` | Fuzz, Chaos and SBOM: the fuzz and chaos suites as named steps, plus the CycloneDX SBOM from `Package.resolved`. |
| `release.yaml` | On tag push: the test suite, then a Forgejo release with notes only. It builds no download; those come from `make candidate` (see [skills/release](skills/release/SKILL.md)). |
| `gitleaks.yml` | Secret scan over full history, on the `ubuntu-latest` runner. |

GitHub (`.github/workflows/`) holds only the mirror-side scans: `codeql.yml` and `unicode-scan.yml`. Build and test do not run there.

CI on a public repo uses a pull-based VM runner, not a listening self-hosted runner: a forked PR cannot reach the hardware. The headless guest has no interactive TCC grants, so `PIPPIN_HEADLESS_CI=1` makes the live Apple-app pagination sweep an explicit XCTest skip. A green CI run does not verify those app integrations: run `make e2e` on a TCC-granted Mac when changing a live app command.

## Local gates

| Command | What it does |
| --- | --- |
| `make ci` | Full gate natively on this host: release build, `swift test`, `swiftformat --lint`, both lint scripts. Same steps as the Forgejo `ci.yaml` job. Run before every push. |
| `make ci-vm` | The same gates inside an isolated ephemeral macOS VM (Tart), for a clean-machine check without burning CI. |
| `make e2e` | `scripts/e2e-smoke.sh` against the installed binary and the real apps, read-only by default. Not part of CI. Exit 2 means permissions are missing. |

Both `make ci` and `make ci-vm` run the same gates. The lints fail when they scan no files. Build details and failure triage live in [gotchas/build.md](gotchas/build.md); the single source for CI facts is this file.

## `make ci-vm`: a one-time setup

```bash
brew install cirruslabs/cli/tart hudochenkov/sshpass/sshpass
# Pull the base macOS+Xcode VM image (~90 GB):
tart clone ghcr.io/cirruslabs/macos-sequoia-xcode:latest pippin-ci-base
```

Requirements: Apple Silicon (Tart uses Apple's Virtualization.framework), macOS 13+, about 90 GB free for the image. Apple's EULA caps a host at 2 macOS VMs at once. Pin the image to an exact Xcode tag (e.g. `:16`) for reproducibility; `:latest` drifts.

`scripts/ci-vm.sh` clones `pippin-ci-base` to an ephemeral `pippin-ci-run`, boots it headless, rsyncs the working tree in, runs the gates over ssh, and destroys the VM on exit (pass or fail).
