import JavaScriptCore
@testable import PippinLib
import XCTest

/// Runs the generated send script in JavaScriptCore against a fake Mail.
final class MailSendScriptBehaviorTests: XCTestCase {
    /// Like Mail, the outgoing message counts its attachments through the
    /// specifier's `length` and fails a call that reads them (-10000).
    private static let fakeMail = """
    var __sent = [];
    var __outgoing = [];
    function delay() {}
    function Path(p) { return p; }
    function Application() {
        return {
            accounts: function() {
                return [{name: function() { return 'Work'; }, emailAddresses: function() { return ['me@example.com']; }}];
            },
            outgoingMessages: __outgoing,
            OutgoingMessage: function(props) {
                var files = [];
                var attachments = function() { throw new Error('AppleEvent handler failed. (-10000)'); };
                attachments.push = function(a) { if (!__refuse) files.push(a.fileName); };
                Object.defineProperty(attachments, 'length', {get: function() { return files.length; }});
                return {
                    toRecipients: [], ccRecipients: [], bccRecipients: [], attachments: attachments,
                    send: function() { __sent.push(files); }, delete: function() {}
                };
            },
            Recipient: function(p) { return p; }, CcRecipient: function(p) { return p; },
            BccRecipient: function(p) { return p; }, Attachment: function(p) { return p; }
        };
    }
    """

    private func send(_ paths: [String], refuse: Bool = false, dryRun: Bool = false, from: String? = nil) throws -> (sent: String?, made: Int32?, error: String?) {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var __refuse = \(refuse);" + Self.fakeMail)
        context.evaluateScript(MailBridge.buildSendScript(
            to: ["a@example.com"], subject: "s", body: "b", from: from, attachmentPaths: paths, dryRun: dryRun
        ))
        let error = context.exception?.toString()
        context.exception = nil
        return (context.evaluateScript("JSON.stringify(__sent)")?.toString(), context.evaluateScript("__outgoing.length")?.toInt32(), error)
    }

    func testAttachmentsAreSentWithTheMessage() throws {
        let result = try send(["/tmp/a.pdf", "/tmp/b.pdf"])
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sent, #"[["/tmp/a.pdf","/tmp/b.pdf"]]"#)
    }

    func testNothingIsSentWhenMailDropsAnAttachment() throws {
        let result = try send(["/tmp/a.pdf"], refuse: true)
        XCTAssertTrue(result.error?.contains("MAILBRIDGE_ERR_ATTACH_FAILED") == true, result.error ?? "no error")
        XCTAssertEqual(result.sent, "[]")
    }

    /// Mail keeps every outgoing message made and saves it to Drafts (pippin-dbr6).
    func testADryRunSendsNothingAndMakesNoMessage() throws {
        let result = try send(["/tmp/a.pdf"], dryRun: true, from: "Work")
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sent, "[]")
        XCTAssertEqual(result.made, 0)
    }

    /// pippin-cr2j: an explicit --from shows in the preview with the address it sends as.
    func testPreviewShowsTheChosenAccountAndAddress() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var __refuse = false;" + Self.fakeMail)
        let value = context.evaluateScript(MailBridge.buildSendScript(
            to: ["a@example.com"], subject: "s", body: "b", from: "Work", dryRun: true
        ))
        XCTAssertNil(context.exception?.toString())
        let output = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(XCTUnwrap(value?.toString()).utf8)) as? [String: Any]
        )
        let details = try XCTUnwrap(output["details"] as? [String: String])
        XCTAssertEqual(details["fromAccount"], "Work")
        XCTAssertEqual(details["sender"], "me@example.com")
        XCTAssertNil(details["threaded"])
    }

    func testAnUnknownAccountIsRefusedBeforeAMessageIsMade() throws {
        for dryRun in [true, false] {
            let result = try send([], dryRun: dryRun, from: "Nope")
            XCTAssertTrue(result.error?.contains("MAILBRIDGE_ERR_ACCT_NOT_FOUND") == true, result.error ?? "no error")
            XCTAssertEqual(result.made, 0)
        }
    }
}
