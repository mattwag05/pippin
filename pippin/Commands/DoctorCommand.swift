import ArgumentParser
import Contacts
import EventKit
import Foundation

/// A single diagnostic check result.
public struct DiagnosticCheck: Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case ok
        case fail
        case skip // optional check not available
    }

    public let name: String
    public let status: Status
    public let detail: String
    /// Structured remediation: `nil` when status is `.ok` or there is
    /// nothing useful to say. Emitted as the `Remediation` shape
    /// (`human_hint`, `doctor_check`, optional `shell_command`).
    public let remediation: Remediation?

    public init(name: String, status: Status, detail: String, remediation: Remediation? = nil) {
        self.name = name
        self.status = status
        self.detail = detail
        self.remediation = remediation
    }
}

public struct DoctorCommand: AgentCommand {
    public static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check system requirements and permissions.",
        discussion: """
        Run this first when a command fails with access_denied. Read the
        failing rows and `warnings`; a produced report exits 0 even when
        checks fail (add --fail-on-failable to exit 1). The Installed
        pippins row lists every installed copy and fails when there is more
        than one, because each copy holds its own macOS grants.
        """
    )

    @Flag(name: .long, help: "Add Mail bridge latency probes (ready/list/activity/search). Each runs against a 20s soft cap; slow probes warn, blown probes fail. Adds up to ~70s wall time on a problem vault.")
    public var latency: Bool = false

    @Flag(name: .long, help: "Exit 1 when any check fails, instead of the default exit 0. Use this in scripts that branch on a nonzero status; by default a produced report is a successful probe (the failed checks are already in `warnings`).")
    public var failOnFailable: Bool = false

    @OptionGroup public var output: OutputOptions

    public init() {}

    public mutating func execute() async throws -> AgentResult {
        let runLatency = latency
        let failOn = failOnFailable
        let checks = await detachBlocking {
            var checks = runAllChecks()
            if runLatency {
                checks.append(contentsOf: runMailLatencyProbes())
            }
            return checks
        }

        return Self.result(for: checks, underMCP: isMCPContext(), failOnFailable: failOn)
    }

    /// The doctor contract: the checks always arrive in an `ok` envelope, and
    /// failed checks are named in `warnings`. The process exits 0 whenever the
    /// report was produced: a finished diagnosis is a successful probe, and a
    /// caller that branches on a nonzero status would mistake a complete
    /// report for a crashed one. Scripts that want a nonzero signal pass
    /// `--fail-on-failable` (pippin-ygdg). Under MCP the exit status is 0 on
    /// either path, because a nonzero child is reported as a tool error.
    static func result(for checks: [DiagnosticCheck], underMCP: Bool, failOnFailable: Bool = false) -> AgentResult {
        let failed = checks.filter { $0.status == .fail }.map(\.name)
        guard !failed.isEmpty else { return AgentResult(checks) }
        let exitCode: Int32 = (!underMCP && failOnFailable) ? 1 : 0
        return AgentResult(
            checks,
            warnings: ["\(failed.count) check(s) failed: \(failed.joined(separator: ", "))"],
            exitCode: exitCode
        )
    }
}

// MARK: - Testable helpers

/// A Mail command that always runs JXA. `mail accounts` calls
/// `MailBridge.listAccounts()`, the same script this doctor check runs, and has
/// no Envelope Index fast path. `mail list` is not a valid check here: it is
/// answered from the index without JXA, so it can succeed while Automation is
/// broken (pippin-tu07).
let mailAutomationVerifyCommand = "pippin mail accounts"

/// Classify a Mail automation error by its description string.
func classifyMailError(_ detail: String) -> DiagnosticCheck {
    if detail.contains("Application can't be found. (-2700)") {
        return DiagnosticCheck(
            name: "Mail automation",
            status: .fail,
            detail: "Mail automation context or app lookup failed",
            remediation: Remediation(
                humanHint: """
                This does not prove Mail is absent. Envelope Index metadata can remain available while JXA body automation cannot resolve Mail in this launch context.
                Open Mail once in this user session, verify Automation access for pippin, then run: \(mailAutomationVerifyCommand)
                """,
                doctorCheck: "Mail automation"
            )
        )
    }
    if detail.contains("not authorized") || detail.contains("AppleEvent") ||
        detail.contains("1002") || detail.contains("TCC") {
        return DiagnosticCheck(
            name: "Mail automation",
            status: .fail,
            detail: "permission denied",
            remediation: Remediation(
                humanHint: """
                Open System Settings > Privacy & Security > Automation
                Grant pippin access to Mail. pippin is its own responsible process by default, so
                the grant belongs to pippin; with PIPPIN_NO_DISCLAIM=1 it belongs to the launching app.
                Then run: \(mailAutomationVerifyCommand)
                """,
                doctorCheck: "Mail automation"
            )
        )
    }
    // Mail answered the Apple Event, so automation works; it just has no
    // account. Like a Voice Memos app never used, that is setup, not a fault.
    if detail.contains("no accounts visible after startup") {
        return DiagnosticCheck(
            name: "Mail automation",
            status: .skip,
            detail: "automation works; Mail has no accounts set up",
            remediation: Remediation(
                humanHint: "Add an account in Mail > Settings > Accounts to use the mail commands, then run: \(mailAutomationVerifyCommand)",
                doctorCheck: "Mail automation"
            )
        )
    }
    if detail.isEmpty {
        return DiagnosticCheck(
            name: "Mail automation",
            status: .fail,
            detail: "Mail.app is not running",
            remediation: Remediation(
                humanHint: "Mail.app is not running. Open it and retry.",
                doctorCheck: "Mail automation",
                shellCommand: "open -a Mail && sleep 4"
            )
        )
    }
    return DiagnosticCheck(
        name: "Mail automation",
        status: .fail,
        detail: detail,
        remediation: Remediation(
            humanHint: """
            Ensure Mail.app is installed and has at least one account configured.
            Then run: \(mailAutomationVerifyCommand)
            """,
            doctorCheck: "Mail automation"
        )
    )
}

