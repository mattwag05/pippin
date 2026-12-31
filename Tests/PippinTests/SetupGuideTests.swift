@testable import PippinLib
import XCTest

/// `pippin setup` against a stand-in for the Mac: no dialog, no System Settings.
final class SetupGuideTests: XCTestCase {
    func testAnAppThatIsOffIsNotOffered() async throws {
        setenv(CallerIdentity.environmentKey, CallerIdentity.local.id, 1)
        setenv(AgentScope.environmentKey, AgentScope(apps: ["calendar", "setup"]).environmentValue, 1)
        defer {
            unsetenv(CallerIdentity.environmentKey)
            unsetenv(AgentScope.environmentKey)
        }
        var command = try SetupCommand.parse(["mail"])
        do {
            _ = try await command.execute()
            XCTFail("Mail was turned on")
        } catch { XCTAssertEqual(agentErrorCode(for: error), "outside_agent_limits") }
        let guide = SetupGuide(mac: .init(
            state: { _ in .notAsked }, ask: { _ in }, open: { _ in }, target: FullDiskAccessGuide.current,
            version: ProcessInfo.processInfo.operatingSystemVersion
        ))
        XCTAssertEqual(guide.report().apps.map(\.app), [.calendar])
    }

    /// Hands out one state after another and writes down what was opened.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [SetupState]
        private(set) var opened: [[String]] = []
        private(set) var asked = 0

        init(_ states: [SetupState]) { self.states = states }

