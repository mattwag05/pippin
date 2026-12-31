import Darwin
import Foundation

/// The app on this Mac that started Pippin, as macOS's process list shows it:
/// the topmost process above this one that is part of an `.app`. A program run
/// in a terminal is therefore that terminal, whatever it was written in, and one
/// started by a background service is nobody Pippin can name.
///
/// It tells the owner which app is asking and keeps one app's switches from
/// covering another. It is no wall against a program running as the owner,
/// which could be started from any app or change Pippin's files itself.
struct LocalApp: Sendable, Hashable {
    /// The bundle identifier.
    let id: String
    let name: String

    static let environmentKey = "PIPPIN_CALLER_APP"

    /// How a child is told, on one line: the id, a space, the name.
    var environmentValue: String { id + " " + name }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init?(environmentValue: String?) {
        guard let parts = environmentValue?.split(separator: " ", maxSplits: 1).map(String.init), parts.count == 2 else { return nil }
        self.init(id: parts[0], name: parts[1])
    }

    /// The app that started this process, looked up once.
    static let current: LocalApp? = find(above: getppid())

    static func find(
        above pid: pid_t, parent: (pid_t) -> pid_t? = parent, path: (pid_t) -> String? = path, bundle: (String) -> LocalApp? = bundle
    ) -> LocalApp? {
        var pid = pid
        var topmost: LocalApp?
        // A chain this long is not one anybody started an app with.
        for _ in 0 ..< 32 {
            guard pid > 1 else { break }
            if let path = path(pid), let app = FullDiskAccessGuide.outermostAppBundle(containing: path), isPart(path, of: app), let found = bundle(app) { topmost = found }
            guard let next = parent(pid), next != pid else { break }
            pid = next
        }
        return topmost
    }

    /// Python and other runtimes come as an app inside a framework, and Xcode
    /// carries command-line tools. Whoever runs those is not that app.
    private static func isPart(_ path: String, of app: String) -> Bool {
        !path.contains(".framework/") && !path.hasPrefix(app + "/Contents/Developer/")
    }

    private static func parent(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func bundle(_ path: String) -> LocalApp? {
        guard let bundle = Bundle(path: path), let id = bundle.bundleIdentifier, !id.contains(where: \.isWhitespace) else { return nil }
        // The name in Finder, which is what the owner knows the app by.
        let name = ApprovalCard.oneLine(((path as NSString).lastPathComponent as NSString).deletingPathExtension, limit: 60)
        return name.isEmpty ? nil : LocalApp(id: id, name: name)
    }
}