/// Classify `python3 --version` output into a DiagnosticCheck.
func classifyPython3Output(exitCode: Int32, output: String) -> DiagnosticCheck {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if exitCode == 0 && !trimmed.isEmpty {
        let version = trimmed.hasPrefix("Python ") ? String(trimmed.dropFirst(7)) : trimmed
        return DiagnosticCheck(
            name: "Python3",
            status: .ok,
            detail: version
        )
    }
    return DiagnosticCheck(
        name: "Python3",
        status: .fail,
        detail: "not found",
        remediation: Remediation(
            humanHint: "python3 is not installed. Install it via Homebrew.",
            doctorCheck: "Python3",
            shellCommand: "brew install python3"
        )
    )
}

// MARK: - Diagnostic checks (shared with InitCommand)

/// Run all diagnostic checks and return results.
public func runAllChecks(config: PippinConfig? = AIProviderFactory.loadConfig()) -> [DiagnosticCheck] {
    runChecksConcurrently([
        { [checkMacOSVersion()] },
        { [checkMailAutomation()] },
        { [checkMailEnvelopeIndex()] },
        { [checkVoiceMemosDB()] },
        { [checkMessagesAccess()] },
        { [checkCalendarAccess()] },
        { [checkRemindersAccess()] },
        { [checkContactsAccess()] },
        { [checkNotesAccess()] },
        { [checkCodeSigning()] },
        { [checkInstalledPippins()] },
        { [checkPython3()] },
        { backendChecks(config: config) },
        { [checkNodeJS()] },
        { [checkPlaywright()] },
        { [checkPippinVersion()] },
        { [checkPolicyFile()] },
        {
            let valid = (try? StandingApprovals().list()) != nil
            return [DiagnosticCheck(name: "Approvals file", status: valid ? .ok : .fail,
                                    detail: valid ? "Readable or absent" : "Cannot read approvals. No standing approvals apply.")]
        },
    ])
}

/// Run every probe at once and return the checks in the order listed. Each
/// probe asks a different subsystem (an app, a database, a helper binary) and
/// shares no state with the others, so the report costs the slowest probe
/// instead of the sum.
func runChecksConcurrently(_ probes: [@Sendable () -> [DiagnosticCheck]]) -> [DiagnosticCheck] {
    let groups = (try? runConcurrently(probes) { $0() }) ?? probes.map { $0() }
    return groups.flatMap(\.self)
}

/// A policy file that does not parse makes the MCP server refuse every write,
/// so it has to show up here.
func checkPolicyFile(path: String = SafetyPaths.policyPath()) -> DiagnosticCheck {
    let report = PolicyReport.make(path: path)
    guard let error = report.error else {
        let detail = report.source == "file" ? "\(path) parses" : "no file at \(path); the built-in policy applies"
        return DiagnosticCheck(name: "Policy file", status: .ok, detail: detail)
    }
    return DiagnosticCheck(
        name: "Policy file", status: .fail, detail: error,
        remediation: Remediation(
            humanHint: "Fix the JSON in \(path), or move the file aside to run on the built-in policy. Until then the MCP server refuses every tool that changes something.",
            doctorCheck: "Policy file"
        )
    )
}

private func checkMacOSVersion() -> DiagnosticCheck {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    let versionStr = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

    // macOS 26+ (Tahoe) required. macOS 15 = Sequoia, 26 = Tahoe.
    // We accept 15+ since that's what SPM targets, but flag if below.
    if version.majorVersion >= 15 {
        return DiagnosticCheck(
            name: "macOS version",
            status: .ok,
            detail: versionStr
        )
    } else {
        return DiagnosticCheck(
            name: "macOS version",
            status: .fail,
            detail: "\(versionStr) (requires macOS 15+)",
            remediation: Remediation(
                humanHint: "Update to macOS 15 (Sequoia) or later.",
                doctorCheck: "macOS version"
            )
        )
    }
}

func checkMailAutomation() -> DiagnosticCheck {
    do {
        _ = try MailBridge.listAccounts()
        return DiagnosticCheck(
            name: "Mail automation",
            status: .ok,
            detail: "granted"
        )
    } catch {
        return classifyMailError(error.localizedDescription)
    }
}

/// Envelope Index fast path availability (pippin-60x). Informational: mail
/// commands work either way (JXA fallback is silent and automatic), so an
/// unreadable index is a `.skip` with a hint — never a `.fail` that would
/// flag existing Automation-only setups as broken.
func checkMailEnvelopeIndex() -> DiagnosticCheck {
    let name = "Mail fast path (Envelope Index)"
    let dbPath: String?
    do {
        dbPath = try MailEnvelopeIndex.defaultDBPath()
    } catch {
        // ~/Library/Mail exists but cannot be listed: almost always a TCC
        // (Full Disk Access) denial for this binary. "Mail.app never used"
        // would be wrong here (pippin-25ay); give the same FDA hint as an
        // unreadable index instead.
        return mailFastPathFDASkip(name: name)
    }
    guard let dbPath else {
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "no Envelope Index under ~/Library/Mail (Mail.app never used on this Mac)"
        )
    }
    do {
        // Accounts aren't needed to probe readability + schema version.
        _ = try MailEnvelopeIndex(dbPath: dbPath, accounts: [])
        return DiagnosticCheck(
            name: name,
            status: .ok,
            detail: "index readable, schema supported — mail list/search/activity use the SQLite fast path"
        )
    } catch let error as MailEnvelopeIndexError {
        switch error {
        case let .unsupportedVersion(v):
            return DiagnosticCheck(
                name: name,
                status: .skip,
                detail: "Envelope Index schema version \(v) is unknown to this pippin build — mail commands use the (slower) JXA path until pippin is updated"
            )
        default:
            return mailFastPathFDASkip(name: name)
        }
    } catch {
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "Envelope Index unreadable (\(error.localizedDescription)) — mail commands use the (slower) JXA path"
        )
    }
}