        func state() -> SetupState { lock.withLock { states.count > 1 ? states.removeFirst() : states[0] } }
        func open(_ what: [String]) { lock.withLock { opened.append(what) } }
        func ask() { lock.withLock { asked += 1 } }
    }

    private func turnOn(
        _ app: SetupApp, _ script: Script, version: (Int, Int) = (27, 3), patience: Double = 5, silent: Bool = false,
        target: FullDiskAccessGuide.Target = .init(kind: .pippin, path: "/Apps/My Files/server/pippin", name: "pippin")
    ) -> (SetupAppStatus, String) {
        let mac = SetupGuide.Mac(
            state: { _ in script.state() },
            ask: { _ in
                script.ask()
                if silent { Thread.sleep(forTimeInterval: 1) }
            },
            open: { script.open($0) },
            target: target,
            version: OperatingSystemVersion(majorVersion: version.0, minorVersion: version.1, patchVersion: 0),
            patience: patience
        )
        let report = SetupGuide(mac: mac).turnOn(app)
        XCTAssertEqual(report.apps.count, 1)
        return (report.apps[0], report.tellUser)
    }

    func testMacOSAsksAndTheAnswerIsReported() {
        let allowed = Script([.notAsked, .ready])
        let (status, text) = turnOn(.calendar, allowed)
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(text, "Calendar is ready.")
        XCTAssertEqual(allowed.asked, 1)
        XCTAssertEqual(allowed.opened, [])

        let refused = Script([.notAsked, .turnedOff])
        let (off, why) = turnOn(.contacts, refused)
        XCTAssertEqual(off.state, .turnedOff)
        XCTAssertTrue(why.contains("Don't Allow"), why)
        XCTAssertEqual(refused.opened, [], "a no is taken as a no: no settings page opens after it")
    }

    func testAnUnansweredQuestionSaysItIsOnTheScreen() {
        let (status, text) = turnOn(.reminders, Script([.notAsked]), patience: 0.05, silent: true)
        XCTAssertEqual(status.state, .waiting)
        XCTAssertTrue(text.contains("Click Allow"), text)
    }

    func testWhenMacOSDoesNotAskThereIsAnotherWay() {
        let (status, text) = turnOn(.reminders, Script([.notAsked]))
        XCTAssertEqual(status.state, .notAsked)
        XCTAssertTrue(text.contains("setup reminders"), text)
    }

    func testAnAppAlreadyOnOrNeverUsedOpensNothing() {
        for state in [SetupState.ready, .unavailable] {
            let script = Script([state])
            XCTAssertEqual(turnOn(.messages, script).0.state, state)
            XCTAssertEqual(script.asked, 0)
            XCTAssertEqual(script.opened, [])
        }
    }

    func testTurnedOffOpensItsOwnPage() {
        let pages: [SetupApp: String] = [.calendar: "Privacy_Calendars", .contacts: "Privacy_Contacts", .reminders: "Privacy_Reminders", .mail: "Privacy_Automation"]
        for (app, page) in pages {
            let script = Script([.turnedOff])
            let (status, _) = turnOn(app, script)
            XCTAssertEqual(script.opened.count, 1)
            XCTAssertTrue(script.opened.first?.first?.hasSuffix(page) == true, "\(script.opened)")
            XCTAssertEqual(script.asked, 0, "macOS does not ask twice")
            XCTAssertEqual(status.steps?.count, 2)
        }
    }

    func testFullDiskAccessShowsTheFileAndTheStepsOfThisMacOS() throws {
        let new = Script([.needsFullDiskAccess])
        let (status, _) = turnOn(.messages, new)
        XCTAssertEqual(new.opened.first, ["-R", "/Apps/My Files/server/pippin"])
        XCTAssertFalse(new.opened[1][0].contains("AllFiles"), "macOS 27.3 has no such address")
        let steps = try XCTUnwrap(status.steps).joined(separator: "\n")
        XCTAssertTrue(steps.contains("Bypass System Protections"), steps)
        XCTAssertTrue(steps.contains("/Apps/My Files/server/pippin"), steps)
        XCTAssertFalse(steps.contains("Terminal"), steps)

        let old = Script([.needsFullDiskAccess])
        let (before, _) = turnOn(.memos, old, version: (27, 2))
        XCTAssertTrue(old.opened[1][0].hasSuffix("Privacy_AllFiles"))
        XCTAssertFalse(try XCTUnwrap(before.steps).joined().contains("Bypass"))
    }

    func testTheOverviewNamesWhatIsReadyAndOpensNothing() {
        let script = Script([.ready])
        let mac = SetupGuide.Mac(
            state: { $0 == .calendar || $0 == .contacts ? .ready : $0 == .memos ? .unavailable : .notAsked },
            ask: { _ in script.ask() }, open: { script.open($0) },
            target: FullDiskAccessGuide.Target(kind: .pippin, path: "/p", name: "pippin"),
            version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
        let report = SetupGuide(mac: mac).report()
        XCTAssertEqual(report.apps.map(\.app), SetupApp.allCases)
        XCTAssertTrue(report.tellUser.hasPrefix("Ready: Calendar and Contacts. Not ready or not known: Reminders, Mail, Notes and Messages."), report.tellUser)
        XCTAssertEqual(script.asked + script.opened.count, 0)
    }

    func testAutomationAnswers() {
        XCTAssertEqual(SetupGuide.Mac.state(forAutomation: noErr), .ready)
        XCTAssertEqual(SetupGuide.Mac.state(forAutomation: -1743), .turnedOff)
        XCTAssertEqual(SetupGuide.Mac.state(forAutomation: -1744), .notAsked)
        XCTAssertEqual(SetupGuide.Mac.state(forAutomation: -600), .unknown)
    }

    func testOnlyAnAppOnThisMacCanRaiseAQuestion() async throws {
        for caller in [CallerIdentity.agent("agent-a"), .oauth(grantId: "g", clientName: "c")] {
            setenv(CallerIdentity.environmentKey, caller.id, 1)
            defer { unsetenv(CallerIdentity.environmentKey) }
            var command = try SetupCommand.parse(["calendar"])
            do {
                _ = try await command.execute()
                XCTFail("\(caller.id) reached setup")
            } catch { XCTAssertEqual(agentErrorCode(for: error), "not_on_this_mac") }
        }
    }

    func testAReadWithoutPermissionPointsHere() {
        let local = SetupApp.calendar.nextStep(human: "Click Allow.", caller: "local")
        XCTAssertEqual(local.nextCall, NextCall(tool: "setup", args: ["app": "calendar"], argv: ["setup", "calendar"]))
        XCTAssertEqual(local.humanAction, "Click Allow.")
        let remote = SetupApp.calendar.nextStep(human: "", caller: "agent:a")
        XCTAssertNil(remote.nextCall)
        XCTAssertTrue(remote.humanAction?.contains("On the Mac itself") == true)
    }
}
