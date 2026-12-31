import ArgumentParser
import Foundation

extension SetupApp: ExpressibleByArgument {}

/// `pippin setup [app]`: what is ready, or one app turned on. Also the MCP tool
/// that takes a person through it in chat, so it runs without a terminal:
/// macOS shows its question to whoever is logged in at the screen.
public struct SetupCommand: AgentCommand {
    public static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Show which apps are ready, or turn one on.",
        discussion: """
        With no app, only looks. With one, macOS asks you about it, or System
        Settings opens at the page where you turn it on. Nothing is allowed
        without your click.
        """
    )

    @Argument(help: "The app to turn on. Leave out to see what is ready.")
    public var app: SetupApp?

    @OptionGroup public var output: OutputOptions

    public init() {}

    public mutating func execute() async throws -> AgentResult {
        // A question on the Mac's screen is for the person at the Mac, so nobody elsewhere can raise one.
        guard [nil, CallerIdentity.local.id].contains(CallerIdentity.currentId()) else { throw SetupError.notOnThisMac }
        let app = app
        if let app { try AgentScope.requireApp(app.rawValue) }
        return AgentResult(await detachBlocking {
            let guide = SetupGuide(mac: .live)
            return app.map { guide.turnOn($0) } ?? guide.report()
        })
    }
}

enum SetupError: LocalizedError, RemediableError {
    case notOnThisMac

    var agentCode: String { "not_on_this_mac" }
    var nextStep: NextStep { .human("Ask an agent on the Mac itself to set up Pippin, or run `pippin setup` there.") }
    var errorDescription: String? { "Setup works only for apps on the Mac itself." }
}
