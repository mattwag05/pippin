import Foundation

/// Tests must never put a dialog on the developer's screen, nor depend on
/// anyone answering one. Both places that open a dialog ask here first. It can
/// only refuse a dialog, never answer one, so it is no way around the person.
enum DialogGuard {
    /// Set by the tests for the pippin processes they start.
    static let variable = "PIPPIN_REFUSE_DIALOGS"

    /// Why no dialog may open here, or nil. Inside a test run it stops the
    /// test: reaching this point means a test forgot to pass its own approver.
    static func refusal(inTest: Bool = NSClassFromString("XCTestCase") != nil, stop: (String) -> Void = { fatalError($0) }) -> String? {
        if inTest {
            stop("A test reached a real Pippin dialog. Give its SafetyGate or RemoteHandler an approver of its own.")
            return "dialogs are off in tests"
        }
        guard ProcessInfo.processInfo.environment[variable] != nil else { return nil }
        return "\(variable) is set"
    }
}
