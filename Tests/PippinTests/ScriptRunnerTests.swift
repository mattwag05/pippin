@testable import PippinLib
import XCTest

/// Tests for the shared osascript runner. Uses real `/usr/bin/osascript`
/// so we exercise the actual SIGTERM path for timeouts.
final class ScriptRunnerTests: XCTestCase {
    // MARK: - Success path

    func testSimpleScriptReturnsStdout() throws {
        let out = try ScriptRunner.run("'hello from JXA'", timeoutSeconds: 10)
        XCTAssertEqual(out, "hello from JXA")
    }

    // MARK: - Timeout without appName: single timeout, no retry

    func testTimeoutWithoutAppNameThrowsImmediately() {
        // Script sleeps ~10s via JXA — guaranteed to exceed the 2s timeout.
        let script = "delay(10); 'never'"
        let start = Date()
        XCTAssertThrowsError(
            try ScriptRunner.run(script, timeoutSeconds: 2, appName: nil)
        ) { err in
            guard case ScriptRunnerError.timeout = err else {
                XCTFail("Expected .timeout, got \(err)")
                return
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        // Single timeout ≈ 2s + cleanup; retry would roughly double this.
        XCTAssertLessThan(elapsed, 6.0, "Saw \(elapsed)s — looks like a retry happened when it shouldn't")
    }

    // MARK: - One deadline: launch first, run once

    func testAppNotRunningIsLaunchedInsideTheSameDeadline() throws {
        let path = NSTemporaryDirectory() + "pippin-runs-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: path) }
        nonisolated(unsafe) var launchCalls: [String] = []
        let start = Date()
        XCTAssertThrowsError(
            try ScriptRunner.run(
                appendThenHang(path), timeoutSeconds: 3, appName: "TestApp", idempotent: true,
                launcher: { launchCalls.append($0); Thread.sleep(forTimeInterval: 2) },
                isAppRunning: { _ in false }
            )
        ) { err in
            guard case ScriptRunnerError.timeout = err else { return XCTFail("Expected .timeout, got \(err)") }
        }
        XCTAssertEqual(launchCalls, ["TestApp"])
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").count, 1)
        // 3s in all, launch included. The old relaunch-and-retry took 3 + 2 + 3.
        XCTAssertLessThan(Date().timeIntervalSince(start), 4.5)
    }

    func testRunningAppIsNotRelaunched() throws {
        nonisolated(unsafe) var launchCalls = 0
        let out = try ScriptRunner.run(
            "'ok'", timeoutSeconds: 10, appName: "TestApp", idempotent: true,
            launcher: { _ in launchCalls += 1 }, isAppRunning: { _ in true }
        )
        XCTAssertEqual(out, "ok")
        XCTAssertEqual(launchCalls, 0)
    }

    /// pippin-nh3g: a stdio MCP server runs its in-process tools in its own
    /// long-lived process, so the old uptime-based "time already used" term
    /// measured server uptime, not command time. After 55s of uptime every
    /// call computed a negative budget and failed before osascript even
    /// started, which NotesBridge reported as "Notes automation timed out.
    /// Ensure Notes.app is running." Age this process like a server between
    /// requests: once it is older than the whole 55s budget, a call must still
    /// run. In a full run the process is usually old enough without waiting.
    func testSecondCommandAfterLongIdleStillRunsUnderMCP() throws {
        XCTAssertEqual(try ScriptRunner.run("'first'", timeoutSeconds: 10, underMCP: true), "first")
        let age = try Date().timeIntervalSince(XCTUnwrap(ProcessTable.startTime(of: getpid())))
        Thread.sleep(forTimeInterval: max(0, ScriptRunner.mcpCommandBudgetSeconds + 1 - age))
        XCTAssertEqual(try ScriptRunner.run("'second'", timeoutSeconds: 10, underMCP: true), "second")
    }

    func testBudgetIsClampedToTheMCPCommandCeiling() {
        XCTAssertEqual(ScriptRunner.budget(requested: 90, underMCP: false), 90)
        XCTAssertEqual(ScriptRunner.budget(requested: 90, underMCP: true), 55)
        XCTAssertEqual(ScriptRunner.budget(requested: 35, underMCP: true), 35)
    }

    func testSpentMCPBudgetAbortsBeforeRunningTheScript() {
        let path = NSTemporaryDirectory() + "pippin-runs-\(UUID().uuidString)"
        // The pre-flight guard has no clock of its own, so drive it through a
        // zero-second request.
        XCTAssertThrowsError(try ScriptRunner.run(appendThenHang(path), timeoutSeconds: 0)) { err in
            guard case ScriptRunnerError.launchAborted = err else { return XCTFail("Expected .launchAborted, got \(err)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// The pre-flight guard fires before osascript starts, so nothing ran:
    /// the error must say that, but its agent code must stay "timeout" so
    /// existing retry logic and the exit-7 classification still match.
    func testLaunchAbortedKeepsTheTimeoutAgentCodeAndAnHonestMessage() {
        let error = AgentError.from(ScriptRunnerError.launchAborted(seconds: 0))
        XCTAssertEqual(error.error.code, "timeout")
        XCTAssertTrue(error.error.nextStep.retryable)
        XCTAssertEqual(PippinExitCode.classify(error.error.code), 7)
        XCTAssertTrue(
            error.error.message.contains("nothing ran"),
            "the message must say no script ran, got: \(error.error.message)"
        )
    }

    // MARK: - Writes run once (pippin-z84j)

    /// JXA that appends one line to `path` and then outlives any short timeout.
    private func appendThenHang(_ path: String) -> String {
        """
        var app = Application.currentApplication(); app.includeStandardAdditions = true;
        app.doShellScript("echo run >> '\(path)'"); delay(10); 'never'
        """
    }

    func testTimeoutDoesNotRerunScriptUnlessIdempotent() throws {
        let path = NSTemporaryDirectory() + "pippin-runs-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: path) }
        nonisolated(unsafe) var launchCalls = 0
        XCTAssertThrowsError(
            try ScriptRunner.run(appendThenHang(path), timeoutSeconds: 3, appName: "TestApp", launcher: { _ in launchCalls += 1 })
        ) { err in
            guard case ScriptRunnerError.timeout = err else { return XCTFail("Expected .timeout, got \(err)") }
        }
        let runs = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").count
        XCTAssertEqual(runs, 1, "a script that is not marked idempotent must run exactly once")
        XCTAssertEqual(launchCalls, 0)
    }

    func testSignalDeathNotFromOurTimerIsACrashAndIsNotRetried() {
        let script = """
        ObjC.import('Foundation');
        var app = Application.currentApplication(); app.includeStandardAdditions = true;
        app.doShellScript('kill -KILL ' + $.NSProcessInfo.processInfo.processIdentifier); delay(10); 'never'
        """
        nonisolated(unsafe) var launchCalls = 0
        XCTAssertThrowsError(
            try ScriptRunner.run(script, timeoutSeconds: 30, appName: "TestApp", idempotent: true, launcher: { _ in launchCalls += 1 }, isAppRunning: { _ in true })
        ) { err in
            guard case let ScriptRunnerError.crashed(signal) = err else { return XCTFail("Expected .crashed, got \(err)") }
            XCTAssertEqual(signal, SIGKILL)
        }
        XCTAssertEqual(launchCalls, 0, "a crash must not trigger the relaunch")
    }

    func testOutcomeUnknownIsNotRetryableAndPointsAtAStateCheck() {
        let error = AgentError.from(ScriptRunnerError.outcomeUnknown(app: "Notes")).error
        XCTAssertEqual(error.code, "outcome_unknown")
        XCTAssertFalse(error.nextStep.retryable)
        XCTAssertEqual(error.nextStep.nextCall?.tool, "notes_list")
        XCTAssertEqual(AgentError.from(ScriptRunnerError.crashed(signal: 11)).error.code, "script_crashed")
        XCTAssertFalse(AgentError.from(ScriptRunnerError.crashed(signal: 11)).error.nextStep.retryable)
    }

    // MARK: - Success on first try skips launcher

    func testSuccessSkipsLauncher() throws {
        nonisolated(unsafe) var launchCalls: [String] = []
        let launcher: ScriptRunner.AppLauncher = { name in
            launchCalls.append(name)
        }

        let out = try ScriptRunner.run(
            "'ok'",
            timeoutSeconds: 10,
            appName: "TestApp",
            launcher: launcher
        )
        XCTAssertEqual(out, "ok")
        XCTAssertEqual(launchCalls, [], "Launcher must not fire when the script succeeds")
    }

    // MARK: - Automation pre-check fast-fail (pippin-qjf)

    func testAutomationDeniedFastFailsWithoutRunningScript() {
        // A script that would otherwise block for ~10s. With the injected check
        // returning .deny, run() must throw .automationDenied immediately and
        // never launch osascript.
        let script = "delay(10); 'never'"
        let denyCheck: ScriptRunner.AutomationCheck = { _, _ in .deny }
        let start = Date()
        XCTAssertThrowsError(
            try ScriptRunner.run(
                script,
                timeoutSeconds: 10,
                automationBundleID: "com.apple.mail",
                automationCheck: denyCheck
            )
        ) { err in
            guard case let ScriptRunnerError.automationDenied(bundleID) = err else {
                XCTFail("Expected .automationDenied, got \(err)")
                return
            }
            XCTAssertEqual(bundleID, "com.apple.mail")
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "Fast-fail took \(elapsed)s — the blocking script appears to have run")
    }

    func testAutomationAllowedRunsScript() throws {
        let allowCheck: ScriptRunner.AutomationCheck = { _, _ in .allow }
        let out = try ScriptRunner.run(
            "'ok'",
            timeoutSeconds: 10,
            automationBundleID: "com.apple.mail",
            automationCheck: allowCheck
        )
        XCTAssertEqual(out, "ok")
    }

    func testNoBundleIDSkipsAutomationCheck() throws {
        // With no automationBundleID the check is never consulted, even one that
        // would deny — preserves the existing call-site behavior.
        nonisolated(unsafe) var consulted = false
        let denyCheck: ScriptRunner.AutomationCheck = { _, _ in
            consulted = true
            return .deny
        }
        let out = try ScriptRunner.run("'ok'", timeoutSeconds: 10, automationCheck: denyCheck)
        XCTAssertEqual(out, "ok")
        XCTAssertFalse(consulted, "Automation check must not run when no bundle id is supplied")
    }

    // MARK: - Non-zero exit maps to nonZeroExit

    func testNonZeroExitThrowsNonZeroExit() {
        // JXA script that throws — osascript exits non-zero with stderr.
        let script = "throw new Error('boom')"
        XCTAssertThrowsError(
            try ScriptRunner.run(script, timeoutSeconds: 10)
        ) { err in
            guard case let ScriptRunnerError.nonZeroExit(msg) = err else {
                XCTFail("Expected .nonZeroExit, got \(err)")
                return
            }
            XCTAssertTrue(msg.contains("boom"), "stderr should include 'boom', got: \(msg)")
        }
    }

    // MARK: - Script body stays out of argv (SEC-11)

    func testScriptBodyIsNotOnTheChildArgv() throws {
        let marker = "SECRET-MARKER-\(UUID().uuidString)"
        let script = """
        ObjC.import('Foundation');
        var marker = '\(marker)';
        ObjC.deepUnwrap($.NSProcessInfo.processInfo.arguments).join('|');
        """
        let out = try ScriptRunner.run(script, timeoutSeconds: 10)
        XCTAssertFalse(out.contains(marker), "script body leaked into osascript argv: \(out.prefix(200))")
    }

    func testLargeScriptBodyRunsViaStdin() throws {
        let padding = String(repeating: "x", count: 300_000)
        let out = try ScriptRunner.run("var p = '\(padding)'; p.length", timeoutSeconds: 20)
        XCTAssertEqual(out, "300000")
    }

    // MARK: - Exit status decides success (REL-6)

    func testStderrNoiseOnZeroExitIsNotAFailure() throws {
        // console.log writes to stderr; the script itself succeeded.
        let out = try ScriptRunner.run("console.log('noise'); 'ok'", timeoutSeconds: 10)
        XCTAssertEqual(out, "ok")
    }
}
