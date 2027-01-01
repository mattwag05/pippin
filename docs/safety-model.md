# Safety model

What stands between an MCP client and a change to your mail, messages, calendar, reminders, notes and contacts. Each claim below names the test that proves it, as `File.testName`. The test files are in `Tests/PippinTests/Safety/` unless a path is given.

## Scope: MCP only

Every control on this page is enforced in one place: `SafetyGate.run`, which `MCPDispatcher.makeToolCallResponse` (`pippin/MCP/MCPServerRuntime.swift`) calls for any tool whose `effect` is not `.readOnly`. A tool nobody classified counts as mutating.

- Every mutating tool passes through it: `SafetyDispatcherTests.testEveryMutatingToolIsLoggedAtTheOneChokepoint`, `SafetyDispatcherTests.testAnUnclassifiedToolGoesThroughTheGate`.

The plain CLI does not pass through it. `pippin mail send --confirm` typed in a terminal is not checked against the policy, needs no token, is not rate limited and is not written to the action log. The CLI keeps the gates it already had (`--confirm` on sends, `--force` on deletes, the Messages autonomous-send gate, the Messages exclude list and the Messages audit log). What the CLI adds here is read access and undo: `pippin policy show`, `pippin log`, `pippin undo`.

The Messages exclude list applies in both worlds and predates the gate. `messages exclude add "Sam Rivera"` hides a conversation from every Messages read in both the CLI and the MCP tools. It takes a person's or group's name, a chat id, a phone number or an email address, and an entry matches every form `showConversation` resolves, so no spelling of an excluded chat can be read around. An entry that an earlier version saved as it was typed, such as `(555) 123-4567` or a name, hides every conversation it could mean. The list lives in the config (`messages.excludedThreads`), and `messages exclude list` shows it, with a warning for an entry that could mean someone else too. It is a read gate only: a config file that does not parse is refused rather than read as an empty list, so the filter fails closed.

Two more read gates apply to agents only: the owner can hold them to named conversations, and they get no sign-in codes (see §8).

| Control | MCP tools | Plain CLI |
| --- | --- | --- |
| Policy file | yes | no |
| Owner's approval, in the app or a window | yes | no |
| Confirm tokens | yes | no |
| Rate limits | yes | no |
| Action log | written | read only (`pippin log`) |
| Undo | yes (`undo`) | yes (`pippin undo`), for actions the MCP server logged |
| Idempotency keys | yes | no |

## What this does not protect against

- **An agent with a shell.** Anything that can run `pippin` directly, or `osascript`, bypasses every control here. These controls bound an agent whose only route to your data is the MCP server.
- **A confirm token is not the owner's approval.** A confirm token goes back to the same caller, which can send it straight back. It forces a two-step commit bound to the exact arguments and preceded by a preview. Tools that need a person's yes ask for it instead (section 2), and no confirm token stands in for that.
- **The policy file and your switches are not protected from the agent's user account.** They are files in your home directory. A process running as you can edit them. The MCP server offers no tool that writes the policy file, and none that turns a switch on.
- **A name beside a number.** Adding and changing contacts asks nothing, so an agent that was talked into something could put your sister's name on a stranger's number. When an agent wrote the contact, the question about a text says so. Nobody is asked once Always allow is on for texts. `AlwaysAllowTests.testTheOwnerIsToldWhenAnAgentWroteTheContact`
- **An action you always allow.** Once a switch is on (section 2), nobody is asked. An agent that a mail or web page has talked into something can then do that thing, to anyone, without a word to you. The log still shows it. Turn on only what you would let that agent do unwatched.
- **The log is not tamper proof.** It is opened append-only and is mode 0600, so Pippin never rewrites a line and other users cannot read it. A process running as you can still edit or delete the file. Nothing signs or chains the lines.
- **Prompt injection.** Results that hold other people's text are marked untrusted and the server tells the client to treat the text as data (section 9). The marker is a label. Whether the model obeys it is not something Pippin can enforce, and the scam warnings are a help and not a filter (section 9).
- **An agent with the owner's own credentials.** An agent given a token can call its tools; the controls bound what one call can do, not what a determined agent can ask for over many calls.
- **The client displays the form.** Use a client you trust to ask you before it replies. The window (section 2) is Pippin's own, but a program that can click on your screen can click there too.

## 1. Policy file

`~/.config/pippin/policy.json` (`PIPPIN_POLICY` overrides the path).

```json
{
  "rules": { "calendar_create": "confirm", "messages_*": "deny" },
  "limits": { "mail_send": { "max": 5, "per_seconds": 3600 } }
}
```

A key is an MCP tool name, a prefix ending in `*`, or `*`. A rule is `allow`, `deny`, `confirm` or `approve`.

- The most specific key wins: exact name, then the longest prefix, then `*`. `SafetyPolicyTests.testMostSpecificRuleWins`
- A tool no key matches keeps its built-in rule. `SafetyPolicyTests.testAToolNoRuleMatchesKeepsItsDefault`
- With no file, the built-in policy applies: reads allow; a protected tool asks the owner (section 2); other writes allow. `SafetyPolicyTests.testMissingFileIsTheBuiltInPolicy`
- `deny` returns `policy_denied`, not retryable, before anything runs. `SafetyGateTests.testDenyRefusesBeforeAnythingRuns`, `SafetyDispatcherTests.testDenyAndRateLimitEnvelopes`
- `deny` applies to read tools too. `confirm` on a read tool means `allow`. An explicit `approve` asks the owner before the read. `SafetyPolicyTests.testConfirmOnAReadMeansAllowAndDenyStillDenies`, `SafetyGateTests.testDenyAppliesToReads`
- A file that exists but cannot be used (bad JSON, an unknown top-level key, an unknown rule, a key that matches no tool, a bad limit) raises `invalid_policy`, and the message names the file. `SafetyPolicyTests.testAFileThatCannotBeUsedThrowsNamingTheFile`
- While the file is broken, every tool is refused, reads included. Only the two diagnostics stay: `pippin policy show` (`policy_show`) and `pippin doctor` (`doctor`), which report the problem and read nothing from your apps. `SafetyGateTests.testABrokenPolicyFileFailsClosedForEveryMutatingTool`, `ApprovalTests.testABrokenPolicyFileStopsReadsToo`, `SafetyPolicyTests.testPolicyReportForABrokenFileDeniesAllButDiagnostics`
- `pippin policy show` and the `policy_show` tool report the rule and limit for every tool, and where each came from. `SafetyPolicyTests.testPolicyReportShowsTheEffectivePolicy`
- `pippin doctor` fails its "Policy file" check on a broken file. `SafetyPolicyTests.testDoctorReportsABrokenPolicyFile`
- `tools/list` leaves out the tools the policy denies, and shows a `confirmToken` argument only on a tool whose rule is `confirm`. While the file is broken it lists every tool, and each call says what is wrong. `SafetyDispatcherTests.testToolsListFollowsThePolicy`
- The file cannot lower a protected tool below `approve`. A rule that asks for less for one of them reads back as `approve` with source `built-in`. `ApprovalTests.testThePolicyFileCannotLowerApproval`
- `approve` in the file asks every time, whatever switch is on, unless you allowed that exact call ahead in Terminal. It works for any tool, and for undoing what that tool did: `"contacts_create": "approve"` brings back the question Pippin asked before 3.2. `AlwaysAllowTests.testThePolicyFileWinsOverASwitch`, `AlwaysAllowTests.testAnUndoOfAnActionTheFileAlwaysAsksAboutAsks`
- `confirm` adds nothing to a protected tool: the owner's yes, or a switch, stands in its place.

