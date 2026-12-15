@testable import PippinLib
import XCTest

/// A client written against the old schema passes `alert` as a string. It must still
/// reach the CLI, not be dropped because the argument became an array (pippin-v8xx).
final class MCPScalarArrayArgTests: XCTestCase {
    func testCalendarAlertAcceptsStringOrArray() throws {
        for name in ["calendar_create", "calendar_edit"] {
            let tool = try XCTUnwrap(MCPToolRegistry.tool(named: name))
            let base: [String: JSONValue] = ["id": .string("E1"), "title": .string("T"), "start": .string("2026-03-07")]
            XCTAssertNoThrow(try SchemaValidator.validate(
                args: .object(["id": .string("E1"), "title": .string("T"), "start": .string("2026-03-07"), "alert": .string("15m")].filter { tool.inputSchema["properties"]?[$0.key] != nil }),
                against: tool.inputSchema
            ), "the server validates before it builds argv")
            let scalar = try tool.buildArgs(.object(base.merging(["alert": .string("15m")]) { $1 }))
            XCTAssertTrue(scalar.contains("--alert=15m"), "\(name): \(scalar)")
            let list = try tool.buildArgs(.object(base.merging(["alert": .array([.string("15m"), .string("1d")])]) { $1 }))
            XCTAssertTrue(list.contains("--alert=15m") && list.contains("--alert=1d"), "\(name): \(list)")
        }
    }
}
