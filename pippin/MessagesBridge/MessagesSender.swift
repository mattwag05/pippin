import Foundation

public enum MessagesSendError: LocalizedError, Sendable {
    case timeout
    case scriptFailed(String)
    case phiFiltered([String])
    case recipientNotAllowed(String)
    case autonomousNotAuthorized
    case accessDenied
    /// macOS is asking the person at the Mac, so nothing was sent.
    case waitingForMac
    /// Messages tried and says it did not go out.
    case notDelivered
    case partOfName(String, String)
    /// Not all of Contacts was read in time.
    case contactsUnread
    case outsideLimits(String)
    /// The attempt line could not be written, so the send was not started.
    case auditLogUnavailable(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return "Messages did not say whether this text went out, so it may or may not have been delivered. Check the conversation before sending again."
        case let .scriptFailed(msg):
            return "Messages send failed: \(msg)"
        case let .phiFiltered(cats):
            return "Refusing to send — body matched guardrails: \(cats.joined(separator: ", "))"
        case let .recipientNotAllowed(who):
            return "Recipient not in autonomous allowlist: \(who)"
        case .autonomousNotAuthorized:
            return "Autonomous send requires PIPPIN_AUTONOMOUS_MESSAGES=1 and --autonomous flag."
        case .accessDenied:
            return "Nothing was sent: macOS does not let Pippin control Messages."
        case .waitingForMac:
            return "Nothing was sent yet: macOS is asking on this Mac's screen whether Pippin may control Messages."
        case .notDelivered:
            return "Messages could not deliver this text. The number may not use iMessage, or this Mac may be offline or signed out of Messages."
        case let .partOfName(typed, whole):
            return "\"\(typed)\" is part of a name. To send a text, give the whole name: \"\(whole)\"."
        case .contactsUnread:
            return "Nothing was sent: Pippin has not finished reading Contacts, so it cannot tell whether two people have this name."
        case let .outsideLimits(who):
            return "Nothing was sent: \(who) is not among the conversations the user shares with this caller."
        case let .auditLogUnavailable(path, detail):
            return "Nothing was sent: the Messages audit log at \(path) could not be written (\(detail))."
        }
    }
}

extension MessagesSendError: RemediableError {
    public var agentCode: String {
        switch self {
        // Not `timeout`: that code is retryable, and a retry here could deliver twice.
        case .timeout: return "send_outcome_unknown"
        case .scriptFailed: return "script_failed"
        case .phiFiltered: return "phi_filtered"
        case .recipientNotAllowed: return "recipient_not_allowed"
        case .autonomousNotAuthorized: return "autonomous_not_authorized"
        case .accessDenied: return "access_denied"
        case .waitingForMac: return "waiting_for_user"
        case .notDelivered: return "not_delivered"
        case .partOfName: return "ambiguous_conversation"
        // Nothing was sent, so this one may be tried again.
        case .contactsUnread: return "timeout"
        case .outsideLimits: return "recipient_not_allowed"
        case .auditLogUnavailable: return "audit_log_unavailable"
        }
    }

    public var nextStep: NextStep {
        switch self {
        case .timeout: return .call(tool: "messages_list", argv: ["messages", "list"])
        case .scriptFailed: return .call(tool: "doctor", argv: ["doctor"])
        case .phiFiltered: return .none
        case .recipientNotAllowed:
            return .human("Add this recipient to messages.autonomousAllowlist in pippin's config if autonomous sends to it are intended.")
        case .autonomousNotAuthorized:
            return .human("Set PIPPIN_AUTONOMOUS_MESSAGES=1 in the environment that runs pippin if autonomous sending is intended.")
        case .accessDenied:
            return .human("In System Settings, open Privacy & Security, then Automation, and turn on Messages below pippin. Then send again.")
        case .waitingForMac:
            return .human("Click Allow on this Mac's screen, then send again.")
        case .notDelivered:
            return .human("Open Messages on this Mac and look at the conversation.")
        case .partOfName: return .call(tool: "messages_list", argv: ["messages", "list"])
        case .contactsUnread: return .retry(after: 2)
        case .outsideLimits:
            return .human("If the user wants this, they name the conversation for this caller on the Mac: `\(MessagesVisibility.opensEveryChat())` opens every one.")
        case let .auditLogUnavailable(path, _):
            return .human("Make \(path) and its folder writable by the user running pippin, then send again. pippin does not send a message it cannot log.")
        }
    }

    public var remediation: Remediation? {
        switch self {
        case .accessDenied: return .automationAccess(app: "Messages", trigger: "pippin messages send")
        default: return nil
        }
    }
}

/// Hands a text to the Messages app with AppleScript, then reads Messages' own
/// record of it. Who may send, and to whom, is settled by the callers.
public enum MessagesSender {
    public struct SendResult: Sendable, Equatable {
        /// Messages says it was sent. False means it was handed over and has not said yet.
        public let delivered: Bool
        public let detail: String
    }

    static let bundleID = "com.apple.MobileSMS"

    typealias Runner = @Sendable (_ script: String, _ timeout: Int) throws -> String