/// The skip row doctor shows whenever the Envelope Index exists but this
/// binary cannot read it: `.skip` (never `.fail`, per pippin-60x — an
/// unreadable index must not flag Automation-only setups as broken), with
/// the FDA grant hint naming the process macOS checks (pippin-5u2a).
func mailFastPathFDASkip(
    name: String,
    target: FullDiskAccessGuide.Target = FullDiskAccessGuide.current,
    version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
) -> DiagnosticCheck {
    DiagnosticCheck(
        name: name,
        status: .skip,
        detail: "Envelope Index unreadable — mail commands use the (slower) JXA path. For ~1000x faster list/search, give \(FullDiskAccessGuide.grantee(target)) Full Disk Access: \(FullDiskAccessGuide.steps(integration: "Mail", target: target, version: version))"
    )
}

/// Which conversations agents on this Mac may read, in words.
func messagesReach(config load: () throws -> PippinConfig? = { try AIProviderFactory.loadConfigOrThrow() }) -> String {
    guard let config = try? load()?.messages ?? PippinConfig.MessagesConfig() else {
        return "agents read no conversation until the config file is fixed"
    }
    let hidden = config.excludedThreads?.count ?? 0
    let but = hidden == 0 ? "" : hidden == 1 ? " except 1 you hid" : " except \(hidden) you hid"
    let reach = MessagesVisibleResult(action: "list", visibleToAgents: config.visibleToAgents)
    return switch reach.agentsRead {
    case "all": "agents on this Mac read every conversation" + but
    case "named": "agents on this Mac read only the \(reach.threads.count) you named" + but
    default: "agents on this Mac read no conversation"
    }
}

/// What the exclude list hides is part of it: an entry nobody can match keeps agents out.
func messagesCheck(_ hidden: HiddenChats?, reach: String = messagesReach()) -> DiagnosticCheck {
    let detail = "database readable; " + reach
    guard let hidden, !hidden.unclear.isEmpty else {
        let guesses = hidden?.entries.count(where: \.isGuess) ?? 0
        let but = guesses == 0 ? "" : "; \(guesses) of those you hid could mean someone else too (see `pippin messages exclude list`)"
        return DiagnosticCheck(name: "Messages access", status: .ok, detail: detail + but)
    }
    let count = hidden.unclear.count
    return DiagnosticCheck(
        name: "Messages access",
        status: .fail,
        detail: "database readable, but Pippin cannot tell which conversation \(count) of those you hid \(count == 1 ? "is" : "are"), so agents read only conversations you named for them",
        remediation: Remediation(
            humanHint: "Run `pippin messages exclude list` to see which. Take the old entry off with `pippin messages exclude remove`, then hide the right conversation by name or number.",
            doctorCheck: "Messages access",
            shellCommand: "pippin messages exclude list"
        )
    )
}

func checkMessagesAccess() -> DiagnosticCheck {
    let dbPath = MessagesDatabase.defaultDBPath()
    do {
        let db = try MessagesDatabase(dbPath: dbPath)
        let config = try? AIProviderFactory.loadConfigOrThrow()
        return messagesCheck(try? MessagesCommand.hidden(config, in: db))
    } catch let error as MessagesError {
        switch error {
        case .databaseNotFound:
            return DiagnosticCheck(
                name: "Messages access",
                status: .skip,
                detail: "no Messages database (Messages.app never used on this Mac)"
            )
        default:
            return DiagnosticCheck(
                name: "Messages access",
                status: .fail,
                detail: "permission denied",
                remediation: .fullDiskAccess(integration: "Messages", listCommand: "pippin messages list")
            )
        }
    } catch {
        return DiagnosticCheck(
            name: "Messages access",
            status: .fail,
            detail: "permission denied",
            remediation: .fullDiskAccess(integration: "Messages", listCommand: "pippin messages list")
        )
    }
}

func checkVoiceMemosDB() -> DiagnosticCheck {
    let dbPath = VoiceMemosDB.defaultDBPath()
    do {
        _ = try VoiceMemosDB(dbPath: dbPath)
        return DiagnosticCheck(
            name: "Voice Memos access",
            status: .ok,
            detail: "database readable"
        )
    } catch let error as VoiceMemosError {
        switch error {
        case .databaseNotFound:
            return classifyMissingVoiceMemosDB(dbPath)
        case let .unsupportedSchemaVersion(v):
            return DiagnosticCheck(
                name: "Voice Memos access",
                status: .fail,
                detail: "unsupported schema version \(v)",
                remediation: Remediation(
                    humanHint: """
                    The Voice Memos database schema has changed (version \(v)). \
                    This version of pippin may need updating.
                    """,
                    doctorCheck: "Voice Memos access"
                )
            )
        case let .accessDenied(reason):
            return DiagnosticCheck(
                name: "Voice Memos access",
                status: .fail,
                detail: "permission denied (\(reason))",
                remediation: RemediationCatalog.forCategory(.accessDenied)
            )
        default:
            return DiagnosticCheck(
                name: "Voice Memos access",
                status: .fail,
                detail: error.localizedDescription,
                remediation: RemediationCatalog.forCategory(.accessDenied)
            )
        }
    } catch {
        return DiagnosticCheck(
            name: "Voice Memos access",
            status: .fail,
            detail: "permission denied",
            remediation: RemediationCatalog.forCategory(.accessDenied)
        )
    }
}

