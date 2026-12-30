@testable import PippinLib
import XCTest

/// pippin-l9gy: a `@ref` is only good for the snapshot that produced it, on the
/// page it was taken on. These tests cover the record and the checks, no node.
final class BrowserRefStalenessTests: XCTestCase {
    private func tempSession() throws -> String {
        let path = NSTemporaryDirectory() + "pippin-browser-refs-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }

    private let tree = [
        ElementRef(ref: "", role: "generic", name: "wrap", children: [
            ElementRef(ref: "@ref1", role: "button", name: "Submit"),
            ElementRef(ref: "@ref2", role: "textbox", name: "Email"),
        ]),
        ElementRef(ref: "@ref3", role: "link", name: "Help"),
    ]

    // MARK: - SnapshotRecord

    func testElementsListsEveryRefInTreeOrder() {
        let elements = SnapshotRecord.elements(of: tree)
        XCTAssertEqual(elements.map(\.ref), ["@ref1", "@ref2", "@ref3"])
        XCTAssertEqual(elements[0].name, "Submit")
        XCTAssertEqual(elements[2].role, "link")
    }

    func testRecordRoundTripsThroughTheSessionFile() throws {
        let session = try tempSession()
        let record = SnapshotRecord(
            url: "https://example.com/form",
            elements: SnapshotRecord.elements(of: tree)
        )
        try BrowserBridge.writeSnapshotRecord(record, sessionDir: session)
        XCTAssertEqual(BrowserBridge.readSnapshotRecord(sessionDir: session)?.url, "https://example.com/form")
        XCTAssertEqual(BrowserBridge.readSnapshotRecord(sessionDir: session)?.elements.count, 3)
    }

    func testDiscardRemovesTheRecord() throws {
        let session = try tempSession()
        try BrowserBridge.writeSnapshotRecord(
            SnapshotRecord(url: "https://example.com", elements: SnapshotRecord.elements(of: tree)),
            sessionDir: session
        )
        BrowserBridge.discardSnapshotRecord(sessionDir: session)
        XCTAssertNil(BrowserBridge.readSnapshotRecord(sessionDir: session))
    }

    // MARK: - verifyRef

    func testVerifyRefRefusesWithNoSnapshot() throws {
        let session = try tempSession()
        XCTAssertThrowsError(try BrowserBridge.verifyRef("@ref1", sessionDir: session)) { error in
            guard case let BrowserBridgeError.staleRef(ref, why) = error else {
                return XCTFail("expected staleRef, got \(error)")
            }
            XCTAssertEqual(ref, "@ref1")
            XCTAssertTrue(why.contains("no snapshot"), why)
        }
    }

    func testVerifyRefRefusesARefFromAnOlderSnapshot() throws {
        let session = try tempSession()
        // The newer snapshot has fewer elements, so @ref3 no longer exists.
        try BrowserBridge.writeSnapshotRecord(
            SnapshotRecord(url: "https://example.com/form", elements: [
                .init(ref: "@ref1", role: "button", name: "Submit"),
            ]),
            sessionDir: session
        )
        XCTAssertNoThrow(try BrowserBridge.verifyRef("@ref1", sessionDir: session))
        XCTAssertThrowsError(try BrowserBridge.verifyRef("@ref3", sessionDir: session)) { error in
            guard case let BrowserBridgeError.staleRef(ref, why) = error else {
                return XCTFail("expected staleRef, got \(error)")
            }
            XCTAssertEqual(ref, "@ref3")
            XCTAssertTrue(why.contains("last snapshot did not have"), why)
        }
    }

    // MARK: - click and fill refuse before touching the page

    func testClickRefusesAStaleRefAndNeverRunsNode() throws {
        let session = try tempSession()
        try BrowserBridge.writeSnapshotRecord(
            SnapshotRecord(url: "https://example.com/a", elements: [.init(ref: "@ref1", role: "button", name: "Go")]),
            sessionDir: session
        )
        XCTAssertThrowsError(try BrowserBridge.click(ref: "@ref9", sessionDir: session)) { error in
            guard case let BrowserBridgeError.staleRef(ref, _) = error else {
                return XCTFail("expected staleRef, got \(error)")
            }
            XCTAssertEqual(ref, "@ref9")
        }
    }

    func testFillRefusesWithNoSnapshot() throws {
        let session = try tempSession()
        XCTAssertThrowsError(try BrowserBridge.fill(ref: "@ref1", value: "x", sessionDir: session)) { error in
            guard case BrowserBridgeError.staleRef = error else {
                return XCTFail("expected staleRef, got \(error)")
            }
        }
    }

    // MARK: - Scripts and the STALE_REF mapping

    func testActionScriptsCheckTheExpectedPageBeforeTouchingAnElement() {
        let click = BrowserBridge.buildClickScript(
            ref: "@ref1", sessionDir: "/tmp/s", expectedURL: "https://example.com/a"
        )
        let fill = BrowserBridge.buildFillScript(
            ref: "@ref2", value: "x", sessionDir: "/tmp/s", expectedURL: "https://example.com/a"
        )
        for script in [click, fill] {
            XCTAssertTrue(script.contains("STALE_REF:"), script)
            XCTAssertTrue(script.contains("https://example.com/a"), script)
            let guardRange = try? XCTUnwrap(script.range(of: "pageUrl !== 'https://example.com/a'"))
            let touchRange = script.range(of: ".all()")
            XCTAssertNotNil(guardRange)
            XCTAssertNotNil(touchRange)
            if let guardRange, let touchRange {
                XCTAssertLessThan(guardRange.lowerBound, touchRange.lowerBound, "the page check must come first")
            }
        }
    }

    // MARK: - Error surface

    func testStaleRefErrorNamesTheRefAndTheFix() {
        let error = BrowserBridgeError.staleRef("@ref4", "the page changed")
        XCTAssertEqual(
            error.errorDescription,
            "Element reference @ref4 is stale: the page changed. Take a new snapshot with 'pippin browser snapshot'."
        )
        XCTAssertEqual(error.agentCode, "stale_ref")
        XCTAssertEqual(PippinExitCode.classify(error.agentCode), 5)
        XCTAssertEqual(error.nextStep, .none)
    }
}
