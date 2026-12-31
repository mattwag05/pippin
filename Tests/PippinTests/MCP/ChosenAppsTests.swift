@testable import PippinLib
import XCTest

/// The switches a person sets where Pippin was installed with one click.
final class ChosenAppsTests: XCTestCase {
    private func chosen(_ environment: [String: String]) -> Set<String>? { McpServerCommand.chosenApps(environment) }

    func testNothingSwitchedOffLeavesEverythingAsItWas() {
        XCTAssertNil(chosen([:]))
        XCTAssertNil(chosen(["PIPPIN_USE_MAIL": "true", "PIPPIN_USE_NOTES": "1", "PIPPIN_USE_MEMOS": ""]))
        XCTAssertNil(chosen(["PIPPIN_USE_MAIL": "${user_config.mail}"]), "an app that has no such setting shows none, so nothing was turned off")
    }

    func testASwitchTurnsOffOneAppAndNothingElse() throws {
        let all = Set(MCPToolRegistry.tools.map(MCPDispatcher.app(of:)))
        for value in ["false", "False", "0", "off", "no", "nonsense"] {
            XCTAssertEqual(chosen(["PIPPIN_USE_MAIL": value]), all.subtracting(["mail"]), value)
        }
        let some = try XCTUnwrap(chosen(["PIPPIN_USE_MAIL": "false", "PIPPIN_USE_MESSAGES": "false"]))
        XCTAssertEqual(some, all.subtracting(["mail", "messages"]))
        XCTAssertTrue(some.isSuperset(of: ["setup", "doctor", "batch"]), "the ones that are no app stay")
    }

    private func call(_ tool: String, _ arguments: JSONValue, apps: Set<String>) async throws -> JSONRPCResponse {
        var caller = CallerIdentity.local
        caller.scope = AgentScope(apps: apps.sorted())
        let message = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .int(1), "method": .string("tools/call"), "params": .object(["name": .string(tool), "arguments": arguments]),
        ])
        let request = try JSONDecoder().decode(JSONRPCRequest.self, from: JSONEncoder().encode(message))
        let response = await MCPDispatcher.handle(request, pippinPath: "/usr/bin/false", apps: apps, caller: caller, runner: { argv in
            XCTFail("ran \(argv)")
            return ("{}", false)
        })
        return try XCTUnwrap(response)
    }

    func testAnAppThatIsOffIsOffInToolsThatRunOthers() async throws {
        let apps = try XCTUnwrap(chosen(["PIPPIN_USE_MAIL": "false"]))
        let direct = try await call("mail_accounts", .object([:]), apps: apps)
        XCTAssertNotNil(direct.error)
        let batch = try await call("batch", .object(["calls": .array([.object(["tool": .string("mail_accounts"), "arguments": .object([:])])])]), apps: apps)
        XCTAssertEqual(batch.result?["structuredContent"]?["error"]?["code"]?.stringValue, "batch_refused")
        let entries = try await call("batch", .object(["entries": .array([.object(["cmd": .string("mail"), "args": .array([.string("accounts")])])])]), apps: apps)
        XCTAssertEqual(entries.result?["structuredContent"]?["error"]?["code"]?.stringValue, "batch_refused")
        let job = try await call("job_run", .object(["argv": .array([.string("mail"), .string("accounts")])]), apps: apps)
        XCTAssertEqual(job.result?["structuredContent"]?["error"]?["code"]?.stringValue, "outside_agent_limits")
    }

    func testAnAppThatIsOffIsNotWrittenToEither() {
        XCTAssertThrowsError(try AgentScope.requireApp("reminders", scope: AgentScope(apps: ["memos"]), caller: "local")) {
            XCTAssertTrue($0.localizedDescription.contains("turned reminders off"))
        }
        XCTAssertNoThrow(try AgentScope.requireApp("reminders", scope: nil, caller: "local"))
        // An agent with a token keeps the write tools the owner named for it.
        XCTAssertNoThrow(try AgentScope.requireApp("reminders", scope: AgentScope(apps: ["memos"]), caller: "agent:a"))
    }

    /// Work done while an app was still on is out of reach once it is off.
    func testAnAppThatIsOffIsOffInTheLogInUndoAndInOldJobs() throws {
        let off = AgentScope(apps: ["calendar", "messages", "job", "undo", "action"])
        func reaches(_ argv: [String], scope: AgentScope? = off, caller: String? = "local") -> Bool { AgentScope.reaches(argv: argv, scope: scope, caller: caller) }
        XCTAssertTrue(reaches(["calendar", "today"]))
        XCTAssertFalse(reaches(["mail", "list"]))
        XCTAssertFalse(reaches(["digest"]), "it may have read Mail")
        XCTAssertTrue(reaches(["digest"], scope: nil))
        XCTAssertTrue(reaches(["mail", "list"], caller: "agent:a"), "it has its own limits")
        let dir = NSTemporaryDirectory() + "pippin-off-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir + "/undo", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertTrue(off.limits(app: "mail"), "Mail shows names from Contacts, so a child leaves them out")
        XCTAssertFalse(AgentScope.reaches(app: "contacts", scope: off, caller: "local"))
        XCTAssertTrue(AgentScope.reaches(app: "contacts", scope: off, caller: nil))
    }

    func testMessagesKeepTheOwnersListWhenAnotherAppIsOff() throws {
        var caller = CallerIdentity.local
        caller.scope = AgentScope(apps: ["messages"])
        XCTAssertNil(MessagesVisibility.visible(config: nil, environment: caller.childEnvironment))
        let named = try JSONDecoder().decode(PippinConfig.self, from: Data(#"{"messages":{"visibleToAgents":["a"]}}"#.utf8))
        XCTAssertEqual(MessagesVisibility.visible(config: named, environment: caller.childEnvironment), ["a"])
    }

    func testTheManifestHasASwitchForEveryApp() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mcpb/manifest.json").path
        let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        for app in SetupApp.allCases.map(\.rawValue) {
            let option = manifest["user_config"]?[app]
            XCTAssertEqual(option?["type"]?.stringValue, "boolean", app)
            XCTAssertEqual(option?["default"]?.boolValue, true, app)
            XCTAssertEqual(manifest["server"]?["mcp_config"]?["env"]?["PIPPIN_USE_\(app.uppercased())"]?.stringValue, "${user_config.\(app)}")
        }
    }
}