private func checkCalendarAccess() -> DiagnosticCheck {
    checkEventKitAccess(integration: "Calendar", entity: .event, listCommand: "pippin calendar list")
}

private func checkRemindersAccess() -> DiagnosticCheck {
    checkEventKitAccess(integration: "Reminders", entity: .reminder, listCommand: "pippin reminders list")
}

/// Shared EventKit (Calendar/Reminders) authorization check. Parameterized so
/// the not-determined / denied messaging lives in exactly one place — editing
/// it for one integration can't silently skip the other. (pippin-xzu /simplify)
private func checkEventKitAccess(
    integration: String,
    entity: EKEntityType,
    listCommand: String
) -> DiagnosticCheck {
    let name = "\(integration) access"
    let status = EKEventStore.authorizationStatus(for: entity)
    switch status {
    case .fullAccess, .authorized:
        return DiagnosticCheck(name: name, status: .ok, detail: "granted")
    case .notDetermined:
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "not yet granted — run `pippin permissions` to grant interactively",
            remediation: PrivacyAccess(rawValue: integration).map { .privacyAccess($0) }
        )
    case .denied, .restricted:
        return DiagnosticCheck(
            name: name,
            status: .fail,
            detail: "permission denied",
            remediation: PrivacyAccess(rawValue: integration).map { .privacyAccess($0) }
        )
    default:
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "status: \(status.rawValue) (grant via `\(listCommand)`)"
        )
    }
}

func checkNotesAccess() -> DiagnosticCheck {
    // Fast pre-check: is Notes.app running? Avoids 30s JXA timeout when it's not.
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-x", "Notes"]
    pgrep.standardOutput = Pipe()
    pgrep.standardError = Pipe()
    if let _ = try? pgrep.run() {
        pgrep.waitUntilExit()
        if pgrep.terminationStatus != 0 {
            return DiagnosticCheck(
                name: "Notes automation",
                status: .fail,
                detail: "Notes.app is not running",
                remediation: Remediation(
                    humanHint: "Notes.app is not running. Open it and retry.",
                    doctorCheck: "Notes automation",
                    shellCommand: "open -a Notes && sleep 2"
                )
            )
        }
    }
    // Notes is running (or pgrep not available) — try the bridge
    do {
        _ = try NotesBridge.listFolders()
        return DiagnosticCheck(
            name: "Notes automation",
            status: .ok,
            detail: "granted"
        )
    } catch let error as NotesBridgeError {
        switch error {
        case .timeout:
            return DiagnosticCheck(
                name: "Notes automation",
                status: .fail,
                detail: "Notes.app is not running or timed out",
                remediation: Remediation(
                    humanHint: "Notes.app is not running or the JXA bridge timed out. Open the app and retry.",
                    doctorCheck: "Notes automation",
                    shellCommand: "open -a Notes && sleep 2"
                )
            )
        default:
            let detail = error.localizedDescription
            if detail.contains("not authorized") || detail.contains("AppleEvent") ||
                detail.contains("1002") || detail.contains("TCC") {
                return DiagnosticCheck(
                    name: "Notes automation",
                    status: .fail,
                    detail: "permission denied",
                    remediation: Remediation(
                        humanHint: """
                        Open System Settings > Privacy & Security > Automation
                        Grant Terminal.app (or pippin binary) access to Notes.
                        Then run: pippin notes folders
                        """,
                        doctorCheck: "Notes automation"
                    )
                )
            }
            return DiagnosticCheck(
                name: "Notes automation",
                status: .fail,
                detail: detail,
                remediation: Remediation(
                    humanHint: "Ensure Notes.app is installed and open, then run: pippin notes folders",
                    doctorCheck: "Notes automation",
                    shellCommand: "open -a Notes && sleep 2"
                )
            )
        }
    } catch {
        return DiagnosticCheck(
            name: "Notes automation",
            status: .fail,
            detail: error.localizedDescription,
            remediation: Remediation(
                humanHint: "Ensure Notes.app is installed and open, then run: pippin notes folders",
                doctorCheck: "Notes automation",
                shellCommand: "open -a Notes && sleep 2"
            )
        )
    }
}

private func checkContactsAccess() -> DiagnosticCheck {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    switch status {
    case .authorized:
        return DiagnosticCheck(name: "Contacts access", status: .ok, detail: "granted")
    case .notDetermined:
        return DiagnosticCheck(
            name: "Contacts access",
            status: .skip,
            detail: "not yet granted — run `pippin permissions` to grant interactively",
            remediation: .privacyAccess(.contacts)
        )
    case .denied, .restricted:
        return DiagnosticCheck(
            name: "Contacts access",
            status: .fail,
            detail: "permission denied",
            remediation: .privacyAccess(.contacts)
        )
    default:
        return DiagnosticCheck(
            name: "Contacts access",
            status: .skip,
            detail: "status: \(status.rawValue) (grant on first use of `pippin contacts`)"
        )
    }
}

