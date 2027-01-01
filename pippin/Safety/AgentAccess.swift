import Darwin
import Foundation

/// Limits on what an agent's call may touch outside Apple's apps: which
/// folders it can write to or attach from, and which AI backends may see the
/// user's text. They apply in the command itself, so a direct tool call, a
/// `batch` entry and a background job all meet them. A command typed in a
/// terminal is not limited.
enum AgentAccessError: LocalizedError, RemediableError, Equatable {
    case saveFolderNotAllowed(String, downloads: Bool)
    case attachNotAllowed(path: String, reason: String)
    case providerLocked(flag: String)
    case providerNotLocal(name: String, host: String)

    var agentCode: String {
        switch self {
        case .saveFolderNotAllowed: "save_folder_not_allowed"
        case .attachNotAllowed: "attachment_not_allowed"
        case .providerLocked: "provider_locked"
        case .providerNotLocal: "provider_not_local"
        }
    }

    var errorDescription: String? {
        switch self {
        case let .saveFolderNotAllowed(path, downloads):
            "Agents may not save to \(path). Leave the folder out to use the default one\(downloads ? ", or name Downloads itself, not a folder in it" : ""). The user can list other folders under files.agentSaveFolders."
        case let .attachNotAllowed(path, reason):
            "\(path) cannot be attached: \(reason)."
        case let .providerLocked(flag):
            "\(flag) is not available to agents. The AI backend comes from the user's own config file."
        case let .providerNotLocal(name, host):
            "The AI backend \(name) (\(host)) is not on this Mac, so agents cannot send it the user's text. Nothing was sent."
        }
    }

    var nextStep: NextStep {
        switch self {
        case .saveFolderNotAllowed, .providerLocked: .none
        case .attachNotAllowed:
            .human("Move the file to a folder agents may attach from (Documents, Downloads or Desktop by default), or attach it by hand.")
        case .providerNotLocal:
            .human("Point the ai settings at a model on this Mac, or list this backend under ai.allowForAgents if it may see your mail, notes and calendar.")
        }
    }
}

// MARK: - Files

enum AgentFileAccess {
    /// Pippin's own folder for files it saves.
    static var ownFolder: String {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/Library/Caches")
            + "/pippin/attachments"
    }

    static let defaultAttachFolders = ["~/Documents", "~/Downloads", "~/Desktop"]
    static let defaultMaxAttachmentMB = 50
    /// Files that hold keys or passwords, wherever they sit.
    private static let secretExtensions: Set = ["pem", "key", "p8", "p12", "pfx", "keychain", "keychain-db", "kdbx", "ovpn", "mobileconfig"]

    /// Symlinks resolved, so a link inside an allowed folder cannot lead out of it.
    static func real(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard let buffer = realpath(expanded, nil) else { return (expanded as NSString).standardizingPath }
        defer { free(buffer) }
        return String(cString: buffer)
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        let root = real(folder)
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Where copies go when nobody names a folder: where the user looks for them,
    /// or Pippin's own folder for an agent that may not save there.
    static func defaultSaveFolder(
        caller: String? = CallerIdentity.currentId(), config: PippinConfig.FilesConfig? = nil, home: String = NSHomeDirectory()
    ) throws -> String {
        let files = try config ?? AIProviderFactory.loadConfigOrThrow()?.files
        guard let caller else { return home + "/Downloads" }
        if let listed = files?.agentSaveFolders { return listed.first ?? ownFolder }
        return caller == CallerIdentity.local.id ? home + "/Downloads" : ownFolder
    }

    /// The real path of `folder`, to write to. Throws unless an agent may save there.
    /// Without a list from the user, an agent on this Mac may also save to Downloads, as a
    /// browser does: to that folder itself, not to the folders in it, which may hold work.
    static func saveFolder(
        _ folder: String, caller: String? = CallerIdentity.currentId(), config: PippinConfig.FilesConfig? = nil,
        home: String = NSHomeDirectory()
    ) throws -> String {
        guard let caller else { return (folder as NSString).expandingTildeInPath }
        let files = try config ?? AIProviderFactory.loadConfigOrThrow()?.files
        // The nearest part that exists decides, so a folder still to be created cannot hide a link.
        var existing = (folder as NSString).expandingTildeInPath
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing), existing != "/", !existing.isEmpty {
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        let target = missing.reduce(real(existing)) { ($0 as NSString).appendingPathComponent($1) }
        let downloads = files?.agentSaveFolders == nil && caller == CallerIdentity.local.id
        guard !missing.contains(".."), downloads && target == real(home + "/Downloads") || ([ownFolder] + (files?.agentSaveFolders ?? [])).contains(where: { isInside(target, $0) }) else {
            throw AgentAccessError.saveFolderNotAllowed(folder, downloads: downloads)
        }
        return target
    }

    /// Throws unless an agent may attach the file at `path` to a mail.
    static func checkAttach(
        _ path: String, caller: String? = CallerIdentity.currentId(), config: PippinConfig.FilesConfig? = nil,
        home: String = NSHomeDirectory()
    ) throws {
        guard caller != nil else { return }
        let files = try config ?? AIProviderFactory.loadConfigOrThrow()?.files
        let target = real(path)
        func refuse(_ reason: String) -> AgentAccessError { .attachNotAllowed(path: path, reason: reason) }

        var info = stat()
        guard lstat(target, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw refuse("it is not a regular file") }
        guard !secretExtensions.contains((target as NSString).pathExtension.lowercased()) else {
            throw refuse("files that hold keys or passwords are never attached")
        }
        guard !holdsPrivateKey(target) else { throw refuse("it holds a private key") }
        // An attachment Pippin itself saved may be sent on.
        if isInside(target, ownFolder) { return }
        guard !target.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
            throw refuse("hidden files and folders, which hold settings and keys, are never attached")
        }
        guard !isInside(target, home + "/Library") else { throw refuse("nothing in your Library folder is attached") }
        let folders = files?.agentAttachFolders ?? defaultAttachFolders
        guard folders.contains(where: { isInside(target, $0) }) else {
            throw refuse("it is outside the folders agents may attach from (\(folders.joined(separator: ", ")))")
        }
    }

