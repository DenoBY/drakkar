import DrakkarModel
import Foundation

/// Why the claude of this Mac's agents did not answer or was not brought to a version.
package enum ClaudeInstallationError: Error, Hashable, Sendable {
    /// No claude is found.
    case notInstalled
    /// claude failed, in its words; `command` is what ran, `nil` when it was not an update.
    case failed(String, command: String?)
    /// npm or Homebrew installed it: theirs to update, with this command the user runs.
    case updatedByUser(command: String)
}

/// The claude this Mac's agents start, as a move of a workspace reaches it: its version, its sign-in, and its update.
///
/// Only a claude of the native installer is updated, with its own `claude install <version>`; one that npm or
/// Homebrew installed is theirs to update, so the user gets the command.
package struct ClaudeInstallation: Sendable {
    /// How Claude Code came to this Mac, as its program's real path tells.
    package enum Installer: Hashable, Sendable {
        case native
        case npm
        case homebrew

        /// The installer of the claude whose symbolic links lead to `path`.
        package static func of(_ path: String) -> Installer {
            if path.contains("/node_modules/") { return .npm }
            if path.contains("/Caskroom/") || path.contains("/Cellar/") { return .homebrew }
            return .native
        }

        /// What the user runs to bring a claude of this installer to `version`; `nil` for the native one, which
        /// Drakkar updates itself.
        package func command(for version: AgentVersion) -> String? {
            switch self {
            case .native: nil
            case .npm: "npm install -g @anthropic-ai/claude-code@\(version)"
            case .homebrew: "brew upgrade --cask claude-code"
            }
        }
    }

    private let locator: any AgentLocator
    private let configuredPath: String?
    private let runner: any ProcessRunner
    private let environment: [String: String]
    private let realPath: @Sendable (URL) -> String

    /// How long `--version` and `auth status` may take: the sign-in may be refreshed on the way.
    static let askLimit: Duration = .seconds(30)
    /// How long `claude install` may take: it downloads the build.
    static let installLimit: Duration = .seconds(600)

    /// Creates the installation of this Mac's agents' claude.
    ///
    /// - Parameters:
    ///   - locator: Finds the claude this Mac's agents start.
    ///   - configuredPath: The claude of Settings, `nil` for the one the lookup finds.
    ///   - runner: Runs claude.
    ///   - environment: The environment the agents start with: their sign-in may come from it.
    ///   - proxy: The proxy Drakkar sets for this Mac's agents, `nil` for none: claude runs here as Drakkar's own
    ///     program, its download and sign-in through it, so it gets it in its environment.
    ///   - realPath: The path a program's symbolic links lead to; replaced in tests.
    package init(
        locator: any AgentLocator,
        configuredPath: String?,
        runner: any ProcessRunner,
        environment: [String: String],
        proxy: AgentProxy? = nil,
        realPath: @escaping @Sendable (URL) -> String = { $0.resolvingSymlinksInPath().path(percentEncoded: false) }
    ) {
        self.locator = locator
        self.configuredPath = configuredPath
        self.runner = runner
        self.environment = environment.merging(proxy?.variables ?? [:]) { _, proxy in proxy }
        self.realPath = realPath
    }

    /// The version of the claude the agents start, `nil` without one or when it does not tell.
    package func version() async -> AgentVersion? {
        guard let program = await program(),
            let result = try? await run(program, ["--version"], within: Self.askLimit), result.succeeded
        else { return nil }
        return AgentVersion(result.stdoutText)
    }

    package func installed() async -> MacAgentProgram? {
        guard let program = await program(), let version = await version() else { return nil }
        return MacAgentProgram(version: version, folder: program.deletingLastPathComponent())
    }

    /// True when the agents are signed in, as `claude auth status --json` tells.
    package func isSignedIn() async throws(ClaudeInstallationError) -> Bool {
        guard let program = await program() else { throw .notInstalled }
        let result: ProcessResult
        do {
            result = try await run(program, Self.statusArguments, within: Self.askLimit)
        } catch {
            throw .failed(ErrorText.of(error), command: nil)
        }
        guard let isSignedIn = Self.isSignedIn(told: result) else { throw .failed(Self.said(result), command: nil) }
        return isSignedIn
    }

    package static func askSignIn(_ program: URL, _ runner: any ProcessRunner) async throws -> Bool? {
        let status = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: statusArguments,
            timeout: .seconds(10)
        )
        return isSignedIn(told: try await runner.run(status))
    }

    private static let statusArguments = ["auth", "status", "--json"]

    /// It answers 1 when signed out, with the same JSON.
    private static func isSignedIn(told result: ProcessResult) -> Bool? {
        try? JSONDecoder().decode(StatusReply.self, from: result.stdout).loggedIn
    }

    /// Brings the claude the agents start to `version`.
    ///
    /// - Throws: Why it did not; ``ClaudeInstallationError/updatedByUser(command:)`` for a claude of npm or Homebrew,
    ///   which runs nothing.
    package func update(to version: AgentVersion) async throws(ClaudeInstallationError) {
        guard let program = await program() else { throw .notInstalled }
        if let command = Installer.of(realPath(program)).command(for: version) {
            throw .updatedByUser(command: command)
        }
        let command = "claude install \(version)"
        let result: ProcessResult
        do {
            result = try await run(program, ["install", version.description], within: Self.installLimit)
        } catch {
            throw .failed(ErrorText.of(error), command: command)
        }
        guard result.succeeded else { throw .failed(Self.said(result), command: command) }
        // The installer may have put the version where this Mac's agents do not look.
        await locator.forget()
        guard let now = await self.version(), now >= version else {
            throw .failed(
                "claude installed \(version), but this Mac's agents still start another version.",
                command: command
            )
        }
    }

    /// The claude the agents start, `nil` without one.
    func program() async -> URL? {
        guard case .found(let program) = await locator.locate(configuredPath: configuredPath) else { return nil }
        return program
    }

    private func run(_ program: URL, _ arguments: [String], within limit: Duration) async throws -> ProcessResult {
        var request = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: arguments,
            environment: environment,
            timeout: limit
        )
        request.inheritsEnvironment = false
        return try await runner.run(request)
    }

    /// What claude said of a failure: its errors, else its output.
    private static func said(_ result: ProcessResult) -> String {
        let errors = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        return errors.isEmpty ? result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) : errors
    }

    private struct StatusReply: Decodable {
        var loggedIn: Bool
    }
}
