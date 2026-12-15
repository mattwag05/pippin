import JavaScriptCore
@testable import PippinLib
import XCTest

/// Runs the generated send script in JavaScriptCore against a fake Mail.
final class MailSendScriptBehaviorTests: XCTestCase {
    /// Like Mail, the outgoing message counts its attachments through the
    /// specifier's `length` and fails a call that reads them (-10000).
    private static let fakeMail = """
    var __sent = [];
    function delay() {}
    function Path(p) { return p; }
    function Application() {
        return {
            accounts: function() { return [{}]; },
            outgoingMessages: [],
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

    private func send(_ paths: [String], refuse: Bool = false, dryRun: Bool = false) throws -> (sent: String?, error: String?) {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var __refuse = \(refuse);" + Self.fakeMail)
        context.evaluateScript(MailBridge.buildSendScript(
            to: ["a@example.com"], subject: "s", body: "b", attachmentPaths: paths, dryRun: dryRun
        ))
        let error = context.exception?.toString()
        context.exception = nil
        return (context.evaluateScript("JSON.stringify(__sent)")?.toString(), error)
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

    func testADryRunSendsNothing() throws {
        let result = try send(["/tmp/a.pdf"], dryRun: true)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sent, "[]")
    }
}
