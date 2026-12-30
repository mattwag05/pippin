# Safety model

What stands between an MCP client and a change to your mail, messages, calendar, reminders, notes and contacts. Each claim below names the test that proves it, as `File.testName`. The test files are in `Tests/PippinTests/Safety/` unless a path is given.

## Scope: MCP only

Every control on this page is enforced in one place: `SafetyGate.run`, which `MCPDispatcher.makeToolCallResponse` (`pippin/MCP/MCPServerRuntime.swift`) calls for any tool whose `effect` is not `.readOnly`. A tool nobody classified counts as mutating.

- Every mutating tool passes through it: `SafetyDispatcherTests.testEveryMutatingToolIsLoggedAtTheOneChokepoint`, `SafetyDispatcherTests.testAnUnclassifiedToolGoesThroughTheGate`.

The plain CLI does not pass through it. `pippin mail send --confirm` typed in a terminal is not checked against the policy, needs no token, is not rate limited and is not written to the action log. The CLI keeps the gates it already had (`--confirm` on sends, `--force` on deletes, the Messages autonomous-send gate, the Messages exclude list and the Messages audit log). What the CLI adds here is read access and undo: `pippin policy show`, `pippin log`, `pippin undo`.

The Messages exclude list applies in both worlds and predates the gate. `messages exclude add <id>` hides a conversation from every Messages read in both the CLI and the MCP tools. The id may be a chat guid, a phone or email, and an entry matches every form `showConversation` resolves, so no spelling of an excluded chat can be read around. The list lives in the config (`messages.excludedThreads`), and `messages exclude list` shows it. It is a read gate only: a config file that does not parse is refused rather than read as an empty list, so the filter fails closed.

A separate read gate applies to agents: a Messages conversation is hidden from every agent until the owner names it (see §8).

| Control | MCP tools | Plain CLI |
| --- | --- | --- |
| Policy file | yes | no |
| Owner's approval dialog | yes | no |
| Confirm tokens | yes | no |
| Rate limits | yes | no |
| Action log | written | read only (`pippin log`) |
| Undo | yes (`undo`) | yes (`pippin undo`), for actions the MCP server logged |
| Idempotency keys | yes | no |

## What this does not protect against

- **An agent with a shell.** Anything that can run `pippin` directly, or `osascript`, bypasses every control here. These controls bound an agent whose only route to your data is the MCP server.
- **A confirm token is not the owner's approval.** A confirm token goes back to the same caller, which can send it straight back. It forces a two-step commit bound to the exact arguments and preceded by a preview. Tools that need a person's yes use a dialog instead (section 2), and no confirm token stands in for that.
- **The policy file is not protected from the agent's user account.** It is a file in your home directory. A process running as you can edit it. The MCP server offers no tool that writes it.
- **The log is not tamper proof.** It is opened append-only and is mode 0600, so Pippin never rewrites a line and other users cannot read it. A process running as you can still edit or delete the file. Nothing signs or chains the lines.
- **Prompt injection.** Results that hold other people's text are marked untrusted and the server tells the client to treat the text as data (section 9). The marker is a label. Whether the model obeys it is not something Pippin can enforce, and the scam warnings are a help and not a filter (section 9).
- **An agent with the owner's own credentials.** An agent given a token can call its tools; the controls bound what one call can do, not what a determined agent can ask for over many calls.
- **Someone at an unlocked Mac.** A person sitting at the Mac can click Allow. The dialog's default button is Deny, and the text shown is filtered (section 2).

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
- With no file, the built-in policy applies: reads allow; `messages_send` confirms; a protected tool asks the owner in a dialog (section 2); other writes allow. `SafetyPolicyTests.testMissingFileIsTheBuiltInPolicy`
- `deny` returns `policy_denied`, not retryable, before anything runs. `SafetyGateTests.testDenyRefusesBeforeAnythingRuns`, `SafetyDispatcherTests.testDenyAndRateLimitEnvelopes`
- `deny` applies to read tools too. `confirm` on a read tool means `allow`. `SafetyPolicyTests.testConfirmOnAReadMeansAllowAndDenyStillDenies`, `SafetyGateTests.testDenyAppliesToReads`
- A file that exists but cannot be used (bad JSON, an unknown top-level key, an unknown rule, a key that matches no tool, a bad limit) raises `invalid_policy`, and the message names the file. `SafetyPolicyTests.testAFileThatCannotBeUsedThrowsNamingTheFile`
- While the file is broken, every tool is refused, reads included. Only the two diagnostics stay: `pippin policy show` (`policy_show`) and `pippin doctor` (`doctor`), which report the problem and read nothing from your apps. `SafetyGateTests.testABrokenPolicyFileFailsClosedForEveryMutatingTool`, `ApprovalTests.testABrokenPolicyFileStopsReadsToo`, `SafetyPolicyTests.testPolicyReportForABrokenFileDeniesAllButDiagnostics`
- `pippin policy show` and the `policy_show` tool report the rule and limit for every tool, and where each came from. `SafetyPolicyTests.testPolicyReportShowsTheEffectivePolicy`
- `pippin doctor` fails its "Policy file" check on a broken file. `SafetyPolicyTests.testDoctorReportsABrokenPolicyFile`
- `tools/list` leaves out the tools the policy denies, and shows a `confirmToken` argument only on a tool whose rule is `confirm`. While the file is broken it lists every tool, and each call says what is wrong. `SafetyDispatcherTests.testToolsListFollowsThePolicy`
- The file cannot lower a protected tool below `approve`. A rule that asks for less for one of them reads back as `approve` with source `built-in`. `ApprovalTests.testThePolicyFileCannotLowerApproval`