/// Classify `codesign -dvv` output into a signing-status check. Pure so it can
/// be unit-tested without a real binary. A stable (non-ad-hoc) signature means
/// TCC grants survive rebuilds/upgrades; ad-hoc or unsigned means they reset.
/// (pippin-xzu)
func classifyCodeSigning(_ output: String) -> DiagnosticCheck {
    let isAdhoc = output.contains("adhoc") || output.contains("Signature=adhoc")
    let hasAuthority = output.contains("Authority=")
    if hasAuthority, !isAdhoc {
        let developerID = output.contains("Authority=Developer ID Application")
        return DiagnosticCheck(
            name: "Code signing",
            status: .ok,
            detail: developerID
                ? "Developer ID — TCC grants persist across upgrades"
                : "stable identity — TCC grants persist across upgrades"
        )
    }
    let detail = isAdhoc ? "ad-hoc signed" : "unsigned"
    return DiagnosticCheck(
        name: "Code signing",
        status: .skip,
        detail: "\(detail) — TCC grants reset on rebuild/upgrade",
        remediation: Remediation(
            humanHint: """
            pippin is \(detail), so macOS may drop its permission grants whenever \
            the binary changes (reinstall/upgrade). Reinstall a stably-signed \
            build — `make install` signs with your Developer ID when available — \
            then run `pippin permissions` once. Grants then persist.
            """,
            doctorCheck: "Code signing"
        )
    )
}

