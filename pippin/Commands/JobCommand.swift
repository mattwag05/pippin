import ArgumentParser
import Foundation

// MARK: - JobCommand

/// Run long `pippin` work in the background without tying up the caller's
/// process. `pippin job run -- <argv>` forks a detached child, returns a
/// `job_id`, and keeps going. Callers poll via `pippin job show`, or block
/// via `pippin job wait`.
public struct JobCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "job",
        abstract: "Manage background Pippin jobs.",
        subcommands: [
            Run.self,
            Schedule.self,
            Schedules.self,
            Unschedule.self,
            Show.self,
            List.self,
            Wait.self,
            Logs.self,
            Gc.self,
        ]
    )

    public init() {}

    // MARK: Run

    public struct Run: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Fork a detached Pippin sub-command; returns a job_id immediately.",
            discussion: """
            Use `--` to separate job flags from the sub-command:
                pippin job run -- mail index
                pippin job run -- memos summarize abc123 --provider ollama
            """
        )

        @Argument(parsing: .captureForPassthrough, help: "pippin argv to run (pass after `--`).")
        public var argv: [String] = []

        @Flag(name: .long, help: "Stay in the foreground until the job ends, then print its final record.")
        public var wait: Bool = false

        @Option(name: .customLong("schedule-id"), help: "Tag the job with a schedule id and skip it if that schedule's previous job is still running.")
        public var scheduleId: String?

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            // `captureForPassthrough` preserves the `--` terminator in the
            // captured array; strip it so the child sees clean argv.
            // A bare `job run --help` asks for this command's help; passthrough
            // capture would otherwise start a real job with argv ["--help"].
            if argv == ["--help"] || argv == ["-h"] { throw CleanExit.helpRequest(self) }
            if argv.first == "--" { argv.removeFirst() }
            guard !argv.isEmpty else {
                throw ValidationError("pippin job run requires an argv — e.g. `pippin job run -- mail index`.")
            }
        }

        public mutating func execute() async throws -> AgentResult {
            let store = JobStore()
            try ensureRoot(store)
            let id = JobId.generate()
            try store.createDir(id)

            if let scheduleId, let skipped = try store.skipIfOverlapping(scheduleId: scheduleId, id: id, argv: argv) {
                return AgentResult(skipped)
            }

            // The parent writes status.json exactly once; the runner owns
            // all subsequent writes (pid, terminal state). Avoids a race
            // where a fast-exiting inner command terminates before the
            // parent's second write lands, which would otherwise clobber
            // the runner's terminal write with `status:"running"`.
            let seed = Job(id: id, argv: argv, status: .running, startedAt: Date(), scheduleId: scheduleId, caller: CallerIdentity.currentId())
            try store.write(seed)

            let pippinPath = MCPServerRuntime.resolvePippinPath()
            let pid = try JobLauncher.launch(
                pippinPath: pippinPath,
                id: id,
                argv: argv,
                stdoutPath: store.stdoutPath(id),
                stderrPath: store.stderrPath(id)
            )

            if wait {
                return try await AgentResult(Wait.wait(store: store, id: id, timeout: 0, pollMs: 200))
            }
            var display = seed
            display.pid = pid

            return AgentResult(display)
        }
    }

    // MARK: Schedule

    public struct Schedule: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "schedule",
            abstract: "Run a Pippin command on a recurring schedule (a LaunchAgent that starts `job run`).",
            discussion: """
            Exactly one of --every or --cron, then `--` and the pippin argv:
                pippin job schedule --every 6h -- mail index
                pippin job schedule --cron "30 7 * * 1,2,3,4,5" -- digest
            --cron takes minute hour day-of-month month day-of-week; each field is
            a number, `*` or a comma list. Ranges and steps are refused.
            A fire is skipped (job status `skipped`, error_code `overlap`) while the
            previous one is still running. Remove it with `pippin job unschedule <id>`.
            """
        )

        @Option(name: .long, help: "Interval such as 15m, 6h or 1d (minimum 1m).")
        public var every: String?

        @Option(name: .long, help: "Five-field cron time: \"minute hour day-of-month month day-of-week\".")
        public var cron: String?

        @Argument(parsing: .captureForPassthrough, help: "pippin argv to run (pass after `--`).")
        public var argv: [String] = []

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            if argv == ["--help"] || argv == ["-h"] { throw CleanExit.helpRequest(self) }
            if argv.first == "--" { argv.removeFirst() }
            guard (every == nil) != (cron == nil) else {
                throw ValidationError("Give exactly one of --every or --cron.")
            }
            guard let first = argv.first, !first.hasPrefix("-"), !first.contains("/") else {
                throw ValidationError("pippin job schedule needs a pippin command after `--`, e.g. `-- mail index`.")
            }
            if isMCPContext() { try MCPCommandPolicy.check(argv) }
            _ = try trigger()
        }

        func trigger() throws -> ScheduleTrigger {
            if let every { return try ScheduleTrigger.parseEvery(every) }
            return try ScheduleTrigger.parseCron(cron ?? "")
        }

        public mutating func execute() async throws -> AgentResult {
            let trigger = try trigger()
            let id = try ScheduleStore().add(trigger: trigger, argv: argv, pippinPath: MCPServerRuntime.resolvePippinPath())
            return AgentResult(ScheduleInfo(id: id, argv: argv, trigger: trigger.description, lastRun: nil, lastStatus: nil))
        }
    }

    // MARK: Schedules

    public struct Schedules: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "schedules",
            abstract: "List recurring schedules with the status of their last run."
        )

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            AgentResult(ScheduleStore().list(jobs: JobStore().all()))
        }
    }

    // MARK: Unschedule

    public struct Unschedule: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "unschedule",
            abstract: "Remove a recurring schedule (unloads and deletes its LaunchAgent)."
        )

        @Argument(help: "Schedule id from `pippin job schedules`.")
        public var id: String

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            try ScheduleStore().remove(id)
            return AgentResult(["removed": id])
        }
    }

    // MARK: Show

    public struct Show: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Show a job's status + stdout/stderr tails."
        )

        @Argument(help: "Job id or unambiguous prefix.")
        public var id: String

        @Option(name: .long, help: "Bytes of stdout to include (default: 4096).")
        public var tail: Int = 4096

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            guard tail >= 0 else { throw ValidationError("--tail must not be negative.") }
            let store = JobStore()
            let job = try store.read(id)
            guard AgentScope.reaches(argv: job.argv) else { throw AgentScopeError.jobOfAppOff }
            let stdoutTail = store.tailStdout(job.id, maxBytes: tail)
            let stderrTail = store.tailStderr(job.id, maxBytes: tail)
            let view = JobView(job: job, stdoutTail: stdoutTail, stderrTail: stderrTail)
            return AgentResult(view)
        }
    }

    // MARK: List

    public struct List: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List recent jobs (default: 20 most recent)."
        )

        @Option(name: .long, help: "Maximum jobs to return (default: 20).")
        public var limit: Int = 20

        @Option(name: .long, help: "Filter by status: running, done, error, killed, skipped.")
        public var status: JobStatus?

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func validate() throws {
            guard limit > 0 else { throw ValidationError("--limit must be positive.") }
        }

        public mutating func execute() async throws -> AgentResult {
            let store = JobStore()
            var jobs = store.all().filter { AgentScope.reaches(argv: $0.argv) }.sorted { $0.startedAt > $1.startedAt }
            if let filter = status {
                jobs = jobs.filter { $0.status == filter }
            }
            jobs = Array(jobs.prefix(limit))
            return AgentResult(jobs)
        }
    }

    // MARK: Wait

    public struct Wait: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "wait",
            abstract: "Block until a job reaches a terminal state, then print its status."
        )

        @Argument(help: "Job id or unambiguous prefix.")
        public var id: String

        @Option(name: .long, help: "Maximum seconds to wait (default: 300). 0 for unbounded.")
        public var timeout: Int = 300

        @Option(name: .long, help: "Poll interval in milliseconds (default: 200).")
        public var pollMs: Int = 200

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            try await AgentResult(Self.wait(store: JobStore(), id: id, timeout: timeout, pollMs: pollMs))
        }

        static func wait(store: JobStore, id: String, timeout: Int, pollMs: Int) async throws -> Job {
            // Resolve prefix once; subsequent reads use the canonical id
            // so we don't re-scan the job dir on every 200ms tick.
            let canonicalId = try store.resolve(id)
            guard try AgentScope.reaches(argv: store.readCanonical(canonicalId).argv) else { throw AgentScopeError.jobOfAppOff }
            let deadline: Date? = timeout > 0 ? Date().addingTimeInterval(Double(timeout)) : nil
            let pollDelayNs = UInt64(max(10, pollMs)) * 1_000_000

            while true {
                let job = try store.readCanonical(canonicalId)
                if job.status.isTerminal {
                    return job
                }
                if let deadline, Date() >= deadline {
                    throw JobCommandError.waitTimedOut(job.id, timeoutSeconds: timeout)
                }
                try? await Task.sleep(nanoseconds: pollDelayNs)
            }
        }
    }

    // MARK: Logs

    public struct Logs: AsyncParsableCommand {
        public static let configuration = CommandConfiguration(
            commandName: "logs",
            abstract: "Print a job's stdout/stderr; --stream to tail until terminal."
        )

        @Argument(help: "Job id or unambiguous prefix.")
        public var id: String

        @Flag(name: .long, help: "Tail until the job reaches a terminal state.")
        public var stream: Bool = false

        @Option(name: .long, help: "Stream poll interval in milliseconds (default: 200).")
        public var pollMs: Int = 200

        @Flag(name: .long, help: "Read stderr instead of stdout.")
        public var stderr: Bool = false

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func run() async throws {
            struct JobLogs: Encodable {
                let id: String
                let stream: String
                let text: String
            }
            let store = JobStore()
            let resolved = try store.resolve(id)
            let path = stderr ? store.stderrPath(resolved) : store.stdoutPath(resolved)
            if !stream {
                let text = (try? Data(contentsOf: URL(fileURLWithPath: path)))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                try print(output.render(AgentResult(JobLogs(id: resolved, stream: stderr ? "stderr" : "stdout", text: text))))
                return
            }
            // Streaming tail: seek to end? Start at beginning for the first
            // call — agents expect the full history.
            var offset: UInt64 = 0
            let pollDelayNs = UInt64(max(10, pollMs)) * 1_000_000
            while true {
                offset += printNewBytes(path: path, from: offset)
                let job = try store.read(resolved)
                if job.status.isTerminal {
                    _ = printNewBytes(path: path, from: offset)
                    return
                }
                try? await Task.sleep(nanoseconds: pollDelayNs)
            }
        }

        /// Append any new bytes at `path` past `from` to stdout; return the
        /// number of bytes consumed so the caller can advance its cursor.
        private func printNewBytes(path: String, from: UInt64) -> UInt64 {
            guard let handle = FileHandle(forReadingAtPath: path) else { return 0 }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            guard size > from else { return 0 }
            try? handle.seek(toOffset: from)
            let data = handle.readDataToEndOfFile()
            FileHandle.standardOutput.write(data)
            return UInt64(data.count)
        }
    }

    // MARK: Gc

    public struct Gc: AgentCommand {
        public static let configuration = CommandConfiguration(
            commandName: "gc",
            abstract: "Prune terminal jobs older than --older-than (default: 7d)."
        )

        @Option(
            name: .customLong("older-than"),
            help: "Cutoff age: number + d/h/m (default: 7d)."
        )
        public var olderThan: String = "7d"

        @OptionGroup public var output: OutputOptions

        public init() {}

        public mutating func execute() async throws -> AgentResult {
            let seconds = try parseDuration(olderThan)
            let cutoff = Date().addingTimeInterval(-Double(seconds))
            let store = JobStore()
            let removed = try store.gc(olderThan: cutoff)
            let result = GcResult(removed: removed, cutoff: cutoff)
            return AgentResult(result)
        }
    }
}