`batch` and `job_run` run a command without the dispatcher's gate, so an MCP client's entries are checked by `MCPCommandPolicy` first. Refused: any command that has no MCP tool (`command_not_allowed`); `batch`, `job_run` and `undo` (`nested_dispatch_not_allowed`); `--autonomous` (`autonomous_not_allowed`); `messages send` without `--draft` (`draft_required`); and, with `direct_call_required`, a write the policy denies, confirms, approves or rate limits, a protected command, `calendar_edit`, or any write with a rate limit. `--dry-run` entries are allowed. A write the policy allows with no limit still runs inside a batch, and is logged only as one `batch` action. `BatchCommandTests.testMCPBatchRefusesACommandThePolicyGates` (`Tests/PippinTests/BatchCommandTests.swift`), `ApprovalTests.testABatchOrJobCannotCarryAProtectedCommand`

The plain CLI `pippin batch` and `pippin job run` do not go through this check.

`MCPCommandPolicy` refusal codes: `command_not_allowed`, `nested_dispatch_not_allowed`, `autonomous_not_allowed`, `draft_required`, `direct_call_required`.

### Dry run on every write

Every mutating tool accepts `dryRun: true`. Where the command has a preview of its own (`--dry-run`, or the plan `mail apply-rules` prints without `--live`), that preview runs and is the result. Where it has none, the gate checks the policy and the arguments, starts no child, and answers `{"dry_run": true, "tool", "rule", "would_do", "arguments"}`. A dry run needs no token, is not rate limited, and is logged with outcome `dry_run`. A dry run of a protected tool does not ask the owner.
- No mutating tool lacks a preview path, and none of them starts a child that acts. `UntrustedContentTests.testEveryMutatingToolHasAPreviewPath`
- A dry run still fails on bad arguments and on `deny`. `UntrustedContentTests.testGateDryRunStillChecksTheArgumentsAndThePolicy`
- A delete dry run needs no token and deletes nothing. `UntrustedContentTests.testADeleteDryRunNeedsNoTokenAndDeletesNothing`

A gate-answered dry run does not look at the target: it cannot say whether the id exists or what the item currently holds. `UntrustedContentTests.testGateDryRunStillChecksTheArgumentsAndThePolicy`
- Every safety envelope (dry run, confirmation required, approval pending, rate limited) validates against `docs/schemas/v4/envelope.schema.json`. `UntrustedContentTests.testEnvelopeSchemaAcceptsTheSafetyEnvelopes`

## 2. The owner's approval dialog

Some calls need the yes of the person sitting at the Mac, in a dialog the server itself opens. The caller gets nothing it can send back: no code, no id, no token. The answer can only be given on the Mac itself; there is no way to approve from a phone or another device.

### What is protected

`ProtectedAction.action` decides from the argv that will actually run, so a call through `batch` or `job_run` is judged by the same rule:

