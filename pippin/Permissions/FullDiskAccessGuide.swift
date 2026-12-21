import Darwin
import Foundation

/// Who macOS checks for Full Disk Access when pippin reads a protected
/// database, and the System Settings steps to grant it (pippin-5u2a).
///
/// TCC answers for the *responsible* process. Normally pippin disclaims and
/// re-execs (pippin-0vr), so it is its own responsible process and the grant
/// goes on the pippin binary at its resolved path. With
/// `PIPPIN_NO_DISCLAIM=1`, or when the relaunch is unavailable, the app that
/// launched pippin (a terminal, an agent host) is responsible instead. Rather
/// than describe both cases to the user, ask macOS which one applies now.
///
/// macOS 27.3 rebuilt the Full Disk Access screens: apps are no longer listed
/// in advance and can't be dragged in, so the user clicks +; macOS then offers
/// a folder choice (the default) or Bypass System Protections, asks the user
/// to confirm each kind of data, and only then enables Turn On Full Disk
/// Access. Grants made before 27.3 stay in effect.
public enum FullDiskAccessGuide {
    /// The process (or app) whose Full Disk Access grant macOS checks.
    public struct Target: Equatable, Sendable {
        public enum Kind: String, Sendable {
            /// pippin is its own responsible process: grant the binary.
            case pippin
            /// pippin runs under another app's responsibility: grant that app.
            case launcher
        }

        public let kind: Kind
        /// What to add with + in System Settings: the binary path, or the
        /// enclosing `.app` bundle for an app.
        public let path: String
        /// A name for messages: "pippin", or the app's name (e.g. "Terminal").
        public let name: String
        /// False when macOS could not be asked (the lookup is private API), so
        /// the target is the usual case rather than a confirmed one.
        public let confirmed: Bool

        public init(kind: Kind, path: String, name: String, confirmed: Bool = true) {
            self.kind = kind
            self.path = path
            self.name = name
            self.confirmed = confirmed
        }
    }

    /// How much of the disk an integration's data needs.
    public enum Scope: Equatable, Sendable {
        /// Only Bypass System Protections works. Voice Memos keeps its
        /// database in another team's group container, which macOS 27 denies
        /// by default, and a folder choice can't open it for a command-line
        /// tool (Apple known issue 184660124).
        case fullOnly
        /// A folder grant on this folder may be enough; the full grant always is.
        case folder(String)

        /// The scope for one of pippin's Full Disk Access integrations.
        public static func forIntegration(_ integration: String) -> Scope {
            switch integration {
            case "Messages": return .folder("~/Library/Messages")
            case "Mail": return .folder("~/Library/Mail")
            default: return .fullOnly
            }
        }
    }

    // MARK: - Who needs the grant

    /// The target for this process, worked out once.
    public static let current: Target = classify(
        responsiblePath: responsibleProcessPath(),
        pippinPath: ExecutablePath.currentResolved,
        environment: ProcessInfo.processInfo.environment
    )

    /// Pure: decide the target from the responsible process's executable path.
    /// A responsible process that is a pippin binary means pippin disclaimed
    /// itself (or is a child of a pippin that did, as the MCP server's tool
    /// children are); its own path is what TCC keys the grant on. Anything
    /// else is the launching app, named by its outermost `.app` bundle, which
    /// is what System Settings lists. With no answer from macOS, assume the
    /// usual disclaimed case unless the user opted out of it.
    static func classify(
        responsiblePath: String?,
        pippinPath: String,
        environment: [String: String] = [:]
    ) -> Target {
        guard let responsible = responsiblePath, !responsible.isEmpty else {
            if optedOut(environment) {
                return Target(
                    kind: .launcher,
                    path: "the app that launches pippin",
                    name: "the app that launches pippin",
                    confirmed: false
                )
            }
            return Target(kind: .pippin, path: pippinPath, name: "pippin", confirmed: false)
        }
        if responsible == pippinPath || (responsible as NSString).lastPathComponent == "pippin" {
            return Target(kind: .pippin, path: responsible, name: "pippin")
        }
        if let app = outermostAppBundle(containing: responsible) {
            let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
            return Target(kind: .launcher, path: app, name: name)
        }
        return Target(kind: .launcher, path: responsible, name: (responsible as NSString).lastPathComponent)
    }

    static func optedOut(_ environment: [String: String]) -> Bool {
        guard let value = environment[DisclaimRespawn.optOutKey] else { return false }
        return value == "1" || value.lowercased() == "true"
    }

