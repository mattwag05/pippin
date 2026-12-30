import Foundation

// MARK: - BrowserBridge

public enum BrowserBridge {
    // MARK: - Default Session Directory

    public static var defaultSessionDir: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".local/share/pippin/browser-session").path
    }

    // MARK: - Availability Checks

    /// Returns true if node is available on PATH.
    public static func isNodeAvailable() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["node"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// What `pippin browser` needs from Playwright, as seen by the runtime.
    public enum PlaywrightReadiness: Equatable, Sendable {
        /// The module resolves and the WebKit executable exists.
        case ready
        /// `require('playwright')` would fail in the browser runtime.
        case moduleMissing
        /// The module resolves, but its WebKit browser is not installed.
        case browserMissing
        /// A probe timed out or failed for another reason.
        case probeFailed(String)
    }

    /// Upper bound for each readiness probe, so `pippin doctor` cannot hang.
    static let playwrightProbeTimeoutSeconds = 5

    /// Loads `playwright` the way browser operations do: a temporary Node
    /// script run with the runtime's environment. Prints `resolved` or
    /// `missing`. It loads rather than only resolving the module, so an install
    /// that resolves but throws on load fails the probe instead of passing it.
    static let playwrightModuleProbeScript = """
    try {
        require.resolve('playwright');
    } catch (e) {
        if (e && e.code === 'MODULE_NOT_FOUND') { console.log('missing'); process.exit(0); }
        throw e;
    }
    require('playwright');
    console.log('resolved');
    """

    /// Checks that the WebKit browser Playwright launches is on disk. Prints
    /// `present` or `absent`.
    static let playwrightBrowserProbeScript = """
    const fs = require('fs');
    let executable = '';
    try { executable = require('playwright').webkit.executablePath(); } catch (e) {}
    console.log(executable && fs.existsSync(executable) ? 'present' : 'absent');
    """

    /// Probes Playwright readiness with the same environment the browser runtime
    /// uses (pippin-eru6). Never invokes npx, so it cannot download packages or
    /// prompt, and each probe is bounded by `playwrightProbeTimeoutSeconds`.
    public static func playwrightReadiness() -> PlaywrightReadiness {
        let module = Result { try runNodeScript(playwrightModuleProbeScript, timeoutSeconds: playwrightProbeTimeoutSeconds) }
        // The browser probe needs `require('playwright')`, so it only runs once
        // the module resolves.
        let browser: Result<String, Error>? = (try? module.get()) == "resolved"
            ? Result { try runNodeScript(playwrightBrowserProbeScript, timeoutSeconds: playwrightProbeTimeoutSeconds) }
            : nil
        return classifyPlaywrightProbe(module: module, browser: browser)
    }

    /// Pure classification of the two probe outputs. `browser` is nil when the
    /// browser probe did not run.
    static func classifyPlaywrightProbe(
        module: Result<String, Error>,
        browser: Result<String, Error>?
    ) -> PlaywrightReadiness {
        switch module {
        case let .failure(error):
            return .probeFailed("module probe: \(error.localizedDescription)")
        case .success("missing"):
            return .moduleMissing
        case .success("resolved"):
            break
        case let .success(output):
            return .probeFailed("module probe: unexpected output '\(output)'")
        }
        switch browser {
        case nil:
            return .probeFailed("browser probe did not run")
        case let .failure(error)?:
            return .probeFailed("browser probe: \(error.localizedDescription)")
        case .success("present")?:
            return .ready
        case .success("absent")?:
            return .browserMissing
        case let .success(output)?:
            return .probeFailed("browser probe: unexpected output '\(output)'")
        }
    }

    // MARK: - Browser Operations

    /// Open a URL in a persistent browser session and return page info.
    public static func open(url: String, sessionDir: String? = nil) throws -> PageInfo {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        try ensureSessionDir(session)
        let script = buildOpenScript(url: url, sessionDir: session)
        discardSnapshotRecord(sessionDir: session)
        let json = try runNodeScript(script, timeoutSeconds: 30)
        return try decodeJSON(PageInfo.self, from: json)
    }

    /// Take an accessibility snapshot of the current page.
    public static func snapshot(sessionDir: String? = nil) throws -> SnapshotResult {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let script = buildSnapshotScript(sessionDir: session)
        let json = try runNodeScript(script, timeoutSeconds: 20)

        // Parse the raw snapshot response which contains url, title, and raw snapshot array
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw BrowserBridgeError.decodingFailed("Failed to parse snapshot response")
        }

        let url = obj["url"] as? String ?? ""
        let title = obj["title"] as? String ?? ""
        let rawSnapshot = obj["snapshot"] as? [[String: Any]] ?? []
        let elements = AccessibilityTree.fromArray(rawSnapshot)
        try? writeSnapshotRecord(SnapshotRecord(url: url, elements: SnapshotRecord.elements(of: elements)), sessionDir: session)

        return SnapshotResult(url: url, title: title, snapshot: elements)
    }

    /// Path of the snapshot record for a session.
    static func snapshotRecordPath(_ sessionDir: String) -> URL {
        URL(fileURLWithPath: sessionDir).appendingPathComponent("snapshot.json")
    }

    static func writeSnapshotRecord(_ record: SnapshotRecord, sessionDir: String) throws {
        try ensureSessionDir(sessionDir)
        let data = try JSONEncoder().encode(record)
        try data.write(to: snapshotRecordPath(sessionDir), options: .atomic)
    }

    /// The last snapshot taken in this session, or nil when there is none.
    static func readSnapshotRecord(sessionDir: String) -> SnapshotRecord? {
        guard let data = try? Data(contentsOf: snapshotRecordPath(sessionDir)) else { return nil }
        return try? JSONDecoder().decode(SnapshotRecord.self, from: data)
    }

    static func discardSnapshotRecord(sessionDir: String) {
        try? FileManager.default.removeItem(at: snapshotRecordPath(sessionDir))
    }

    /// Refuse a ref that the last snapshot in this session did not produce.
    /// Returns the record the ref came from.
    static func verifyRef(_ ref: String, sessionDir: String) throws -> SnapshotRecord {
        guard let record = readSnapshotRecord(sessionDir: sessionDir) else {
            throw BrowserBridgeError.staleRef(ref, "no snapshot has been taken in this session")
        }
        guard record.elements.contains(where: { $0.ref == ref }) else {
            throw BrowserBridgeError.staleRef(ref, "the last snapshot did not have this reference")
        }
        return record
    }

    /// Take a screenshot and save to outputPath. Returns the saved path.
    public static func screenshot(outputPath: String, sessionDir: String? = nil) throws -> String {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let script = buildScreenshotScript(outputPath: outputPath, sessionDir: session)
        _ = try runNodeScript(script, timeoutSeconds: 20)
        return outputPath
    }

    /// Click an element by @ref ID.
    public static func click(ref: String, sessionDir: String? = nil) throws -> Bool {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let record = try verifyRef(ref, sessionDir: session)
        let script = buildClickScript(ref: ref, sessionDir: session, expectedURL: record.url)
        let json = try runActionScript(script, ref: ref, timeoutSeconds: 15)
        return try decodeBoolResult(from: json)
    }

    /// Fill an input element by @ref ID with a value.
    public static func fill(ref: String, value: String, sessionDir: String? = nil) throws -> Bool {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let record = try verifyRef(ref, sessionDir: session)
        let script = buildFillScript(ref: ref, value: value, sessionDir: session, expectedURL: record.url)
        let json = try runActionScript(script, ref: ref, timeoutSeconds: 15)
        return try decodeBoolResult(from: json)
    }

    /// Scroll the page in a direction ("up", "down", "left", "right").
    public static func scroll(direction: String, sessionDir: String? = nil) throws -> Bool {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let script = buildScrollScript(direction: direction, sessionDir: session)
        let json = try runNodeScript(script, timeoutSeconds: 10)
        return try decodeBoolResult(from: json)
    }

    /// List all open tabs.
    public static func tabs(sessionDir: String? = nil) throws -> [TabInfo] {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let script = buildTabsScript(sessionDir: session)
        let json = try runNodeScript(script, timeoutSeconds: 10)
        return try decodeJSON([TabInfo].self, from: json)
    }

    /// Close the browser session.
    public static func close(sessionDir: String? = nil) throws {
        guard isNodeAvailable() else { throw BrowserBridgeError.nodeNotInstalled }
        let session = sessionDir ?? defaultSessionDir
        let script = buildCloseScript(sessionDir: session)
        _ = try runNodeScript(script, timeoutSeconds: 10)
        discardSnapshotRecord(sessionDir: session)
    }

    /// Simple HTTP fetch without a browser — uses URLSession.
    public static func fetch(url: String) throws -> String {
        guard let requestURL = URL(string: url) else {
            throw BrowserBridgeError.fetchFailed("Invalid URL: \(url)")
        }
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<String, Error> = .failure(BrowserBridgeError.fetchFailed("timeout"))
        let task = URLSession.shared.dataTask(with: requestURL) { data, _, error in
            if let error {
                result = .failure(BrowserBridgeError.fetchFailed(error.localizedDescription))
            } else if let data, let str = String(data: data, encoding: .utf8) {
                result = .success(str)
            } else {
                result = .failure(BrowserBridgeError.fetchFailed("No data returned"))
            }
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        return try result.get()
    }

    // MARK: - Script Builders

    /// Escape a Swift string for safe embedding inside a JavaScript single-quoted string.
    static func jsEscape(_ s: String) -> String {
        PippinLib.jsEscape(s)
    }

    static func buildOpenScript(url: String, sessionDir: String) -> String {
        let safeUrl = jsEscape(url)
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            let status = null;
            page.on('response', resp => { if (resp.url() === page.url()) status = resp.status(); });
            await page.goto('\(safeUrl)', { waitUntil: 'domcontentloaded', timeout: 25000 });
            const title = await page.title();
            const finalUrl = page.url();
            console.log(JSON.stringify({ url: finalUrl, title: title, status: status }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildSnapshotScript(sessionDir: String) -> String {
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            const title = await page.title();
            const url = page.url();
            let children = [];
            if (page.accessibility && typeof page.accessibility.snapshot === 'function') {
                const snapshot = await page.accessibility.snapshot({ interestingOnly: false });
                children = (snapshot && snapshot.children) ? snapshot.children : [];
            } else {
                // Fallback: build a basic accessibility tree from DOM elements
                children = await page.evaluate(() => {
                    const elements = [];
                    const interactiveSelector = 'a, button, input, select, textarea, [role], [aria-label], h1, h2, h3, h4, h5, h6, img, table';
                    let refId = 1;
                    document.querySelectorAll(interactiveSelector).forEach(el => {
                        const role = el.getAttribute('role') || el.tagName.toLowerCase();
                        const name = el.getAttribute('aria-label') || el.textContent?.trim().substring(0, 100) || '';
                        if (name) {
                            elements.push({ role: role, name: '@ref' + refId + ' ' + name });
                            refId++;
                        }
                    });
                    return elements;
                });
            }
            console.log(JSON.stringify({ url: url, title: title, snapshot: children }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildScreenshotScript(outputPath: String, sessionDir: String) -> String {
        let safePath = jsEscape(outputPath)
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            await page.screenshot({ path: '\(safePath)', fullPage: false });
            console.log(JSON.stringify({ saved: '\(safePath)' }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildClickScript(ref: String, sessionDir: String, expectedURL: String = "") -> String {
        let safeRef = jsEscape(ref)
        let safeSession = jsEscape(sessionDir)
        let safeExpected = jsEscape(expectedURL)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            const pageUrl = page.url();
            if (pageUrl !== '\(safeExpected)') {
                throw new Error('STALE_REF: the page was ' + '\(safeExpected)' + ' when the snapshot was taken, and is ' + pageUrl + ' now');
            }
            const locators = await page.locator('[aria-label], button, a, input, select, textarea').all();
            let clicked = false;
            for (let i = 0; i < locators.length; i++) {
                const label = '@ref' + (i + 1);
                if (label === '\(safeRef)') {
                    await locators[i].click({ timeout: 5000 });
                    clicked = true;
                    break;
                }
            }
            if (!clicked) { throw new Error('Element not found: \(safeRef)'); }
            console.log(JSON.stringify({ success: true, url: page.url() }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildFillScript(ref: String, value: String, sessionDir: String, expectedURL: String = "") -> String {
        let safeRef = jsEscape(ref)
        let safeValue = jsEscape(value)
        let safeSession = jsEscape(sessionDir)
        let safeExpected = jsEscape(expectedURL)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            const pageUrl = page.url();
            if (pageUrl !== '\(safeExpected)') {
                throw new Error('STALE_REF: the page was ' + '\(safeExpected)' + ' when the snapshot was taken, and is ' + pageUrl + ' now');
            }
            const locators = await page.locator('input, textarea, [contenteditable]').all();
            let filled = false;
            for (let i = 0; i < locators.length; i++) {
                const label = '@ref' + (i + 1);
                if (label === '\(safeRef)') {
                    await locators[i].fill('\(safeValue)', { timeout: 5000 });
                    filled = true;
                    break;
                }
            }
            if (!filled) { throw new Error('Element not found: \(safeRef)'); }
            console.log(JSON.stringify({ success: true, url: page.url() }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildScrollScript(direction: String, sessionDir: String) -> String {
        let safeDirection = jsEscape(direction)
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const page = browser.pages()[0] || await browser.newPage();
            const dir = '\(safeDirection)'.toLowerCase();
            const scrollMap = {
                'down':  [0,  600],
                'up':    [0, -600],
                'right': [600,  0],
                'left':  [-600, 0]
            };
            const delta = scrollMap[dir] || [0, 600];
            await page.mouse.wheel(delta[0], delta[1]);
            console.log(JSON.stringify({ success: true }));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildTabsScript(sessionDir: String) -> String {
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            const pages = browser.pages();
            const results = [];
            for (let i = 0; i < pages.length; i++) {
                const p = pages[i];
                results.push({
                    index: i,
                    url: p.url(),
                    title: await p.title(),
                    isActive: i === pages.length - 1
                });
            }
            console.log(JSON.stringify(results));
            await browser.close();
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    static func buildCloseScript(sessionDir: String) -> String {
        let safeSession = jsEscape(sessionDir)
        return """
        const { webkit } = require('playwright');
        (async () => {
            const browser = await webkit.launchPersistentContext('\(safeSession)', { headless: true });
            await browser.close();
            console.log(JSON.stringify({ success: true }));
        })().catch(e => { process.stderr.write(e.message + '\\n'); process.exit(1); });
        """
    }

    // MARK: - Helpers

    private static func ensureSessionDir(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw BrowserBridgeError.scriptFailed("Cannot create session directory \(path): \(error.localizedDescription)")
        }
    }

    /// Run a script whose node side refuses a changed page with `STALE_REF:`.
    /// The page is checked before the element is touched, so a navigation that
    /// the action itself causes is fine.
    static func runActionScript(_ script: String, ref: String, timeoutSeconds: Int) throws -> String {
        do {
            return try runNodeScript(script, timeoutSeconds: timeoutSeconds)
        } catch let BrowserBridgeError.scriptFailed(message) where message.contains("STALE_REF:") {
            let why = message.components(separatedBy: "STALE_REF: ").last ?? message
            throw BrowserBridgeError.staleRef(ref, why.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func decodeBoolResult(from json: String) throws -> Bool {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw BrowserBridgeError.decodingFailed("Failed to parse action result")
        }
        return obj["success"] as? Bool ?? false
    }

    // MARK: - Node Process Runner

    /// Run an inline Node.js script and return stdout.
    static func runNodeScript(_ script: String, timeoutSeconds: Int = 15) throws -> String {
        // Write the script to a temp file to avoid shell quoting issues.
        try withTemporaryFile(prefix: "pippin-browser-", extension: "js") { tmpFile in
            do {
                try script.write(to: tmpFile, atomically: true, encoding: .utf8)
            } catch {
                throw BrowserBridgeError.scriptFailed("Failed to write temp script: \(error.localizedDescription)")
            }
            return try runNodeScriptFile(tmpFile, timeoutSeconds: timeoutSeconds)
        }
    }

    /// The environment every Node script runs with: the current environment plus
    /// a NODE_PATH covering common global npm module directories when none is
    /// set. Shared by browser operations and the readiness probe so the probe
    /// resolves `playwright` exactly as the runtime does.
    static func nodeEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String: String] {
        var env = base
        if env["NODE_PATH"] == nil {
            // Try common global npm module paths
            let npmGlobalPaths = [
                "/opt/homebrew/lib/node_modules",
                "/usr/local/lib/node_modules",
                "\(home)/.npm-global/lib/node_modules",
            ]
            let existingPaths = npmGlobalPaths.filter(fileExists)
            if !existingPaths.isEmpty {
                env["NODE_PATH"] = existingPaths.joined(separator: ":")
            }
        }
        return env
    }

    /// Runs an already-written Node script file and returns stdout. Split out so
    /// `runNodeScript` owns the temp-file lifetime via `withTemporaryFile`.
    private static func runNodeScriptFile(_ tmpFile: URL, timeoutSeconds: Int) throws -> String {
        let outcome: Subprocess.Outcome
        do {
            outcome = try Subprocess.run(
                // Use env to pick up PATH-installed node
                executable: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["node", tmpFile.path],
                environment: nodeEnvironment(),
                timeout: TimeInterval(timeoutSeconds)
            )
        } catch {
            throw BrowserBridgeError.nodeNotInstalled
        }

        // Detect timeout via termination reason
        if outcome.signaled {
            throw BrowserBridgeError.timeout
        }

        let stderrStr = outcome.stderrText
        guard outcome.status == 0 else {
            throw BrowserBridgeError.scriptFailed(stderrStr.isEmpty ? "Node process exited with status \(outcome.status)" : stderrStr)
        }

        return outcome.stdoutText
    }

    // MARK: - JSON Decoder

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard !json.isEmpty else {
            throw BrowserBridgeError.decodingFailed("Node script returned empty output")
        }
        guard let data = json.data(using: .utf8) else {
            throw BrowserBridgeError.decodingFailed("Non-UTF8 output from Node script")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw BrowserBridgeError.decodingFailed("JSON decode error: \(error.localizedDescription)")
        }
    }
}
