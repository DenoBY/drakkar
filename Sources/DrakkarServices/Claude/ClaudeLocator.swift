import DrakkarModel
import Foundation
import os

/// Finds `claude`: asks the user's login shell, then checks the usual install folders.
///
/// An app started from the Dock gets a minimal `PATH`; `zsh -l -c 'command -v claude'` sees the
/// `PATH` from `.zprofile`. The native installer adds `~/.local/bin` in `.zshrc`, which a
/// non-interactive login shell does not read, hence the known folders after it.
package actor LoginShellClaudeLocator: AgentLocator {
    private static let log = Logger(subsystem: "dev.drakkar", category: "claude")
    private static let lookupTimeout = Duration.seconds(10)
    private static let versionTimeout = Duration.seconds(5)
    /// What the login shell runs to find `claude`.
    private static let lookupCommand = "command -v claude"

    private let runner: any ProcessRunner
    private let shell: String
    private let knownPaths: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private var lookup: Task<URL?, Never>?
    package nonisolated let lookupDescription: String

    /// Creates a locator.
    ///
    /// - Parameters:
    ///   - runner: Runs the login shell.
    ///   - shell: The shell asked for `PATH`.
    ///   - home: Home folder for the known install paths.
    ///   - isExecutable: Tells whether a path is an executable file; replaced in tests.
    package init(
        runner: any ProcessRunner,
        shell: String = "/bin/zsh",
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: @escaping @Sendable (String) -> Bool = LoginShellClaudeLocator.isExecutableFile
    ) {
        self.runner = runner
        self.shell = shell
        lookupDescription = Self.lookupDescription(shell: shell)
        knownPaths = Self.knownPaths(home: home)
        self.isExecutable = isExecutable
    }

    /// How `shell` is asked for `claude`, as a pane that found none tells it: `zsh -l -c 'command -v claude'`.
    package static func lookupDescription(shell: String = "/bin/zsh") -> String {
        "\(URL(filePath: shell).lastPathComponent) -l -c '\(lookupCommand)'"
    }

    /// Folders the installers put `claude` in, tried when the login shell does not find it.
    package static func knownPaths(home: URL) -> [String] {
        let homePath = FilePaths.plainPath(of: home)
        return [
            "\(homePath)/.local/bin/claude",
            "\(homePath)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
    }

    package func locate(configuredPath: String?) async -> AgentLocation {
        if let configuredPath, !configuredPath.isEmpty {
            let path = (configuredPath as NSString).expandingTildeInPath
            return isExecutable(path) ? .found(URL(filePath: path)) : .notFound(configuredPath: configuredPath)
        }
        let task = lookup ?? Task { await self.search() }
        lookup = task
        let found = await task.value
        // Only a found claude is kept: one installed after a failed search is found the next time.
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
            return Self.version(in: result.stdoutText)
        } catch {
            Self.log.error(
                "claude --version failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return nil
        }
    }

    /// The version `claude --version` printed: its first word, as in `2.1.303 (Claude Code)`; `nil`
    /// when that word is no version.
    static func version(in output: String) -> String? {
        guard let word = output.split(whereSeparator: \.isWhitespace).first,
            word.wholeMatch(of: /\d+(\.\d+)+/.asciiOnlyDigits()) != nil
        else { return nil }
        return String(word)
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
            arguments: ["-l", "-c", Self.lookupCommand],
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
            Self.log.error(
                "Login shell lookup of claude failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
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
