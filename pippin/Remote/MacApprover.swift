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

    private static let script = """
    on run argv
        try
            set answer to display dialog (item 1 of argv) with title "pippin: allow remote access?" default answer "" buttons {"Deny", "Connect"} default button "Connect" cancel button "Deny" with icon caution giving up after 170
            if gave up of answer then return ""
            return "code:" & (text returned of answer)
        end try
        return ""
    end run
    """

    /// The text typed into the dialog, or nil for Deny or timeout.
    private static func ask(_ prompt: ApprovalPrompt) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, message(prompt)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return out.hasPrefix("code:") ? String(out.dropFirst(5)) : nil
    }
}
