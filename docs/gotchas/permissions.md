# Gotchas: macOS permissions (TCC)

Hard-won notes on how Pippin obtains and keeps macOS privacy permissions. Load
when touching `pippin/Permissions/`, the `init`/`permissions`/`doctor` commands,
or any bridge's `ensureAccess()`.

## The mechanisms differ per integration

| Integration | Mechanism | System Settings pane | Promptable by Pippin? |
|-------------|-----------|----------------------|-----------------------|
| Reminders | EventKit `.reminder` | Reminders | Yes: `requestFullAccessToReminders()` |
| Calendar | EventKit `.event` | Calendars | Yes: `requestFullAccessToEvents()` |
| Contacts | Contacts framework | Contacts | Yes: `CNContactStore.requestAccess` |
| Mail | Apple Events (Automation) | Automation | Yes: fires on first script run |
| Notes | Apple Events (Automation) | Automation | Yes: fires on first script run |
| Voice Memos | Full Disk Access | Full Disk Access | **No**: no request API |
| Messages | Full Disk Access | Full Disk Access | **No**: no request API |

`PermissionMechanism.isPromptable` encodes this. Full Disk Access has **no
prompt**: `pippin permissions` cannot grant it; the user must toggle it
manually. Since pippin disclaims itself, the grant goes on the **pippin binary
at its resolved path** (a bare binary's FDA grant is keyed on the path, so a
grant to the Homebrew Cellar binary does not cover `~/.local/bin/pippin` or an
`.mcpb` copy). Add it via System Settings > Privacy & Security > Full Disk
Access > + > Cmd-Shift-G <resolved pippin path> (pippin-dbz9).

### macOS 27.3 rebuilt the Full Disk Access screens (pippin-5u2a)

Sources: Apple's developer news "Updates to Device Control and Data Access,
and Full Disk Access in macOS", Apple support article 149699, 27.3 release
notes (192585326, 194595765), Michael Tsai's Nov 17 2026 roundup.

- Apps are no longer listed in advance and can't be dragged in. The user
  clicks **+** and picks the item (Cmd-Shift-G still takes a path).
- macOS then offers a folder choice (the default) or **Bypass System
  Protections**. The second lists each kind of data and needs a confirm on
  each before **Turn On Full Disk Access** is enabled, then the password and
  **Modify Settings**. Folder grants show under Files & Folders, not Full
  Disk Access. The whole `~/Library` folder can't be chosen.
- Grants made before 27.3 stay in effect. Only backup and assistive apps get
  entitlements to keep the old flow; Pippin is neither.
- The `Privacy_AllFiles` settings link was removed. Pippin never opened it.
- Since 27.0, other teams' app group containers are denied by default, and a
  process without a bundle ID can't get a per-container grant (Apple known
  issue 184660124). `CloudRecordings.db` is in
  `group.com.apple.VoiceMemos.shared`, so Voice Memos needs Bypass System
  Protections. Whether a folder grant on `~/Library/Mail` or
  `~/Library/Messages` is enough for the Envelope Index or chat.db is
  untested; a community report says the Messages folder grant reads chat.db.

`FullDiskAccessGuide` builds every FDA hint: it asks macOS for the
responsible process (`responsibility_get_pid_responsible_for_pid` via
`dlsym`) and names that, so the hint says "the pippin binary at <path>"
after a respawn and the launching `.app` (with the reason) when the
respawn didn't run. It gives the 27.3 steps on 27.3 and later and the old
switch before that. Doctor still decides access by trying each read, so a
partial folder grant shows up row by row.

## What an agent does on `access_denied`

1. Stop retrying: `next_step.retryable` is false.
2. If `next_step.next_call` names `setup`, offer it to the user and call it when they agree. Otherwise run `pippin doctor` (MCP tool `doctor`) and read the failing rows. It names the pane and the resolved binary path to grant.
3. Tell the user the `error.next_step.human_action` text. Only a person can grant Full Disk Access, Automation, Calendars, Reminders or Contacts.
4. If doctor's Installed pippins row fails, two copies are installed with separate grants. Ask the user to keep one.
5. Do not fall back to `osascript` to get around the denial. It needs its own grant and skips Pippin's safety controls.

