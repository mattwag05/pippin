@testable import PippinLib
import XCTest

final class PrivacyAccessTests: XCTestCase {
    private let copy = FullDiskAccessGuide.Target(kind: .pippin, path: "/tmp/new build/pippin", name: "pippin")
    private let terminal = FullDiskAccessGuide.Target(kind: .launcher, path: "/Applications/Utilities/Terminal.app", name: "Terminal")

    func testNeverAskedIsNotCalledDeniedAndNamesTheExactFile() {
        for access in [PrivacyAccess.calendar, .reminders, .contacts] {
            let text = access.message(state: .notDetermined, target: copy)
            XCTAssertTrue(text.contains("has not asked yet"), text)
            XCTAssertTrue(text.contains("/tmp/new build/pippin"), text)
            XCTAssertTrue(text.contains("'/tmp/new build/pippin' setup \(access.rawValue.lowercased())"), "the command must run as written: \(text)")
            XCTAssertFalse(text.lowercased().contains("denied"), text)
        }
    }

    func testTurnedOffNamesTheSettingsPage() {
        let text = PrivacyAccess.calendar.message(state: .denied, target: copy)
        XCTAssertTrue(text.contains("turned off"), text)
        XCTAssertTrue(text.contains("Privacy & Security > Calendars"), text)
        XCTAssertTrue(PrivacyAccess.reminders.message(state: .denied, target: terminal).contains("Terminal, the app that started Pippin"))
    }

    func testDigestAndStatusKeepToTheAgentsApps() {
        let scope = AgentScope(apps: ["calendar", "digest", "status"])
        XCTAssertTrue(AgentScope.allowsApp("calendar", scope: scope))
        XCTAssertFalse(AgentScope.allowsApp("mail", scope: scope))
        XCTAssertTrue(AgentScope.allowsApp("mail", scope: AgentScope()))
        XCTAssertTrue(AgentScope.allowsApp("mail", scope: nil))
        XCTAssertFalse(AgentScope.allowsApp("mail", scope: .nothing))
        XCTAssertTrue(scope.limits(app: "digest"), "the in-process path would read every app")
        XCTAssertFalse(scope.limits(app: "calendar"))

        var probes = StatusProbes()
        probes.mailAccounts = { XCTFail("mail must not be read"); return nil }
        probes.notesFolders = { XCTFail("notes must not be read"); return nil }
        probes.notesCount = { XCTFail("notes must not be read"); return nil }
        probes.memos = { XCTFail("memos must not be read"); return nil }
        probes.contacts = { XCTFail("contacts must not be read"); return nil }
        let kept = probes.limited(to: scope)
        XCTAssertNil(kept.mailAccounts())
        XCTAssertNil(kept.notesFolders())
        XCTAssertNil(kept.notesCount())
        XCTAssertNil(kept.memos())
        XCTAssertNil(kept.contacts())
    }
}