// MARK: - JobRunnerInternalCommand

/// Hidden sub-command invoked by `pippin job run`. Forks the actual pippin
/// argv, waits for it, and records terminal state in status.json. Separated
/// so status-file writes never run in the user-facing `pippin` code path
/// (the CLI process exits 0 immediately after launching this).
public struct JobRunnerInternalCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "job-runner-internal",
        abstract: "Internal — do not call directly. Executes a detached job and updates status.json.",
        shouldDisplay: false
    )

    @Argument(help: "Job id.")
    public var id: String

    @Argument(parsing: .captureForPassthrough, help: "pippin argv to run.")
    public var argv: [String] = []

    public init() {}

    public mutating func run() async throws {
        // Own session, so a host tearing down its process group leaves the job alive.
        _ = setsid()
        if argv.first == "--" { argv.removeFirst() }
        let store = JobStore()
        var job = try store.readCanonical(id, reconcile: false)

        // Runner is the sole author of pid + terminal state in status.json
        // — see the note in JobCommand.Run.run for the race this avoids.
        job.pid = ProcessInfo.processInfo.processIdentifier
        try store.write(job)

        let pippinPath = MCPServerRuntime.resolvePippinPath()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pippinPath)
        process.arguments = argv
        // stdout/stderr were redirected to the log files by the parent
        // (via dup). The inner pippin child inherits those fds — its
        // bytes land in the same files.
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            job.status = .error
            job.exitCode = -1
            job.endedAt = Date()
            try? store.write(job)
            Darwin.exit(1)
        }

        process.waitUntilExit()

        job.finish(exitStatus: process.terminationStatus, reason: process.terminationReason)
        try? store.write(job)
        Darwin.exit(process.terminationStatus)
    }
}

