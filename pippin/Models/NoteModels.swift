import Foundation

public enum NotesBridgeError: LocalizedError, Sendable {
    case scriptFailed(String)
    /// The JXA scripts throw the sentinel `NOTESBRIDGE_ERR_NOT_FOUND: <id>` for
    /// a missing note; `NotesBridge.mapScriptFailure` detects it and produces
    /// this typed case so agents get `error.code = "note_not_found"` (exit 3)
    /// instead of a generic `script_failed` (exit 5). Mirrors
    /// `ContactsBridgeError.contactNotFound`.
    case noteNotFound(String)
    /// The note is already in Recently Deleted. Deleting it again purges it
    /// permanently, so edit and delete refuse (sentinel
    /// `NOTESBRIDGE_ERR_IN_TRASH: <id>`).
    case noteInTrash(String)
    /// `notes create --folder` named a folder that does not exist (sentinel
    /// `NOTESBRIDGE_ERR_FOLDER_NOT_FOUND: <name>`).
    case folderNotFound(String)
    /// A folder value fits these folders, given as paths (sentinel
    /// `NOTESBRIDGE_ERR_AMBIGUOUS_FOLDER: <json>`).
    case ambiguousFolder(String, matches: [String])
    /// `--account` names no Notes account (sentinel
    /// `NOTESBRIDGE_ERR_ACCOUNT_NOT_FOUND: <json>`).
    case accountNotFound(String, available: [String])
    /// A body edit would delete this many images, files or drawings
    /// (sentinel `NOTESBRIDGE_ERR_HAS_ATTACHMENTS: <count>`).
    case noteHasAttachments(Int)
    case timeout
    case decodingFailed(String)
    case accessDenied

    public var errorDescription: String? {
        switch self {
        case let .scriptFailed(msg):
            return "Notes automation script failed: \(msg.prefix(200))"
        case let .noteNotFound(id):
            return id.isEmpty ? "Note not found." : "Note not found: \(id)"
        case let .noteInTrash(id):
            return "Note \(id) is already in Recently Deleted. Deleting it again would purge it permanently; "
                + "restore it in the Notes app before changing it."
        case let .folderNotFound(name):
            return "Notes folder not found: \(name). Nothing was created."
        case let .ambiguousFolder(name, matches):
            return "\"\(name)\" fits more than one Notes folder: \(matches.joined(separator: ", ")). "
                + "Pass one of these paths, or the folder's id from `notes folders`."
        case let .accountNotFound(name, available):
            return "No Notes account named \"\(name)\". Accounts: \(available.joined(separator: ", "))."
        case let .noteHasAttachments(count):
            return "The note has \(count) attachment(s) (images, files, scans or drawings). Writing its body, also with --append, "
                + "would delete them, so nothing was changed. Edit it in the Notes app, put the text in a new note, or pass --force to lose them."
        case .timeout: return "Notes automation timed out. Ensure Notes.app is running."
        case .decodingFailed: return "Failed to decode Notes response"
        case .accessDenied: return "Notes automation is not authorized. Grant Automation control of Notes and retry."
        }
    }

    /// Raw technical detail for debugging — do not write to stdout
    public var debugDetail: String? {
        switch self {
        case let .scriptFailed(msg): return msg
        case let .decodingFailed(msg): return msg
        default: return nil
        }
    }
}

extension NotesBridgeError: RemediableError {
    public var agentCode: String {
        switch self {
        case .scriptFailed: return "script_failed"
        case .noteNotFound: return "note_not_found"
        case .noteInTrash: return "note_in_trash"
        case .folderNotFound: return "folder_not_found"
        case .ambiguousFolder: return "ambiguous_folder"
        case .accountNotFound: return "account_not_found"
        case .noteHasAttachments: return "note_has_attachments"
        case .timeout: return "timeout"
        case .decodingFailed: return "decoding_failed"
        case .accessDenied: return "access_denied"
        }
    }

