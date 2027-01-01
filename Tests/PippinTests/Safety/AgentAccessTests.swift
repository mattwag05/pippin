import Foundation
@testable import PippinLib
import XCTest

/// What an agent's call may touch outside Apple's apps: folders and AI backends.
final class AgentAccessTests: XCTestCase {
    private var root = ""
    private let agent = "agent:agent-a"

    override func setUpWithError() throws {
        root = AgentFileAccess.real(NSTemporaryDirectory()) + "/pippin-access-\(UUID().uuidString)"
        for folder in ["Documents/sub", "Library/Mail", "Documents/.ssh", ".config/pippin", "Outside"] {
            try FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func write(_ path: String, _ text: String = "x") throws -> String {
        let full = root + "/" + path
        try text.write(toFile: full, atomically: true, encoding: .utf8)
        return full
    }

    private var files: PippinConfig.FilesConfig {
        .init(agentSaveFolders: [root + "/Documents"], agentAttachFolders: [root + "/Documents", root + "/Library", root + "/.config"], maxAttachmentMB: 1)
    }

    // MARK: - Attaching

    func testOnlyPlainFilesInNamedFoldersCanBeAttached() throws {
        let good = try write("Documents/sub/report.pdf")
        XCTAssertNoThrow(try AgentFileAccess.checkAttach(good, caller: agent, config: files, home: root))
        let link = root + "/Documents/innocent.txt"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: write("Outside/secret.txt"))
        try [
            write("Outside/a.txt"), link, root + "/Documents/../Outside/a.txt", root + "/Documents/sub",
            write("Documents/.ssh/id_ed25519"), write("Documents/.hidden"), write("Documents/server.key"), write("Documents/id.PEM"),
            write("Documents/vault.kdbx"),
            // Listing a folder does not open Library or hidden settings.
            write("Library/Mail/x.txt"), write(".config/pippin/config.json"), write(".config/pippin/remote-agents.json"),
            root + "/Documents/missing.txt", "/etc/passwd", "/dev/null", "",
        ].forEach { path in
            XCTAssertThrowsError(try AgentFileAccess.checkAttach(path, caller: agent, config: files, home: root), path) {
                XCTAssertEqual(agentErrorCode(for: $0), "attachment_not_allowed", path)
            }
        }
        // An ordinary name does not hide a key.
        let renamed = root + "/Documents/notes"
        try ("-----BEGIN OPENSSH " + "PRIVATE KEY-----\nmade up\n").write(toFile: renamed, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AgentFileAccess.checkAttach(renamed, caller: agent, config: files, home: root))
        XCTAssertNoThrow(try AgentFileAccess.checkAttach("/etc/passwd", caller: nil, config: files, home: root), "a terminal is not limited")
    }

    func testDefaultAttachFoldersAreTheThreeUserFolders() {
        XCTAssertEqual(AgentFileAccess.defaultAttachFolders, ["~/Documents", "~/Downloads", "~/Desktop"])
        XCTAssertThrowsError(try AgentFileAccess.checkAttach("/etc/hosts", caller: agent, config: .init()))
    }

    // MARK: - Saving

    func testAgentsSaveOnlyToPippinsFolderOrAListedOne() throws {
        XCTAssertNoThrow(try AgentFileAccess.saveFolder(AgentFileAccess.ownFolder + "/msg-1", caller: agent, config: .init()))
        XCTAssertNoThrow(try AgentFileAccess.saveFolder(root + "/Documents/new/deeper", caller: agent, config: files))
        let link = root + "/Documents/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: root + "/Outside")
        for folder in [
            root + "/Outside", root, "/", "/tmp", "~/Library/LaunchAgents", NSHomeDirectory() + "/.zshrc.d", link, link + "/new",
            root + "/Documents/../Outside", root + "/Documents/missing/../../Outside", root + "/DocumentsEvil", AgentFileAccess.ownFolder + "/../../..",
        ] {
            XCTAssertThrowsError(try AgentFileAccess.saveFolder(folder, caller: agent, config: files), folder) {
                XCTAssertEqual(agentErrorCode(for: $0), "save_folder_not_allowed", folder)
            }
        }
        XCTAssertThrowsError(try AgentFileAccess.saveFolder(root + "/Documents", caller: agent, config: .init()), "nothing listed, only Pippin's own")
        XCTAssertNoThrow(try AgentFileAccess.saveFolder("/tmp", caller: nil, config: files))
    }

    /// As a browser does: into Downloads itself, for the apps on this Mac.
    func testAnAgentOnThisMacMaySaveToDownloadsItself() throws {
        let downloads = root + "/Downloads"
        try FileManager.default.createDirectory(atPath: downloads + "/project", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: downloads + "/link", withDestinationPath: root + "/Outside")
        func save(_ folder: String, _ caller: String, _ config: PippinConfig.FilesConfig = .init()) throws -> String {
            try AgentFileAccess.saveFolder(folder, caller: caller, config: config, home: root)
        }
        let here = CallerIdentity.local.id
        for folder in [downloads, downloads + "/", downloads + "/project/.."] {
            XCTAssertEqual(try save(folder, here), downloads, folder)
        }
        for folder in [
            downloads + "/project", downloads + "/new", downloads + "/link", downloads + "/.hidden", downloads + "/new/..", downloads + "Evil",
            root + "/Documents", root + "/Desktop", root,
        ] {
            XCTAssertThrowsError(try save(folder, here), folder) {
                XCTAssertEqual(agentErrorCode(for: $0), "save_folder_not_allowed", folder)
                XCTAssertTrue($0.localizedDescription.contains("name Downloads itself"), folder)
            }
        }
        XCTAssertThrowsError(try save(downloads, agent), "an agent on another computer") {
            XCTAssertFalse($0.localizedDescription.contains("name Downloads itself"))
        }
        // The owner's list takes its place, also an empty one.
        XCTAssertThrowsError(try save(downloads, here, files))
        XCTAssertThrowsError(try save(downloads, here, .init(agentSaveFolders: [])))
        XCTAssertEqual(try save(downloads + "/new", here, .init(agentSaveFolders: [downloads])), downloads + "/new")
    }

    /// The folder used when nobody names one is always one that caller may save to.
    func testWithoutAFolderCopiesGoWhereTheCallerMaySave() throws {
        try FileManager.default.createDirectory(atPath: root + "/Downloads", withIntermediateDirectories: true)
        for (caller, config, expected) in [
            (CallerIdentity.local.id, PippinConfig.FilesConfig(), root + "/Downloads"), (nil, files, root + "/Downloads"),
            (CallerIdentity.local.id, files, root + "/Documents"), (agent, files, root + "/Documents"),
            (agent, .init(), AgentFileAccess.ownFolder), (CallerIdentity.local.id, .init(agentSaveFolders: []), AgentFileAccess.ownFolder),
        ] as [(String?, PippinConfig.FilesConfig, String)] {
            let folder = try AgentFileAccess.defaultSaveFolder(caller: caller, config: config, home: root)
            XCTAssertEqual(folder, expected, caller ?? "terminal")
            XCTAssertNoThrow(try AgentFileAccess.saveFolder(folder, caller: caller, config: config, home: root))
        }
        XCTAssertNil(try MemosCommand.Export.parse(["memo-1"]).outputDir, "a folder is not required")
    }

    func testAFolderWithATildeIsTheUsersOwn() throws {
        XCTAssertEqual(try AgentFileAccess.saveFolder("~/Music/x", caller: nil, config: .init()), NSHomeDirectory() + "/Music/x")
    }

    // MARK: - Saved attachments

    func testSavedFilesAreCappedQuarantinedAndFlagged() throws {
        let staged = root + "/staged"
        let save = root + "/Documents"
        try FileManager.default.createDirectory(atPath: staged, withIntermediateDirectories: true)
        try Data(count: 10).write(to: URL(fileURLWithPath: staged + "/0"))
        try Data(count: 2_000_000).write(to: URL(fileURLWithPath: staged + "/1"))
        try Data(count: 10).write(to: URL(fileURLWithPath: staged + "/2"))
        let rows = MailBridge.finalizeSavedAttachments([
            Attachment(name: "../../Library/LaunchAgents/evil.plist", mimeType: "text/xml", size: 10, savedPath: staged + "/0"),
            // The sender says 10 bytes; the file is 2 MB.
            Attachment(name: "big.pdf", mimeType: "application/pdf", size: 10, savedPath: staged + "/1"),
            Attachment(name: "invoice.pdf.command", mimeType: "application/pdf", size: 10, savedPath: staged + "/2"),
        ], saveDir: save, maxBytes: 1_048_576)

        XCTAssertEqual(rows[0].savedPath.map(AgentFileAccess.real), AgentFileAccess.real(save + "/evil.plist"))
        XCTAssertNil(rows[1].savedPath)
        XCTAssertTrue(rows[1].saveError?.contains("larger than") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: save + "/big.pdf"))
        XCTAssertTrue(rows[2].warning?.contains("disguise") == true)
        for path in [rows[0].savedPath, rows[2].savedPath].compactMap({ $0 }) {
            XCTAssertGreaterThan(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0), 0, "\(path) must carry the download mark")
        }
    }

    func testFileNameWarningsAndOrdinaryNames() {
        for name in [
            "run.command", "Setup.PKG", "photo.jpg.exe", "a.docm", "page.html", "x.terminal", "files.zip", "invoice.pdf .app",
            "report\u{202E}fdp.exe", "report.pdf\u{200B}",
        ] {
            XCTAssertNotNil(AgentFileAccess.warning(forName: name), name)
        }
        for name in ["report.pdf", "IMG_0001.HEIC", "notes.txt", "Q4 budget v1.2.xlsx", "résumé.docx", "README", "invite.ics", "slides.pptx"] {
            XCTAssertNil(AgentFileAccess.warning(forName: name), name)
        }
    }

    // MARK: - AI backends

    func testNoToolLetsACallerPickABackendKeyOrRulesFile() {
        for tool in MCPToolRegistry.tools {
            guard case let .object(properties)? = tool.inputSchema["properties"] else { continue }
            for name in ["provider", "model", "api_key", "apiKey", "rulesFile", "ollamaUrl", "baseURL"] {
                XCTAssertNil(properties[name], "\(tool.name).\(name)")
            }
        }
    }

    func testFlagsPassedThroughBatchOrAJobAreRefusedInTheCommand() {
        for flags in [[("--provider", "claude")], [("--model", "gpt")], [("--api-key", "x")]] {
            let given = flags.map { (name: $0.0, value: String?($0.1)) }
            XCTAssertThrowsError(try AgentProviderPolicy.checkFlags(given, caller: agent)) {
                XCTAssertEqual(agentErrorCode(for: $0), "provider_locked")
            }
            XCTAssertNoThrow(try AgentProviderPolicy.checkFlags(given, caller: nil))
        }
    }

    func testAgentTextGoesOnlyToThisMacUnlessTheOwnerListsABackend() {
        func check(_ name: String, _ url: String?, _ allowed: [String]? = nil) throws {
            try AgentProviderPolicy.checkBackend(name: name, baseURL: url, allowed: allowed, caller: agent)
        }
        for url in ["http://127.0.0.1:8000/v1", "http://localhost:11434", "http://[::1]:8080/v1", "http://127.9.9.9"] {
            XCTAssertNoThrow(try check("openai", url), url)
        }
        XCTAssertNoThrow(try check("apple", nil))
        for url in [
            "https://api.openai.com/v1", "http://localhost.example.com", "http://127.0.0.1.example.com", "http://192.168.1.5:8000",
            "https://gateway.example.ts.net/v1", "http://0x7f000001.example.org", "not a url", "http://127.0.0.1@evil.example/v1",
        ] {
            XCTAssertThrowsError(try check("openai", url), url) { XCTAssertEqual(agentErrorCode(for: $0), "provider_not_local") }
        }
        XCTAssertThrowsError(try check("claude", nil))
        XCTAssertNoThrow(try check("claude", nil, ["Claude"]))
        XCTAssertNoThrow(try check("openai", "https://gateway.example.ts.net/v1", ["gateway.example.ts.net"]))
        XCTAssertThrowsError(try check("openai", "https://api.openai.com/v1", ["openai"]), "a kind of backend does not allow every address")
        XCTAssertNoThrow(try AgentProviderPolicy.checkBackend(name: "claude", baseURL: nil, allowed: nil, caller: nil))
    }

    // MARK: - Jobs

    func testAJobKeepsItsCallersLimitsAndLosesOnlyTheClamp() {
        let kept = JobLauncher.jobEnvironment(from: ["PIPPIN_MCP": "1", "PIPPIN_CALLER": agent, "PATH": "/bin"])
        XCTAssertEqual(kept, ["PIPPIN_CALLER": agent, "PATH": "/bin"])
        XCTAssertEqual(CallerIdentity.currentId(kept), agent)
        XCTAssertEqual(JobLauncher.jobEnvironment(from: ["PIPPIN_MCP": "1"]), ["PIPPIN_CALLER": "local"])
        XCTAssertEqual(JobLauncher.jobEnvironment(from: ["PATH": "/bin"]), ["PATH": "/bin"])
    }

    func testOneCallersJobsAreAbsentToAnother() throws {
        let owner = JobStore(root: root + "/jobs", caller: agent)
        try owner.createDir("job-aaaa1111")
        try owner.write(Job(id: "job-aaaa1111", argv: ["mail", "list"], status: .done, caller: agent))
        try "private".write(toFile: owner.stdoutPath("job-aaaa1111"), atomically: true, encoding: .utf8)
        XCTAssertEqual(owner.all().map(\.id), ["job-aaaa1111"])
        XCTAssertEqual(JobStore(root: root + "/jobs", caller: nil).all().count, 1)
        let other = JobStore(root: root + "/jobs", caller: "agent:agent-b")
        XCTAssertEqual(other.all().map(\.id), [])
        for id in ["job-aaaa1111", "job-"] { XCTAssertThrowsError(try other.read(id)) }
    }
}
