@testable import PippinLib
import XCTest

/// MCP 2026-07-28 (stateless) alongside the older `initialize` handshake.
final class ProtocolVersionTests: XCTestCase {
    private func call(_ json: String) async throws -> [String: Any] {
        let request = try JSONDecoder().decode(JSONRPCRequest.self, from: Data(json.utf8))
        let handled = await MCPDispatcher.handle(request, pippinPath: "/bin/echo")
        let response = try XCTUnwrap(handled)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
    }

    private func meta(_ version: String) -> String {
        #"{"io.modelcontextprotocol/protocolVersion":"\#(version)","io.modelcontextprotocol/clientCapabilities":{}}"#
    }

    func testInitializeEchoesASupportedLegacyVersion() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}"#)
        XCTAssertEqual((root["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
    }

    func testInitializeOffersNewestLegacyVersionForAnUnknownOne() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}"#)
        XCTAssertEqual((root["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
    }

    func testDiscoverAdvertisesVersionsAndCacheHints() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":\#(meta("2026-07-28"))}}"#)
        let result = try XCTUnwrap(root["result"] as? [String: Any])
        let versions = try XCTUnwrap(result["supportedVersions"] as? [String])
        XCTAssertEqual(versions.first, "2026-07-28")
        XCTAssertTrue(versions.contains("2024-11-05"))
        XCTAssertEqual(result["resultType"] as? String, "complete")
        XCTAssertNotNil(result["ttlMs"] as? Int)
        XCTAssertEqual(result["cacheScope"] as? String, "public")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let serverInfo = (result["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any]
        XCTAssertEqual(serverInfo?["name"] as? String, "pippin")
    }

    func testDiscoverWorksWithoutMeta() async throws {
        // Clients MAY probe with server/discover on stdio before knowing the version.
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"server/discover"}"#)
        XCTAssertNotNil((root["result"] as? [String: Any])?["supportedVersions"])
    }

    func testUnsupportedVersionInMetaIsRejected() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":\#(meta("1900-01-01"))}}"#)
        let error = try XCTUnwrap(root["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32022)
        let data = try XCTUnwrap(error["data"] as? [String: Any])
        XCTAssertEqual(data["requested"] as? String, "1900-01-01")
        XCTAssertTrue((data["supported"] as? [String])?.contains("2026-07-28") == true)
    }

    func testToolsListCarriesResultTypeAndCacheHints() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":\#(meta("2026-07-28"))}}"#)
        let result = try XCTUnwrap(root["result"] as? [String: Any])
        XCTAssertEqual(result["resultType"] as? String, "complete")
        XCTAssertNotNil(result["ttlMs"] as? Int)
        XCTAssertEqual(result["cacheScope"] as? String, "private", "lists differ per agent")
        XCTAssertNotNil((result["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"])
    }

    func testStatelessRequestsMustNameTheirCapabilities() async throws {
        for meta in [#"{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}"#,
                     #"{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":true}"#] {
            let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":\#(meta)}}"#)
            XCTAssertEqual((root["error"] as? [String: Any])?["code"] as? Int, -32602)
        }
        // Older clients never send the key.
        let old = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-11-25"}}}"#)
        XCTAssertNotNil(old["result"])
    }

    func testAWrongProtocolLabelIsRefused() async throws {
        let root = try await call(#"{"jsonrpc":"1.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual((root["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    func testToolResultsComeAsTextAndAsStructure() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reminders_create","arguments":{}}}"#)
        let result = try XCTUnwrap(root["result"] as? [String: Any])
        let text = try XCTUnwrap(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
        XCTAssertEqual(parsed, result["structuredContent"] as? NSDictionary)
    }

    func testToolCallResultCarriesResultType() async throws {
        let root = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reminders_create","arguments":{},"_meta":\#(meta("2026-07-28"))}}"#)
        XCTAssertEqual((root["result"] as? [String: Any])?["resultType"] as? String, "complete")
    }
}
