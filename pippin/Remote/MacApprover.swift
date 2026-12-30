import Foundation

/// Asks the person at this Mac to type the code the sign-in page shows. Only
/// whoever is looking at that browser page knows the code, so a sign-in a
/// stranger started cannot be approved by a habitual click. Client-supplied
/// text reaches AppleScript only as an argv item, never inside the script.
enum MacApprover {
    static let live: RemoteHandler.Approver = { prompt in
        await detachBlocking { ask(prompt) }
    }

    static func message(_ prompt: ApprovalPrompt) -> String {
        let access = prompt.allowsWrites ? "read and change" : "read (not change)"
        let returns = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(prompt.redirectHost)
            ? "It returns to an app on the computer where the sign-in started, not to a website."
            : "It returns to \(prompt.redirectHost)."
        return """
        A sign-in as \(prompt.clientName) (\(prompt.clientHost)) wants to \(access) your Mail, Calendar, Reminders, Contacts, Notes, Messages and Voice Memos through pippin. \(returns)

        If you started it, type the code your browser shows. If you did not, click Deny.
        """
    }

    /// Deny is the cancel button, so it arrives as error -128 and reads as a
    /// refusal. Any other error means the dialog never reached the person
    /// (for example -1713 under a background launch), and its number goes
    /// back to Swift so it is not mistaken for Deny.
    private static let script = """
    on run argv
        try
            set answer to display dialog (item 1 of argv) with title "pippin: allow remote access?" default answer "" buttons {"Deny", "Connect"} default button "Connect" cancel button "Deny" with icon caution giving up after 170
            if gave up of answer then return ""
            return "code:" & (text returned of answer)
        on error errorMessage number errorNumber
            if errorNumber is -128 then return ""
            return "error:" & errorNumber
        end try
    end run
    """

    private static func ask(_ prompt: ApprovalPrompt) -> ApprovalAnswer {
        if let reason = DialogGuard.refusal() { return .unavailable(reason) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, message(prompt)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unavailable("could not start osascript") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return answer(scriptOutput: String(decoding: data, as: UTF8.self), exitStatus: process.terminationStatus)
    }

    /// Maps what the script printed to the person's answer. Pure, so the
    /// "dialog could not show" case is unit-tested without a dialog.
    static func answer(scriptOutput: String, exitStatus: Int32) -> ApprovalAnswer {
        let out = scriptOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasPrefix("code:") { return .typed(String(out.dropFirst(5))) }
        if out.hasPrefix("error:") {
            return .unavailable(describe(Int(out.dropFirst(6)) ?? 0))
        }
        if exitStatus != 0 { return .unavailable("osascript exited with status \(exitStatus)") }
        return .declined
    }

    static func describe(_ errorNumber: Int) -> String {
        switch errorNumber {
        case -1713: return "no user interaction allowed (-1713)"
        case -1712: return "the dialog timed out (-1712)"
        case -1743: return "not allowed to show a dialog (-1743)"
        default: return "AppleScript error \(errorNumber)"
        }
    }
}
