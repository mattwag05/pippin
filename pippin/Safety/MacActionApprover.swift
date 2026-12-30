import Foundation

/// Asks the person at this Mac to allow one action, in a dialog of its own.
/// Deny is the default button and the Escape key, and doing nothing refuses.
/// There is no setting, argument or environment variable that answers for them.
enum MacActionApprover {
    static let dialogSeconds = 170
    /// Longest body shown in the dialog itself; the rest is one click away.
    static let bodyPreviewLength = 700

    static let live: ActionApprover = { request in
        await ask(request)
    }

    private static let allow = "Allow Once"
    private static let showAll = "Show Full Text"

    /// The request's text reaches AppleScript only as argv items.
    private static let script = """
    on run argv
        set theButtons to {}
        repeat with i from 3 to count of argv
            set end of theButtons to item i of argv
        end repeat
        try
            set answer to display dialog (item 1 of argv) with title "Pippin: allow this?" buttons theButtons default button "Deny" cancel button "Deny" with icon caution giving up after (item 2 of argv as integer)
            if gave up of answer then return "timeout"
            return "button:" & (button returned of answer)
        on error errorMessage number errorNumber
            if errorNumber is -128 then return "button:Deny"
            return "error:" & errorNumber
        end try
    end run
    """

    // MARK: - Text

    /// One line of someone else's text: no control, invisible or
    /// direction-changing characters, whitespace folded, long text cut in the
    /// middle with a count so nothing disappears without a word.
    static func oneLine(_ text: String, limit: Int = 300) -> String {
        shorten(visible(text).split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: limit)
    }

    /// Keeps newlines; replaces every other invisible character with a mark.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" || scalar == "\t": out.append(scalar)
            case .lineSeparator, .paragraphSeparator: out.append("\n")
            case .control, .format, .surrogate, .privateUse, .unassigned: out.append("\u{FFFD}")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    static func shorten(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = limit * 2 / 3
        let tail = limit - head
        return "\(text.prefix(head)) [... \(text.count - limit) characters not shown ...] \(text.suffix(tail))"
    }

    /// Facts first, then the body quoted line by line, so text written by the
    /// caller cannot pass for something Pippin says.
    static func message(_ request: ActionApprovalRequest) -> String {
        var lines = ["\(oneLine(request.caller.displayName, limit: 120)) wants to \(request.action).", ""]
        lines += request.facts.prefix(24).map { "\(oneLine($0.label, limit: 40)): \(oneLine($0.value))" }
        if request.facts.count > 24 { lines.append("... and \(request.facts.count - 24) more details") }
        if let body = request.body, !body.isEmpty {
            let shown = shorten(visible(body), limit: bodyPreviewLength)
            var quoted = shown.split(separator: "\n", omittingEmptySubsequences: false).map { "|  \($0)" }
            if quoted.count > 14 { quoted = quoted.prefix(12) + ["|  [... \(quoted.count - 12) more lines ...]"] }
            lines += ["", "Text (\(body.count) characters):"] + quoted
        }
        lines += ["", "Allow it only if you asked for exactly this. It is refused if you do nothing."]
        return lines.joined(separator: "\n")
    }

    /// True when `message` had to leave part of the request out.
    static func isShortened(_ request: ActionApprovalRequest) -> Bool {
        let body = request.body ?? ""
        return body.count > bodyPreviewLength || body.split(separator: "\n", omittingEmptySubsequences: false).count > 14
            || request.facts.count > 24 || request.facts.contains { $0.value.count > 300 }
    }

    /// The whole request as plain text, for the "Show Full Text" window.
    static func fullText(_ request: ActionApprovalRequest) -> String {
        var lines = ["\(oneLine(request.caller.displayName, limit: 120)) wants to \(request.action).", ""]
        lines += request.facts.map { "\(oneLine($0.label, limit: 40)): \(visible($0.value))" }
        if let body = request.body { lines += ["", "Text (\(body.count) characters):", "", visible(body)] }
        lines += ["", "This is a copy for reading. Answer in Pippin's dialog."]
        return lines.joined(separator: "\n")
    }

    /// Maps what the script printed to an answer. Anything unexpected is not a yes.
    static func decision(scriptOutput: String, exitStatus: Int32) -> ActionDecision {
        let out = scriptOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if out == "button:\(allow)", exitStatus == 0 { return .approved }
        if out == "timeout" { return .timedOut }
        if out.hasPrefix("error:") { return .unavailable(MacApprover.describe(Int(out.dropFirst(6)) ?? 0)) }
        if out.hasPrefix("button:") { return .denied }
        return .unavailable("osascript exited with status \(exitStatus)")
    }

    // MARK: - Dialog

    private static func ask(_ request: ActionApprovalRequest) async -> ActionDecision {
        if let reason = DialogGuard.refusal() { return .unavailable(reason) }
        let deadline = Date().addingTimeInterval(TimeInterval(dialogSeconds))
        let shortened = isShortened(request)
        var opened: String?
        defer { if let opened { try? FileManager.default.removeItem(atPath: opened) } }
        while true {
            let left = Int(deadline.timeIntervalSinceNow)
            guard left > 0, !Task.isCancelled else { return .timedOut }
            let buttons = (shortened ? [showAll] : []) + ["Deny", allow]
            let result = await run([message(request), String(left)] + buttons)
            if result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "button:\(showAll)" {
                if opened == nil { opened = openCopy(fullText(request)) }
                continue
            }
            return decision(scriptOutput: result.output, exitStatus: result.status)
        }
    }

    /// Writes a private, temporary copy and opens it in TextEdit.
    private static func openCopy(_ text: String) -> String? {
        let path = NSTemporaryDirectory() + "pippin-approval-\(UUID().uuidString).txt"
        guard (try? PrivateFile.writeAtomically(Data(text.utf8), to: path)) != nil else { return nil }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-e", path]
        try? open.run()
        return path
    }

    private static func run(_ arguments: [String]) async -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return ("", 127) }
        let running = RunningProcess(process)
        return await withTaskCancellationHandler {
            await detachBlocking {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                running.process.waitUntilExit()
                return (String(decoding: data, as: UTF8.self), running.process.terminationStatus)
            }
        } onCancel: {
            running.process.terminate()
        }
    }

    /// `Process` is not Sendable; `terminate` is safe to call from another thread.
    private final class RunningProcess: @unchecked Sendable {
        let process: Process
        init(_ process: Process) {
            self.process = process
        }
    }
}