## `setup`: macOS can ask while an agent runs Pippin

A process in the logged-in user's session can raise macOS's question even with no terminal and no
window of its own. `pippin setup <app>` (MCP tool `setup`) uses that: it asks for Calendar,
Reminders, Contacts, Mail or Notes and waits 45 seconds, inside the 60 a tool call may take. The
question stays up after that, and the answer counts even if the process that asked has exited, so
a later call finds the app ready. Seen on macOS 26.6.2 with the 3.1.0 binary started by a
LaunchAgent, with its own disclaimed identity. A session with no screen (SSH, a daemon) still
cannot ask. macOS asks once: after a "Don't Allow", `setup` opens the app's page in System Settings.

`setup` never answers anything, takes one app per call, and refuses every caller that is not on
this Mac. `SetupGuideTests`

## "Never asked" and "turned off" are two different answers

EventKit and Contacts cannot tell you why access is missing from the error alone, so Pippin reads
the authorization status and says which case it is. A `notDetermined` Calendar, Reminders or
Contacts permission is not a denial: the message says "macOS has not asked yet", names the exact
binary path, and gives the command that makes macOS ask (`setup calendar`), with
`next_step.next_call` naming the same `setup` call for an agent. A denied one says the access is "turned off" and names the
System Settings pane to switch on. The path is the one macOS checks for the responsible process:
this copy of Pippin, or the app that started it. `PrivacyAccessTests.testNeverAskedIsNotCalledDeniedAndNamesTheExactFile`,
`PrivacyAccessTests.testTurnedOffNamesTheSettingsPage`

## `digest` sections

`pippin digest` (and the `digest` MCP tool) takes `--calendar` and `--list` to narrow the calendar
and reminder sections, and `--skip mail,calendar,reminders,notes` to leave sections out. A skipped
section is never asked for and its field stays empty, which under an agent's limits is how a
`digest` call stays inside the apps the agent was given.

## The "first use" trap (why priming exists)

A `.notDetermined` EventKit/Contacts permission only prompts on first access. If
"first use" happens from a **background LaunchAgent** (e.g. an agent gateway), there
is no GUI session to present the dialog, so the request silently returns denied,
the bug behind pippin-ci2/pippin-k8g. Fix: resolve every prompt once,
interactively, via `pippin permissions` (or `pippin init`), or one at a time with
`setup` above, which only runs when someone asked for it. `PermissionPriming.
shouldPrime` gates this to interactive TTY / not-MCP / not-structured-output ,
**never** trigger a prompt nobody asked for.

## Embedded Info.plist is load-bearing

`requestFullAccess*` requires usage-description strings
(`NSRemindersFullAccessUsageDescription`, etc.). A bare SPM executable has none,
so the request is unreliable (or crashes) outside an interactive terminal. We
embed `pippin-entry/Info.plist` into the binary's `__TEXT,__info_plist` section
via linker `-sectcreate` flags in `Package.swift` (`.unsafeFlags`: fine because
Pippin is never a versioned library dependency). Verify after a build:

```bash
otool -s __TEXT __info_plist "$(swift build -c release --show-bin-path)/pippin"
```

## Persistence: stable code signing (pippin-xzu)

SwiftPM **ad-hoc / linker-signs** by default (`flags=…(adhoc,linker-signed)`),
so the code identity macOS TCC keys grants on IS the CDHash: a content hash
that changes on every build. TCC then treats each build as a new app and orphans
the prior grant (every `make install` / `brew upgrade` re-prompts), and the two
install paths (`~/.local/bin/pippin`, `/opt/homebrew/bin/pippin`) get separate
grants because their hashes differ.