// MARK: - JobLauncher

/// Detached-process launcher. Redirects stdout/stderr to the per-job log
/// files via append-mode FileHandles so the runner-internal (and its child)
/// can inherit them transparently.
enum JobLauncher {
    static func launch(
        pippinPath: String,
        id: String,
        argv: [String],
        stdoutPath: String,
        stderrPath: String
    ) throws -> Int32 {
        let stdoutHandle = try openAppend(stdoutPath)
        let stderrHandle = try openAppend(stderrPath)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: pippinPath)
        process.arguments = ["job-runner-internal", id, "--"] + argv
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        process.standardInput = FileHandle.nullDevice
        process.environment = jobEnvironment(from: ProcessInfo.processInfo.environment)

        do {
            try process.run()
        } catch {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            throw JobCommandError.launchFailed(error.localizedDescription)
        }
        // Close our copies — the child keeps its own fds open.
        try? stdoutHandle.close()
        try? stderrHandle.close()
        return process.processIdentifier
    }

    /// A job outlives the MCP call that started it, so it must not keep that
    /// call's clamps (55s script cap, 50s AI budget). It keeps the caller, and
    /// with it every limit on what that caller may read, write or send where.
    static func jobEnvironment(from environment: [String: String]) -> [String: String] {
        var kept = environment.filter { $0.key != "PIPPIN_MCP" }
        kept[CallerIdentity.environmentKey] = CallerIdentity.currentId(environment)
        return kept
    }

    private static func openAppend(_ path: String) throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        PrivateFile.restrict(path)
        do {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try handle.seekToEnd()
            return handle
        } catch {
            throw JobCommandError.launchFailed("could not open \(path) for appending: \(error.localizedDescription)")
        }
    }
}

