import DrakkarModel
import Foundation

/// Finds an agent's program: asks the user's login shell, then checks the folders its installers use.
///
/// An app started from the Dock gets a minimal `PATH`; `zsh -l -c 'command -v <command>'` sees the
/// `PATH` from `.zprofile`. Installers add `~/.local/bin` in `.zshrc`, which a
/// non-interactive login shell does not read, hence the known folders after it.
package actor LoginShellAgentLocator: AgentLocator {
    private static let log = DrakkarLog(.agents)
    private static let lookupTimeout = Duration.seconds(10)
    private static let versionTimeout = Duration.seconds(5)

    private let command: String
    private let readVersion: @Sendable (_ output: String) -> String?
    private let askSignIn: @Sendable (_ program: URL, _ runner: any ProcessRunner) async throws -> Bool?
    private let runner: any ProcessRunner
    private let shell: String
    private let knownPaths: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private var lookup: Task<URL?, Never>?
    package nonisolated let lookupDescription: String

    /// Creates a locator.
    ///
    /// - Parameters:
    ///   - command: The agent's command.
    ///   - knownPaths: Where its installers put it, tried when the login shell does not find it.
    ///   - readVersion: Reads the version in what `<command> --version` prints.
    ///   - askSignIn: Asks the program whether its user is signed in; `nil` when it does not tell.
    ///   - runner: Runs the login shell.
    ///   - shell: The shell asked for `PATH`.
    ///   - isExecutable: Tells whether a path is an executable file; replaced in tests.
    package init(
        command: String,
        knownPaths: [String],
        readVersion: @escaping @Sendable (_ output: String) -> String?,
        askSignIn: @escaping @Sendable (_ program: URL, _ runner: any ProcessRunner) async throws -> Bool?,
        runner: any ProcessRunner,
        shell: String = "/bin/zsh",
        isExecutable: @escaping @Sendable (String) -> Bool = LoginShellAgentLocator.isExecutableFile
    ) {
        self.command = command
        self.knownPaths = knownPaths
        self.readVersion = readVersion
        self.askSignIn = askSignIn
        self.runner = runner
        self.shell = shell
        lookupDescription = Self.lookupDescription(of: command, shell: shell)
        self.isExecutable = isExecutable
    }

    /// How `shell` is asked for `command`, as a pane that found none tells it: `zsh -l -c 'command -v claude'`.
    package static func lookupDescription(of command: String, shell: String = "/bin/zsh") -> String {
        "\(URL(filePath: shell).lastPathComponent) -l -c 'command -v \(command)'"
    }

    package func locate(configuredPath: String?) async -> AgentLocation {
        if let configuredPath, !configuredPath.isEmpty {
            let path = PathKey.expandingTilde(configuredPath, localHome: NSHomeDirectory())
            return isExecutable(path) ? .found(URL(filePath: path)) : .notFound(configuredPath: configuredPath)
        }
        let task = lookup ?? Task { await self.search() }
        lookup = task
        let found = await task.value
        // Only a found program is kept: one installed after a failed search is found the next time.
        if found == nil, lookup == task { lookup = nil }
        return found.map(AgentLocation.found) ?? .notFound(configuredPath: nil)
    }

    package func forget() {
        lookup = nil
    }

    package func version(of program: URL) async -> String? {
        let request = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: ["--version"],
            timeout: Self.versionTimeout
        )
        do {
            let result = try await runner.run(request)
            guard result.succeeded else { return nil }
            return readVersion(result.stdoutText)
        } catch {
            Self.log.error("\(command) --version failed: ", error: error)
            return nil
        }
    }

    package func isSignedIn(_ program: URL) async -> Bool? {
        do {
            return try await askSignIn(program, runner)
        } catch {
            Self.log.error("\(command) did not tell whether it is signed in: ", error: error)
            return nil
        }
    }

    private func search() async -> URL? {
        if let path = await loginShellPath() {
            return URL(filePath: path)
        }
        return knownPaths.first(where: isExecutable).map { URL(filePath: $0) }
    }

    private func loginShellPath() async -> String? {
        let request = ProcessRequest(
            executable: shell,
            arguments: ["-l", "-c", "command -v \(command)"],
            timeout: Self.lookupTimeout
        )
        do {
            let result = try await runner.run(request)
            // Profile scripts may print banners; the answer is the last line that is a path.
            let lines = result.stdoutText.split(whereSeparator: \.isNewline).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            return lines.last { $0.hasPrefix("/") && isExecutable($0) }
        } catch {
            Self.log.error("Login shell lookup of \(command) failed: ", error: error)
            return nil
        }
    }

    /// True when `path` is a regular file the user may execute.
    package static func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}
