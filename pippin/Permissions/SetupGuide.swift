import Contacts
import EventKit
import Foundation

/// An app a person can turn on for Pippin, and what macOS needs for it.
public enum SetupApp: String, CaseIterable, Codable, Sendable {
    case calendar, reminders, contacts, mail, notes, messages, memos

    enum Need: Equatable {
        /// macOS asks, once, when Pippin requests it.
        case privacy(PrivacyAccess)
        /// macOS asks, once, while the app is open.
        case automation(bundleID: String)
        /// Nothing asks: the person adds Pippin in System Settings.
        case fullDiskAccess
    }

    var title: String {
        self == .memos ? "Voice Memos" : rawValue.capitalized
    }

    var need: Need {
        switch self {
        case .calendar: .privacy(.calendar)
        case .reminders: .privacy(.reminders)
        case .contacts: .privacy(.contacts)
        case .mail: .automation(bundleID: "com.apple.mail")
        case .notes: .automation(bundleID: "com.apple.Notes")
        case .messages, .memos: .fullDiskAccess
        }
    }

    /// The next step of a read this app's permission stopped: `setup` for an app
    /// on this Mac, words for a caller that is not on it.
    func nextStep(human: String, caller: String? = CallerIdentity.currentId()) -> NextStep {
        guard caller == nil || caller == CallerIdentity.local.id else {
            return .human("On the Mac itself, run `pippin setup \(rawValue)`, or ask an agent there to set up \(title) for Pippin.")
        }
        return NextStep(nextCall: NextCall(tool: "setup", args: ["app": rawValue], argv: ["setup", rawValue]), humanAction: human)
    }
}

public enum SetupState: String, CaseIterable, Codable, Sendable {
    case ready
    /// macOS has not asked yet; `setup` with this app makes it ask.
    case notAsked = "not_asked"
    /// The question is on the Mac's screen, or was, with no answer yet.
    case waiting
    case turnedOff = "turned_off"
    case needsFullDiskAccess = "needs_full_disk_access"
    /// The app is closed, so macOS does not say.
    case unknown
    /// The app has never been used on this Mac.
    case unavailable
}

public struct SetupAppStatus: Codable, Sendable, Equatable {
    public let app: SetupApp
    public let name: String
    public let state: SetupState
    /// What the person does now, one click or so each, in order.
    public let steps: [String]?
}

/// What `pippin setup` answers. `tell_user` is ready to say as it is.
public struct SetupReport: Codable, Sendable, Equatable {
    public let apps: [SetupAppStatus]
    public let tellUser: String

    private enum CodingKeys: String, CodingKey {
        case apps
        case tellUser = "tell_user"
    }
}

/// Gets Pippin's apps working one at a time, for a person who has never opened
/// Terminal. It asks macOS to ask, or opens the page where the person decides.
/// It cannot allow anything itself.
struct SetupGuide: Sendable {
    /// Everything that looks at or touches the Mac, so tests can stand in for it.
    struct Mac: Sendable {
        var state: @Sendable (SetupApp) -> SetupState
        /// Blocks until the person answers.
        var ask: @Sendable (SetupApp) -> Void
        /// Opens a System Settings address or shows a file in Finder.
        var open: @Sendable ([String]) -> Void
        var target: FullDiskAccessGuide.Target
        var version: OperatingSystemVersion
        /// Below the 60 seconds a tool call may take. macOS keeps the question up,
        /// and the answer counts, after this process has gone.
        var patience: Double = 45
    }

    var mac: Mac

    func report() -> SetupReport {
        let apps = SetupApp.allCases.filter { AgentScope.reaches(app: $0.rawValue) }.map { status($0, mac.state($0)) }
        let ready = apps.filter { $0.state == .ready }.map(\.name)
        let rest = apps.filter { ![.ready, .unavailable].contains($0.state) }.map(\.name)
        var text = ready.isEmpty ? "No app is ready yet." : "Ready: \(Self.list(ready))."
        if !rest.isEmpty { text += " Not ready or not known: \(Self.list(rest)). Which do you want to use? They are turned on one at a time, on this Mac." }
        return SetupReport(apps: apps, tellUser: text)
    }

    func turnOn(_ app: SetupApp) -> SetupReport {
        func answer(_ state: SetupState, _ text: String, steps: [String]? = nil) -> SetupReport {
            SetupReport(apps: [status(app, state, steps: steps)], tellUser: text)
        }
        switch mac.state(app) {
        case .ready:
            return answer(.ready, "\(app.title) is ready.")
        case .unavailable:
            return answer(.unavailable, "\(app.title) has not been used on this Mac. Open it once, then try again.")
        case .needsFullDiskAccess:
            mac.open(["-R", mac.target.path])
            mac.open([Self.settings("AllFiles", version: mac.version)])
            return answer(
                .needsFullDiskAccess,
                "\(app.title) needs one switch that only you can turn on. System Settings and a Finder window are open on this Mac.",
                steps: fullDiskAccessSteps()
            )
        case .turnedOff:
            mac.open([Self.settings(app.pane, version: mac.version)])
            return answer(.turnedOff, "\(app.title) is turned off for Pippin. System Settings is open on this Mac.", steps: turnOnSteps(app))
        case .notAsked, .unknown, .waiting:
            let mac = mac
            let answered = runConcurrentlyWithBudget(budgetMs: Int(mac.patience * 1000), [{ mac.ask(app) }])
            switch mac.state(app) {
            case .ready:
                return answer(.ready, "\(app.title) is ready.")
            case .turnedOff:
                return answer(.turnedOff, "\(app.title) stays off, because the answer was Don't Allow. To change it, ask again and System Settings opens.")
            default:
                guard !answered else {
                    return answer(.notAsked, "macOS did not show its question. In Terminal on this Mac, run: \(Self.quoted(ExecutablePath.currentResolved)) setup \(app.rawValue)")
                }
                return answer(.waiting, "macOS is asking on this Mac's screen whether Pippin may use \(app.title). Click Allow, then say when that's done.")
            }
        }
    }