func checkCodeSigning() -> DiagnosticCheck {
    guard let path = Bundle.main.executablePath else {
        return DiagnosticCheck(name: "Code signing", status: .skip, detail: "could not locate the pippin binary")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    process.arguments = ["-dvv", path]
    let pipe = Pipe()
    // codesign writes its description to stderr.
    process.standardError = pipe
    process.standardOutput = Pipe()
    guard (try? process.run()) != nil else {
        return DiagnosticCheck(name: "Code signing", status: .skip, detail: "codesign unavailable")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return classifyCodeSigning(String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Installed pippin copies (pippin-yvtv)

/// One installed copy of the pippin binary. macOS TCC keys grants on the
/// binary that actually runs, so two installed copies hold two independent
/// grant sets even when both are signed with the same Developer ID. Observed
/// live on v2.0.0: a Homebrew install and a `make install` copy of the same
/// release held opposite grant sets, and PATH decided which one a command
/// got.
public struct InstalledPippinCopy: Sendable, Equatable {
    /// Resolved (symlink-free) absolute path of the copy.
    public let path: String
    /// Filesystem inode, so a reinstalled copy is distinguishable from the
    /// grant given to its predecessor at the same path.
    public let inode: String
    /// The `Authority=` line from `codesign -dvv` output, "adhoc" for an
    /// ad-hoc signed copy, nil when unsigned or when codesign failed.
    public let signingIdentity: String?

    public init(path: String, inode: String, signingIdentity: String?) {
        self.path = path
        self.inode = inode
        self.signingIdentity = signingIdentity
    }
}

/// True when the copy's signature keeps a stable identity, so its TCC grants
/// survive rebuild/reinstall (mirrors `classifyCodeSigning`).
private func isStablySigned(_ copy: InstalledPippinCopy) -> Bool {
    guard let identity = copy.signingIdentity else { return false }
    return !identity.lowercased().contains("adhoc")
}

/// One line of the row's detail: resolved path, inode, signing identity, and
/// a `running` marker when this is the copy the doctor process is.
private func describeCopy(_ copy: InstalledPippinCopy, runningPath: String?) -> String {
    let identity: String
    switch copy.signingIdentity {
    case let signed? where signed.lowercased().contains("adhoc"):
        identity = "ad-hoc signed"
    case .some:
        identity = "stable identity"
    case .none:
        identity = "unsigned"
    }
    let running = copy.path == runningPath ? ", running" : ""
    return "\(copy.path) (inode \(copy.inode), \(identity)\(running))"
}

/// Classify the installed pippin copies. Pure so it can be unit-tested with
/// fixtures. `runningPath` (the resolved path of the binary this process is)
/// marks the copy the report speaks for. A single copy is `ok` and names it
/// (path + inode) so doctor says which binary it is reporting on. Two or
/// more copies is a `fail`, not a `skip`: each copy holds its own TCC grants,
/// so which one PATH resolves to decides whether a command works, and a
/// report from one copy says nothing about the other. (pippin-yvtv)
func classifyInstalledPippins(_ copies: [InstalledPippinCopy], runningPath: String? = nil) -> DiagnosticCheck {
    let name = "Installed pippins"
    if copies.isEmpty {
        return DiagnosticCheck(name: name, status: .skip, detail: "no pippin binary found on PATH")
    }
    if copies.count == 1 {
        return DiagnosticCheck(
            name: name,
            status: .ok,
            detail: "one copy: \(describeCopy(copies[0], runningPath: runningPath))"
        )
    }
    let listed = copies.map { describeCopy($0, runningPath: runningPath) }.joined(separator: "; ")
    let detail = "\(copies.count) copies, each copy holds its own TCC grants: \(listed)"
    let weakCopies = copies.filter { !isStablySigned($0) }
    let hint: String
    if weakCopies.isEmpty {
        hint = """
        Which grants apply depends on which copy PATH resolves to: a grant on one \
        copy does not cover the other. Run `pippin permissions` once for each \
        copy you use, or remove the extra copy (if a Homebrew copy and the \
        claude-plugins plugin both provide it, prefer one).
        """
    } else {
        hint = """
        \(weakCopies.map(\.path).joined(separator: ", ")): ad-hoc or unsigned, so \
        macOS drops those grants on every reinstall/upgrade. Reinstall a \
        stably-signed build (`make install`), then run `pippin permissions` once \
        for each copy you use. Grants do not transfer between copies: each copy \
        holds its own.
        """
    }
    return DiagnosticCheck(
        name: name,
        status: .fail,
        detail: detail,
        remediation: Remediation(humanHint: hint, doctorCheck: name)
    )
}

/// First `Authority=` line of `codesign -dvv` for a binary, "adhoc" when it is
/// ad-hoc signed, nil when unsigned or when codesign failed. codesign writes
/// its description to stderr.
func codesignAuthority(ofBinaryAt path: String) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    process.arguments = ["-dvv", path]
    let pipe = Pipe()
    process.standardError = pipe
    process.standardOutput = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(data: data, encoding: .utf8) ?? ""
    if let authority = output.split(separator: "\n").first(where: { $0.hasPrefix("Authority=") }) {
        return String(authority)
    }
    return output.contains("adhoc") ? "adhoc" : nil
}

/// Find every installed pippin copy: the running binary, every PATH entry and
/// the well-known install locations, symlinks resolved and deduped. Symlink
/// resolution matters: Homebrew's /opt/homebrew/bin/pippin is a symlink into
/// the Cellar, and the Cellar path is the binary TCC keys on.
func discoverInstalledPippins() -> [InstalledPippinCopy] {
    var candidates: Set<String> = []
    if let running = Bundle.main.executablePath, running.hasSuffix("/pippin") {
        candidates.insert(running)
    }
    let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for dir in pathEnv.split(separator: ":") {
        candidates.insert("\(dir)/pippin")
    }
    candidates.insert(NSHomeDirectory() + "/.local/bin/pippin")
    candidates.insert("/opt/homebrew/bin/pippin")
    candidates.insert("/usr/local/bin/pippin")

    var copies: [InstalledPippinCopy] = []
    var seen: Set<String> = []
    for candidate in candidates.sorted() {
        let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
        guard resolved.hasSuffix("/pippin"), !seen.contains(resolved) else { continue }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              let inode = attributes[.systemFileNumber] as? Int
        else { continue }
        seen.insert(resolved)
        copies.append(
            InstalledPippinCopy(
                path: resolved,
                inode: String(inode),
                signingIdentity: codesignAuthority(ofBinaryAt: resolved)
            )
        )
    }
    return copies
}

func checkInstalledPippins() -> DiagnosticCheck {
    let running = Bundle.main.executablePath.map {
        URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
    }
    return classifyInstalledPippins(discoverInstalledPippins(), runningPath: running)
}

func checkPython3(command: [String] = ["python3", "--version"], timeout: Int = 5) -> DiagnosticCheck {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe // python3 may write to stderr

    guard (try? process.run()) != nil else {
        return classifyPython3Output(exitCode: 1, output: "")
    }

    let deadline = DispatchTime.now() + .seconds(timeout)
    let result = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        process.waitUntilExit()
        result.signal()
    }
    if result.wait(timeout: deadline) == .timedOut {
        process.terminate()
        return DiagnosticCheck(
            name: "Python3",
            status: .fail,
            detail: "did not answer within \(timeout) second\(timeout == 1 ? "" : "s")",
            remediation: Remediation(
                humanHint: "python3 is slow to start, which can happen the first time it runs after a restart. Run `pippin doctor` again.",
                doctorCheck: "Python3"
            )
        )
    }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: data, encoding: .utf8) ?? ""
    return classifyPython3Output(exitCode: process.terminationStatus, output: output)
}

/// The Voice Memos database file is absent. A folder that does not exist or
/// lists fine means Voice Memos has not been used here yet: an optional app,
/// so `skip`, not a failure. A folder that cannot be listed is a blocked read
/// (no Full Disk Access), which still fails.
func classifyMissingVoiceMemosDB(_ dbPath: String) -> DiagnosticCheck {
    let dir = (dbPath as NSString).deletingLastPathComponent
    do {
        _ = try FileManager.default.contentsOfDirectory(atPath: dir)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        // Not used yet; handled below.
    } catch {
        return DiagnosticCheck(
            name: "Voice Memos access",
            status: .fail,
            detail: "permission denied (cannot list \(dir))",
            remediation: RemediationCatalog.forCategory(.accessDenied)
        )
    }
    return DiagnosticCheck(
        name: "Voice Memos access",
        status: .skip,
        detail: "no Voice Memos database yet (Voice Memos has not been used on this Mac)",
        remediation: RemediationCatalog.forCategory(.databaseNotFound)
    )
}

/// mlx-audio is absent. When the user picked it as the transcription backend
/// that is a failure; when it is only the default, transcription is an
/// optional feature they have not set up, so the check is skipped.
func mlxAudioNotFound(configured: Bool) -> DiagnosticCheck {
    DiagnosticCheck(
        name: "mlx-audio",
        status: configured ? .fail : .skip,
        detail: configured
            ? "not found (the configured transcription backend; set ai.transcription.provider to apple or openai to use another)"
            : "not installed (optional: needed only for memos transcribe, summarize and capture)",
        remediation: RemediationCatalog.forCategory(.notAvailable)
    )
}

func checkMLXAudio(configured: Bool = true) -> DiagnosticCheck {
    let pinned = AudioBridge.pinnedMLXAudioVersion
    guard let entry = AudioBridge.resolveSTTEntry() else {
        // mlx_audio itself might still be importable (version skew) — prefer
        // the versionMismatch-shaped hint when we can read a version.
        if let installed = AudioBridge.installedMLXAudioVersion() {
            return DiagnosticCheck(
                name: "mlx-audio",
                status: .fail,
                detail: "installed \(installed), expected \(pinned) (STT entry not resolvable)",
                remediation: Remediation(
                    humanHint: "mlx-audio \(installed) is installed but the expected STT entry point is missing. Reinstall pinned version.",
                    doctorCheck: "mlx-audio",
                    shellCommand: "pipx install 'mlx-audio==\(pinned)' --force"
                )
            )
        }
        return mlxAudioNotFound(configured: configured)
    }

    // Entry resolves — record installed version + run a dry invocation to
    // catch broken installs beyond the version string.
    let installedVersion = AudioBridge.installedMLXAudioVersion() ?? "unknown"
    guard let helpText = runSTTHelp(entry: entry) else {
        return DiagnosticCheck(
            name: "mlx-audio",
            status: .fail,
            detail: "installed \(installedVersion), dry invocation failed",
            remediation: Remediation(
                humanHint: "mlx-audio is installed but `--help` on the STT entry fails. Reinstall the pinned version.",
                doctorCheck: "mlx-audio",
                shellCommand: "pipx install 'mlx-audio==\(pinned)' --force"
            )
        )
    }

    // The `--help` text parsed — assert the flags `buildSTTArgs` will pass are
    // actually advertised by the installed CLI. `--help` returning exit 0 is not
    // enough: mlx-audio 0.4.2 exits 0 on `--help` but a version skew that renames
    // or drops `--audio`/`--output-path` would still fail every real
    // transcription (pippin-xua). Catch the arg-shape mismatch here.
    let missingFlags = sttFlagsMissing(fromHelp: helpText, expected: AudioBridge.expectedSTTFlags(for: entry))
    if !missingFlags.isEmpty {
        let missingList = missingFlags.joined(separator: ", ")
        return DiagnosticCheck(
            name: "mlx-audio",
            status: .fail,
            detail: "installed \(installedVersion), STT CLI does not accept required flag(s): \(missingList)",
            remediation: Remediation(
                humanHint: "The installed mlx-audio STT CLI is missing flag(s) pippin requires (\(missingList)) — `memos transcribe`/`summarize`/`capture` will fail. Reinstall the pinned version.",
                doctorCheck: "mlx-audio",
                shellCommand: "pipx install 'mlx-audio==\(pinned)' --force"
            )
        )
    }

    let detail: String
    if installedVersion == pinned {
        detail = "available, version \(installedVersion) (\(entry.executable.path))"
    } else {
        detail = "available, installed \(installedVersion), pinned \(pinned) (\(entry.executable.path))"
    }
    return DiagnosticCheck(name: "mlx-audio", status: .ok, detail: detail)
}

/// Runs `<entry> --help` with a short timeout. Returns the combined
/// stdout+stderr help text on exit status 0, else nil (broken/unresponsive
/// install). The text is then matched against the flags pippin will pass.
private func runSTTHelp(entry: AudioBridge.STTEntry) -> String? {
    let process = Process()
    process.executableURL = entry.executable
    process.arguments = entry.prefixArgs + ["--help"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe // argparse may print usage to either stream
    do {
        try process.run()
    } catch {
        return nil
    }
    let deadline = DispatchTime.now() + .seconds(10)
    let sem = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        process.waitUntilExit()
        sem.signal()
    }
    if sem.wait(timeout: deadline) == .timedOut {
        process.terminate()
        return nil
    }
    // `--help` output is small (a few KB), well under the pipe buffer, so
    // reading after exit cannot deadlock.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8) ?? ""
}

/// The subset of `expected` flag tokens that do NOT appear in the CLI's
/// `--help` text. Pure (no I/O) so it's unit-testable against a captured help
/// fixture. A flag counts as present only when SOME occurrence ends on a token
/// boundary (space, `=`, `,`, `]`, `)`, `/`, whitespace, or end-of-text) — so
/// `--format` is not satisfied by `--format-version` alone, and a real
/// `--format` elsewhere in the text still counts.
func sttFlagsMissing(fromHelp help: String, expected: [String]) -> [String] {
    let boundary: Set<Character> = [" ", "=", ",", "]", ")", "\n", "\t", "/", "\r"]
    return expected.filter { flag in
        var searchStart = help.startIndex
        while let range = help.range(of: flag, range: searchStart ..< help.endIndex) {
            let after = range.upperBound
            if after == help.endIndex || boundary.contains(help[after]) {
                return false // found a whole-token occurrence → present
            }
            searchStart = range.upperBound
        }
        return true // no whole-token occurrence → missing
    }
}

/// Returns a non-nil DiagnosticCheck when the configured model is not
/// available; nil means the model is present (caller emits the green check).
/// Tags probe + model-name matching are shared with `OllamaProvider`'s
/// model-not-found path (issue #22) — see `OllamaProvider.modelIsAvailable`.
func checkOllamaModel(baseURL: String, configuredModel: String) -> DiagnosticCheck? {
    guard let availableNames = OllamaProvider.fetchAvailableModels(baseURL: baseURL) else {
        // Couldn't probe tags — Ollama is up so don't flag a hard failure.
        return DiagnosticCheck(
            name: "Ollama",
            status: .ok,
            detail: "reachable at \(baseURL) (model presence not verified)"
        )
    }

    if OllamaProvider.modelIsAvailable(configured: configuredModel, available: availableNames) {
        return nil
    }

    let suggestion: String
    if availableNames.isEmpty {
        suggestion = "ollama pull \(configuredModel)"
    } else {
        let sample = availableNames.sorted().prefix(3).joined(separator: ", ")
        suggestion = "ollama pull \(configuredModel)  # or set ai.ollama.model in ~/.config/pippin/config.json (available: \(sample))"
    }
    return DiagnosticCheck(
        name: "Ollama",
        status: .fail,
        detail: "reachable at \(baseURL) but model \(configuredModel) is not pulled — `pippin memos summarize`, `calendar agenda`, `actions extract` will fail",
        remediation: Remediation(
            humanHint: "The configured Ollama model is not pulled. Pull it with the command below, or set a different model under ai.ollama.model in ~/.config/pippin/config.json.",
            doctorCheck: "Ollama",
            shellCommand: suggestion
        )
    )
}

private func checkNodeJS() -> DiagnosticCheck {
    if BrowserBridge.isNodeAvailable() {
        return DiagnosticCheck(name: "Node.js", status: .ok, detail: "found")
    }
    return DiagnosticCheck(
        name: "Node.js",
        status: .skip,
        detail: "not found (optional — required for `pippin browser`)",
        remediation: Remediation(
            humanHint: "Node.js is optional — install it only if you plan to use `pippin browser`.",
            doctorCheck: "Node.js",
            shellCommand: "brew install node"
        )
    )
}

private func checkPlaywright() -> DiagnosticCheck {
    guard BrowserBridge.isNodeAvailable() else {
        return DiagnosticCheck(name: "Playwright", status: .skip, detail: "skipped (Node.js not found)")
    }
    return classifyPlaywright(BrowserBridge.playwrightReadiness())
}

/// Map a Playwright readiness probe to a doctor row (pippin-eru6). Browser is
/// optional, so every not-ready state is a `.skip` whose advice names the
/// missing part: the global module the runtime `require`s, the WebKit browser,
/// or both.
func classifyPlaywright(_ readiness: BrowserBridge.PlaywrightReadiness) -> DiagnosticCheck {
    let name = "Playwright"
    let optional = "Playwright is optional. Install it only if you plan to use `pippin browser`."
    switch readiness {
    case .ready:
        return DiagnosticCheck(name: name, status: .ok, detail: "module resolves, WebKit installed")
    case .moduleMissing:
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "playwright module not resolvable by the browser runtime (optional, required for `pippin browser`)",
            remediation: Remediation(
                humanHint: "\(optional) Install the module globally so pippin's Node runtime can require it, then install its WebKit browser.",
                doctorCheck: name,
                shellCommand: "npm install -g playwright && npx playwright install webkit"
            )
        )
    case .browserMissing:
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "playwright module resolves, but the WebKit browser is not installed (optional, required for `pippin browser`)",
            remediation: Remediation(
                humanHint: "\(optional) The module is installed; install its WebKit browser.",
                doctorCheck: name,
                shellCommand: "npx playwright install webkit"
            )
        )
    case let .probeFailed(reason):
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "readiness probe failed: \(reason) (optional, required for `pippin browser`)",
            remediation: Remediation(
                humanHint: "\(optional) Make sure the module is installed globally and its WebKit browser is installed.",
                doctorCheck: name,
                shellCommand: "npm install -g playwright && npx playwright install webkit"
            )
        )
    }
}