    /// A key file with an ordinary name still opens with its own header.
    private static func holdsPrivateKey(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        let start = (try? file.read(upToCount: 65536)) ?? Data()
        return start.range(of: Data("PRIVATE KEY-----".utf8)) != nil || start.starts(with: Data("PuTTY-User-Key-File".utf8))
    }

    /// Private copies of files the owner just allowed to go out. The mail is
    /// sent from these, so a file swapped after the click is not what leaves.
    /// Mail reads them a moment after the command ends, so old copies are
    /// cleared by a later call.
    static func holdForSending(_ paths: [String], in folder: String) throws -> [String] {
        let files = FileManager.default
        for old in (try? files.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "/" + old
            let made = (try? files.attributesOfItem(atPath: path)[.creationDate] as? Date) ?? nil
            if let made, Date().timeIntervalSince(made) > 3600 { try? files.removeItem(atPath: path) }
        }
        let batch = folder + "/" + UUID().uuidString
        return try paths.enumerated().map { index, path in
            let place = "\(batch)/\(index)"
            try files.createDirectory(atPath: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let copy = place + "/" + (path as NSString).lastPathComponent
            try files.copyItem(atPath: real(path), toPath: copy)
            return copy
        }
    }

    static func maxAttachmentBytes(_ config: PippinConfig? = AIProviderFactory.loadConfig()) -> Int {
        max(1, config?.files?.maxAttachmentMB ?? defaultMaxAttachmentMB) * 1_048_576
    }

    /// Mark a file from a message the way a browser marks a download, so
    /// macOS checks it before it can run.
    @discardableResult
    static func quarantine(_ path: String) -> Bool {
        let value = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));Pippin;\(UUID().uuidString)"
        return value.withCString { setxattr(path, "com.apple.quarantine", $0, strlen($0), 0, XATTR_NOFOLLOW) } == 0
    }

    private static let riskyExtensions: Set = [
        "app", "command", "tool", "terminal", "scpt", "scptd", "applescript", "workflow", "action", "pkg", "mpkg", "dmg", "iso",
        "sh", "zsh", "bash", "py", "rb", "pl", "js", "jse", "vbs", "vbe", "wsf", "hta", "jar", "exe", "msi", "scr", "bat", "cmd",
        "ps1", "lnk", "url", "webloc", "inetloc", "fileloc", "mobileconfig", "prefpane", "kext", "plugin", "dylib", "bundle",
        "docm", "xlsm", "pptm", "xlam", "one", "img", "cab", "ace", "html", "htm", "xhtml", "svg", "shtml", "mht",
    ]
    private static let archiveExtensions: Set = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]

    static func isArchive(_ name: String) -> Bool {
        archiveExtensions.contains((name.lowercased() as NSString).pathExtension)
    }

    /// Why a file name deserves care before anyone opens the file, or nil.
    static func warning(forName name: String) -> String? {
        let visible = name.unicodeScalars.filter { ![.format, .control].contains($0.properties.generalCategory) }
        let clean = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let parts = clean.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 1, let last = parts.last else { return nil }
        if riskyExtensions.contains(last) {
            let disguised = parts.count > 2 && ["pdf", "doc", "docx", "xls", "xlsx", "jpg", "jpeg", "png", "txt"].contains(parts[parts.count - 2])
            return disguised
                ? "possible disguise: the name looks like a .\(parts[parts.count - 2]) but the file is a .\(last), which can run code"
                : "a .\(last) file can run code or open a web page; do not open it unless it was expected"
        }
        if archiveExtensions.contains(last) { return "an archive: its contents were not checked" }
        if visible.count != name.unicodeScalars.count { return "the name holds invisible characters, a way to disguise its real type" }
        return nil
    }
}

// MARK: - AI backends

enum AgentProviderPolicy {
    /// Throws when an agent's call names a backend, model or key itself.
    static func checkFlags(_ flags: [(name: String, value: String?)], caller: String? = CallerIdentity.currentId()) throws {
        guard caller != nil else { return }
        if let given = flags.first(where: { $0.value != nil }) { throw AgentAccessError.providerLocked(flag: given.name) }
    }

    /// Throws unless text may go to this backend for an agent: it runs on this
    /// Mac, or the owner listed it by name or host in `ai.allowForAgents`.
    static func checkBackend(
        name: String, baseURL: String?, allowed: [String]?, caller: String? = CallerIdentity.currentId()
    ) throws {
        guard caller != nil else { return }
        let host = baseURL.flatMap { URLComponents(string: $0)?.host?.lowercased() }
        if let host, isThisMac(host) { return }
        // On-device: no address at all.
        if host == nil, ["apple", "mlx-audio", "mlx"].contains(name) { return }
        let listed = Set((allowed ?? []).map { $0.lowercased() })
        // A remote server is allowed by its host; naming "openai" does not allow every address.
        if let host { if listed.contains(host) { return } } else if listed.contains(name) { return }
        throw AgentAccessError.providerNotLocal(name: name, host: host ?? "a cloud service")
    }

    /// Exact loopback names only: `localhost.example.com` is someone else.
    static func isThisMac(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare == "localhost" || bare == "::1" { return true }
        var address = in_addr()
        guard inet_pton(AF_INET, bare, &address) == 1 else { return false }
        return UInt32(bigEndian: address.s_addr) >> 24 == 127
    }
}