    static let live: Runner = { script, timeout in
        // No appName: the relaunch-and-retry would re-run a send that may
        // already have gone out.
        try ScriptRunner.run(script, language: "AppleScript", timeoutSeconds: timeout, automationBundleID: bundleID)
    }

    /// Runs the script once. Never retried: a second run could send twice.
    static func send(to recipient: TextRecipient, body: String, timeoutSeconds: Int = 15, runner: Runner = live) throws -> SendResult {
        do {
            guard try runner(buildScript(to: recipient, body: body), timeoutSeconds) != unsure else { throw MessagesSendError.timeout }
            return SendResult(delivered: false, detail: "handed to Messages")
        } catch ScriptRunnerError.automationDenied {
            throw MessagesSendError.accessDenied
        } catch ScriptRunnerError.timeout {
            throw MessagesSendError.timeout
        } catch ScriptRunnerError.crashed {
            throw MessagesSendError.timeout
        } catch let ScriptRunnerError.nonZeroExit(msg) {
            throw MessagesSendError.scriptFailed(msg)
        } catch let ScriptRunnerError.stderrOnSuccess(msg) {
            throw MessagesSendError.scriptFailed(msg)
        } catch let ScriptRunnerError.launchFailed(msg) {
            throw MessagesSendError.scriptFailed("osascript launch failed: \(msg)")
        }
    }

    /// Sends and waits a moment for Messages to say what became of it.
    static func sendAndCheck(
        to recipient: TextRecipient, body: String, database: MessagesDatabase, runner: Runner = live, patience: Double = 8,
        wait: () -> Void = { Thread.sleep(forTimeInterval: 0.25) }
    ) throws -> SendResult {
        let (before, started) = try (database.lastMessage(), Date())
        // After a timeout Messages' own record can still say what happened.
        var doubt: MessagesSendError?
        do { _ = try send(to: recipient, body: body, runner: runner) } catch MessagesSendError.timeout { doubt = .timeout }
        let deadline = Date().addingTimeInterval(patience)
        repeat {
            switch try? database.state(of: body, to: recipient, after: before, since: started) {
            case .sent: return SendResult(delivered: true, detail: "sent")
            case .failed: throw MessagesSendError.notDelivered
            default: wait()
            }
        } while Date() < deadline
        if let doubt { throw doubt }
        return SendResult(delivered: false, detail: "handed to Messages, which has not said yet that it was sent. Check the conversation before sending it again")
    }

    /// What the script answers when `send` itself failed: the text may be out.
    static let unsure = "unsure"

    /// Finds the conversation first, so that an error up to there means nothing
    /// was sent. Then one `send`. A one-to-one conversation Messages does not find
    /// by its id is written to by its number or address, but only over iMessage,
    /// which is what the owner was shown; never one that goes by SMS.
    static func buildScript(to recipient: TextRecipient, body: String) -> String {
        let bySMS = ["SMS;", "RCS;"].contains { recipient.chat?.hasPrefix($0) == true }
        return """
        set theBody to \(quoted(body))
        set theChat to \(quoted(recipient.chat ?? ""))
        set theHandle to \(quoted(bySMS ? "" : recipient.handle ?? ""))
        tell application "Messages"
            set theTarget to missing value
            if theChat is not "" then
                try
                    get id of chat id theChat
                    set theTarget to chat id theChat
                on error theError number theNumber
                    if theNumber is not -1728 then error theError number theNumber
                end try
            end if
            if theTarget is missing value then
                if theHandle is "" then error "Messages has no such conversation"
                try
                    set theAccount to first account whose service type is iMessage and enabled is true
                on error number -1719
                    error "Messages is not signed in to iMessage on this Mac"
                end try
                set theTarget to participant theHandle of theAccount
            end if
            try
                send theBody to theTarget
            on error
                return "\(unsure)"
            end try
        end tell
        return "ok"
        """
    }

    /// An AppleScript string. Line breaks and every other character stand as they are.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// macOS asks once whether Pippin may control Messages. Asking before the
    /// script runs keeps a waiting question from looking like a send that may
    /// have happened. The question is on this Mac's screen, like Pippin's window.
    static func askForMessages(
        patience: Double = 30, refusal: () -> String? = { DialogGuard.refusal() }, open: () -> Void = { ScriptRunner.defaultAppLauncher("Messages") },
        status: @escaping @Sendable (Bool) -> OSStatus = { AutomationPermission.rawStatus(bundleID: bundleID, askUserIfNeeded: $0) }
    ) throws {
        guard refusal() == nil else { return }
        guard AutomationPermission.decision(for: status(false)) == .deny || status(false) == OSStatus(procNotFound) else { return }
        open()
        _ = runConcurrentlyWithBudget(budgetMs: Int(patience * 1000), [{ _ = status(true) }])
        switch status(false) {
        case OSStatus(errAEEventWouldRequireUserConsent): throw MessagesSendError.waitingForMac
        case OSStatus(errAEEventNotPermitted): throw MessagesSendError.accessDenied
        default: return
        }
    }
}