private func checkPippinVersion() -> DiagnosticCheck {
    DiagnosticCheck(
        name: "pippin version",
        status: .ok,
        detail: PippinVersion.version
    )
}

// MARK: - Mail latency probes (opt-in via --latency)

/// Run the three MCP-relevant Mail probes (list/activity/search) and
/// classify by wall-clock latency. Each probe uses a 20s soft timeout
/// inside the bridge (well under the 22s default and the 35-50s hard
/// caps) so the worst case is bounded — a thoroughly broken vault still
/// returns a typed error within ~60s rather than hanging.
public func runMailLatencyProbes() -> [DiagnosticCheck] {
    [
        runMailLatencyProbe(name: "Mail.app ready latency") {
            // Ready-poll only (no mailbox scan) — isolates Mail.app launch/sync
            // time from per-query latency in the probes below.
            try MailBridge.probeReady()
        },
        runMailLatencyProbe(name: "Mail list latency") {
            _ = try MailBridge.listMessages(
                mailbox: "INBOX", unread: false, limit: 1, softTimeoutMs: 20000,
                fastPath: false // probes measure the JXA/Mail.app path, not SQLite
            )
        },
        runMailLatencyProbe(name: "Mail activity latency") {
            let oneHourAgo = Calendar.current.date(byAdding: .hour, value: -1, to: Date())
            _ = try MailBridge.listActivity(
                mailboxes: ["INBOX"], since: oneHourAgo, limit: 1, preview: 0,
                softTimeoutMs: 20000, fastPath: false
            )
        },
        runMailLatencyProbe(name: "Mail search latency") {
            _ = try MailBridge.searchMessages(
                query: "pippin-doctor-probe-no-match-expected", limit: 1,
                softTimeoutMs: 20000, fastPath: false
            )
        },
    ]
}

