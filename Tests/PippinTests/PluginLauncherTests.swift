import Foundation
import XCTest

/// `plugin/scripts/pippin-mcp.sh` on a machine that cannot run Pippin, such as
/// a Linux cloud session (pippin-8atb).
final class PluginLauncherTests: XCTestCase {
    func testOffMacOSEveryRequestGetsTheReason() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("pippin-launcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let uname = bin.appendingPathComponent("uname")
        try "#!/bin/sh\necho Linux\n".write(to: uname, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: uname.path)

        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [root.appendingPathComponent("plugin/scripts/pippin-mcp.sh").path]
        process.environment = ["PATH": "\(bin.path):/usr/bin:/bin", "HOME": bin.path]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Claude Code probes with `server/discover` before it sends `initialize`.
        stdin.fileHandleForWriting.write(Data("""
        {"jsonrpc":"2.0","id":"probe-1","method":"server/discover","params":{"clientInfo":{"name":"x"}}}
        {"jsonrpc":"2.0","method":"notifications/x"}
        {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}

        """.utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let replies = try output.split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
        XCTAssertEqual(process.terminationStatus, 127)
        XCTAssertEqual(replies.count, 2)
        XCTAssertEqual(replies.first?["id"] as? String, "probe-1")
        XCTAssertEqual(replies.last?["id"] as? Int, 0)
        for reply in replies {
            let message = (reply["error"] as? [String: Any])?["message"] as? String
            XCTAssertTrue(message?.contains("only runs on macOS") == true, "\(reply)")
        }
    }
}