    /// `/Applications/Foo.app/Contents/Frameworks/Bar.app/Contents/MacOS/Bar`
    /// → `/Applications/Foo.app`. Nil when no path component ends in `.app`.
    static func outermostAppBundle(containing path: String) -> String? {
        var built = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            built += "/" + component
            if component.hasSuffix(".app") { return built }
        }
        return nil
    }

    /// The executable path of the process macOS holds responsible for this
    /// one, via the private `responsibility_get_pid_responsible_for_pid`
    /// (resolved with `dlsym`, like the disclaim SPI in `CDisclaimSpawn`).
    /// Nil if the symbol or the path lookup is unavailable.
    static func responsibleProcessPath(for pid: pid_t = getpid()) -> String? {
        typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
        // RTLD_DEFAULT is ((void *) -2) on Darwin.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        let responsible = unsafeBitCast(symbol, to: ResponsibleFn.self)(pid)
        guard responsible > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        guard proc_pidpath(responsible, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let resolved = Foundation.realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - What to tell the user

    /// macOS 27.3 and later show the new Full Disk Access screens.
    public static func usesNewScreens(_ version: OperatingSystemVersion) -> Bool {
        version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3)
    }

    /// One sentence on which process macOS checks, and why.
    public static func whoNeedsIt(_ target: Target = current, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        switch target.kind {
        case .pippin:
            let base = "macOS checks the pippin binary itself for Full Disk Access, because pippin runs as its own responsible process, so add \(target.path) (not your terminal or agent app)."
            guard target.confirmed else {
                return base + " If the grant doesn't take, pippin may be running under the app that launched it; `pippin doctor` names the one macOS checks."
            }
            return base
        case .launcher:
            guard target.confirmed else {
                return "With PIPPIN_NO_DISCLAIM set, macOS checks the app that launches pippin (your terminal or agent app) for Full Disk Access. Unset it to have the grant go on pippin itself."
            }
            let why = optedOut(environment)
                ? "PIPPIN_NO_DISCLAIM is set; unset it to have the grant go on pippin itself"
                : "the relaunch that makes pippin its own responsible process did not run"
            return "macOS checks \(target.name) for Full Disk Access, because pippin is running under it (\(why)), so add \(target.path)."
        }
    }

    /// The System Settings steps for this macOS version, as one paragraph.
    public static func steps(
        integration: String,
        target: Target = current,
        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        let scope = Scope.forIntegration(integration)
        let add = target.kind == .launcher && !target.confirmed
            ? "Open System Settings > Privacy & Security > Full Disk Access, click + and choose the app that launches pippin."
            : "Open System Settings > Privacy & Security > Full Disk Access, click +, press Cmd-Shift-G, enter \(target.path) and click Open."
        let relaunch = target.kind == .launcher && target.confirmed
            ? " Reopen \(target.name) afterwards, since macOS quits it to apply the change."
            : ""
        guard usesNewScreens(version) else {
            return "\(add) Turn its switch on.\(relaunch)"
        }
        let choice: String
        switch scope {
        case .fullOnly:
            choice = "When macOS asks how much to allow, click Bypass System Protections (a folder choice can't reach the \(integration) database, which sits in another app's protected container) and confirm each item."
        case let .folder(folder):
            choice = "When macOS asks how much to allow, either choose folders and pick \(folder), or click Bypass System Protections and confirm each item."
        }
        return "\(add) \(choice) Click Turn On Full Disk Access, enter your password and click Modify Settings.\(relaunch)"
    }

    /// The grantee as a short phrase: "the pippin binary at /path",
    /// "Terminal (/System/Applications/Utilities/Terminal.app)".
    public static func grantee(_ target: Target = current) -> String {
        switch target.kind {
        case .pippin: return "the pippin binary at \(target.path)"
        case .launcher: return target.confirmed ? "\(target.name) (\(target.path))" : target.name
        }
    }

    /// The `next_step.human_action` text for an `access_denied` read.
    public static func humanAction(
        integration: String,
        target: Target = current,
        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        "Give \(grantee(target)) Full Disk Access for \(integration). \(steps(integration: integration, target: target, version: version)) Then re-run."
    }

    /// The full human hint: who, how, and how to check.
    public static func instructions(
        integration: String,
        target: Target = current,
        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        "\(integration) needs Full Disk Access. \(whoNeedsIt(target, environment: environment)) \(steps(integration: integration, target: target, version: version))"
    }
}
