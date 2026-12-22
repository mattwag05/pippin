@testable import PippinLib
import XCTest

final class RemoteSetupTests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "remote-setup-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private final class Calls: @unchecked Sendable {
        var log: [[String]] = []
        let lock = NSLock()
        func add(_ call: [String]) {
            lock.lock(); log.append(call); lock.unlock()
        }
    }

    private func setup(_ calls: Calls, serve: String = #"{"TCP":{}}"#, funnelStatus: Int32 = 0) -> RemoteSetup {
        RemoteSetup(directory: dir, run: { exe, args in
            calls.add([exe] + args)
            switch args.first {
            case "status": return (0, #"{"BackendState":"Running","Self":{"DNSName":"mac.example.ts.net."}}"#)
            case "serve": return (0, serve)
            case "funnel": return (funnelStatus, funnelStatus == 0 ? "" : "Funnel is not enabled")
            case "print": return (0, "state = running")
            default: return (0, "")
            }
        }, uid: 501, tailscale: "/fake/tailscale")
    }

    func testDnsNameNeedsARunningTailnet() throws {
        XCTAssertEqual(try RemoteSetup.dnsName(statusJSON: #"{"BackendState":"Running","Self":{"DNSName":"a.b.ts.net."}}"#), "a.b.ts.net")
        XCTAssertThrowsError(try RemoteSetup.dnsName(statusJSON: #"{"BackendState":"Stopped","Self":{"DNSName":"a.b.ts.net."}}"#))
    }

    func testDetectsAnotherServiceOn443() {
        let serve = #"{"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8787"}}}}}"#
        XCTAssertEqual(try RemoteSetup.otherServiceOn443(serveJSON: serve, host: "mac.example.ts.net", port: 8790), "/ -> http://127.0.0.1:8787")
        let ours = #"{"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8790"}}}}}"#
        XCTAssertNil(try RemoteSetup.otherServiceOn443(serveJSON: ours, host: "mac.example.ts.net", port: 8790))
        XCTAssertNil(try RemoteSetup.otherServiceOn443(serveJSON: #"{"TCP":{}}"#, host: "mac.example.ts.net", port: 8790))
        XCTAssertThrowsError(try RemoteSetup.otherServiceOn443(serveJSON: "error: not logged in", host: "mac.example.ts.net", port: 8790),
                             "unreadable serve status must fail closed")
    }

    func testSetupRefusesToPublishSomeoneElsesPort443() throws {
        let calls = Calls()
        let busy = #"{"Web":{"mac.example.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8787"}}}}}"#
        let remote = setup(calls, serve: busy)
        XCTAssertThrowsError(try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, pippinPath: "/x/pippin")) { error in
            guard case RemoteSetupError.port443Busy = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(calls.log.contains { $0.contains("funnel") }, "funnel must not run")
        XCTAssertFalse(FileManager.default.fileExists(atPath: remote.plistPath))
    }

    func testSetupWithTailscaleInstallsAgentThenFunnel() throws {
        let calls = Calls()
        let remote = setup(calls)
        let status = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, pippinPath: "/x/pippin")
        XCTAssertEqual(status.url, "https://mac.example.ts.net/mcp")
        let plist = try XCTUnwrap(remote.loaded())
        XCTAssertEqual(plist["ProgramArguments"] as? [String],
                       ["/x/pippin", "mcp-server", "--http", "8790", "--public-url", "https://mac.example.ts.net"])
        let bootstrap = try XCTUnwrap(calls.log.firstIndex { $0.contains("bootstrap") })
        let funnel = try XCTUnwrap(calls.log.firstIndex { $0.contains("funnel") })
        XCTAssertLessThan(bootstrap, funnel)
        XCTAssertTrue(calls.log[funnel].contains("http://127.0.0.1:8790"))
    }

    func testFailedFunnelRollsBackTheAgent() throws {
        let calls = Calls()
        let remote = setup(calls, funnelStatus: 1)
        XCTAssertThrowsError(try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, pippinPath: "/x/pippin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: remote.plistPath))
    }

    func testExternalTunnelSkipsTailscaleAndKeepsWritesFlag() throws {
        let calls = Calls()
        let remote = setup(calls)
        let status = try remote.setup(port: 9000, publicURL: "https://pippin.example.com/", writes: true, apps: "calendar", pippinPath: "/x/pippin")
        XCTAssertEqual(status.url, "https://pippin.example.com/mcp")
        XCTAssertEqual(status.tunnel, "external")
        XCTAssertFalse(calls.log.contains { $0.contains("funnel") || $0.contains("status") })
        let args = try XCTUnwrap(remote.loaded()?["ProgramArguments"] as? [String])
        XCTAssertTrue(args.contains("--allow-writes"))
        XCTAssertEqual(Array(args.suffix(2)), ["--apps", "calendar"])

        let shown = try remote.status(clients: 2)
        XCTAssertEqual(shown.url, "https://pippin.example.com/mcp")
        XCTAssertEqual(shown.port, 9000)
        XCTAssertTrue(shown.writes)
        XCTAssertEqual(shown.running, true)

        try remote.disable()
        XCTAssertNil(remote.loaded())
        XCTAssertFalse(calls.log.contains { $0.contains("off") }, "setup did not turn Funnel on, so disable must not turn it off")
    }

    // MARK: Private Tailscale Serve for agents

    func testServeSetupPublishesOnlyTheChosenPrivatePort() throws {
        let calls = Calls()
        let remote = setup(calls)
        let status = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: 8448,
                                      agentTokens: true, noOAuth: true, pippinPath: "/x/pippin")
        XCTAssertEqual(status.url, "https://mac.example.ts.net:8448/mcp")
        XCTAssertEqual(status.tunnel, "tailscale-serve")
        XCTAssertTrue(status.agentTokens)
        XCTAssertFalse(status.oauth)
        XCTAssertFalse(calls.log.contains { $0.contains("funnel") }, "Serve setup must never touch Funnel")
        let serve = try XCTUnwrap(calls.log.first { $0.contains("--bg") })
        XCTAssertEqual(Array(serve.dropFirst()), ["serve", "--bg", "--https=8448", "http://127.0.0.1:8790"])
        let args = try XCTUnwrap(remote.loaded()?["ProgramArguments"] as? [String])
        XCTAssertEqual(args, ["/x/pippin", "mcp-server", "--http", "8790", "--public-url", "https://mac.example.ts.net:8448",
                              "--agent-tokens", "--no-oauth"])

        let shown = try remote.status(clients: 0)
        XCTAssertEqual(shown.tunnel, "tailscale-serve")
        XCTAssertFalse(shown.oauth)

        try remote.disable()
        let off = try XCTUnwrap(calls.log.last { $0.contains("off") })
        XCTAssertEqual(Array(off.dropFirst()), ["serve", "--https=8448", "off"])
    }

    func testServeSetupRefusesAPortInUseOrPublic() throws {
        let busy = #"{"Web":{"mac.example.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#
        let funnel = #"{"AllowFunnel":{"mac.example.ts.net:8448":true},"Web":{"mac.example.ts.net:8448":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8790"}}}}}"#
        let tcp = #"{"TCP":{"8448":{"TCPForward":"127.0.0.1:22"}}}"#
        for (serve, port) in [(busy, 8443), (funnel, 8448), (tcp, 8448)] {
            let calls = Calls()
            let remote = setup(calls, serve: serve)
            XCTAssertThrowsError(try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: port,
                                                  agentTokens: true, noOAuth: true, pippinPath: "/x/pippin")) { error in
                guard case RemoteSetupError.servePortBusy = error else { return XCTFail("\(error)") }
            }
            XCTAssertFalse(calls.log.contains { $0.contains("--bg") }, "nothing may be published")
            XCTAssertFalse(FileManager.default.fileExists(atPath: remote.plistPath))
        }
        // Switching takes the old address down: Funnel to Serve, and one Serve port to another.
        let switching = Calls()
        let remote = setup(switching)
        _ = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, pippinPath: "/x/pippin")
        _ = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: 8448,
                             agentTokens: true, noOAuth: true, pippinPath: "/x/pippin")
        XCTAssertTrue(switching.log.contains { Array($0.dropFirst()) == ["funnel", "--https=443", "off"] })
        _ = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: 8449,
                             agentTokens: true, noOAuth: true, pippinPath: "/x/pippin")
        XCTAssertTrue(switching.log.contains { Array($0.dropFirst()) == ["serve", "--https=8448", "off"] })
        let offs = switching.log.filter { $0.contains("off") }.count
        _ = try remote.setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: 8449,
                             agentTokens: true, noOAuth: true, pippinPath: "/x/pippin")
        XCTAssertEqual(switching.log.filter { $0.contains("off") }.count, offs, "re-running the same setup turns nothing off")

        // Another port being busy is fine.
        let calls = Calls()
        XCTAssertNoThrow(try setup(calls, serve: busy).setup(port: 8790, publicURL: nil, writes: false, apps: nil, servePort: 8448,
                                                             agentTokens: true, pippinPath: "/x/pippin"))
    }
}