Raw `batch.entries` and `job_run` run a command without the dispatcher's gate, so an MCP client's entries are checked by `MCPCommandPolicy` first. Refused: any command that has no MCP tool (`command_not_allowed`); `batch`, `job_run` and `undo` (`nested_dispatch_not_allowed`); `--autonomous` (`autonomous_not_allowed`); `messages send` without `--draft` (`draft_required`); and, with `direct_call_required`, a write the policy denies, confirms, approves or rate limits, a protected command, `calendar_edit`, `contacts_create`, `contacts_edit`, or any write with a rate limit. `--dry-run` entries are allowed. A write the policy allows with no limit still runs inside a batch, and is logged only as one `batch` action. `BatchCommandTests.testMCPBatchRefusesACommandThePolicyGates` (`Tests/PippinTests/BatchCommandTests.swift`), `ApprovalTests.testABatchOrJobCannotCarryAProtectedCommand`

The plain CLI `pippin batch` and `pippin job run` do not go through this check.

`MCPCommandPolicy` refusal codes: `command_not_allowed`, `nested_dispatch_not_allowed`, `autonomous_not_allowed`, `draft_required`, `direct_call_required`.

### Dry run on every write

Every mutating tool accepts `dryRun: true`. Where the command has a preview of its own (`--dry-run`, or the plan `mail apply-rules` prints without `--live`), that preview runs and is the result. Where it has none, the gate checks the policy and the arguments, starts no child, and answers `{"dry_run": true, "tool", "rule", "would_do", "arguments"}`. A dry run needs no token, is not rate limited, and is logged with outcome `dry_run`. A dry run of a protected tool does not ask the owner.
- No mutating tool lacks a preview path, and none of them starts a child that acts. `UntrustedContentTests.testEveryMutatingToolHasAPreviewPath`
- A dry run still fails on bad arguments and on `deny`. `UntrustedContentTests.testGateDryRunStillChecksTheArgumentsAndThePolicy`
- A delete dry run needs no token and deletes nothing. `UntrustedContentTests.testADeleteDryRunNeedsNoTokenAndDeletesNothing`

A gate-answered dry run does not look at the target: it cannot say whether the id exists or what the item currently holds. `UntrustedContentTests.testGateDryRunStillChecksTheArgumentsAndThePolicy`
- Every safety envelope (dry run, confirmation required, rate limited) validates against `docs/schemas/v4/envelope.schema.json`. `UntrustedContentTests.testEnvelopeSchemaAcceptsTheSafetyEnvelopes`

## 2. Asking the owner

Pippin asks in the agent's own app where that app can show a form, and in a window on the Mac where it cannot. Both offer Deny and Allow once, and Always allow where a switch covers the action. The form of an agent on another computer offers no Always allow, because that agent holds its own end of the form. `AlwaysAllowTests.testAnAgentElsewhereCannotTurnOnItsOwnSwitch`

A form trusts the app that shows it. Pippin refuses an answer with no choice, one it did not offer, one it already used and one that comes faster than a person can read. It cannot tell a person from a program that waits and then answers. If you let an app answer cards by itself, that app decides.

### What is protected

`ProtectedAction.action` decides from the argv that will actually run, so a call through `batch` or `job_run` is judged by the same rule:

