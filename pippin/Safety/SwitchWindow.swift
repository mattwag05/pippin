import AppKit
import Foundation

/// What the window with the switches shows: every action for whoever opened it,
/// and what the owner has allowed anyone else, to turn off.
struct SwitchSheet: Codable, Equatable {
    struct Item: Codable, Equatable {
        /// What Save writes for this line.
        let row: AlwaysAllow.Row
        let label: String
        let on: Bool
    }

    struct Group: Codable, Equatable {
        let title: String
        let items: [Item]
    }

    let path: String
    let groups: [Group]

    /// `who` is the agent the sheet opens for; nil for the owner in Terminal, who sees what is on.
    init(path: String, rows: [AlwaysAllow.Row], who: CallerIdentity?, now: Date = Date()) {
        self.path = path
        var groups: [Group] = []
        if let who {
            groups.append(Group(title: Self.heading(Self.name(who)), items: AlwaysAllow.Action.allCases.map { action in
                let saved = rows.first { $0.action == action && $0.belongs(to: who) }
                return Item(
                    row: saved ?? AlwaysAllow.Row(action: action, caller: who.id, app: who.app?.id, name: Self.name(who), generation: who.generation, createdAt: now),
                    label: Self.label(action), on: saved != nil
                )
            }))
        }
        var others: [(name: String, rows: [AlwaysAllow.Row])] = []
        for row in rows where who.map({ !row.belongs(to: $0) }) ?? true {
            if let index = others.firstIndex(where: { $0.rows[0].caller == row.caller && $0.rows[0].app == row.app }) {
                others[index].rows.append(row)
            } else {
                others.append((row.name, [row]))
            }
        }
        groups += others.map { other in
            Group(title: Self.heading(other.name), items: other.rows.map { Item(row: $0, label: Self.label($0.action), on: true) })
        }
        self.groups = groups
    }

    /// Terminal cannot know which apps there are, so an agent opens the window that turns one on.
    static let nothing = "Nothing. Pippin asks you every time. To turn something on, ask your agent to show Pippin's switches."

    /// By itself in a list, "this app" would say nothing.
    static func name(_ who: CallerIdentity) -> String {
        who.id == CallerIdentity.local.id && who.app == nil ? "apps Pippin cannot name" : who.shortName
    }

    private static func heading(_ name: String) -> String { "Without asking, \(ApprovalCard.oneLine(name, limit: 60)) may:" }

    private static func label(_ action: AlwaysAllow.Action) -> String {
        action.phrase.prefix(1).uppercased() + action.phrase.dropFirst()
    }

    /// Writes what the person ticked. Only lines they changed are touched, so
    /// something switched meanwhile stays as it was left.
    func save(_ ticked: [Bool]) throws {
        let items = groups.flatMap(\.items)
        guard ticked.count == items.count else { return }
        let changed = zip(items, ticked).filter { $0.on != $1 }
        guard !changed.isEmpty else { return }
        try AlwaysAllow(path: path).update { rows in
            for (item, on) in changed {
                rows.removeAll { $0.isSame(item.row) }
                if on { rows.append(item.row) }
            }
        }
    }
}

@MainActor
enum SwitchWindow {
    /// Long enough to read it all. Pippin's questions wait until it closes.
    static let seconds: Double = 300

    /// How often an agent may open it again after the owner closed it without saving.
    nonisolated static let patience = (closings: 3, within: 600.0)

    nonisolated static func closings(_ path: String = ApprovalWindow.lockPath, now: Date = Date()) -> [Double] {
        ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Double($0) }
            .filter { now.timeIntervalSince1970 - $0 < patience.within }
    }

    /// Written in place: the lock is on this file.
    nonisolated static func closed(saved: Bool, _ path: String = ApprovalWindow.lockPath, now: Date = Date()) {
        let text = saved ? "" : (closings(path, now: now) + [now.timeIntervalSince1970]).map { "\($0)\n" }.joined()
        try? Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    /// Opens the window in a process of its own and returns at once, or says why it cannot.
    nonisolated static func open(_ sheet: SwitchSheet, forAgent: Bool) throws -> String? {
        if let reason = DialogGuard.refusal() ?? ApprovalWindow.screenIsAway() { return reason + ". Try again when the user is at the Mac" }
        if ApprovalWindow.screenIsTaken() { return "another Pippin window is on the screen, which the user answers or closes first" }
        if forAgent, closings().count >= patience.closings { return "the user closed it several times just now without a change. Do not open it again unless they ask" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: MCPServerRuntime.resolvePippinPath())
        process.arguments = ["approval-window", "--switches"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        signal(SIGPIPE, SIG_IGN)
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(sheet))
        try input.fileHandleForWriting.close()
        return nil
    }

    static func run(_ sheet: SwitchSheet) {
        let alert = PippinAlert.make(
            title: "What Pippin does without asking you",
            note: "A tick means Pippin does it when that app or agent asks for it, with no question. An app stands for every agent in it. Anything without a tick asks you each time. Everything is written to Pippin's log."
        )
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        var boxes: [NSButton] = []
        for group in sheet.groups {
            let title = NSTextField(labelWithString: group.title)
            title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            stack.addArrangedSubview(title)
            for item in group.items {
                let box = NSButton(checkboxWithTitle: item.label, target: nil, action: nil)
                box.state = item.on ? .on : .off
                boxes.append(box)
                stack.addArrangedSubview(box)
            }
        }
        if boxes.isEmpty {
            let label = NSTextField(wrappingLabelWithString: SwitchSheet.nothing)
            label.preferredMaxLayoutWidth = 400
            stack.addArrangedSubview(label)
        }
        stack.frame.size = stack.fittingSize
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: min(stack.fittingSize.height, 380)))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let page = FlippedView(frame: NSRect(x: 0, y: 0, width: 420, height: stack.fittingSize.height))
        page.addSubview(stack)
        scroll.documentView = page
        alert.accessoryView = scroll
        let save = alert.addButton(withTitle: "Save")
        save.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard PippinAlert.run(alert, holding: [save], seconds: seconds) == 0 else {
            closed(saved: false)
            return
        }
        closed(saved: true)
        do {
            try sheet.save(boxes.map { $0.state == .on })
        } catch {
            let failed = PippinAlert.make(title: "Pippin could not save this", note: error.localizedDescription)
            failed.addButton(withTitle: "OK")
            _ = PippinAlert.run(failed, holding: [], seconds: seconds)
        }
    }

    /// So the list starts at its top.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
