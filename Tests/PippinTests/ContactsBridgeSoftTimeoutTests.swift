@testable import PippinLib
import XCTest

/// Tests for `ContactsBridge.Outcome<T>` construction, the shared
/// `SoftTimeout` clamp/default, and the pure coverage-audit seam that backs
/// the walk-based searches (pippin-6lmu). The actual enumeration path
/// requires a real `CNContactStore` and isn't covered here — these are the
/// pure, I/O-free pieces of the soft-timeout pattern (mirroring
/// `NotesBridgeSoftTimeoutTests`).
final class ContactsBridgeSoftTimeoutTests: XCTestCase {
    func testOutcomeConstructionPreservesFields() {
        let outcome = ContactsBridge.Outcome<[Int]>(results: [1, 2, 3], timedOut: false)
        XCTAssertEqual(outcome.results, [1, 2, 3])
        XCTAssertFalse(outcome.timedOut)
    }

    func testOutcomeTimedOutFlag() {
        let outcome = ContactsBridge.Outcome<[Int]>(results: [], timedOut: true)
        XCTAssertTrue(outcome.timedOut)
        XCTAssertTrue(outcome.results.isEmpty)
    }

    // MARK: - Coverage audit seam (pippin-6lmu)

    // Expected values trace to the bead's done-check, not the
    // implementation: the walk's card count (643 = the incident store) must
    // agree with an independent store recount before a result may serialize
    // without the partial marker; an unavailable audit fails closed.

    func testWalkCoveredStoreWhenWalkMatchesAudit() {
        XCTAssertTrue(ContactsBridge.walkCoveredStore(visited: 643, covered: 643))
    }

    func testWalkDidNotCoverStoreWhenAuditCountsMoreCards() {
        XCTAssertFalse(ContactsBridge.walkCoveredStore(visited: 312, covered: 643))
    }

    func testWalkDidNotCoverStoreWhenAuditFails() {
        XCTAssertFalse(ContactsBridge.walkCoveredStore(visited: 643, covered: nil))
    }

    func testWalkCoveredEmptyStore() {
        XCTAssertTrue(ContactsBridge.walkCoveredStore(visited: 0, covered: 0))
    }

    func testWalkDidNotCoverStoreWhenAuditCountsFewerCards() {
        XCTAssertFalse(ContactsBridge.walkCoveredStore(visited: 643, covered: 640))
    }
}
