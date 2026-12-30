# Security

## Reporting a vulnerability

Do not open a public issue with exploit details.

Use the repository's private vulnerability report (the "Security" tab on GitHub, or the equivalent private report on the Forgejo instance that hosts the canonical repository). If the repository does not offer one, open a public issue that says only "I have a security report" and ask for a private channel. Include the Pippin version (`pippin --version`), your macOS version, and the steps to reproduce.

This project has no published security email address.

## Supported versions

Only the latest release gets security fixes. Upgrade before you report, if you can.

## Threat model

Pippin lets an AI agent read and change your Mail, Messages, Notes, Contacts, Calendar, Reminders and Voice Memos. The model below is about one case: an agent whose only route to that data is `pippin mcp-server`. The full list of controls, with the test behind each, is in [docs/safety-model.md](docs/safety-model.md).

### Assets

- Mail, messages, notes, contacts, calendar events, reminders and voice memo transcripts.
- The ability to send as you: email through Mail and messages through Messages.
- The action log, the policy file and the local caches (see "Data handling").

### Trust boundaries

| Party | Trust |
| --- | --- |
| You, the human user | Trusted. You write the policy file, and you are the only one who can allow a protected action, in a dialog on the Mac. |
| The agent and the MCP client | Not trusted to act alone on writes. It may be confused, looping or manipulated. |
| Text read from apps (a mail body, a note, a message, an event title) | Untrusted. Anyone can put text there. |
| The local machine and your user account | Trusted. A process running as you can edit Pippin's files. |

### Threats and controls

