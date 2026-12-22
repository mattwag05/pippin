import Foundation

extension MailBridge {
    // MARK: - Process Runner

    /// `sending` marks a script that delivers mail. A timeout there cannot say
    /// whether delivery happened, so the runner must not re-run it (a nil
    /// `appName` disables its relaunch-and-retry) and the failure is not retryable.
    /// `timeoutHint` rides the timeout error: the narrowing flags the calling
    /// command actually accepts (pippin-cmwj).
    static func runScript(
        _ script: String,
        timeoutSeconds: Int = 10,
        sending: Bool = false,
        idempotent: Bool = false,
        timeoutHint: String? = nil
    ) throws -> String {
        do {
            return try ScriptRunner.run(
                script,
                timeoutSeconds: timeoutSeconds,
                appName: sending ? nil : "Mail",
                idempotent: idempotent && !sending,
                automationBundleID: "com.apple.mail"
            )
        } catch ScriptRunnerError.automationDenied {
            throw MailBridgeError.accessDenied
        } catch ScriptRunnerError.timeout {
            if sending { throw MailBridgeError.sendOutcomeUnknown }
            guard idempotent else { throw ScriptRunnerError.outcomeUnknown(app: "Mail") }
            throw MailBridgeError.timeout(hint: timeoutHint)
        } catch let ScriptRunnerError.nonZeroExit(msg) {
            throw mapScriptFailure(msg)
        } catch let ScriptRunnerError.stderrOnSuccess(msg) {
            throw MailBridgeError.scriptFailed(msg)
        } catch let ScriptRunnerError.launchFailed(msg) {
            throw MailBridgeError.scriptFailed("osascript launch failed: \(msg)")
        }
    }

    /// Map a JXA script failure to a typed error. The scripts signal
    /// message-not-found as `MAILBRIDGE_ERR_MSG_NOT_FOUND` (move/attachments/
    /// mark's per-mailbox guard), `MAILBRIDGE_ERR_NOT_FOUND` (mark's outer
    /// guard), or `Message not found` (read script); osascript wraps them as
    /// `execution error: Error: Error: <msg> (-2700)`. Detecting the signature
    /// here gives every call site `message_not_found` (exit 3) instead of the
    /// generic `script_failed` (exit 5) with a raw JXA dump.
    /// `MAILBRIDGE_ERR_TARGET_NOT_FOUND` / `_ACCT_NOT_FOUND` are different
    /// resources and stay `scriptFailed` here: this has no account name to
    /// report. `runSendScript`, which knows the `--from` name, types the
    /// account one.
    static func mapScriptFailure(_ msg: String) -> MailBridgeError {
        if msg.contains("MAILBRIDGE_ERR_IDENTITY_MISMATCH") { return .messageIdentityMismatch }
        let notFoundSignatures = ["MAILBRIDGE_ERR_MSG_NOT_FOUND", "MAILBRIDGE_ERR_NOT_FOUND", "Message not found"]
        if notFoundSignatures.contains(where: msg.contains) {
            return .messageNotFound(msg)
        }
        return .scriptFailed(msg)
    }

    /// Runs a send, reply or forward script. The script refuses an unknown
    /// `--from` before any message exists; that refusal comes back as a typed
    /// `accountNotFound` naming the real accounts (`account_not_found`, exit 3),
    /// not a raw `script_failed` dump (pippin-ce2x).
    static func runSendScript(_ script: String, from accountName: String?, dryRun: Bool) throws -> BridgeActionResult {
        do {
            let json = try runScript(script, timeoutSeconds: 45, sending: !dryRun)
            return try decode(BridgeActionResult.self, from: json)
        } catch {
            throw unknownSenderError(error, from: accountName) {
                (try? fetchAccountRecords().map(\.name)) ?? []
            }
        }
    }

    /// Pure core of `runSendScript`'s mapping (unit-testable without Mail.app).
    /// `availableNames` runs only when the script refused the account.
    static func unknownSenderError(
        _ error: Error, from accountName: String?, availableNames: () -> [String]
    ) -> Error {
        guard let accountName,
              case let MailBridgeError.scriptFailed(msg) = error,
              msg.contains("MAILBRIDGE_ERR_ACCT_NOT_FOUND")
        else { return error }
        return MailBridgeError.accountNotFound(accountName, available: availableNames())
    }

    // MARK: - Decoder

    static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        try decodeScriptJSON(type, from: json, makeError: MailBridgeError.decodingFailed)
    }
}