| Tool | Protected when |
| --- | --- |
| `mail_send`, `mail_reply`, `mail_forward` | always |
| `mail_apply_rules` | `--live` is passed (the preview is not protected) |
| `mail_move` | the destination is trash or junk: `trash`, `bin`, `deleted`, `deleted messages`, `deleted items`, `junk`, `junk e-mail`, `junk email`, `spam` and their German, French, Spanish, Italian, Portuguese and Dutch names, matched on the last path component so `[Gmail]/Trash` counts |
| `contacts_create`, `contacts_edit` | always |
| `notes_edit` | `--force` is passed (it can delete a note's attachments) |
| `memos_export` | always (it copies recordings out of Voice Memos) |
| `messages_exclude_remove` | always (it makes a hidden conversation readable by agents again) |
| every `*_delete` tool | always, and any delete tool added later before anyone writes a line for it |
| `calendar_edit` | when the event has invitees, since the change is sent to other people |

`ProtectedAction.isAlwaysProtected` names the tools whose every acting call is protected (the ones `action(tool:argv: [])` already reports, which is what `pippin policy show` and the built-in policy use).

- Every protected tool asks, and nothing acts unless the owner allows it: an allow answers, a denial, a timeout and a dialog that cannot open all leave the action unrun. `ApprovalTests.testNoProtectedCallActsUnlessTheOwnerAllowsIt`
- Every tool the built-in list protects is in that check, so the list cannot fall behind the registry. `ApprovalTests.testEveryAlwaysProtectedToolIsCovered`
- Everyday writes raise no dialog: `mail_mark`, a move to a normal mailbox, a draft, an edit to an event with no invitees. `ApprovalTests.testOrdinaryWritesDoNotAsk`, `ApprovalTests.testEditingAnEventWithInviteesAsksAndWithoutDoesNot`
- The policy file cannot lower a protected tool to `allow` or `confirm`. `ApprovalTests.testThePolicyFileCannotLowerApproval`
- `batch` and `job_run` cannot carry a protected command. `ApprovalTests.testABatchOrJobCannotCarryAProtectedCommand`

### How the approval works

`ApprovalDesk` (an actor, `pippin/Safety/ApprovalDesk.swift`) holds approvals in the server's memory only. Only the approver closure can create one. A caller can only repeat the identical call, and the desk matches the caller and the exact arguments itself.

- An approval covers one caller and one exact action (the same tool, the same arguments, and the same state of the target). It works once, for five minutes.
- The first call opens a dialog and waits up to 40 seconds for the answer. If no answer arrives in that time the caller gets `approval_pending` (`next_step.retryable` true, so repeating the same call is allowed) and the next identical call collects the answer whenever it arrives. `ApprovalTests.testALateYesServesOnlyTheSameCallerAndArguments`
- Another caller cannot spend it, and neither can changed arguments. `ApprovalTests.testALateYesServesOnlyTheSameCallerAndArguments`
- An unused yes expires and the next call asks again. `ApprovalTests.testAnUnusedYesExpires`
- A restart forgets every approval. `ApprovalTests.testARestartForgetsEveryApproval`
- A no, or a dialog nobody answered, is remembered for a minute, so repeating a refused call does not reopen the dialog. After three refused dialogs within ten minutes, further protected calls from that same caller name get `approval_paused` instead of a dialog, so nobody can be worn down into clicking Allow. `ApprovalTests.testDialogsStopAfterThreeRefusals`
- One dialog is open at a time on the Mac, whoever asks. Another caller's call gets `approval_busy` with a retry hint (15 seconds). `ApprovalTests.testOnlyOneDialogIsOpenAtATime`
- Cancelling the call closes its dialog, and the abandoned request leaves no yes behind. `ApprovalTests.testACancelledCallTakesItsDialogDown`

What the owner sees is built from the arguments that will run, the tool's own preview and a fresh read of the target: who is asking (by its established caller name), what it wants to do, recipients, subject, the item's title, the account, attached file paths with sizes, a warning for lookalike address alphabets, the plan for `mail_apply_rules`, and up to 700 characters of the message or note text. "Show Full Text" opens the rest. The text is filtered: control, invisible and direction-changing characters are replaced, long text is cut in the middle with a count so nothing disappears without a word, and body lines are quoted so text written by the caller cannot pass for something Pippin says. The request's text reaches AppleScript only as argv items, never as script text.

- The dialog's text cannot be forged by a caller and cannot hide invisible characters. `ApprovalTests.testDialogTextCannotBeForgedOrHidden`
- Only the "Allow Once" button is yes. Deny is the default button and the Escape key, giving up counts as a timeout, and a script error counts as a refusal. `ApprovalTests.testOnlyTheAllowButtonIsAYes`
- Lookalike recipients are called out in the dialog. `ApprovalTests.testLookalikeRecipientsAreCalledOut`

Before the action runs, the gate checks again what can have changed while the dialog was open: the caller's access (`access_revoked`), the policy file (a new `deny` stops the call), the target (a changed title or a swapped attachment gives `approval_target_changed`), the rate limit, and that the call was not cancelled. `ApprovalTests.testAccessRevokedDuringTheDialogStopsTheCall`, `ApprovalTests.testAPolicyChangedToDenyDuringTheDialogStopsTheCall`, `ApprovalTests.testATargetThatChangedAfterTheYesIsLeftAlone`, `ApprovalTests.testASwappedAttachmentIsCaught`

An approved mail is sent from private copies of its attachments, made after the click and compared with what the owner was shown, so a file swapped later is not what leaves. Copies are cleared by a later send once they are an hour old. `ApprovalTests.testWhatLeavesIsTheFileTheOwnerSawEvenIfItIsSwappedLater` This has a limit: another program running as the same user could still swap a held copy in the few milliseconds before the send.

An undo is judged by the change it makes: undoing a contact edit, or an edit to an event with invitees, asks again and shows what it puts back. `UndoTests.testUndoOfAProtectedChangeAsksTheOwnerAgain`

An item edited in the instant between the last check and the action itself is not caught. The window is the start of one process.

Nothing a caller sends counts as the owner's yes: not a `confirmToken`, not `approved: true`, not `approval: "approved"`, not `approvalId`, `human`, `confirm` or `force`, not an `idempotencyKey` of `"approved"`. `ApprovalTests.testNothingACallerSendsStandsInForTheOwner`

A call whose target cannot be read is refused and never put to the owner. `ApprovalTests.testATargetThatCannotBeReadIsNotPutToTheOwner`

When the dialog cannot be shown at all (for example macOS refuses dialogs to a background launch, AppleScript error -1713) that is not a denial: the caller gets `approval_unavailable`, the answer says why, and nothing runs.

Error codes: `approval_pending`, `approval_denied`, `approval_timed_out`, `approval_unavailable`, `approval_busy`, `approval_paused`, `approval_target_changed`, `access_revoked`.

## 3. Confirm tokens

For a tool whose rule is `confirm`:

1. The first call does not act. It runs the tool's own preview where one exists (`--dry-run`), and returns `confirmation_required` with `details.confirmToken`, `details.summary` (the tool and its arguments, bodies shown as lengths), `details.expires_at` (5 minutes) and `details.preview`.
2. The second call passes the same arguments plus `confirmToken`, and acts.

- Nothing but the preview runs until a valid token arrives. `SafetyGateTests.testFirstCallPreviewsAndReturnsATokenSecondCallActs`
- `messages_send` (which only drafts over MCP) is held at the dispatcher. `SafetyDispatcherTests.testADraftedMessageIsHeldForAToken`
- A token is bound to the caller, the tool name and a hash of the arguments. `SafetyGateTests.testTokenIsBoundToToolAndArguments`, `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`
- A token works once. `SafetyGateTests.testTokenIsSingleUse`
- A token expires after 5 minutes. `SafetyGateTests.testTokenExpiresAfterFiveMinutes`
- Tokens live in server memory only, are never written to disk, and do not survive a restart. `SafetyGateTests.testUnknownTokenAndRestartedServerAreRefused`
- An explicit `dryRun: true` or `confirm: false` only previews, and needs no token. `SafetyGateTests.testAnExplicitDryRunOrConfirmFalseOnlyPreviews`
- Every mutating tool accepts `confirmToken` and `idempotencyKey`, and no read tool does. `tools/list` names them only where they matter: the token where the policy says `confirm`, the key where a repeat would add something. Each must be 1 to 128 characters with no NUL. `SafetyDispatcherTests.testToolsListFollowsThePolicy`, `SafetyDispatcherTests.testReadsAreNotLoggedAndDoNotTakeReservedArguments`, `SafetyGateTests.testReservedArgumentsMustBeShortStrings`

Errors: `confirm_token_invalid`, `confirm_token_reused`, `confirm_token_expired`, `confirm_token_mismatch`.

The `confirm` argument is not part of the hash, so the second call may pass it or leave it out. A token issued to one caller reads as invalid to another, and is not spent.

## 4. Rate limits

A sliding window per tool. Defaults: 10 per hour for each send tool, 30 per hour for each delete tool, 60 per hour for `mail_move` (a loop of single moves is a bulk move), none for anything else, never for reads. `limits` in the policy file overrides them, with the same key matching as rules.

- Defaults and overrides. `SafetyPolicyTests.testDefaultLimitsCoverSendsDeletesAndMailMoves`, `SafetyPolicyTests.testLimitFromFileOverridesDefaultAndReadsAreNeverLimited`, `SafetyGateTests.testDefaultSendLimitIsTenPerHour`
- The window slides, the count is read from `rate-limits.json` (mode 0600) so it survives a restart, and a dry run is not counted. `SafetyGateTests.testRateLimitIsASlidingWindowThatSurvivesARestart`
- Over the limit returns `rate_limited`, retryable, with `next_step.retry_after_seconds`. `SafetyDispatcherTests.testDenyAndRateLimitEnvelopes`
- The limit is checked before a token is issued and before a dialog opens. `SafetyGateTests.testTheRateLimitIsCheckedBeforeATokenIsIssued`
- Counts belong to one caller: one agent's calls do not use up another's limit. `ApprovalTests.testTokensKeysHistoryAndUndoBelongToOneCaller`

Only calls that reach the action count. A refused or previewed call does not.

Separately, a remote caller may have at most 16 calls running at once and 240 calls a minute over the whole remote endpoint, shared across its tools. Past either, the call is refused with `rate_limited`. `CancelAndLimitTests.testOneCallerCannotRunTooManyCallsAtOnceOrTooFast`

## 5. Action log

`~/.local/share/pippin/actions.jsonl` (`PIPPIN_STATE_DIR` moves the directory). One JSON object per line, mode 0600, opened with `O_APPEND`. Each mutating tool call writes an `intent` line before anything runs and an `outcome` line after. Reads are not logged.
Fields: `ts` (ISO 8601), `id`, `phase`, `tool`, `args` (intent only), `rule`, `outcome`, `error_code`, `undo`, `idempotency_key`, `caller`, and `approval` for a call that opened a dialog (approved, denied, timed_out, unavailable, cancelled, pending).
Outcomes: `success`, `failed`, `outcome_unknown`, `refused`, `dry_run`, `denied`, `confirmation_required`, `approval_pending`, `rate_limited`, `cancelled`, `replayed`.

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

An agent reached over `pippin remote` (with its own token, or signed in with OAuth) can be limited to named accounts, mailboxes, calendars, reminder lists, conversations, apps and read tools. The owner sets the limits with `pippin remote agent add` or `pippin remote agent limit`; the server hands them to every child process it starts for that agent, and the code that opens Mail, EventKit and the Messages database applies them. `AgentScope` is the rule. A command typed in a terminal, and any client on the stdio transport, is not limited.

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

### Messages conversations are opt-in

A Messages conversation is hidden from every agent, and from every remote client, until the owner names it. An agent names conversations with `--chat` (`pippin remote agent add` or `limit`); a signed-in or stdio client uses `messages.visibleToAgents` in the config, and the owner uses `pippin messages visible add <id>` in a terminal. An agent whose list is empty sees none: the absence of a limit here means no access, the opposite of the other limits.

- No conversation is visible to an agent until one is named, and reads keep to the visible ones. `AgentScopeTests.testNoChatIsVisibleToAnAgentUntilOneIsNamed`, `AgentScopeTests.testReadsKeepToTheVisibleChats`
- No tool lets an agent see more than you allowed. An agent can put a conversation on the exclude list, which only hides it; taking one off asks you first. `AgentScopeTests.testAnAgentCannotChangeWhatIsVisible`
- When an agent can see no conversation, the answer says so and names the command the owner runs. `MessagesCommand.visibilityWarning` (no test covers that warning, only the empty result).
- A read or write outside the limits is refused with `outside_agent_limits` (or `conversation_not_visible` for a chat), and the message names only what the agent may use, never what else exists. `AgentScopeTests.testReadsKeepToTheVisibleChats`

### Outside Apple's apps

What an agent may do with the file system and with AI backends is limited in the command itself, so a direct call, a `batch` entry and a background job all meet the same rule. A command typed in a terminal is not limited.

- An agent may save a file only to Pippin's own attachments folder or to a folder the owner listed under `files.agentSaveFolders`. `AgentAccessTests.testAgentsSaveOnlyToPippinsFolderOrAListedOne`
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
- The read tools left unmarked are a fixed, reviewed list (account, mailbox, calendar, list, group and folder names, the exclude list, `status`, `doctor`, job records, `policy_show`, `action_log`). `UntrustedContentTests.testUnmarkedReadToolsAreExactlyTheReviewedList`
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
