import ArgumentParser
import CDisclaimSpawn
import Foundation
import PippinLib

@main
struct Pippin: AsyncParsableCommand {
    static let configuration: CommandConfiguration = {
        var commands: [ParsableCommand.Type] = [
            MailCommand.self, MemosCommand.self, CalendarCommand.self,
            ContactsCommand.self,
            RemindersCommand.self, NotesCommand.self, MessagesCommand.self,
            ActionsCommand.self,
            DigestCommand.self,
            DoctorCommand.self, StatusCommand.self, InitCommand.self,
            PermissionsCommand.self, SetupCommand.self, CompletionsCommand.self,
            AgentInfoCommand.self,
            ShellCommand.self, McpServerCommand.self, RemoteCommand.self,
            BatchCommand.self,
            JobCommand.self, JobRunnerInternalCommand.self,
            DoCommand.self,
            ApprovalsCommand.self, ApprovalWindowCommand.self, PolicyCommand.self, LogCommand.self, UndoCommand.self,
            // Also reachable as `memos templates`; templates aren't memo-
            // specific (mail/notes/memos all summarize with them), so expose a
            // top-level alias too (pippin-77t).
            TemplatesCommand.self,
        ]
        if ProcessInfo.processInfo.environment["PIPPIN_EXPERIMENTAL"] == "1" {
            commands.append(AudioCommand.self)
            commands.append(BrowserCommand.self)
        }
        // A call names its app first, and the parser describes every command it is
        // given before it reads a word. The others would only cost time.
        let named = CommandLine.arguments.dropFirst().first
        let apps: [ParsableCommand.Type] = [
            MailCommand.self, MemosCommand.self, CalendarCommand.self, ContactsCommand.self, RemindersCommand.self, NotesCommand.self, MessagesCommand.self,
        ]
        if let app = apps.first(where: { $0.configuration.commandName == named }) { commands = [app] }
        return CommandConfiguration(
            commandName: "pippin",
            abstract: PippinVersion.tagline,
            discussion: """
            Output is always one JSON envelope: check `status`, then read
            `data`. On an error, act on `error.code` and `error.next_step`.

            Order of use: MCP tools first when a Pippin server is attached;
            otherwise this CLI. On access_denied run `pippin doctor`, tell
            the user what it reports, and stop. Use osascript only as a last
            resort, because it skips Pippin's safety checks.

            Sending mail needs --confirm (without it you get a preview).
            Deleting needs --force (without it the command refuses).
            """,
            version: "pippin \(PippinVersion.version)",
            subcommands: commands
        )
    }()

    static func main() async {
        // Wall-clock start for error envelopes: `printAgentError` has no
        // command-scoped `OutputOptions.startedAt` to thread, so without this
        // every error reported `duration_ms: 0` even after a full JXA round-trip.
        let startedAt = Date()

        // Before anything else: re-exec as our own TCC responsible process so
        // EventKit/Contacts/Automation grants key on pippin's signed identity
        // regardless of which app launched us (Terminal, Codex, an agent
        // gateway, launchd). One grant to pippin then works under every launcher.
        // See pippin-0vr.
        becomeOwnResponsibleProcess()

        // Inject the parser so ShellCommand can dispatch subcommands
        // without a circular dependency on the Pippin root command.
        ShellCommand.parser = { args in
            try Pippin.parseAsRoot(args)
        }

        // Let agent-mode error envelopes recover ArgumentParser's actionable
        // validation text (which localizedDescription swallows) via the root
        // command's `message(for:)`. PippinLib can't reference Pippin directly.
        // See pippin-kzi.
        AgentError.argumentParserMessage = { Pippin.message(for: $0) }

        // Let `agent-info` advertise the live subcommand list without
        // duplicating it — resolved once here (on the main actor) from the root
        // command's own registry, then read as a plain array.
        AgentInfoCommand.commandNames = configuration.subcommands
            .filter { $0.configuration.shouldDisplay }
            .compactMap { $0.configuration.commandName }

        do {
            var command = try parseAsRoot(nil)

            // If no subcommand was given, default to the REPL shell
            if command is Pippin {
                var shell = try ShellCommand.parse([]) // parsed, so its @Option defaults are readable
                try await shell.run()
                return
            }

            if var asyncCommand = command as? AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
        } catch {
            // CleanExit (--help, --version) and ExitCode (intentional exit code) must be handled normally.
            // `parseAsRoot` wraps --help/--version in a CommandError, so ask
            // ArgumentParser whether this is a success rather than testing types.
            if error is CleanExit || error is ExitCode || Pippin.exitCode(for: error) == .success {
                Pippin.exit(withError: error)
            } else {
                // Every failure, including argument parsing, is an error
                // envelope (pippin-xg3z). Typed exit code so a calling shell
                // can branch on the failure class without parsing the JSON.
                printAgentError(error, startedAt: startedAt)
                Darwin.exit(PippinExitCode.from(error))
            }
        }
    }

    /// Re-exec disclaimed (once per process tree) so pippin is its own TCC
    /// responsible process. No-op when already disclaimed, opted out
    /// (`PIPPIN_NO_DISCLAIM=1`), or when the disclaim SPI is unavailable. See
    /// pippin-0vr / `DisclaimRespawn`.
    private static func becomeOwnResponsibleProcess() {
        guard DisclaimRespawn.shouldRespawn(environment: ProcessInfo.processInfo.environment) else {
            return
        }
        // Set before spawning so the child (and anything it spawns) inherits the
        // guard via environ and won't re-exec again.
        setenv(DisclaimRespawn.guardKey, "1", 1)
        // `pippin_respawn_disclaimed` blocks in waitpid for the child's lifetime.
        // That's a deliberate exception to the detach-blocking rule: this is the
        // very first statement of `main()`, a supervisor that does nothing but
        // wait — no cooperative work has been scheduled and no fan-out exists yet,
        // so it cannot starve the cooperative pool. detach-lint:allow
        let status = pippin_respawn_disclaimed(CommandLine.unsafeArgv)
        if status >= 0 {
            // The disclaimed child ran to completion — propagate its exit status.
            Darwin.exit(status)
        }
        // status < 0: SPI unavailable (-2) or spawn failed (-1) — run in-process.
    }
}

struct CompletionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completions",
        abstract: "Generate shell completion scripts.",
        discussion: """
        Outputs a completion script for the given shell. To install:

          # zsh
          pippin completions zsh > ~/.zfunc/_pippin
          # Add to ~/.zshrc: fpath=(~/.zfunc $fpath)
          # Then: autoload -Uz compinit && compinit

          # bash
          pippin completions bash >> ~/.bash_completion

          # fish
          pippin completions fish > ~/.config/fish/completions/pippin.fish
        """
    )

    @Argument(help: "Shell to generate completions for: zsh, bash, or fish.")
    var shell: String

    func run() throws {
        guard let completionShell = CompletionShell(rawValue: shell) else {
            throw ValidationError("Unknown shell '\(shell)'. Supported: zsh, bash, fish.")
        }
        print(Pippin.completionScript(for: completionShell))
    }
}