    private func status(_ app: SetupApp, _ state: SetupState, steps: [String]? = nil) -> SetupAppStatus {
        SetupAppStatus(app: app, name: app.title, state: state, steps: steps)
    }

    /// The file to add, as a person sees it in Finder.
    private var file: String { (mac.target.path as NSString).lastPathComponent }

    private func turnOnSteps(_ app: SetupApp) -> [String] {
        let holder = mac.target.name
        if case .automation = app.need {
            return ["Find \(holder) under Automation in Privacy & Security.", "Turn on \(app.title) below it."]
        }
        return [
            "Find \(holder) in the \(app.pane) list.",
            app == .contacts ? "Turn on its switch." : "Turn on its switch and choose full access.",
        ]
    }

    private func fullDiskAccessSteps() -> [String] {
        let new = FullDiskAccessGuide.usesNewScreens(mac.version)
        var steps = new ? ["In Privacy & Security, click Full Disk Access."] : []
        steps += [
            "Click the + button, and enter your Mac password if asked.",
            "Drag \(file) from the Finder window onto the window that opened, then click Open. Or press Command, Shift and G there, paste \(mac.target.path) and press Return.",
        ]
        steps += new
            ? [
                "Choose Bypass System Protections and confirm each item. This lets Pippin read files across your Mac, and it uses that for Messages, Voice Memos and faster mail.",
                "Click Turn On Full Disk Access, enter your password and click Modify Settings.",
            ]
            : ["Check that the switch next to \(file) is on."]
        if mac.target.kind == .launcher { steps.append("Quit \(mac.target.name) and open it again.") }
        return steps
    }

    /// macOS 27.3 took away the address of the Full Disk Access page, so there
    /// the page above it opens.
    static func settings(_ pane: String, version: OperatingSystemVersion) -> String {
        let page = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
        return pane == "AllFiles" && FullDiskAccessGuide.usesNewScreens(version) ? page : "\(page)?Privacy_\(pane)"
    }

    private static func list(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }

    private static func quoted(_ path: String) -> String {
        path.contains(" ") ? "\"\(path)\"" : path
    }
}

private extension SetupApp {
    /// Its page under Privacy & Security, as in the page's address.
    var pane: String {
        switch need {
        case let .privacy(access): access.pane
        case .automation: "Automation"
        case .fullDiskAccess: "AllFiles"
        }
    }
}

// MARK: - The real Mac

extension SetupGuide.Mac {
    static let live = SetupGuide.Mac(
        state: { liveState($0) },
        ask: { app in
            guard DialogGuard.refusal() == nil else { return }
            liveAsk(app)
        },
        open: { arguments in
            guard DialogGuard.refusal() == nil else { return }
            _ = try? Subprocess.run(executable: URL(fileURLWithPath: "/usr/bin/open"), arguments: arguments, timeout: 5)
        },
        target: FullDiskAccessGuide.current,
        version: ProcessInfo.processInfo.operatingSystemVersion
    )

    private static func liveState(_ app: SetupApp) -> SetupState {
        switch app.need {
        case let .privacy(access):
            switch access.state {
            case .granted: .ready
            case .notDetermined: .notAsked
            default: .turnedOff
            }
        case let .automation(bundleID):
            state(forAutomation: AutomationPermission.rawStatus(bundleID: bundleID, askUserIfNeeded: false))
        case .fullDiskAccess:
            state(forFullDiskAccess: app == .messages ? checkMessagesAccess() : checkVoiceMemosDB(), app)
        }
    }

    static func state(forAutomation status: OSStatus) -> SetupState {
        switch status {
        case noErr: .ready
        case OSStatus(errAEEventNotPermitted): .turnedOff
        case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
        default: .unknown
        }
    }

    static func state(forFullDiskAccess check: DiagnosticCheck, _ app: SetupApp) -> SetupState {
        switch PermissionPrimer.report(from: check, integration: app.title, mechanism: .fullDiskAccess, listCommand: "").state {
        case .granted: .ready
        case .unavailable: .unavailable
        default: .needsFullDiskAccess
        }
    }

    private static func liveAsk(_ app: SetupApp) {
        let answered = DispatchSemaphore(value: 0)
        switch app.need {
        case .privacy(.calendar): EKEventStore().requestFullAccessToEvents { _, _ in answered.signal() }
        case .privacy(.reminders): EKEventStore().requestFullAccessToReminders { _, _ in answered.signal() }
        case .privacy(.contacts): CNContactStore().requestAccess(for: .contacts) { _, _ in answered.signal() }
        case let .automation(bundleID):
            // macOS asks only about an app that is open.
            ScriptRunner.defaultAppLauncher(app.title)
            _ = AutomationPermission.rawStatus(bundleID: bundleID, askUserIfNeeded: true)
            return
        case .fullDiskAccess: return
        }
        answered.wait()
    }
}
