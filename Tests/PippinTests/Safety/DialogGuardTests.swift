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

    /// Only these files may put something on the screen, and each asks here first.
    func testOnlyTheseOpenADialog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("pippin")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let openers = try files.filter { $0.pathExtension == "swift" }
            .filter { try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n").contains { $0.contains("display dialog") || $0.contains("runModal") || $0.contains("\"approval-window\"]") || $0.contains("\"approval-window\", ") } }
            .map(\.lastPathComponent).sorted()
        XCTAssertEqual(openers, ["ApprovalWindow.swift", "MacApprover.swift", "SwitchWindow.swift"])
        for file in files where openers.contains(file.lastPathComponent) {
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("DialogGuard.refusal()"), file.lastPathComponent)
        }
    }
}