// MARK: - Errors

public enum JobCommandError: LocalizedError {
    case launchFailed(String)
    case waitTimedOut(String, timeoutSeconds: Int)
    case invalidDuration(String)

    public var errorDescription: String? {
        switch self {
        case let .launchFailed(detail):
            return "Failed to launch job: \(detail)"
        case let .waitTimedOut(id, seconds):
            return "Job \(id) did not reach a terminal state within \(seconds)s."
        case let .invalidDuration(input):
            return "Could not parse duration '\(input)'. Expected a number followed by d, h, or m (e.g. 7d)."
        }
    }
}

extension JobCommandError: RemediableError {
    public var agentCode: String {
        switch self {
        case .launchFailed: return "launch_failed"
        case .waitTimedOut: return "wait_timed_out"
        case .invalidDuration: return "invalid_duration"
        }
    }

    public var nextStep: NextStep {
        switch self {
        case .launchFailed, .invalidDuration: return .none
        case .waitTimedOut: return .retry(after: 5)
        }
    }
}

// MARK: - Views

/// Output shape for `pippin job show` — adds log tails to the base Job.
public struct JobView: Encodable, Sendable {
    public let job: Job
    public let stdoutTail: String
    public let stderrTail: String

    enum CodingKeys: String, CodingKey {
        case v, id, argv, pid, status
        case exitCode = "exit_code"
        case errorCode = "error_code"
        case scheduleId = "schedule_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMs = "duration_ms"
        case stdoutTail = "stdout_tail"
        case stderrTail = "stderr_tail"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(job.v, forKey: .v)
        try container.encode(job.id, forKey: .id)
        try container.encode(job.argv, forKey: .argv)
        try container.encodeIfPresent(job.pid, forKey: .pid)
        try container.encode(job.status, forKey: .status)
        try container.encodeIfPresent(job.exitCode, forKey: .exitCode)
        try container.encodeIfPresent(job.errorCode, forKey: .errorCode)
        try container.encodeIfPresent(job.scheduleId, forKey: .scheduleId)
        try container.encode(job.startedAt, forKey: .startedAt)
        try container.encodeIfPresent(job.endedAt, forKey: .endedAt)
        try container.encodeIfPresent(job.durationMs, forKey: .durationMs)
        try container.encode(stdoutTail, forKey: .stdoutTail)
        try container.encode(stderrTail, forKey: .stderrTail)
    }
}

