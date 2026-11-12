import DrakkarModel
import DrakkarProtocol
import Foundation

/// This Mac's Claude Code as a move of a workspace reaches it: the claude its agents start, its version, its sign-in,
/// and its update to the version of the machine the workspace comes from.
///
/// Only a claude of the native installer is updated, with its own `claude install <version>`; one that npm or
/// Homebrew installed is theirs to update, so the move gives the user the command and waits for Retry.
package nonisolated struct LocalClaude: MoveClaude {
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
        package func command(for version: ClaudeVersion) -> String? {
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

    /// Creates this Mac's Claude Code for one move.
    ///
    /// - Parameters:
    ///   - locator: Finds the claude this Mac's agents start.
    ///   - configuredPath: The claude of Settings, `nil` for the one the lookup finds.
    ///   - runner: Runs claude.
    ///   - environment: The environment the agents start with: their sign-in may come from it.
    ///   - realPath: The path a program's symbolic links lead to; replaced in tests.
    package init(
        locator: any AgentLocator,
        configuredPath: String?,
        runner: any ProcessRunner,
        environment: [String: String],
        realPath: @escaping @Sendable (URL) -> String = { $0.resolvingSymlinksInPath().path(percentEncoded: false) }
    ) {
        self.locator = locator
        self.configuredPath = configuredPath
        self.runner = runner
        self.environment = environment
        self.realPath = realPath
    }

    package func version() async throws(HostError) -> ClaudeVersion? {
        guard let program = await program() else { return nil }
        return await version(of: program)
    }

    package func isSignedIn() async throws(HostError) -> Bool {
        guard let program = await program() else { throw .claude(.notInstalled) }
        let result: ProcessResult
        do {
            result = try await run(program, ["auth", "status", "--json"], within: Self.askLimit)
        } catch {
            throw .claude(.claudeFailed("\(error)"))
        }
        // It answers 1 when signed out, with the same JSON.
        guard let reply = try? JSONDecoder().decode(StatusReply.self, from: result.stdout) else {
            throw .claude(.claudeFailed(Self.said(result)))
        }
        return reply.loggedIn
    }

    package func update(to version: ClaudeVersion) async throws(MoveUpdateFailure) {
        guard let program = await program() else { throw MoveUpdateFailure(.notInstalled) }
        let installer = Installer.of(realPath(program))
        if let command = installer.command(for: version) { throw MoveUpdateFailure(nil, command: command) }
        let command = "claude install \(version)"
        let result: ProcessResult
        do {
            result = try await run(program, ["install", version.description], within: Self.installLimit)
        } catch {
            throw MoveUpdateFailure(.claudeFailed("\(error)"), command: command)
        }
        guard result.succeeded else { throw MoveUpdateFailure(.claudeFailed(Self.said(result)), command: command) }
        // The installer may have put the version where this Mac's agents do not look.
        await locator.forget()
        guard let now = try? await self.version(), now >= version else {
            throw MoveUpdateFailure(
                .claudeFailed("claude installed \(version), but this Mac's agents still start another version."),
                command: command
            )
        }
    }

    /// The claude the agents start, `nil` without one.
    private func program() async -> URL? {
        guard case .found(let program) = await locator.locate(configuredPath: configuredPath) else { return nil }
        return program
    }

    private func version(of program: URL) async -> ClaudeVersion? {
        guard let result = try? await run(program, ["--version"], within: Self.askLimit), result.succeeded else {
            return nil
        }
        return ClaudeVersion(result.stdoutText)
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
