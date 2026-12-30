@testable import PippinLib
import XCTest

final class DialogGuardTests: XCTestCase {
    func testATestThatReachesADialogIsStoppedAndNothingOpens() {
        var said = ""
        let reason = DialogGuard.refusal(stop: { said = $0 })
        XCTAssertTrue(said.contains("approver of its own"))
        XCTAssertNotNil(reason, "refused even if the test were to go on")
    }

    func testOutsideATestOnlyTheVariableRefuses() {
        let set = ProcessInfo.processInfo.environment[DialogGuard.variable] != nil
        XCTAssertEqual(DialogGuard.refusal(inTest: false) == nil, !set)
    }

    /// No file but the guard's two callers may start a dialog.
    func testDialogsAreOpenedInTwoPlacesOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("pippin")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let openers = try files.filter { $0.pathExtension == "swift" }
            .filter { try String(contentsOf: $0, encoding: .utf8).contains("display dialog") }
            .map(\.lastPathComponent).sorted()
        XCTAssertEqual(openers, ["MacActionApprover.swift", "MacApprover.swift"])
    }
}