| Threat | Control | Held by |
| --- | --- | --- |
| Prompt injection through mail, notes, messages or events: the agent reads text that tells it to act. | Results that hold other people's text carry `content_trust: "untrusted"` and `untrusted_fields`, invisible characters are stripped, and the `initialize` result tells the client to treat the text as data. Under the default policy the actions an injection most wants (send, reply, forward, delete) need the owner's yes in a dialog, which the caller cannot supply. See [safety model section 9](docs/safety-model.md#9-untrusted-content). | `UntrustedContentTests.testEveryToolIsClassified`, `UntrustedContentTests.testEveryToolThatReturnsExternalTextCarriesTheMarkerThroughTheDispatcher`, `UntrustedContentTests.testAnErrorIsNotMarkedAndTheServerSaysHowToTreatMarkedFields`, `MailRiskTests.testInvisibleCharactersAreDroppedAndMeaningIsKept` |
| The agent sends, deletes or edits without the owner's yes. | Every mutating tool goes through `SafetyGate.run`. Protected actions (every send, reply, forward, delete, contact create or edit, `memos_export`, `messages_exclude_remove`, and a few flagged variants) ask the person at the Mac in a dialog; nothing runs unless they click Allow, the caller gets no code or token, and the policy file cannot lower one of them to `allow` or `confirm`. `messages_send` can only create a draft and needs a confirm token, which is not a person's yes. See [safety model sections 1 and 2](docs/safety-model.md#1-policy-file) and [section 3](docs/safety-model.md#3-confirm-tokens). | `ApprovalTests.testNoProtectedCallActsUnlessTheOwnerAllowsIt`, `ApprovalTests.testThePolicyFileCannotLowerApproval`, `ApprovalTests.testNothingACallerSendsStandsInForTheOwner`, `ApprovalTests.testEveryAlwaysProtectedToolIsCovered`, `SafetyDispatcherTests.testMailSendDoesNotActUntilTheOwnerAllowsIt`, `SafetyGateTests.testTokenIsSingleUse`, `SafetyGateTests.testTokenIsBoundToToolAndArguments`, `ToolRegistryTests.testMessagesSendAlwaysDraftAndRequiresToAndBody` |
| A tool the user wants off is called anyway. | `deny` rules in `~/.config/pippin/policy.json` refuse the tool before anything runs. A broken policy file refuses every tool, reads included, except `policy_show` and `doctor`. `pippin mcp-server --apps` hides whole tool groups. | `SafetyGateTests.testDenyRefusesBeforeAnythingRuns`, `SafetyGateTests.testABrokenPolicyFileFailsClosedForEveryMutatingTool`, `ApprovalTests.testABrokenPolicyFileStopsReadsToo`, `AppFilterTests.testAHiddenToolCannotBeCalled` |
| An agent reads or writes outside what the owner gave it. | An agent with its own remote token, or signed in remotely, can be limited to named accounts, mailboxes, calendars, reminder lists, conversations, apps and read tools. Messages conversations are hidden from every agent until the owner names them. An agent whose limits cannot be read reaches nothing. An agent can attach only plain files in Documents, Downloads or Desktop and save only into Pippin's own folder or one the owner named, and cannot choose an AI backend or send text to one that is not on this Mac. See [safety model section 8](docs/safety-model.md#8-agent-limits). | `AgentScopeTests.testNoChatIsVisibleToAnAgentUntilOneIsNamed`, `AgentScopeTests.testAnAgentWithMissingOrDamagedLimitsReachesNothing`, `AgentScopeTests.testALimitedAgentNeverSendsFromMailsDefaultAccount`, `AgentAccessTests.testOnlyPlainFilesInNamedFoldersCanBeAttached`, `AgentAccessTests.testAgentTextGoesOnlyToThisMacUnlessTheOwnerListsABackend` |
| A runaway loop sends or deletes in bulk. | Sliding-window rate limits that survive a restart: 10 per hour for each send tool, 30 per hour for each delete tool, 60 mail moves per hour, set in the policy file. See [section 4](docs/safety-model.md#4-rate-limits). | `SafetyGateTests.testDefaultSendLimitIsTenPerHour`, `SafetyGateTests.testRateLimitIsASlidingWindowThatSurvivesARestart` |
| A write is replayed or duplicated (a retry, a client bug). | `idempotencyKey` returns the first result with `replayed: true` instead of acting again, for 24 hours. A token works once. See [section 7](docs/safety-model.md#7-idempotency-keys). | `SafetyGateTests.testSameKeyAndArgumentsReplaysWithoutActing`, `SafetyGateTests.testSameKeyWithDifferentArgumentsIsAnError`, `SafetyGateTests.testTokenIsSingleUse` |
| Argument injection: a crafted string breaks into a JXA script or the child process argv. | Every call is checked against the tool's input schema, and unknown or mistyped arguments are refused. The child runs through `posix_spawn` with an argv array, not a shell. A NUL in any argument is refused. Strings placed in JXA scripts are escaped, and the script goes to `osascript` on stdin, so its text (which can hold mail or note content) is not in any process listing. `batch` and `job_run` accept only commands that have an MCP tool, and refuse nested dispatch, `--autonomous` and any command the policy gates. | `NextStepTests.testToolsCallRejectsUnknownAndMistypedArguments`, `NULArgumentTests.testNULInAnyStringArgumentIsATypedErrorAndTheServerKeepsAnswering`, `NULArgumentTests.testRunChildRefusesNULInsteadOfTruncatingTheArgument`, `JXAScriptBuilderTests.testListScriptEscapesSpecialCharsInMailbox`, `NotesTests.testJsEscapeSingleQuote`, `BatchCommandTests.testMCPBatchRejectsNestedDispatch`, `BatchCommandTests.testMCPBatchRefusesACommandThePolicyGates` |
| A write whose outcome is unknown (a timeout, a crash). | A timed-out write returns `outcome_unknown`, not a retryable timeout, and points at a read tool. The action log records an intent with no outcome as `outcome_unknown`. A key whose first attempt is unknown is never run again. | `ToolEffectTests.testTimeoutOnMutatingToolIsOutcomeUnknownAndNotRetryable`, `ToolEffectTests.testTimeoutOnUnclassifiedToolFailsClosedAsOutcomeUnknown`, `SafetyGateTests.testAnIntentWithNoOutcomeReadsAsOutcomeUnknown`, `SafetyGateTests.testAKeyWhoseFirstAttemptIsUnknownIsNotRunAgain` |
| A stranger reaches the remote endpoint (`pippin remote`, `mcp-server --http`). | The server listens on 127.0.0.1 only and is published on the owner's own tailnet with Tailscale Serve. A request that came through a public Funnel is refused (403), and a request addressed to another host name is refused. Every `/mcp` call needs an OAuth access token bound to this server or an agent token from `pippin remote agent add`. OAuth sign-in needs the code from the sign-in page typed into a dialog on the Mac, so a click cannot approve a stranger. One sign-in waits at a time. PKCE S256 is required, codes are single use, refresh tokens rotate and reusing an older one revokes the client, and only token hashes are stored (mode 0600). Agent tokens expire after 90 days and are shown once. Remote callers get read-only tools unless `--allow-writes` is set on the server or `--allow-write` names tools for an agent. One caller is limited to 240 calls a minute and 16 at once, and wrong tokens are answered slower and slower. Requests with a browser `Origin`, oversize bodies and mismatched MCP headers are refused. Client metadata is fetched only from public https hosts. See [remote-access.md](docs/remote-access.md#how-it-is-protected). | `RemoteHandlerTests.testAWrongCodeIsNotApprovalAndCoolsDown`, `RemoteHandlerTests.testTheDialogNeverShowsTheCode`, `RemoteHandlerTests.testClientFromAnUntrustedHostIsRefusedBeforeAnyFetch`, `RemoteHandlerTests.testCodeIsSingleUseAndNeedsTheVerifier`, `RemoteHandlerTests.testRefreshRotatesAndReuseRevokesTheGrant`, `RemoteHandlerTests.testReadOnlyServerRefusesAWriteTool`, `RemoteHandlerTests.testBrowserOriginIsRejected`, `RemoteHandlerTests.testOnlyOneSignInWaitsAtATime`, `RemoteHandlerTests.testGrantFileHoldsNoTokensAndIsPrivate`, `RemotePartsTests.testClientIdMustBeAPublicHTTPSURL`, `CancelAndLimitTests.testPublicRequestsAreRefusedEvenWithAGoodToken`, `CancelAndLimitTests.testOneCallerCannotRunTooManyCallsAtOnceOrTooFast`, `CancelAndLimitTests.testWrongTokensAreAnsweredSlowlyAndGoodOnesAreNot`, `AgentTokenTests.testFileKeepsOnlyHashesAndIsPrivate`, `AgentTokenTests.testExpiryIsNamedNotSilent`, `RemoteSetupTests.testServeSetupPublishesOnlyTheChosenPrivatePort`, `RemoteSetupTests.testServeSetupRefusesAPortInUseOrPublic` |
| Tampering with the action log, or acting without a record. | The log is opened append-only and is mode 0600. The intent line is written before the action. If it cannot be written, the action does not run. Bodies and secrets are logged as a length and a hash. See [section 5](docs/safety-model.md#5-action-log). | `SafetyGateTests.testNoIntentLineNoAction`, `SafetyGateTests.testIntentIsWrittenBeforeTheActionAndOutcomeAfter`, `SafetyGateTests.testBodiesAndSecretsNeverReachTheLog` |

### What Pippin does not defend against

- **An agent with shell access.** Anything that can run `pippin` or `osascript` directly bypasses the MCP gate. The plain CLI has no policy file, no confirm tokens, no rate limits and no action log. It keeps only the gates it had before (`--confirm` on sends, `--force` on deletes, the Messages autonomous-send gate and the Messages audit log).
- **A confirm token is not proof of human approval.** The caller that receives a token can send it straight back. This applies to `messages_send` and to any tool the policy file sets to `confirm`. The protected actions do not rely on it: they ask the person at the Mac in a dialog and the caller gets nothing it can send back. `--allow-writes` only lifts the read-only filter; the dialog still applies to every protected call.
- **The action log is append-only by convention, not tamper-proof.** Nothing signs or chains its lines. A process running as you can edit or delete it, and can edit `policy.json`.
- **Someone at an unlocked Mac.** A person sitting there can click Allow in the approval dialog. The default button is Deny, the text shown is filtered, and one dialog is open at a time.
- **Prompt injection itself.** The untrusted marker is a label. Whether a model obeys it is outside Pippin's control. The scam warnings miss some scams ([the measured rates](docs/safety-model.md#security-notes)), so a message without one is not proven safe.
- **Undo limits.** Sends, deletes and creates cannot be undone. The seven edit inverses have only been run against fakes, not live apps (see "Not verified live" in the safety model).
- **Someone who can see your browser and type into your unlocked Mac, or a compromised Claude account.** Either can get a remote token. `pippin remote list` shows approved clients and `pippin remote revoke` removes them.
- **Other people's access to your machine.** Pippin does not encrypt its caches or protect your session. macOS permissions (Automation, Full Disk Access, Contacts, Calendars) are the boundary.
- **A broken policy file takes the server down with it.** A file that does not parse refuses every tool, reads included, except `policy_show` and `doctor`. That is deliberate. `pippin doctor` reports the file.

## Data handling

Everything runs on your machine. Pippin has no hosted service and no account. `pippin remote setup` (off by default) publishes an OAuth-protected MCP endpoint on this Mac inside your own tailnet with Tailscale Serve, never to the internet; see [remote-access.md](docs/remote-access.md). The Swift source uses the network in these places only: the AI provider, embedding and transcription clients (`pippin/AIProvider/`, `pippin/MailAIBridge/EmbeddingProvider.swift`, `pippin/MemosBridge/Transcriber.swift`), the `doctor` checks that probe the configured provider, the remote server when you turn it on (`pippin/Remote/`: a listener on 127.0.0.1, and an https fetch of a client's metadata at sign-in), and the experimental `browser fetch` command. Helper processes Pippin starts are separate programs with their own behavior: `mlx-audio` may download model weights on first use, and the experimental browser runs Playwright.

### Files Pippin writes

Paths are verified in the source; the file named in each row defines the location.

| Path | Holds |
| --- | --- |
| `~/.config/pippin/config.json` | Your settings, including AI provider settings and any API key you put there. You write it. |
| `~/.config/pippin/policy.json` | The safety policy. You write it. |
| `~/.config/pippin/mail-cache.db`, `mail-meta.db`, `mail-baseline.db`, `mail-embeddings.db`, `mail-accounts.json` | Mail bodies, message metadata, sender baselines, embeddings and the account list. |
| `~/.config/pippin/contact-index.db` | A contact index. |
| `~/.config/pippin/transcripts.db` | Voice memo transcripts. |
| `~/.config/pippin/triage-rules.json`, `templates/`, `session.json`, `notes-write.lock` | Your triage rules, your templates, REPL state and a Notes write lock. |
| `~/.config/pippin/remote-grants.json`, `remote.log` | Approved remote clients with SHA-256 hashes of their tokens (mode 0600), and the remote server's request log (method, path, status; no tokens). |
| `~/.config/pippin/remote-agents.json` | Agent tokens, stored as SHA-256 hashes only (mode 0600), with each agent's name, expiry and limits. |
| `~/.cache/pippin/jobs/<id>/` | Background job status and stdout and stderr. |
| `~/Library/Caches/pippin/attachments/` | Mail attachments saved when `saveDir` is not given. |
| `~/.local/share/pippin/actions.jsonl`, `rate-limits.json`, `idempotency.json`, `undo/` | The action log, rate-limit counts, idempotency records (these can hold a tool's full result) and undo sidecars, mode 0600. `PIPPIN_STATE_DIR` moves them. The log keeps recipients, subjects, titles and ids as plain text. |
| `~/.local/share/pippin/messages-audit.jsonl` | Messages reads and sends, with a hash of the body. |
| `~/.local/share/pippin/browser-session` | Browser session data, only with the experimental browser enabled. |

The caches hold private content. Pippin creates its directories mode 0700 and its config, session, cache database, account cache and job files mode 0600, and tightens looser ones from an older version when it opens them (`FileModeTests`). Saved attachments, templates and exported memos keep the default mode. Any process running as you can still read all of it.

Release and `make install` binaries are signed with the hardened runtime, which blocks library injection and debugger attach. Release binaries from v1.1.0 on are also notarized by Apple; a local `make install` build is not. The action log keeps recipients, subjects, titles and ids as plain text. The Messages audit log keeps a hash of the body.

### What can leave the machine

Features that call an AI provider send the text they work on to that provider. The provider comes from `ai.provider` in `config.json`, or `--provider`. The default is `ollama`.

| Provider | Where it sends data |
| --- | --- |
| `ollama` (default) | `http://localhost:11434` unless you set `ai.ollama.url`. |
| `claude` | `https://api.anthropic.com/v1/messages`. This one is remote. |
| `openai` or `openai-compatible` | The `ai.openai.baseURL` you set; it defaults to `http://localhost:11434/v1`. It is remote only if you point it at a remote host. |

Commands that take a provider include `memos summarize`, `memos capture`, `calendar smart-create`, `calendar agenda`, `reminders smart-create`, `actions extract`, `pippin do` and the mail AI commands (`mail triage`, `mail index`). Mail embeddings use `ollama` or `openai` only. Voice memo transcription uses `mlx-audio` by default, or `apple`, or an `openai`-compatible endpoint if you set `ai.transcription.provider` to it. Check your config before you use a remote provider on mail or messages.

The experimental `browser fetch` command (needs `PIPPIN_EXPERIMENTAL=1`) fetches the URL you give it.