Fix: sign with a **stable identity** (a Developer ID Application cert) and a
fixed `--identifier com.mattwag05.pippin`. That gives a content-independent
Designated Requirement, so a grant given once survives rebuilds **of the copy at
the same path**. `scripts/sign.sh` does this; `make install` and `make candidate`
call it. A copy at another path needs its own grants (see "Two installed copies").

- **Guarded**: `sign.sh` resolves the first "Developer ID Application" identity,
  falling back to the first "Apple Development" identity (override either with
  `PIPPIN_SIGN_IDENTITY`). If none is present it warns and exits 0, leaving the
  ad-hoc signature, so CI / the ci-vm / other machines still build. The formula
  also `File.exist?`-guards the call for tags predating the script.
- **The ad-hoc fallback is silent at exit-code level.** After the 2026-09-27 Mac
  reset the login keychain had no signing identity, so every `make install` and
  release build on 2026-10-18 produced ad-hoc binaries with only a warning line
  (`sign.sh: no 'Developer ID Application' or 'Apple Development' identity
  found`). `security find-identity -v -p codesigning` reporting `0 valid
  identities` means the identity is missing from the keychain itself, not hidden
  by a Claude session sandbox (the same result appeared in Terminal.app).
  `make candidate` now refuses such a binary; `make install` still only warns.
  Reissue it in Xcode > Settings > Accounts > Manage Certificates, then rebuild
  and re-grant once with `pippin permissions`.
- **Apple Development is a usable fallback for LOCAL TCC persistence** (pippin-ink):
  on a machine with only the everyday Xcode "Apple Development" cert (no paid
  Developer ID), `make install` still yields a content-independent DR
  (`identifier "com.mattwag05.pippin" and … certificate leaf[subject.CN] =
  "Apple Development: …"`), so grants survive rebuilds. Caveat vs Developer ID:
  the DR pins to the **leaf cert**, so grants reset when that cert is renewed/
  expires (~1yr); Developer ID's DR is team-based and survives renewal. Apple
  Development also can't be notarized for distribution: local dev loop only.
- **Notarization is NOT needed for TCC.** It's a Gatekeeper/quarantine concern
  (binaries *downloaded* to other Macs). Codesign already gives a Developer ID
  signature a secure timestamp, so release builds notarize as built; the release
  skill submits each one (`notarytool` profile `pippin-notary`).
  `PIPPIN_SIGN_HARDENED=1` forces `--timestamp` for other identities.
- **The hardened runtime is always on** (`--options runtime`), with
  `scripts/pippin.entitlements` granting Apple Events, Calendars (EventKit,
  which covers Reminders) and Contacts. Under the hardened runtime a missing
  entitlement is refused before TCC is asked, so a new in-process framework
  that reads protected data needs its entitlement added there. Entitlements
  are not part of the Designated Requirement, so changing them keeps grants.
- `pippin doctor` reports a **Code signing** row: `ok` for a stable identity,
  `skip` (with remediation) when ad-hoc/unsigned. Verify directly with
  `codesign -dvv "$(command -v pippin)"`.
- After (re)signing with a *new* identity the DR changes once → one re-grant via
  `pippin permissions`, then it persists.
- **Homebrew (pippin-jt9):** `brew install/upgrade` builds in a sandbox with no
  login-keychain access, so it *cannot* Developer-ID-sign a from-source build.
  Resolved by having the formula install the **pre-signed release tarball** (the
  `make candidate` asset, signed on a real machine at release time) for tagged
  versions, so `brew install pippin` lands a Developer-ID-signed binary. Its
  grants still do **not** last: Homebrew installs each version under a new
  `Cellar/<version>/` path, so every `brew upgrade` asks again (pippin-6sf). Run
  `pippin permissions` after each upgrade, or use the copy that `make install`
  keeps at `~/.local/bin/pippin`. Only `brew install --HEAD` builds from source and is
  ad-hoc. **Release implication:** the asset must be built+signed+uploaded to the
  GitHub release *before* the formula is pointed at it (url + sha256). See the
  release skill.

