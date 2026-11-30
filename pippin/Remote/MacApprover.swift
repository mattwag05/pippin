import Foundation

/// Asks the person at this Mac to approve a remote sign-in with a native
/// dialog. Client-supplied text reaches AppleScript only as an argv item,
/// never inside the script source.
enum MacApprover {
    static let live: RemoteHandler.Approver = { prompt in
        await detachBlocking { ask(prompt) }
    }

    static func message(_ prompt: ApprovalPrompt) -> String {
        let access = prompt.allowsWrites ? "read and change" : "read (not change)"
        return """
        \(prompt.clientName) (\(prompt.clientHost)) wants to \(access) your Mail, Calendar, Reminders, Contacts, Notes, Messages and Voice Memos through pippin.

        Code: \(prompt.pairingCode)

        Allow only if you just started this sign-in and your browser shows the same code. It returns to \(prompt.redirectHost).
        """
    }

    private static let script = """
    on run argv
        try
            set answer to display dialog (item 1 of argv) with title "pippin: allow remote access?" buttons {"Deny", "Allow"} default button "Deny" cancel button "Deny" with icon caution giving up after 170
            if gave up of answer then return "deny"
            if button returned of answer is "Allow" then return "allow"
        end try
        return "deny"
    end run
    """

    private static func ask(_ prompt: ApprovalPrompt) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, message(prompt)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let allowed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "allow"
        MCPStdioWriter.log("remote sign-in from \(prompt.clientHost): \(allowed ? "allowed" : "denied")")
        return allowed
    }
}