private func runMailLatencyProbe(name: String, body: () throws -> Void) -> DiagnosticCheck {
    let start = Date()
    do {
        try body()
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return classifyLatency(name: name, ms: ms)
    } catch {
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return DiagnosticCheck(
            name: name,
            status: .fail,
            detail: "errored after \(ms)ms: \(error.localizedDescription)",
            remediation: Remediation(
                humanHint: "The Mail bridge raised an error during the latency probe. Open Mail.app, retry `pippin mail list --limit 1`, and check `pippin doctor` for permissions issues.",
                doctorCheck: name
            )
        )
    }
}

func classifyLatency(name: String, ms: Int) -> DiagnosticCheck {
    // 20s yellow, 55s red — chosen to match the MCP runChild 60s cap with
    // a 5s headroom for the JSON-RPC roundtrip on top of the probe itself.
    if ms >= 55000 {
        return DiagnosticCheck(
            name: name,
            status: .fail,
            detail: "\(ms)ms — exceeds MCP 60s runChild cap; this tool will be SIGKILL'd under MCP",
            remediation: Remediation(
                humanHint: "Mail bridge is too slow for MCP use. Narrow the call (--account, --mailbox, --limit) or investigate Mail.app sync state. Consider quitting and reopening Mail.app.",
                doctorCheck: name,
                shellCommand: "killall Mail && open -a Mail"
            )
        )
    }
    if ms >= 20000 {
        return DiagnosticCheck(
            name: name,
            status: .skip,
            detail: "warning: \(ms)ms — slow; narrow scope for reliable MCP use",
            remediation: Remediation(
                humanHint: "This probe took longer than the 22s soft cap most callers use. Mail.app may be syncing. Re-run after sync completes.",
                doctorCheck: name
            )
        )
    }
    return DiagnosticCheck(name: name, status: .ok, detail: "\(ms)ms")
}