    public var nextStep: NextStep {
        switch self {
        case .scriptFailed: return .call(tool: "doctor", argv: ["doctor"])
        case .noteNotFound: return .call(tool: "notes_list", argv: ["notes", "list"])
        case .noteInTrash:
            return .human("Restore the note from Recently Deleted in the Notes app if it should be kept.")
        case .folderNotFound, .ambiguousFolder, .accountNotFound: return .call(tool: "notes_folders", argv: ["notes", "folders"])
        case .noteHasAttachments:
            return .human("Edit the note in the Notes app, or confirm that its attachments may be deleted.")
        case .timeout: return .retry(after: 5)
        case .decodingFailed: return .none
        case .accessDenied:
            return .human("Run `pippin permissions` in a terminal and approve Automation control of Notes.")
        }
    }

    public var remediation: Remediation? {
        switch self {
        case .accessDenied: return .automationAccess(app: "Notes", trigger: "pippin notes folders")
        default: return nil
        }
    }
}

extension NoteInfo: EssentialRow {
    public static let essentialFields = ["id", "title", "folder", "modifiedAt"]

    /// `x-coredata://…/ICNote/p1200` is `p1200` (`NotesBridge.jsNotesWithId`).
    public static func shortId(_ row: [String: Any]) -> String? {
        (row["id"] as? String).flatMap { $0.firstMatch(of: /\/ICNote\/(p\d+)$/).map { String($0.output.1) } }
    }
}

public struct NoteInfo: Codable, Sendable {
    public let id: String
    public let title: String
    /// HTML body. Only `notes show` fetches it — list/search skip the
    /// expensive per-note `.body()` Apple Event and leave this nil, so it is
    /// omitted from their serialized output (use `notes show <id>` for HTML).
    public let body: String?
    public let plainText: String
    public let folder: String
    public let folderId: String
    public let account: String?
    public let creationDate: String
    public let modificationDate: String

    /// Serialized keys use `createdAt`/`modifiedAt` (envelope v2 field rename);
    /// the Swift property names stay `creationDate`/`modificationDate` because
    /// external consumers (`NoteDigestInfo`, `actions extract`) read them.
    private enum CodingKeys: String, CodingKey {
        case id, title, body, plainText, folder, folderId, account
        case creationDate = "createdAt"
        case modificationDate = "modifiedAt"
    }

    public init(
        id: String,
        title: String,
        body: String? = nil,
        plainText: String,
        folder: String,
        folderId: String,
        account: String? = nil,
        creationDate: String,
        modificationDate: String
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.plainText = plainText
        self.folder = folder
        self.folderId = folderId
        self.account = account
        self.creationDate = creationDate
        self.modificationDate = modificationDate
    }
}

/// What `notes edit` answers with. A body edit replaces the whole body unless
/// `--append` is passed, so the lengths (characters of the note's HTML body)
/// let a caller see how much text an edit removed, and `--dry-run` reports
/// them without writing.
public struct NoteEditResult: Codable, Sendable {
    public let success: Bool
    public let action: String
    public let details: [String: String]
    public let title: String
    public let previousBodyLength: Int
    public let newBodyLength: Int
    public let dryRun: Bool
    /// Nil when no title was passed. False when only the note's name changed: its
    /// first line keeps the old title, because rewriting the body could lose content.
    public let titleLineUpdated: Bool?
    /// Images, files and drawings the body write deleted (or would, on a dry run).
    public let attachmentsLost: Int?
    /// True when an append rewrote a note with lists.
    public let listsFlattened: Bool?
}

public struct NoteFolder: Codable, Sendable {
    public let id: String
    public let name: String
    public let account: String?
    /// `Account/Folder/Sub`, which `--folder` accepts.
    public let path: String?
    /// Id of the folder this one is in; nil at the top level.
    public let parentId: String?
    public let noteCount: Int

    public init(
        id: String, name: String, account: String? = nil, path: String? = nil, parentId: String? = nil, noteCount: Int
    ) {
        self.id = id
        self.name = name
        self.account = account
        self.path = path
        self.parentId = parentId
        self.noteCount = noteCount
    }
}
