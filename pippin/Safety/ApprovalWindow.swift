import AppKit
import ArgumentParser
import Foundation

/// A window on this Mac's screen in which the owner answers when the agent's
/// own app cannot show Pippin's question. It opens in a process of its own,
/// `pippin approval-window`, because the server has no user interface.
///
/// There is no setting, argument or variable that answers for the person.
/// Deny is Escape, the window's close and what happens if nobody does anything.
enum ApprovalWindow {
    /// What the window's process reads from its standard input.
    struct Question: Codable, Equatable {
        var title: String
        /// All of it, in a box that scrolls. Nothing is cut without a word.
        var text: String
        /// The words of the Always allow button's note, or nil where Pippin asks every time.
        var always: String?
        /// The bundle id of the app that asks, for its icon.
        var app: String?
        var seconds: Double = ApprovalWindow.seconds
    }

    typealias Ask = @Sendable (Question) async -> ActionDecision

    /// Below the three minutes after which apps give a call up.
    static let seconds: Double = 170

    static func question(_ request: ActionApprovalRequest, always action: AlwaysAllow.Action?, list: [String]? = nil) -> Question {
        let who = ApprovalCard.oneLine(request.caller.displayName, limit: 120)
        let text = list.map { $0.joined(separator: "\n\n") } ?? ApprovalCard.details(request).joined(separator: "\n")
        return Question(title: "\(who) wants to \(request.action)", text: text, always: action.map { note($0, for: request.caller) }, app: request.caller.app?.id)
    }

    /// What Always allow would mean, in the owner's words.
    static func note(_ action: AlwaysAllow.Action, for caller: CallerIdentity) -> String {
        let name = ApprovalCard.oneLine(caller.shortName, limit: 80)
        let whose = switch (caller.id == CallerIdentity.local.id, caller.app) {
        case (true, .some): " That covers every agent in \(name)."
        case (true, nil): " Pippin cannot tell which app this is, so that covers every app it cannot name."
        default: ""
        }
        return "Always allow means \(name) may \(action.phrase), without asking, until you turn that off.\(whose) To turn it off, ask an agent on this Mac to show Pippin's switches."
    }

    static func decision(_ output: String, status: Int32) -> ActionDecision {
        let out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0 else { return .unavailable("the window could not open") }
        switch out {
        case "once": return .approved
        case "always": return .approvedAlways
        case "deny": return .denied
        case "timeout": return .timedOut
        case "busy": return .busy
        default: return .unavailable(out.hasPrefix("unavailable:") ? String(out.dropFirst(12)) : "the window gave no answer")
        }
    }

    static let live: Ask = { question in
        if let reason = DialogGuard.refusal() { return .unavailable(reason) }
        if let reason = screenIsAway() { return .unavailable(reason) }
        guard let input = try? JSONEncoder().encode(question) else { return .unavailable("the window could not open") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: MCPServerRuntime.resolvePippinPath())
        process.arguments = ["approval-window"]
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unavailable("the window could not open") }
        let running = Running(process)
        // The window closes by itself first. This is for one that hangs, and for a Mac that slept meanwhile.
        let started = ContinuousClock.now
        let limit = Duration.seconds(seconds + 15)
        let giveUp = Task {
            try await Task.sleep(for: limit)
            running.stop()
        }
        defer { giveUp.cancel() }
        let answer = await withTaskCancellationHandler {
            await detachBlocking {
                // More than a pipe holds would block until the window's process reads it, which it does first.
                // One that is gone by then must not take this process with it.
                signal(SIGPIPE, SIG_IGN)
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                running.process.waitUntilExit()
                return decision(String(decoding: output, as: UTF8.self), status: running.process.terminationStatus)
            }
        } onCancel: {
            running.stop()
        }
        return ContinuousClock.now - started < limit ? answer : .timedOut
    }

    /// `Process` is not Sendable; stopping it is safe from another thread.
    private final class Running: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }

        func stop() {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    // MARK: - One window at a time, whichever server or app it is for

    /// Holds the lock, and when the owner last closed the switches without saving.
    static var lockPath: String { AlwaysAllow().path + ".window" }

    /// Takes the screen for as long as this process lives, or says another window has it.
    static func takeScreen() -> Bool {
        try? PrivateFile.ensureDirectory((lockPath as NSString).deletingLastPathComponent)
        let lock = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        return lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0
    }

    static func screenIsTaken() -> Bool {
        let lock = open(lockPath, O_RDWR | O_CLOEXEC)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        return flock(lock, LOCK_EX | LOCK_NB) != 0
    }

    /// Why nobody would see a window now, or nil.
    static func screenIsAway(_ session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) -> String? {
        guard let session, session["kCGSSessionOnConsoleKey"] as? Bool == true else { return "nobody is logged in at this Mac's screen" }
        return session["CGSSessionScreenIsLocked"] as? Bool == true ? "this Mac's screen is locked" : nil
    }
}

