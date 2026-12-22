@testable import PippinLib
import XCTest

/// pippin-dbz9, pippin-5u2a: every Full Disk Access remediation surface
/// (error hint, next_step, catalog) names the process macOS checks, which is
/// the pippin binary at its resolved path when pippin is its own responsible
/// process, and gives the Cmd-Shift-G steps. In the test host pippin is not
/// the responsible process, so these compare against
/// `FullDiskAccessGuide.current`; `FullDiskAccessGuideTests` covers each target.
final class FullDiskAccessPathTests: XCTestCase {
    private let pippinTarget = FullDiskAccessGuide.Target(
        kind: .pippin, path: ExecutablePath.currentResolved, name: "pippin"
    )

    /// The resolved executable path is absolute and symlink-free, so it can be
    /// pasted into System Settings' Cmd-Shift-G box and matches the path TCC
    /// keys a bare-binary FDA grant on.
    func testResolvedExecutablePathIsAbsoluteAndSymlinkFree() {
        let path = ExecutablePath.currentResolved
        XCTAssertTrue(path.hasPrefix("/"), "resolved executable path must be absolute, got: \(path)")
        let resolving = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        XCTAssertEqual(path, resolving, "resolved executable path must be symlink-free, got: \(path)")
    }

    func testCatalogAccessDeniedNamesTheCheckedProcess() throws {
        let remediation = try XCTUnwrap(RemediationCatalog.forCode("access_denied"))
        XCTAssertTrue(
            remediation.humanHint.contains(FullDiskAccessGuide.current.path),
            "Voice Memos FDA hint must name the process macOS checks, got: \(remediation.humanHint)"
        )
        XCTAssertTrue(remediation.humanHint.contains("Cmd-Shift-G") || !FullDiskAccessGuide.current.confirmed)
        XCTAssertEqual(remediation.doctorCheck, "Voice Memos access")
    }

    func testFullDiskAccessFactoryForPippinNamesExecutablePathNotTerminal() {
        let remediation = Remediation.fullDiskAccess(
            integration: "Messages", listCommand: "pippin messages list", target: pippinTarget
        )
        XCTAssertTrue(remediation.humanHint.contains(ExecutablePath.currentResolved))
        XCTAssertTrue(remediation.humanHint.contains("Cmd-Shift-G"))
        XCTAssertTrue(remediation.humanHint.contains("not your terminal"))
        XCTAssertFalse(remediation.humanHint.contains("grant access to your terminal"))
    }

    func testMessagesAccessDeniedDescriptionsNameTheCheckedProcess() throws {
        let action = try XCTUnwrap(MessagesError.accessDenied("raw detail").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(FullDiskAccessGuide.grantee()),
            "Messages access_denied next_step must name the process macOS checks, got: \(action)"
        )
        let description = try XCTUnwrap(MessagesError.accessDenied("raw detail").errorDescription)
        XCTAssertTrue(description.contains(FullDiskAccessGuide.grantee()))
    }

    func testVoiceMemosAccessDeniedNextStepNamesTheCheckedProcess() throws {
        let action = try XCTUnwrap(VoiceMemosError.accessDenied("raw detail").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(FullDiskAccessGuide.grantee()),
            "Voice Memos access_denied next_step must name the process macOS checks, got: \(action)"
        )
    }

    func testMailEnvelopeIndexAccessDeniedNextStepNamesTheCheckedProcess() throws {
        let action = try XCTUnwrap(MailEnvelopeIndexError.accessDenied("").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(FullDiskAccessGuide.grantee()),
            "Envelope Index access_denied next_step must name the process macOS checks, got: \(action)"
        )
    }

    /// Doctor's Mail fast-path skip row carries the 27.3 steps on 27.3.
    func testMailFastPathSkipGivesNewStepsOn27_3() {
        let check = mailFastPathFDASkip(
            name: "Mail fast path (Envelope Index)",
            target: pippinTarget,
            version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
        XCTAssertEqual(check.status, .skip)
        XCTAssertTrue(check.detail.contains(ExecutablePath.currentResolved), check.detail)
        XCTAssertTrue(check.detail.contains("~/Library/Mail"), check.detail)
        XCTAssertTrue(check.detail.contains("Turn On Full Disk Access"), check.detail)
    }
}