public struct GcResult: Encodable, Sendable {
    public let removed: [String]
    public let cutoff: Date

    enum CodingKeys: String, CodingKey {
        case removed, cutoff
    }
}

// MARK: - Helpers

private func ensureRoot(_ store: JobStore) throws {
    try? PrivateFile.ensureDirectory(store.root)
}

/// Parse "7d" / "12h" / "30m" / "2w" into seconds. Used by `job gc
/// --older-than`.
func parseDuration(_ input: String) throws -> Int {
    let trimmed = input.trimmingCharacters(in: .whitespaces)
    guard let unitChar = trimmed.last else {
        throw JobCommandError.invalidDuration(input)
    }
    let numberPart = String(trimmed.dropLast())
    guard let value = Int(numberPart), value >= 0 else {
        throw JobCommandError.invalidDuration(input)
    }
    let unit: Int
    switch unitChar {
    case "s", "S": unit = 1
    case "m", "M": unit = 60
    case "h", "H": unit = 3600
    case "d", "D": unit = 86400
    case "w", "W": unit = 86400 * 7
    default: throw JobCommandError.invalidDuration(input)
    }
    // Unchecked multiplication traps on overflow; a count that large is not a duration.
    let (seconds, overflow) = value.multipliedReportingOverflow(by: unit)
    guard !overflow else { throw JobCommandError.invalidDuration(input) }
    return seconds
}
