import Foundation

// MARK: - Page Info

public struct PageInfo: Codable, Sendable {
    public let url: String
    public let title: String
    public let status: Int? // HTTP status code if available

    public init(url: String, title: String, status: Int? = nil) {
        self.url = url
        self.title = title
        self.status = status
    }
}

// MARK: - Element Reference

public struct ElementRef: Codable, Sendable {
    public let ref: String // "@ref1", "@ref2", etc.
    public let role: String // "button", "link", "textbox", etc.
    public let name: String? // accessible name/label
    public let value: String? // current value (for inputs)
    public let children: [ElementRef] // child elements

    public init(ref: String, role: String, name: String? = nil, value: String? = nil, children: [ElementRef] = []) {
        self.ref = ref
        self.role = role
        self.name = name
        self.value = value
        self.children = children
    }
}

// MARK: - Snapshot Record

/// What the last snapshot in a session saw: the page it was taken on and the
/// element each `@ref` points at. `click` and `fill` check a ref against this,
/// so a ref from an older snapshot or another page is refused instead of being
/// applied to whatever element now holds that number.
public struct SnapshotRecord: Codable, Sendable {
    public struct Element: Codable, Sendable {
        public let ref: String
        public let role: String
        public let name: String?

        public init(ref: String, role: String, name: String? = nil) {
            self.ref = ref
            self.role = role
            self.name = name
        }
    }

    public let url: String
    public let elements: [Element]

    public init(url: String, elements: [Element]) {
        self.url = url
        self.elements = elements
    }

    /// Every element with a ref in `snapshot`, in tree order.
    public static func elements(of snapshot: [ElementRef]) -> [Element] {
        snapshot.flatMap { node -> [Element] in
            let selfEntry = node.ref.isEmpty ? [] : [Element(ref: node.ref, role: node.role, name: node.name)]
            return selfEntry + elements(of: node.children)
        }
    }
}

// MARK: - Snapshot Result

public struct SnapshotResult: Codable, Sendable {
    public let url: String
    public let title: String
    public let snapshot: [ElementRef] // top-level elements

    public init(url: String, title: String, snapshot: [ElementRef]) {
        self.url = url
        self.title = title
        self.snapshot = snapshot
    }
}

// MARK: - Tab Info

public struct TabInfo: Codable, Sendable {
    public let index: Int
    public let url: String
    public let title: String
    public let isActive: Bool

    public init(index: Int, url: String, title: String, isActive: Bool) {
        self.index = index
        self.url = url
        self.title = title
        self.isActive = isActive
    }
}

// MARK: - Fetch Result

/// Structured payload for `pippin browser fetch`.
public struct FetchResult: Codable, Sendable {
    public let url: String
    public let content: String

    public init(url: String, content: String) {
        self.url = url
        self.content = content
    }
}

// MARK: - Action Result

public struct BrowserActionResult: Codable, Sendable {
    public let success: Bool
    public let action: String
    public let details: [String: String]

    public init(success: Bool, action: String, details: [String: String] = [:]) {
        self.success = success
        self.action = action
        self.details = details
    }
}

// MARK: - Errors

public enum BrowserBridgeError: LocalizedError, Sendable {
    case nodeNotInstalled // node/npx not found
    case playwrightNotInstalled // npx playwright not found
    case sessionNotActive // no active browser session
    case navigationFailed(String)
    case elementNotFound(String) // ref ID not found
    case staleRef(String, String) // ref, why it cannot be trusted
    case scriptFailed(String) // node script exited non-zero or setup error
    case decodingFailed(String) // JSON parse or decode error
    case timeout // node script exceeded timeout
    case fetchFailed(String) // HTTP fetch failed

    public var errorDescription: String? {
        switch self {
        case .nodeNotInstalled:
            return "Node.js is not installed. Install via Homebrew: brew install node"
        case .playwrightNotInstalled:
            return "Playwright is not installed. Install via npm: npm install -g playwright"
        case .sessionNotActive:
            return "No active browser session. Use 'pippin browser open <url>' to start one."
        case let .navigationFailed(msg):
            return "Browser navigation failed: \(msg)"
        case let .elementNotFound(ref):
            return "Element not found: \(ref)"
        case let .staleRef(ref, why):
            return "Element reference \(ref) is stale: \(why). Take a new snapshot with 'pippin browser snapshot'."
        case let .scriptFailed(msg):
            return "Browser script failed: \(msg)"
        case let .decodingFailed(msg):
            return "Failed to decode browser response: \(msg)"
        case .timeout:
            return "Browser operation timed out"
        case let .fetchFailed(msg):
            return "HTTP fetch failed: \(msg)"
        }
    }

    /// Raw technical detail for debugging — do not write to stdout
    public var debugDetail: String? {
        switch self {
        case let .scriptFailed(msg): return msg
        case let .decodingFailed(msg): return msg
        case let .navigationFailed(msg): return msg
        case let .fetchFailed(msg): return msg
        default: return nil
        }
    }
}

extension BrowserBridgeError: RemediableError {
    public var agentCode: String {
        switch self {
        case .nodeNotInstalled: return "node_not_installed"
        case .playwrightNotInstalled: return "playwright_not_installed"
        case .sessionNotActive: return "session_not_active"
        case .navigationFailed: return "navigation_failed"
        case .elementNotFound: return "element_not_found"
        case .staleRef: return "stale_ref"
        case .scriptFailed: return "script_failed"
        case .decodingFailed: return "decoding_failed"
        case .timeout: return "timeout"
        case .fetchFailed: return "fetch_failed"
        }
    }

    public var nextStep: NextStep {
        switch self {
        case .nodeNotInstalled: return .human("Install Node.js with `brew install node`.")
        case .playwrightNotInstalled: return .human("Install Playwright with `npm install -g playwright`.")
        case .sessionNotActive, .navigationFailed, .elementNotFound, .decodingFailed, .fetchFailed, .staleRef: return .none
        case .scriptFailed: return .call(tool: "doctor", argv: ["doctor"])
        case .timeout: return .retry(after: 5)
        }
    }
}