### The responsible-process caveat applies to EventKit/Contacts too (pippin-0vr)

**TCC associates consent with the *responsible (launching) process*, not Pippin's
own binary**: for EventKit (Reminders/Calendar), Contacts, Full Disk Access, AND
Apple Events. So a grant approved while Pippin runs under **Terminal** does **not**
transfer to Pippin spawned by a **background agent / MCP gateway** (e.g. an agent gateway
whose responsible process is its own LaunchAgent): that's a different
launcher, so the call is denied. Observed 2026-06-08: `pippin permissions --status`
on the Developer-ID-signed binary reports Reminders `not_determined` from a
non-Terminal launcher while Terminal has a working grant.

What signing *does* buy: a stable code identity so TCC doesn't re-prompt when the
binary's hash changes on a rebuild at the same path **under the same launcher**. It does **not** make one launcher's grant apply
to another.

**Resolution (pippin-0vr): Pippin disclaims responsibility for itself.** As of
v0.31.0 Pippin re-execs itself at startup with
`responsibility_spawnattrs_setdisclaim` (a private SPI resolved via `dlsym`;
`CDisclaimSpawn` C target + `DisclaimRespawn` + the `becomeOwnResponsibleProcess()`
call in `@main`). The re-exec'd process is its own responsible process, so TCC keys
consent on Pippin's own code identity (`com.mattwag05.pippin`) regardless of
launcher. **Grant Pippin once and it works under Terminal, Codex, an agent
gateway, launchd: everywhere.** Notes:

- One disclaim per process tree: the child sets `PIPPIN_DISCLAIMED=1`, so the MCP
  server's per-tool-call children inherit Pippin's responsibility (no per-call
  re-exec). Opt out with `PIPPIN_NO_DISCLAIM=1`.
- The re-exec inherits argv/stdio/environ and forwards termination signals, so it
  is transparent to terminals and the MCP JSON-RPC pipe. ~one extra process
  startup per *direct* CLI invocation (not per MCP tool call).
- **One-time migration cost:** because consent now attaches to Pippin's identity
  (not the launcher's), every permission must be re-granted once after upgrading ,
  run `pippin permissions` from a terminal and approve. Until then, EventKit
  commands fail fast (see below) and Mail/Notes **Automation** calls fail fast as
  `automation_denied` when un-granted (`AutomationPermission` pre-check in
  `ScriptRunner.run`, covered by `AutomationPermissionTests`; interactive Terminal
  use self-heals because the automation prompt appears on first call).
- Bridges only block on `requestFullAccess*` when a user can answer the dialog
  (`PermissionPriming.canRequestAccess()` = interactive TTY && not MCP); otherwise
  they throw `accessDenied` immediately instead of hanging on an un-showable prompt
 : now the common path, since a disclaimed Pippin sees its own `.notDetermined`
  status under background launchers.

## Two installed copies hold separate grants (pippin-yvtv)

Observed 2026-12-07: two Developer-ID-signed v2.0.0 copies
(`/opt/homebrew/bin/pippin`, a symlink into the Cellar, and `~/.local/bin/pippin`,
same team, different file hashes) held **opposite** TCC grant sets. The Homebrew
copy was denied Mail/Notes while the `make install` copy was granted them, and
`which` on PATH decided which one a command hit. A stable signing identity makes
a grant survive rebuilds **of the same installed copy**; it does not transfer the
grant to a second copy at another path.

So `pippin doctor` reports an **Installed pippins** row: every installed copy
with its resolved path, inode, and signing identity (the running copy is
marked), `ok` when there is exactly one, `fail` when there are more. Each copy
holds its own grants, so run `pippin permissions` once for each copy you use,
or remove the extra copy (if a Homebrew copy and the claude-plugins plugin both
provide it, prefer one).
