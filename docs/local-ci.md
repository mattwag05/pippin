# CI and local gates

CI runs on Forgejo. Every push to `main` and every PR runs four workflows from `.forgejo/workflows/` on the self-hosted `macos-tart` runner (a headless Tart macOS VM with Xcode already selected):

| Workflow | Jobs |
| --- | --- |
| `ci.yaml` | Build and Test: `swift build`, `PIPPIN_HEADLESS_CI=1 swift test`, release build, `swiftformat --lint`, the lint scripts (each with a `--self-test` first) and the version check. |
| `quality.yaml` | Fuzz, Chaos and SBOM: the fuzz and chaos suites as named steps, plus the CycloneDX SBOM from `Package.resolved`. |
| `release.yaml` | On tag push: the test suite, then a Forgejo release with notes only. It builds no download; those come from `make candidate` (see [skills/release](skills/release/SKILL.md)). |
| `gitleaks.yml` | Secret scan over full history, on the `ubuntu-latest` runner. |

GitHub (`.github/workflows/`) holds only the mirror-side scans; build and test do not run there. `codeql.yml` scans the Python scripts and the workflows on every push, and `unicode-scan.yml` looks for hidden characters. `codeql-swift.yml` scans the Swift code once a week and by hand before each release ([skills/release](skills/release/SKILL.md), step 6), so a push does not start it. GitHub cancels it when no Mac is free within 15 minutes; the weekly scan then tries again the next day, until Thursday.

CI on a public repo uses a pull-based VM runner, not a listening self-hosted runner: a forked PR cannot reach the hardware. The headless guest has no interactive TCC grants, so `PIPPIN_HEADLESS_CI=1` makes the live Apple-app pagination sweep an explicit XCTest skip. A green CI run does not verify those app integrations: run `make e2e` on a TCC-granted Mac when changing a live app command.

## Local gates

| Command | What it does |
| --- | --- |
| `make ci` | Full gate natively on this host: release build, `swift test`, `swiftformat --lint` and the lint scripts, plus the self-tests of the hook, e2e and packaging scripts. [CONTRIBUTING.md](../CONTRIBUTING.md#commands) lists every step. Run before every push. |
| `./verify` | `make ci` and a secret scan with gitleaks. |
| `make ci-vm` | The same gates inside an isolated ephemeral macOS VM (Tart), for a clean-machine check without burning CI. |
| `make e2e` | `scripts/e2e-smoke.sh` against the installed binary and the real apps, read-only by default. Not part of CI. Exit 2 means permissions are missing. |

Both `make ci` and `make ci-vm` run the same gates. The lints fail when they scan no files. Build details and failure triage live in [gotchas/build.md](gotchas/build.md); the single source for CI facts is this file.

## The outside-in adversarial suite

`Tests/adversarial/run.py <path to pippin> [--json results.json]` attacks a built binary the way a
hostile agent, mail or client would, and exits 0 only when every check passes. It needs nothing but
Python 3 and a built `pippin`: the binary gets a made-up home folder, made-up Mail and Messages
databases and its own policy, state and token files, and a `sandbox-exec` profile stops it from
starting `osascript` or `open`, sending Apple events, reaching Calendar, Reminders, Contacts or the
permission service, reading the real home's private folders, or using any network but this Mac. No
dialog can appear, so an approval can never be given and every protected call must end refused. It
is safe to run on a Mac in use, never touches the real apps or the owner's data, and no `make`
target runs it.

## `make ci-vm`: a one-time setup

```bash
brew install cirruslabs/cli/tart hudochenkov/sshpass/sshpass
# Pull the base macOS+Xcode VM image (~90 GB):
tart clone ghcr.io/cirruslabs/macos-sequoia-xcode:latest pippin-ci-base
```

Requirements: Apple Silicon (Tart uses Apple's Virtualization.framework), macOS 13+, about 90 GB free for the image. Apple's EULA caps a host at 2 macOS VMs at once. Pin the image to an exact Xcode tag (e.g. `:16`) for reproducibility; `:latest` drifts.

`scripts/ci-vm.sh` clones `pippin-ci-base` to an ephemeral `pippin-ci-run`, boots it headless, rsyncs the working tree in, runs the gates over ssh, and destroys the VM on exit (pass or fail).
