@testable import PippinLib
import XCTest

/// pippin-5u2a: Full Disk Access text names the process macOS actually checks
/// and gives the macOS 27.3 steps (+, Bypass System Protections or a folder,
/// Turn On Full Disk Access) on 27.3 and later, the old switch before it.
final class FullDiskAccessGuideTests: XCTestCase {
    private let pippinPath = "/opt/homebrew/Cellar/pippin/2.3.1/bin/pippin"
    private let v27_3 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    private let v27_2 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
    private let v26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 2)
    private let v28 = OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)

    // MARK: - Who macOS checks

    func testResponsiblePippinIsThePippinTarget() {
        let t = FullDiskAccessGuide.classify(responsiblePath: pippinPath, pippinPath: pippinPath)
        XCTAssertEqual(t, .init(kind: .pippin, path: pippinPath, name: "pippin"))
    }

    /// An MCP tool child inherits the server's responsibility: the server's own
    /// pippin copy (here the plugin's) is what TCC checks, not this process's path.
    func testAnotherPippinCopyAsResponsibleIsNamedByItsOwnPath() {
        let plugin = "/Users/me/.claude/plugins/pippin/bin/pippin"
        let t = FullDiskAccessGuide.classify(responsiblePath: plugin, pippinPath: pippinPath)
        XCTAssertEqual(t.kind, .pippin)
        XCTAssertEqual(t.path, plugin)
    }

    func testTerminalAsResponsibleIsNamedByItsAppBundle() {
        let t = FullDiskAccessGuide.classify(
            responsiblePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
            pippinPath: pippinPath
        )
        XCTAssertEqual(t, .init(kind: .launcher, path: "/System/Applications/Utilities/Terminal.app", name: "Terminal"))
    }

    func testHelperInsideAnAppIsNamedByTheOutermostApp() {
        let t = FullDiskAccessGuide.classify(
            responsiblePath: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper",
            pippinPath: pippinPath
        )
        XCTAssertEqual(t.path, "/Applications/Claude.app")
        XCTAssertEqual(t.name, "Claude")
    }

    func testBareLauncherBinaryIsNamedByItsPath() {
        let t = FullDiskAccessGuide.classify(responsiblePath: "/opt/homebrew/bin/node", pippinPath: pippinPath)
        XCTAssertEqual(t, .init(kind: .launcher, path: "/opt/homebrew/bin/node", name: "node"))
    }

    func testNoAnswerFromMacOSAssumesPippinUnconfirmed() {
        let t = FullDiskAccessGuide.classify(responsiblePath: nil, pippinPath: pippinPath)
        XCTAssertEqual(t.kind, .pippin)
        XCTAssertEqual(t.path, pippinPath)
        XCTAssertFalse(t.confirmed)
        XCTAssertTrue(FullDiskAccessGuide.whoNeedsIt(t, environment: [:]).contains("pippin doctor"))
    }

    func testNoAnswerWithOptOutPointsAtTheLauncher() {
        let t = FullDiskAccessGuide.classify(
            responsiblePath: nil, pippinPath: pippinPath, environment: ["PIPPIN_NO_DISCLAIM": "1"]
        )
        XCTAssertEqual(t.kind, .launcher)
        XCTAssertFalse(t.confirmed)
        XCTAssertTrue(FullDiskAccessGuide.whoNeedsIt(t, environment: [:]).contains("PIPPIN_NO_DISCLAIM"))
    }

    func testWhoNeedsItSaysWhyTheLauncherIsChecked() {
        let terminal = FullDiskAccessGuide.Target(kind: .launcher, path: "/System/Applications/Utilities/Terminal.app", name: "Terminal")
        let optedOut = FullDiskAccessGuide.whoNeedsIt(terminal, environment: ["PIPPIN_NO_DISCLAIM": "true"])
        XCTAssertTrue(optedOut.contains("macOS checks Terminal"), optedOut)
        XCTAssertTrue(optedOut.contains("PIPPIN_NO_DISCLAIM is set"), optedOut)
        let failed = FullDiskAccessGuide.whoNeedsIt(terminal, environment: [:])
        XCTAssertTrue(failed.contains("did not run"), failed)
    }

    func testWhoNeedsItForPippinSaysNotTheTerminal() {
        let t = FullDiskAccessGuide.Target(kind: .pippin, path: pippinPath, name: "pippin")
        let line = FullDiskAccessGuide.whoNeedsIt(t, environment: [:])
        XCTAssertTrue(line.contains(pippinPath))
        XCTAssertTrue(line.contains("not your terminal"))
    }

    /// The lookup runs against the real responsible process in the test host.
    /// Whatever it finds, the path it returns must be absolute.
    func testLiveResponsibleProcessPathIsAbsoluteWhenFound() {
        if let path = FullDiskAccessGuide.responsibleProcessPath() {
            XCTAssertTrue(path.hasPrefix("/"), path)
        }
        XCTAssertTrue(FullDiskAccessGuide.current.path.hasPrefix("/") || !FullDiskAccessGuide.current.confirmed)
    }

    // MARK: - Steps by macOS version

    func testNewScreensStartAt27_3() {
        XCTAssertFalse(FullDiskAccessGuide.usesNewScreens(v26))
        XCTAssertFalse(FullDiskAccessGuide.usesNewScreens(v27_2))
        XCTAssertTrue(FullDiskAccessGuide.usesNewScreens(v27_3))
        XCTAssertTrue(FullDiskAccessGuide.usesNewScreens(v28))
    }

    func testVoiceMemosOn27_3NeedsBypassSystemProtections() {
        let t = FullDiskAccessGuide.Target(kind: .pippin, path: pippinPath, name: "pippin")
        let s = FullDiskAccessGuide.steps(integration: "Voice Memos", target: t, version: v27_3)
        XCTAssertTrue(s.contains("click +"), s)
        XCTAssertTrue(s.contains("Cmd-Shift-G"), s)
        XCTAssertTrue(s.contains(pippinPath), s)
        XCTAssertTrue(s.contains("Bypass System Protections"), s)
        XCTAssertFalse(s.contains("choose folders"), "Voice Memos can't use a folder grant: \(s)")
        XCTAssertTrue(s.contains("Turn On Full Disk Access"), s)
        XCTAssertTrue(s.contains("Modify Settings"), s)
        XCTAssertFalse(s.contains("switch"), s)
    }

    func testMessagesAndMailOn27_3OfferTheirFolder() {
        let t = FullDiskAccessGuide.Target(kind: .pippin, path: pippinPath, name: "pippin")
        let messages = FullDiskAccessGuide.steps(integration: "Messages", target: t, version: v27_3)
        XCTAssertTrue(messages.contains("~/Library/Messages"), messages)
        XCTAssertTrue(messages.contains("Bypass System Protections"), messages)
        let mail = FullDiskAccessGuide.steps(integration: "Mail", target: t, version: v27_3)
        XCTAssertTrue(mail.contains("~/Library/Mail"), mail)
    }

    func testBefore27_3KeepsTheSwitch() {
        let t = FullDiskAccessGuide.Target(kind: .pippin, path: pippinPath, name: "pippin")
        let s = FullDiskAccessGuide.steps(integration: "Voice Memos", target: t, version: v27_2)
        XCTAssertTrue(s.contains("Turn its switch on"), s)
        XCTAssertFalse(s.contains("Bypass System Protections"), s)
    }

    func testLauncherStepsAddTheAppAndReopenIt() {
        let t = FullDiskAccessGuide.Target(kind: .launcher, path: "/Applications/Ghostty.app", name: "Ghostty")
        let s = FullDiskAccessGuide.steps(integration: "Messages", target: t, version: v27_3)
        XCTAssertTrue(s.contains("/Applications/Ghostty.app"), s)
        XCTAssertTrue(s.contains("Reopen Ghostty"), s)
    }

    func testPippinStepsDoNotAskToReopenAnything() {
        let t = FullDiskAccessGuide.Target(kind: .pippin, path: pippinPath, name: "pippin")
        XCTAssertFalse(FullDiskAccessGuide.steps(integration: "Messages", target: t, version: v27_3).lowercased().contains("reopen"))
    }

    // MARK: - Remediations use it

    func testFullDiskAccessRemediationUsesTheGuide() {
        let t = FullDiskAccessGuide.Target(kind: .launcher, path: "/Applications/Ghostty.app", name: "Ghostty")
        let r = Remediation.fullDiskAccess(integration: "Voice Memos", listCommand: "pippin memos list", target: t, version: v27_3)
        XCTAssertTrue(r.humanHint.contains("macOS checks Ghostty"), r.humanHint)
        XCTAssertTrue(r.humanHint.contains("Bypass System Protections"), r.humanHint)
        XCTAssertTrue(r.humanHint.contains("pippin memos list"), r.humanHint)
        XCTAssertEqual(r.doctorCheck, "Voice Memos access")
        XCTAssertNil(r.shellCommand, "Full Disk Access has no command that grants it")
    }
}