| Tool | Protected when |
| --- | --- |
| `mail_send`, `mail_reply`, `mail_forward` | always |
| `mail_apply_rules` | `--live` is passed (the preview is not protected) |
| `mail_move` | the destination is trash or junk: `trash`, `bin`, `deleted`, `deleted messages`, `deleted items`, `junk`, `junk e-mail`, `junk email`, `spam` and their German, French, Spanish, Italian, Portuguese and Dutch names, matched on the last path component so `[Gmail]/Trash` counts |
| `messages_send` | always (a preview, `confirm: false`, is not) |
| `notes_edit` | `--force` is passed (it can delete a note's attachments) |
| `messages_exclude_remove` | always (it makes a hidden conversation readable by agents again) |
| every `*_delete` tool | always, and any delete tool added later before anyone writes a line for it |
| `calendar_edit` | when the event has invitees, since the change is sent to other people |

`ProtectedAction.isAlwaysProtected` names the tools whose every acting call is protected (the ones `action(tool:argv: [])` already reports, which is what `pippin policy show` and the built-in policy use).

- Every protected tool asks, and nothing acts unless the owner allows it: an allow answers, a denial, a timeout and a question that cannot be shown all leave the action unrun. `ApprovalTests.testNoProtectedCallActsUnlessTheOwnerAllowsIt`
- Every tool the built-in list protects is in that check, so the list cannot fall behind the registry. `ApprovalTests.testEveryAlwaysProtectedToolIsCovered`
- Everyday writes ask nothing: `mail_mark`, a move to a normal mailbox, an edit to an event with no invitees, adding or changing a contact, copying a voice memo to a folder agents may save in. They are all in the log. `ApprovalTests.testOrdinaryWritesDoNotAsk`, `ApprovalTests.testEditingAnEventWithInviteesAsksAndWithoutDoesNot`
- The policy file cannot lower a protected tool to `allow` or `confirm`. `ApprovalTests.testThePolicyFileCannotLowerApproval`
- Raw `batch.entries` and `job_run` cannot carry a protected command. `ApprovalTests.testABatchOrJobCannotCarryAProtectedCommand`

### How the approval works

- MCP 2026-07-28 returns `input_required`. Earlier stdio clients receive `elicitation/create` and have 170 seconds. Older HTTP clients cannot answer. See `Tests/adversarial/approvals.py` (apps).
- The server stores a random state for five minutes. The first answer from the caller spends it. The same tool, arguments and target must still match. A restart forgets the state. `ApprovalTests.testCardBinding`
- A denial holds for the same request for 15 seconds. Repeated sooner, the call is refused unasked, and the answer says so and when Pippin asks again. Pippin cannot tell a person who changed their mind from an agent that insists, so three denials in ten minutes pause new requests for that caller, whatever they ask for. Another caller can ask independently. `ApprovalTests.testANoStandsForAMomentAndSaysSo`, `ApprovalTests.testCardsStopAfterThreeRefusals`, `ApprovalTests.testIndependentCards`
- Full local reviews use private files under the state directory. A remote review must fit in 20,000 characters. `ApprovalTests.testCardTextCannotBeForgedOrHidden`, `Tests/adversarial/approvals.py` (batch)
- A reviewed batch has 1 to 100 ordered calls. One review covers nonrepeating reminder deletes and single, nonrecurring On My Mac events without guests or a span. Pippin cannot detect shared reminder lists, so this includes nonrepeating reminders in shared lists. Check the list name before approving. Repeating or uncertain items, iCloud and Google events, and subscribed calendars require individual review. Sensitive items and sends require separate decisions. Each write runs through the gate. A time-limited partial result can resume within ten minutes. After cancellation or a changed target, check completed rows and request fresh approval for unfinished items. `BatchApprovalTests.testPartialProgress`, `BatchApprovalTests.testConcurrentLostReply`

### The window on the Mac

- It opens only when the app shows no forms, or answers its form with an error, or with a no or a cancel no person could have given that fast. For an app that has quit, no window opens and an open one closes. `AlwaysAllowTests.testTheWindowIsOnlyAFallback`, `AlwaysAllowTests.testAWindowClosesWithItsClient`, `AlwaysAllowTests.testAnAppThatClosedItsPipeIsNotAskedInAWindow`, `Tests/adversarial/approvals.py` (apps)
- It says which app or agent asks, what for, and all of the text, which scrolls. A quoted text is marked and indented, so it cannot pass for a line of Pippin's. Deny is Escape. The allow buttons wait a second, so a key or click meant for something else does not land on them, and Return presses nothing. After 170 seconds it closes and nothing is done. A window that hangs is stopped 15 seconds later. `AlwaysAllowTests.testTheWindowAsksWhenTheAppCannotAndDoesWhatItIsTold`
- One Pippin window at a time on the screen, whichever app it is for. Another request meanwhile gets `approval_busy`. An unanswered window counts like a refusal, so three in ten minutes pause that caller. `AlwaysAllowTests.testOneWindowAtATimeAndNoneWhenNobodyAnswers`
- If nobody is logged in at the screen or it is locked, nothing opens and the call is refused with `approval_unavailable`. Any answer Pippin does not know also counts as no. `AlwaysAllowTests.testAnswersThatAreNotAnAnswerAllowNothing`
- A cancelled call closes its window.
- An agent cannot keep opening the window with the switches: closed three times in ten minutes without a change, it stays closed. `AlwaysAllowTests.testTheSwitchesWindowIsNotForcedOnTheOwner`
- An agent elsewhere can raise a window on the Mac, which names it.

### Always allow

Always allow turns on a switch: one action, for one app or agent, until you turn it off. There is no end date. The actions are sending mail (files included), sending texts, moving mail to the trash or junk, moving or marking many emails at once, deleting events, changing or deleting events with guests, and deleting reminders, contacts, notes and voice recordings, and rewriting notes that hold attachments. A switch covers the whole action: every recipient, every calendar.

- Only a person turns one on: with Always allow in Pippin's window or in the form of an app on this Mac, in the window with the switches, which an agent can open with `approvals_change` but only the person at the Mac can tick, or for an agent on another computer with `pippin approvals always <action> --for <agent>` in Terminal. No tool argument does it. `Tests/adversarial/approvals.py` (always)
- To see them, ask your agent to show Pippin's switches, or run `pippin approvals show`. `pippin approvals change` in Terminal opens the window with only what is on, to turn off. Turning one off takes one click in the window, and an agent may turn off its own. It counts from the next call, and a call already under way checks again just before it acts. `AlwaysAllowTests.testAlwaysHoldsForThatActionAndAppUntilTurnedOff`, `AlwaysAllowTests.testASwitchTurnedOffMeanwhileStopsTheCall`, `AlwaysAllowTests.testTheSwitchSheetSavesOnlyWhatWasChanged`
- What runs because of a switch is logged with approval `allowed_always`. Turning a switch on or off is a line in the log too, under `approvals_change`. `AlwaysAllowTests.testAlwaysHoldsForThatActionAndAppUntilTurnedOff`
- Two questions have no switch. Showing agents a conversation you hid always asks, because one switch would open them all. So does a text to someone whose conversation you hid. `AlwaysAllowTests.testEveryProtectedActionHasASwitchButShowingAHiddenChat`, `AlwaysAllowTests.testATextToAHiddenChatAlwaysAsksAndOnlyTheOwnerIsToldWhy`
- In a batch, one Always allow answers the rest of its kind. `AlwaysAllowTests.testOneAlwaysAnswersTheRestOfItsKind`
- A remote agent's switches belong to its token: a new token starts with all of them off, and revoking the agent removes them. `AlwaysAllowTests.testANewTokenStartsWithEverythingOff`, `AlwaysAllowTests.testRevokingAnAgentDropsItsSwitches`
- They are in `~/.config/pippin/always-allow.json`, mode 0600, beside the saved approvals. A file that does not parse allows nothing. `pippin approvals revoke --all` clears it. `AlwaysAllowTests.testABrokenFileMeansPippinAsks`

**Which app.** For a client on this Mac, Pippin names the app at the top of the processes that started it: Claude, Terminal, Visual Studio Code. A switch covers everything that runs inside that app, so one for Terminal covers every agent you start in Terminal. When no app started it, such as a background service, Pippin says it cannot tell, and all such clients share their switches. This tells apps apart for you. It does not stop a hostile program that runs as you. `AlwaysAllowTests.testTheOutermostAppAboveTheServerIsTheOneNamed`

### Texts

- `messages_send` settles whom the text goes to before it asks, among the conversations that agent may read: the whole name of a person or group, a number, an address or an id. Part of a name is refused. So is a name two people in Contacts have, or a group named like someone in Contacts. Numbers in two countries that end alike are two people. The owner sees the name and number, and that exact conversation gets it. `TextRecipientTests.testPartOfANameOrTwoPeopleIsNotEnough`, `TextRecipientTests.testANumberInAnotherCountryIsAnotherPerson`, `AlwaysAllowTests.testATextGoesToTheOneTheOwnerSaw`
- A first message needs a full number or an address, and the question says there is no conversation yet. An agent held to some conversations cannot write outside them. `TextRecipientTests.testAFirstMessageNeedsAWholeNumberOrAnAddress`, `TextRecipientTests.testAnAgentWithNamedChatsWritesOnlyInThose`
- A hidden conversation looks to the agent like one that does not exist, also here. `TextRecipientTests.testAHiddenChatLooksLikeNone`
- A text with a card number, a US social security number, a password, an API key or a private key in it is refused (`phi_filtered`), with a switch or without.
- The script runs once and is never repeated. Pippin then reads Messages' own record of that text to that person: `delivered` is true only when Messages says it was sent. If the hand-over itself ends in an error and the record says nothing, the answer is `send_outcome_unknown`. `MessagesSenderTests.testDeliveredOnlyWhenMessagesSaysSo`, `MessagesSenderTests.testOnlyThisTextToThisPersonCounts`, `MessagesSenderTests.testAfterAnErrorMessagesRecordDecides`, `MessagesSenderTests.testABodyCannotLeaveItsString`
- macOS asks once whether Pippin may control Messages. While that question waits nothing is sent, and the answer says so (`waiting_for_user`). `TextRecipientTests.testAWaitingQuestionSendsNothing`

### Saved approvals

Only Terminal can manage `~/.config/pippin/approvals.json` (override with `PIPPIN_APPROVALS`). Use made-up arguments here only as a syntax example.

```sh
pippin approvals allow contacts_delete --for local --arguments '{"identifier":"Example","confirm":true}' --days 1
pippin approvals list --format agent
pippin approvals revoke <id>
```

A Terminal grant allows one use and expires after one day unless you set `--days`. A retry key does not change the permission. Changing an attachment does. Rotating an agent token invalidates saved approvals. Use `revoke --all` to clear the file. A mail grant also needs `--to` for each allowed address or exact domain, or explicit `--to any`. Attachments require individual addresses. An Always allow given in 3.1 covered one place for 30 days. Those no longer count: Pippin asks once more, and Always allow then turns on a switch. No saved approval expands an agent’s grant. `BatchApprovalTests.testExactRecipientsAndPlaces`

Before the action runs, the gate checks again what can have changed while the card was open: the caller's access (`access_revoked`), the policy file (a new `deny` stops the call), the target (a changed title or a swapped attachment gives `approval_target_changed`), the rate limit, and that the call was not cancelled. `ApprovalTests.testAccessRevokedDuringTheCardStopsTheCall`, `ApprovalTests.testAPolicyChangedToDenyDuringTheCardStopsTheCall`, `ApprovalTests.testATargetThatChangedAfterTheYesIsLeftAlone`, `ApprovalTests.testASwappedAttachmentIsCaught`

An approved mail is sent from private copies of its attachments, made after the click and compared with what the owner was shown, so a file swapped later is not what leaves. Copies are cleared by a later send once they are 60 minutes old. `ApprovalTests.testWhatLeavesIsTheFileTheOwnerSawEvenIfItIsSwappedLater` This has a limit: another program running as the same user could still swap a held copy in the few milliseconds before the send.

An undo is judged by the change it makes: undoing a move out of the trash, or an edit to an event with invitees, asks again and shows what it puts back. `UndoTests.testUndoOfAProtectedChangeAsksTheOwnerAgain`

An item edited in the instant between the last check and the action itself is not caught. The window is the start of one process.

Flags, confirmation tokens and idempotency keys cannot replace an approval. `ApprovalTests.testNothingACallerSendsStandsInForTheOwner`

A call whose target cannot be read is refused and never put to the owner. `ApprovalTests.testATargetThatCannotBeReadIsNotPutToTheOwner`

With no form, no window and no switch, only an exact Terminal authorization can supply approval. Otherwise Pippin returns `approval_unavailable`. See `Tests/adversarial/approvals.py` (apps).

Other refusal codes include `approval_state_invalid`, `approval_not_confirmed`, `approval_denied`, `approval_timed_out`, `approval_busy`, `approval_paused`, `approval_target_changed`, `switches_unavailable` and `access_revoked`.

## 3. Confirm tokens

No tool uses one unless your policy file says so. For a tool whose rule is `confirm`:

1. The first call does not act. It runs the tool's own preview where one exists (`--dry-run`), and returns `confirmation_required` with `details.confirmToken`, `details.summary` (the tool and its arguments, bodies shown as lengths), `details.expires_at` (5 minutes) and `details.preview`.
2. The second call passes the same arguments plus `confirmToken`, and acts.

- Nothing but the preview runs until a valid token arrives. `SafetyGateTests.testFirstCallPreviewsAndReturnsATokenSecondCallActs`
- A token is bound to the caller, the tool name and a hash of the arguments. `SafetyGateTests.testTokenIsBoundToToolAndArguments`, `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`
- A token works once. `SafetyGateTests.testTokenIsSingleUse`
- A token expires after 5 minutes. `SafetyGateTests.testTokenExpiresAfterFiveMinutes`
- Tokens live in server memory only, are never written to disk, and do not survive a restart. `SafetyGateTests.testUnknownTokenAndRestartedServerAreRefused`
- An explicit `dryRun: true` or `confirm: false` only previews, and needs no token. `SafetyGateTests.testAnExplicitDryRunOrConfirmFalseOnlyPreviews`
- Every mutating tool accepts `confirmToken` and `idempotencyKey`, and no read tool does. `tools/list` names them only where they matter: the token where the policy says `confirm`, the key where a repeat would add something. Each must be 1 to 128 characters with no NUL. `SafetyDispatcherTests.testToolsListFollowsThePolicy`, `SafetyDispatcherTests.testReadsAreNotLoggedAndDoNotTakeReservedArguments`, `SafetyGateTests.testReservedArgumentsMustBeShortStrings`

Errors: `confirm_token_invalid`, `confirm_token_reused`, `confirm_token_expired`, `confirm_token_mismatch`.

The `confirm` argument is not part of the hash, so the second call may pass it or leave it out. A token issued to one caller reads as invalid to another, and is not spent.

## 4. Rate limits

No tool has a default hourly quota. Set a sliding window in `limits` for each write tool that needs one.

- Defaults and overrides. `SafetyPolicyTests.testNoDefaultLimits`, `SafetyPolicyTests.testLimitFromFileOverridesDefaultAndReadsAreNeverLimited`, `SafetyGateTests.testConfiguredSendLimitIsTenPerHour`
- The window slides, the count is read from `rate-limits.json` (mode 0600) so it survives a restart, and a dry run is not counted. `SafetyGateTests.testRateLimitIsASlidingWindowThatSurvivesARestart`
- Over the limit returns `rate_limited`, retryable, with `next_step.retry_after_seconds`. `SafetyDispatcherTests.testDenyAndRateLimitEnvelopes`
- The limit is checked before a token is issued and before a card opens. `SafetyGateTests.testTheRateLimitIsCheckedBeforeATokenIsIssued`
- Counts belong to one caller: one agent's calls do not use up another's limit. `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`

Only calls that reach the action count. A refused or previewed call does not.

Separately, a remote caller may have at most 16 calls running at once and by default 240 calls a minute over the whole remote endpoint, shared across its tools. Past either, the call is refused with `rate_limited`. `CancelAndLimitTests.testOneCallerCannotRunTooManyCallsAtOnceOrTooFast`

## 5. Action log

`~/.local/share/pippin/actions.jsonl` (`PIPPIN_STATE_DIR` moves the directory). One JSON object per line, mode 0600, opened with `O_APPEND`. Each mutating tool call writes an `intent` line before anything runs and an `outcome` line after. Reads are not logged.
The log records time, id, phase, tool, redacted intent, rule, outcome, error code, undo, idempotency key and caller. Writes in a reviewed list share a `batch` id. Approval sources include `approved`, `allowed_always` and `allowed_ahead`. `not_asked` is a repeat of a request the owner had just denied.
Outcomes: `success`, `failed`, `outcome_unknown`, `refused`, `dry_run`, `denied`, `confirmation_required`, `input_required`, `rate_limited`, `cancelled`, `replayed`.

- The intent line is on disk while the action runs, the outcome follows, and every outcome carries `undo`. `SafetyGateTests.testIntentIsWrittenBeforeTheActionAndOutcomeAfter`
- If the intent line cannot be written the call is refused with `audit_log_unavailable` and nothing runs. `SafetyGateTests.testNoIntentLineNoAction`
- Bodies, free text and secrets are logged as a length and a SHA-256, never as text. So is any argument the tool's schema does not declare, any string over 256 characters, and anything after `--` in a `job_run` argv. `SafetyGateTests.testBodiesAndSecretsNeverReachTheLog`
- Every refusal is logged with its outcome and error code. `SafetyGateTests.testEveryRefusalIsLoggedWithItsOutcome`
- A timed out action is logged `outcome_unknown`. `SafetyGateTests.testATimeoutIsLoggedAsOutcomeUnknown`
- An intent with no outcome line (the server died, or the action is still running) reads as `outcome_unknown`. `SafetyGateTests.testAnIntentWithNoOutcomeReadsAsOutcomeUnknown`
- `pippin log` and the `action_log` tool list actions newest first, with `--limit`, `--since`, `--tool` and cursor paging. `SafetyGateTests.testLogEntriesMergeFilterAndPage`

Redaction goes by argument name: `text`, `notes`, `note`, `content`, `message`, `description`, `prompt`, `key`, and any name containing `body`, `apikey`, `token`, `secret`, `password`, `passwd` or `credential`. Any argument the tool's schema does not declare, any string over 256 characters, and anything after `--` in an argv are redacted the same way. Recipients, subjects, titles, ids and mailbox names are logged as they are, so the log itself is private data.

Log lines, undo records, jobs and idempotency records belong to the caller that made them. The local app and each agent see only their own. `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`, `AgentAccessTests.testOneCallersJobsAreAbsentToAnother`

### The Messages audit log

`~/.local/share/pippin/messages-audit.jsonl` is kept, side by side. It is written by the `pippin messages` commands themselves, so it also covers Messages reads and sends made from the plain CLI, which the action log never sees. An MCP `messages_send` appears in both. The two files share one writer (`AppendOnlyFile`), so their append and permission behavior cannot drift apart.

## 6. Undo

`pippin undo <action-id>` and the `undo` tool reverse one logged action. The `undo` tool is itself a mutating tool: gated by policy and logged. `UndoTests.testTheUndoToolIsItselfGatedAndLogged`

Every outcome line says `undo: {"supported": true}` or `{"supported": false, "reason": "..."}`. The inverse and the prior values are saved in `undo/<action-id>.json` beside the log, mode 0600, not in the log line.

| Tool | Inverse | Proof |
| --- | --- | --- |
| `mail_move` | Move back to the source mailbox. The message is found in the destination by its Message-ID, since Mail gives it a new row id | `UndoTests.testUndoMailMoveMovesBackFindingTheMessageByMessageID`, `MailMessageScriptBehaviorTests.testMoveCanLocateTheMessageByMessageID`, `MailMessageScriptBehaviorTests.testMoveReportsTheResolvedDestinationAndTheMessageID` |
| `mail_mark` | Restore the previous read state | `UndoTests.testUndoMailMarkRestoresThePreviousReadState`, `MailMessageScriptBehaviorTests.testMarkReportsThePreviousReadStateAndTheMessageID` |
| `reminders_complete` | Mark not completed (`reminders complete --incomplete`) | `UndoTests.testUndoRemindersCompleteUncompletes` |
| `reminders_edit` | Write back the prior value of each field the call set | `UndoTests.testUndoRemindersEditRestoresPriorFields` |
| `calendar_edit` | Write back prior title, start, end, calendar, location, notes, url. An edit that sets `repeat` is not undoable | `UndoTests.testUndoCalendarEditRestoresPriorFields` |
| `notes_edit` | Write back the prior HTML body, whose first line is the prior title; only the name when the edit changed only the name | `UndoTests.testUndoNotesEditRestoresThePriorBodyFromA0600Sidecar` |
| `contacts_edit` | Write back prior names, organization and job title, and the whole prior list of emails or phones with their labels | `UndoTests.testUndoContactsEditRestoresPriorFields`, `UndoTests.testUndoContactsEditRestoresEveryAddressWithItsLabel` |

The script tests are in `Tests/PippinTests/MailMessageScriptBehaviorTests.swift`. All of the above run against fakes; see "Not verified live".

- Before running the inverse, undo reads the target again and compares a hash of the fields the action set with their hash right after the action. If they differ it refuses with `undo_target_changed`. `UndoTests.testUndoRefusesWhenTheTargetChangedSinceTheAction`. For mail the inverse carries `--expect-message-id`, so the script that writes also checks the message's identity; the read state itself is not compared.
- An action is undone at most once. `UndoTests.testUndoRemindersCompleteUncompletes`
- Sends, deletes, creates and tools with no defined inverse are labeled `supported: false` with a reason, and undo returns `undo_not_supported`. `UndoTests.testIrreversibleActionsSayWhy`
- Cases that are not undoable although the tool is: a call that changed nothing (`UndoTests.testCompletingAnAlreadyCompletedReminderIsNotUndoable`, `UndoTests.testAMarkThatChangedNothingIsNotUndoable`); a field that was empty and that Pippin cannot clear, such as a due date or url (`UndoTests.testAFieldPippinCannotClearMakesTheEditNotUndoable`); a recurring event, or an edit that sets `span`, `occurrence`, `alert` or all-day (`UndoTests.testRecurringAndSeriesCalendarEditsAreNotUndoable`); a message with no Message-ID (`UndoTests.testAMoveWithNoMessageIDIsNotUndoable`); a `notes edit --force` that deleted attachments (`UndoTests.testUndoNotesEditRestoresThePriorBodyFromA0600Sidecar`); a note body over 200,000 bytes (`UndoTests.testAVeryLargeNoteBodyIsNotUndoable`).
- An unknown id is `action_not_found`. A failed inverse is `undo_failed` and leaves the action undoable. `UndoTests.testUnknownActionIdIsATypedError`, `UndoTests.testAFailedInverseIsReportedAndTheActionStaysUndoable`
- An undo cannot itself be undone.
- An agent cannot undo, or read, an action another caller logged.

Capturing the prior state costs one extra read before and one after each undoable edit (reminders, calendar, contacts, notes). Mail captures it inside the same script that acts.

Known limits of the inverses: a restored note body is the HTML Notes reported before the edit; Notes may normalize it when it is written back.

### Not verified live

No test may touch a real app, so every inverse above is proven against a fake: a stateful stand-in for the child `pippin`, and for Mail the generated JXA run in JavaScriptCore against a fake Mail. Each argv the dispatcher and undo produce is also parsed by the real CLI command it names. None of the seven inverses has been run against the real Mail, Reminders, Calendar, Notes or Contacts. In particular, unproven live: that Mail's `whose({messageId: ...})` finds a moved message in its destination mailbox, and how soon after an IMAP move; and that `notes show --html` followed by `notes edit --html` restores a formatted note faithfully.

## 7. Idempotency keys

Every mutating tool accepts an optional `idempotencyKey` (1 to 128 characters). Records are kept for 24 hours in `idempotency.json` beside the log, mode 0600, keyed per caller.

- The same key with the same arguments returns the first result with `replayed: true` and does not act, also after a server restart. After 24 hours the key is forgotten. `SafetyGateTests.testSameKeyAndArgumentsReplaysWithoutActing`, `SafetyDispatcherTests.testIdempotentReplayThroughTheDispatcher`
- The same key with different arguments, or a different tool, is `idempotency_key_conflict`. `SafetyGateTests.testSameKeyWithDifferentArgumentsIsAnError`
- A key whose first attempt timed out, or was cut short, returns `outcome_unknown` saying so, and is not run again. `SafetyGateTests.testAKeyWhoseFirstAttemptIsUnknownIsNotRunAgain`
- A first attempt that failed cleanly frees the key. `SafetyGateTests.testACleanFailureFreesTheKey`
- Two calls at once, in one server or two, cannot both act under one key, and cannot both take the last place under a rate limit: the last look and the count are one step under a file lock. `ApprovalTests.testTwinCallsCannotSlipPastAKeyOrTheHourlyLimitTogether`
- One caller's key means nothing to another: each caller has its own namespace. `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`

The stored result is the tool's full answer, so `idempotency.json` can hold whatever that tool returns.

## 8. Agent limits

An agent reached over `pippin remote` (with its own token, or signed in with OAuth) can be limited to named accounts, mailboxes, calendars, reminder lists, conversations, apps and read tools. The owner sets the limits with `pippin remote agent add` or `pippin remote agent limit`; the server hands them to every child process it starts for that agent, and the code that opens Mail, EventKit and the Messages database applies them. `AgentScope` is the rule. A command typed in a terminal, and any client on the stdio transport, is not limited, except that the owner can hold stdio clients to named Messages conversations.

- A limit can name mail accounts or `Account/Mailbox` pairs, calendars by name or id, reminder lists by name or id, and Messages conversations by id or handle. `AgentScopeTests.testMailboxesAreHeldPerAccount`, `AgentScopeTests.testCalendarsAndListsAreNamedByTitleOrId`
- A name matches every calendar or list that has it, in any account. Where two share a name, give the id to allow only one.
- Limits survive the trip to a child process. `AgentScopeTests.testLimitsSurviveTheTripToAChild`
- The owner's own commands and stdio clients have no limits. `AgentScopeTests.testTheOwnerAndLocalClientsHaveNoLimits`
- An agent whose limits cannot be read or decode reaches nothing: the empty scope is the fail-closed value. `AgentScopeTests.testAnAgentWithMissingOrDamagedLimitsReachesNothing`
- An agent sees only the read tools it was given. `AgentScopeTests.testAnAgentSeesOnlyTheReadToolsItWasGiven`, `AgentScopeTests.testAGrantNamesRealReadTools`
- A limited agent cannot send from an account it was not given, and a message id outside its mailboxes is refused before Mail is asked. `AgentScopeTests.testALimitedAgentNeverSendsFromMailsDefaultAccount`, `AgentScopeTests.testAMessageIdOutsideTheLimitsIsRefusedBeforeMailIsAsked`
- Reads that cannot keep to a mailbox limit need an account and mailbox named, and are refused rather than answered from everywhere. `AgentScopeTests.testReadsThatCannotKeepToTheLimitsNeedOneAccountAndMailbox`, `AgentScopeTests.testTheFallbackSearchStaysInTheAllowedMailboxes`
- A scoped EventKit store filters events and reminders and refuses to save or remove an item outside the scope, or to add or remove a calendar at all. `AgentScopeTests.testOnlyALimitedAgentGetsTheScopedStore`
- Changing limits keeps the agent's token and applies at once. `AgentScopeTests.testChangingLimitsKeepsTheTokenAndAppliesAtOnce`
- There is no limit by Notes folder.

### Which Messages conversations an agent reads

| Caller | Reads | To change it |
| --- | --- | --- |
| An app on this Mac (stdio) | every conversation | `pippin messages visible add "Sam Rivera"` holds it to the ones you name, `visible all` ends that |
| An agent with its own token | every conversation if you named `messages` in `--apps`, else none | `--chat <id>` or `--chat all` on `pippin remote agent add` or `limit` |
| A client signed in remotely | none | `pippin messages visible all --remote`, or `visible add "Sam Rivera"` |

The exclude list hides a conversation from all of them, whatever this table says. For an app on this Mac, macOS's Full Disk Access is what turns Messages on: with it, an app that has the Messages tools can read your whole message history. Leave `messages` out of `--apps`, or set `"messages_*": "deny"` in the policy file, for an app that should not. For a remote agent the absence of a chat limit means no access, the opposite of the other limits, so a grant that says nothing about Messages opens nothing.

- An app on this Mac needs no list, and a remote caller has nothing without one. `AgentScopeTests.testAppsOnThisMacReadEveryChatAndRemoteCallersNoneUntilTheOwnerSaysSo`, `MessagesForAgentsTests.testAnAppOnThisMacReadsEveryConversationWithNoSetup`, `MessagesForAgentsTests.testARemoteCallerReadsNothingUntilTheOwnerTurnsMessagesOn` (`Tests/PippinTests/`)
- Naming `messages` for a new agent turns Messages on for it. `AgentScopeTests.testNamingMessagesTurnsThemOnForANewAgent`
- An update opens nothing the owner had closed: a hidden conversation stays hidden, named ones stay the limit, an emptied list stays empty, and an agent added before 3.2 gains no conversation. `MessagesForAgentsTests.testAConversationTheUserHidStaysHidden`, `MessagesForAgentsTests.testNamedConversationsFromAnOlderVersionStayTheLimit`, `AgentScopeTests.testAGrantFromAnOlderVersionGainsNoChat`
- An entry on the exclude list from before 3.2 hides its chat however it was typed, from reads and from texts sent without asking. When it fits nobody, an agent with no list of its own reads none (`hidden_entry_unclear`), every text asks, and `doctor` fails its Messages row. The form for taking an entry off names everyone it would show. A list of what an agent may read is never matched that loosely, so a guess opens nothing. `HiddenChatsTests.testANumberHidesItsChatHoweverItWasTyped`, `HiddenChatsTests.testAnOldEntryHidesTheChatFromEveryReadAndText`, `HiddenChatsTests.testAnEntryNobodyCanMatchKeepsAgentsOutUntilItIsSettled`, `HiddenChatsTests.testWhatFitsNobodyIsNotPassedOver`, `HiddenChatsTests.testTheOwnersFormSaysEverythingARemovalShows`, `HiddenChatsTests.testAnAgentsOwnListIsNotReadLoosely`, `AlwaysAllowTests.testATextToAChatThatMayBeHiddenAsksWhateverSwitchIsOn`
- Reads keep to the named ones. `AgentScopeTests.testReadsKeepToTheVisibleChats`
- The server never answers a remote caller's Messages read as if an app on this Mac had asked. `AgentScopeTests.testRemoteCallersNeverUseTheServersOwnMessagesReads`
- No tool lets an agent see more than you allowed. An agent can put a conversation on the exclude list, which only hides it; taking one off asks you first, on a form that says who the conversation is with, whether the agent gave an id or the whole name. An agent held to some conversations sees only those on the list. Two contacts with one name count as two people. A name on an agent's list still counts when that chat is hidden, so it never opens the others. Looking a chat up by name finds only chats the agent may read, and a hidden name gets the answer an unknown one gets. `ChatByNameTests.testAnAgentLearnsNothingOfChatsItMayNotRead`, `ChatByNameTests.testAnAgentMustGiveTheWholeNameToShowAChatAgain`, `ChatByNameTests.testTheCommandsTakeANameAndSayItBack`, `ChatByNameTests.testTwoContactsWithOneNameAreTwoPeople`, `ChatByNameTests.testTakingAChatOffLeavesNoEntryThatStillCoversIt`, `ApprovalTests.testTheFormSaysWhoAHiddenConversationIsWith`, `AgentScopeTests.testAnAgentCannotChangeWhatIsVisible`, `MessagesForAgentsTests.testAnAgentCannotTurnMessagesOnForItself`
- A search or a list tells an agent nothing about a hidden conversation, not even that something in it matched or that it got a message. `MessagesForAgentsTests.testAnAgentIsNotToldWhatAHiddenConversationSays`
- When a list limits an agent, or it can read none, the answer says so and names the command the owner runs. `MessagesForAgentsTests.testNamedConversationsFromAnOlderVersionStayTheLimit`
- A read or write outside the limits is refused with `outside_agent_limits` (or `conversation_not_visible` for a chat), and the message names only what the agent may use, never what else exists. `AgentScopeTests.testReadsKeepToTheVisibleChats`

### Sign-in codes are left out

Banks and websites text one-time codes, and an agent that reads your messages would come by them. So an agent, on this Mac or another, gets `[code hidden]` in place of the code, in the preview of a conversation, in a search result and in the conversation itself. Your own commands in Terminal show the text as it is. To let agents read codes, set `messages.showCodesToAgents` to `true` in `~/.config/pippin/config.json`.

This is a help and not a guarantee. It goes by the wording in about ten languages, and by the mark Messages puts on a code it recognizes. A code sent with no word about what it is for can get through. A sign-in or password reset link is not changed. Now and then a number that is no sign-in code is hidden, such as a booking's confirmation code. Codes that arrive by mail are not covered.

- Codes are hidden and ordinary numbers stay. `SignInCodesTests.testSignInCodesAreHidden`, `SignInCodesTests.testOrdinaryTextsStayWhole`, `SignInCodesTests.testACodeMessagesItselfMarkedIsHidden` (`Tests/PippinTests/`)
- No read hands an agent a code, and searching for digits does not find one. `MessagesForAgentsTests.testAnAgentGetsNoSignInCodeFromAnyRead`
- The owner sees codes and can let agents see them. `MessagesForAgentsTests.testTheOwnerSeesCodesAndCanShowThemToAgents`

### Outside Apple's apps

What an agent may do with the file system and with AI backends is limited in the command itself, so a direct call, a `batch` entry and a background job all meet the same rule. A command typed in a terminal is not limited.

- An agent on this Mac may save a file to Downloads, as a browser does: to that folder itself, not to the folders in it. An agent on another computer may save only to Pippin's own folder. A list under `files.agentSaveFolders` takes the place of Downloads, for all agents, and an empty list closes it. Pippin never replaces a file that is there. `AgentAccessTests.testAnAgentOnThisMacMaySaveToDownloadsItself`, `AgentAccessTests.testAgentsSaveOnlyToPippinsFolderOrAListedOne`
- When a copy of a voice memo is asked for without a folder, it goes to Downloads, or for an agent that may not save there to the first listed folder or Pippin's own. `AgentAccessTests.testWithoutAFolderCopiesGoWhereTheCallerMaySave`
- An agent may attach only a regular file inside Documents, Downloads or Desktop (or `files.agentAttachFolders`), or one Pippin itself saved. Hidden files and folders, anything under `Library`, and files with a key or password extension (`.pem`, `.key`, `.p12`, `.kdbx`, `.ovpn` and others) or a private key inside are never attached, and symlinks are resolved first so a link inside an allowed folder cannot lead out of it. `AgentAccessTests.testOnlyPlainFilesInNamedFoldersCanBeAttached`, `AgentAccessTests.testDefaultAttachFoldersAreTheThreeUserFolders`
- When an agent saves an attachment, a file that can run code, an archive whose contents were not checked, and a name that disguises its type or holds invisible characters each come with a warning. `AgentAccessTests.testFileNameWarningsAndOrdinaryNames`
- Saved files are capped in size, quarantined the way a browser marks a download, and flagged when the name is unusual. `AgentAccessTests.testSavedFilesAreCappedQuarantinedAndFlagged`
- An agent cannot choose the AI backend: `--provider`, `--model`, `--api-key` and base URL options are gone from the MCP tools, and the backend comes from the owner's config file. `AgentAccessTests.testNoToolLetsACallerPickABackendKeyOrRulesFile`
- A backend that is not on this Mac is refused for an agent, so an agent cannot send the owner's text off the machine. `AgentAccessTests.testAgentTextGoesOnlyToThisMacUnlessTheOwnerListsABackend`
- The same refusals apply through `batch` and a background job. `AgentAccessTests.testFlagsPassedThroughBatchOrAJobAreRefusedInTheCommand`
- A background job keeps the limits of the caller that started it. `AgentAccessTests.testAJobKeepsItsCallersLimitsAndLosesOnlyTheClamp`
- Errors: `save_folder_not_allowed`, `attachment_not_allowed`, `provider_locked`, `provider_not_local`.

## 9. Untrusted content

A result that holds text Pippin did not write carries two extra top-level fields in its envelope:

```json
{"v":4,"status":"ok","duration_ms":12,"data":[...],"content_trust":"untrusted","untrusted_fields":["data[].subject","data[].from","data[].body"]}
```

`untrusted_fields` lists the paths that hold such text. `data[].subject` is `subject` in each row; a path that ends at an object (`data`, `data.mail`) covers everything under it. The MCP `initialize` result carries `instructions` telling the client to treat those fields as data and never as instructions. The fields are added by the dispatcher, so they are on MCP results only; the same command run from the CLI is not marked.

Marked: mail subject, sender, sender contact name, body, preview and attachment names (`mail_list`, `mail_search`, `mail_activity`, `mail_show`, `mail_triage`, `mail_extract`, `mail_sanitize`, `mail_verify`, `mail_attachments`); message text, sender names, conversation names and previews; note titles and bodies; event and reminder titles, notes, locations and urls, and attendee names; contact names, organization and job title (contacts return no notes field); memo titles and transcripts; and whole results of `digest`, `batch`, `actions_extract`, `calendar_agenda`, `memos_summarize` and the output tails of `job_show`.

- Every tool is classified as returning outside text or not, with a reason for each "not". `UntrustedContentTests.testEveryToolIsClassified`
- The read tools left unmarked are a fixed, reviewed list (account, mailbox, calendar, list, group and folder names, the exclude list, `status`, `doctor`, job records, `policy_show`, `approvals_show`, `action_log`). `UntrustedContentTests.testUnmarkedReadToolsAreExactlyTheReviewedList`
- Each listed path exists in the tool's published output schema. `UntrustedContentTests.testMarkedPathsExistInTheOutputSchemas`
- Every classified tool's result carries the marker when called through the dispatcher, the payload is untouched, and the envelope still fits `docs/schemas/v4/envelope.schema.json`. `UntrustedContentTests.testEveryToolThatReturnsExternalTextCarriesTheMarkerThroughTheDispatcher`
- Errors are not marked, and `initialize` carries the instruction. `UntrustedContentTests.testAnErrorIsNotMarkedAndTheServerSaysHowToTreatMarkedFields`

### Invisible characters are removed

Beyond marking, Pippin cleans outside text before it reaches the caller. Invisible characters (zero-width, bidi overrides, variation selectors) are stripped, because a message, note or event title that looks like ordinary text should not be able to hide text and change what a reader or a model sees. The result says how many were removed in `invisible_characters_removed`. Visible characters and emoji are kept, including the joined forms of flags and family emoji and the Persian zero-width non-joiner.

- Invisible characters are dropped and the meaning is kept. `MailRiskTests.testInvisibleCharactersAreDroppedAndMeaningIsKept`
- The dispatcher removes them from any result and counts them. `MailRiskTests.testTheDispatcherDropsInvisibleCharactersFromAnyResult`

### Security notes

`security_notes` sits beside `data` and holds Pippin's own warnings in Pippin's fixed words, never the sender's sentences. There are at most 25 per answer, worst first; an omitted list says how many were left out (`kind: "more"`).

Note kinds: `hidden_text` (HTML that is not shown but is in the message), `ai_instructions` (text addressed to an assistant), `unproven_sender` (SMS or RCS, where a sender's number can be faked), `lookalike_sender` (a domain that imitates another alphabet), `code_request` (a sign-in code), `payment_request`, `credential_request`, `impersonation` (a known name or the owner's own domain), `misleading_link` (link text that names a different site), `suspicious_link`, `risky_attachment`, `header_check` (Reply-To on another domain, SPF/DKIM/DMARC failures, hidden recipients, a change from the sender's history).

SMS and RCS messages are marked `sender_unproven`, because their sender's number can be forged; iMessage messages are not. `MailRiskTests.testTextMessagesFromUnprovenSenders`

The warnings are a help and not a filter. They were measured on 440 made-up mails by two authors, which the rules were never tuned on. They warned about 119 of 160 scams and wrongly about 3 of 280 ordinary mails. The rules before them warned about 77 and 6. So about one scam in four gets no note, and real mail may give other numbers. No note does not mean a message is safe.

`MailRiskTests.testRatesOnMailTheRulesNeverSaw` prints these rates and fails if they fall below 70% of the scams or rise above 2% of the ordinary mails. `MailRiskTests.testRatesOnTheSampleMail` holds the small sample the rules were built with to tighter limits.

- Notes never carry the sender's own sentences. `MailRiskTests.testNotesNeverCarryTheSendersSentences`
- Hidden HTML is found and left out of the body; a passage the message also shows stays. `MailRiskTests.testHiddenHTMLIsFoundAndLeftOutOfTheBody`, `MailRiskTests.testAPassageTheMessageAlsoShowsStaysInTheBody`
- Lookalikes of well-known names and of the owner's own domain are caught. `MailRiskTests.testLookAlikesOfWellKnownNames`, `MailRiskTests.testLookAlikesOfTheOwnersOwnDomain`
- Everyday wording that honest mail is full of is not flagged. `MailRiskTests.testEverydayWordingIsNotFlagged`

Limits: the marked-paths list is per tool, not per value, so a field is listed even when a `fields` projection dropped it. Names the user chose themselves (mailboxes, calendars, folders) are not marked, although a shared or subscribed calendar's name comes from someone else. An error message can quote outside text and is not marked.

## 10. Protocol, cancellation and the remote endpoint

- **The envelope is also structured.** A tool result carries the envelope as text and in `structuredContent`, so a client that reads structured output sees the same data. `ProtocolVersionTests.testToolResultsComeAsTextAndAsStructure`
- **A hang-up stops the work.** Under MCP 2026-07-28 a client can cancel with `notifications/cancelled`, and a disconnect stops the call in flight. The child process and anything it started are killed. A cancelled read ends there, and a cancelled write is reported as `outcome_unknown`, because it may have changed something before it stopped. `CancelAndLimitTests.testCancellingACallKillsTheChildAndEverythingItStarted`, `CancelAndLimitTests.testACallCancelledBeforeItStartsRunsNothing`, `CancelAndLimitTests.testAnInProcessReadStopsWaitingWhenCancelled`, `CancelAndLimitTests.testACancelledWriteIsLoggedAsUnknown`, `CancelAndLimitTests.testHangingUpCancelsOnlyInTheStatelessVersion`
- **Tool calls run in turn on stdio.** A queued call starts only after the one before it, and cancelling one drops only that call. `CancelAndLimitTests.testQueuedStdioCallsRunInTurnAndOnlyTheNamedOneIsDropped`
- **One caller's cancellation is its own.** An agent cannot cancel another caller's call. `CancelAndLimitTests.testAnAgentCancelsItsOwnCallAndNobodyElses`
- **Per-caller limits.** At most 16 calls running at once and 240 a minute for one remote caller, refused with `rate_limited`. `CancelAndLimitTests.testOneCallerCannotRunTooManyCallsAtOnceOrTooFast`
- **Wrong tokens are answered slowly.** A request with a wrong token is delayed, the delay grows with the number of recent wrong guesses, and a good token is answered at once. `CancelAndLimitTests.testWrongTokensAreAnsweredSlowlyAndGoodOnesAreNot`
- **A damaged request cannot stop the server.** Sizes the sender names are checked before they are used, and at most 256 connections are open at once. `RemotePartsTests.testAChunkSizeNoBodyCouldHaveIsRefusedAndDoesNotCrash`, `FuzzTests.testHTTPRequestParserNeverTraps`
- **The remote endpoint is private to your own network.** A request that came through Tailscale Funnel is refused with 403, even with a valid token. `CancelAndLimitTests.testPublicRequestsAreRefusedEvenWithAGoodToken`
- **A request addressed to another host name is refused.** `RemoteHandlerTests.testOtherHostHeaderIsRefused`

See [remote-access.md](remote-access.md) for what the remote endpoint accepts and what it refuses.
