@testable import PippinLib
import XCTest

/// pippin-dbz9: pippin disclaims and re-execs as its own responsible process,
/// so the Full Disk Access grant is keyed on the pippin binary at its resolved
/// path — not on the terminal that launches it. Every FDA remediation surface
/// (error hint, next_step, catalog) must name that path and give the
/// Cmd-Shift-G steps, and must not tell the user to grant "your terminal".
final class FullDiskAccessPathTests: XCTestCase {
    /// The resolved executable path is absolute and symlink-free, so it can be
    /// pasted into System Settings' Cmd-Shift-G box and matches the path TCC
    /// keys a bare-binary FDA grant on.
    func testResolvedExecutablePathIsAbsoluteAndSymlinkFree() {
        let path = ExecutablePath.currentResolved
        XCTAssertTrue(path.hasPrefix("/"), "resolved executable path must be absolute, got: \(path)")
        let resolving = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        XCTAssertEqual(path, resolving, "resolved executable path must be symlink-free, got: \(path)")
    }

    func testCatalogAccessDeniedNamesExecutablePathNotTerminal() throws {
        let remediation = try XCTUnwrap(RemediationCatalog.forCode("access_denied"))
        XCTAssertTrue(
            remediation.humanHint.contains(ExecutablePath.currentResolved),
            "Voice Memos FDA hint must name the resolved executable path, got: \(remediation.humanHint)"
        )
        XCTAssertFalse(
            remediation.humanHint.contains("grant access to your terminal"),
            "FDA hint must not tell the user to grant the terminal, got: \(remediation.humanHint)"
        )
        XCTAssertTrue(remediation.humanHint.contains("Cmd-Shift-G"))
    }

    func testFullDiskAccessFactoryNamesExecutablePathNotTerminal() {
        let remediation = Remediation.fullDiskAccess(
            integration: "Messages", listCommand: "pippin messages list"
        )
        XCTAssertTrue(remediation.humanHint.contains(ExecutablePath.currentResolved))
        XCTAssertTrue(remediation.humanHint.contains("Cmd-Shift-G"))
        XCTAssertFalse(remediation.humanHint.contains("grant access to your terminal"))
        // The PIPPIN_NO_DISCLAIM exception must survive: without the re-exec the
        // grant attaches to the launching app after all.
        XCTAssertTrue(remediation.humanHint.contains("PIPPIN_NO_DISCLAIM"))
    }

    func testMessagesAccessDeniedDescriptionsNameExecutablePath() throws {
        let action = try XCTUnwrap(MessagesError.accessDenied("raw detail").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(ExecutablePath.currentResolved),
            "Messages access_denied next_step must name the resolved executable path, got: \(action)"
        )
        let description = try XCTUnwrap(MessagesError.accessDenied("raw detail").errorDescription)
        XCTAssertTrue(description.contains(ExecutablePath.currentResolved))
    }

    func testVoiceMemosAccessDeniedNextStepNamesExecutablePath() throws {
        let action = try XCTUnwrap(VoiceMemosError.accessDenied("raw detail").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(ExecutablePath.currentResolved),
            "Voice Memos access_denied next_step must name the resolved executable path, got: \(action)"
        )
    }

    func testMailEnvelopeIndexAccessDeniedNextStepNamesExecutablePath() throws {
        let action = try XCTUnwrap(MailEnvelopeIndexError.accessDenied("").nextStep.humanAction)
        XCTAssertTrue(
            action.contains(ExecutablePath.currentResolved),
            "Envelope Index access_denied next_step must name the resolved executable path, got: \(action)"
        )
    }
}