/// The window's own process. Hidden from help: people meet it only as a window.
public struct ApprovalWindowCommand: ParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "approval-window", abstract: "Show Pippin's question in a window (used by the MCP server).", shouldDisplay: false
    )

    @Flag(help: "Show the switches of what Pippin no longer asks about.")
    var switches = false

    public init() {}

    public func run() throws {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if let reason = DialogGuard.refusal() ?? ApprovalWindow.screenIsAway() {
            print("unavailable:" + reason)
            return
        }
        guard ApprovalWindow.takeScreen() else {
            print("busy")
            return
        }
        if switches {
            let sheet = try JSONDecoder().decode(SwitchSheet.self, from: input)
            MainActor.assumeIsolated { SwitchWindow.run(sheet) }
            return
        }
        let question = try JSONDecoder().decode(ApprovalWindow.Question.self, from: input)
        print(MainActor.assumeIsolated { QuestionWindow.run(question) })
    }
}

/// What both windows share: an alert that comes to the front, whose allowing
/// buttons wait a second, so a key or click meant for another window does not
/// land on them.
@MainActor
enum PippinAlert {
    static func make(title: String, note: String) -> NSAlert {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = note
        alert.window.title = "Pippin"
        // Without this a program with no bundle shows the icon of its folder.
        alert.icon = NSImage(named: NSImage.cautionName)
        alert.window.level = .modalPanel
        alert.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return alert
    }

    /// Runs the alert and returns the index of the button pressed, or nil when time ran out.
    static func run(_ alert: NSAlert, holding buttons: [NSButton], seconds: Double) -> Int? {
        buttons.forEach { $0.isEnabled = false }
        // The main queue is busy with this call, so only timers in the modal loop fire.
        let release = Timer(timeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { buttons.forEach { $0.isEnabled = true } } }
        let giveUp = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { NSApplication.shared.abortModal() } }
        // A server that has gone cannot act on an answer.
        let orphan = Timer(timeInterval: 1, repeats: true) { _ in if getppid() == 1, seconds <= ApprovalWindow.seconds { exit(3) } }
        for timer in [release, giveUp, orphan] { RunLoop.main.add(timer, forMode: .modalPanel) }
        defer { for timer in [release, giveUp, orphan] { timer.invalidate() } }
        NSApplication.shared.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        guard answer != .abort else { return nil }
        return answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private static let tallest: CGFloat = 260

    /// Text in a box that scrolls and cannot be changed, and whether some of it is out of sight.
    static func box(_ text: String, width: CGFloat = 440) -> (view: NSView, scrolls: Bool) {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return (scroll, true) }
        view.isEditable = false
        view.isRichText = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.string = text
        // A line that wraps stays indented, so no part of a quoted text can pass for a line of Pippin's.
        let style = NSMutableParagraphStyle()
        style.headIndent = 14
        view.textStorage?.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: (text as NSString).length))
        let needed = (text as NSString).boundingRect(
            with: NSSize(width: width - 40, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .paragraphStyle: style]
        ).height + 20
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: min(max(needed, 48), tallest))
        scroll.borderType = .bezelBorder
        scroll.autohidesScrollers = true
        return (scroll, needed > tallest)
    }
}

@MainActor
private enum QuestionWindow {
    static func run(_ question: ApprovalWindow.Question) -> String {
        let box = PippinAlert.box(question.text)
        let alert = PippinAlert.make(
            title: question.title,
            note: "Allow it only if you asked for exactly this. If you do nothing, it is not done."
                + (box.scrolls ? " Scroll the box to read all of it." : "") + (question.always.map { "\n\n" + $0 } ?? "")
        )
        alert.accessoryView = box.view
        if let app = question.app.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) {
            alert.icon = NSWorkspace.shared.icon(forFile: app.path)
        }
        let deny = alert.addButton(withTitle: "Deny")
        // Return must not deny or allow anything by accident; Escape denies.
        deny.keyEquivalent = "\u{1b}"
        var allowing = [alert.addButton(withTitle: "Allow once")]
        if question.always != nil { allowing.append(alert.addButton(withTitle: "Always allow")) }
        switch PippinAlert.run(alert, holding: allowing, seconds: min(question.seconds, ApprovalWindow.seconds)) {
        case 1: return "once"
        case 2: return "always"
        case nil: return "timeout"
        default: return "deny"
        }
    }
}
