import Foundation
import os

/// Where the `claude` executable is.
package enum ClaudeLocation: Sendable, Hashable {
    case found(URL)
    /// No `claude`; `configuredPath` is the path from Settings when that one is wrong.
    case notFound(configuredPath: String?)
}

/// Finds the `claude` executable.
package protocol ClaudeLocator: Sendable {
    /// Finds `claude`: the path from Settings when set, otherwise a lookup; a lookup that found it is
    /// cached until `forget()`.
    ///
    /// - Parameter configuredPath: `Settings.claudePath`; `~` is expanded.
    /// - Returns: The executable, or why there is none.
    func locate(configuredPath: String?) async -> ClaudeLocation

    /// Drops the cached lookup, after the user installed `claude` or changed their shell setup.
    func forget() async

    /// Asks `claude` for its version, such as `2.1.303`.
    ///
    /// - Parameter claude: The executable ``locate(configuredPath:)`` found.
    /// - Returns: The version, `nil` when `claude` did not tell one.
    func version(of claude: URL) async -> String?
}

extension ClaudeLocator {
    /// A locator that runs no `claude`, such as a fake in a harness, knows no version.
    package func version(of claude: URL) async -> String? { nil }
}

/// `ClaudeLocator` that asks the user's login shell, then checks the usual install folders.
///
/// An app started from the Dock gets a minimal `PATH`; `zsh -l -c 'command -v claude'` sees the
/// `PATH` from `.zprofile`. The native installer adds `~/.local/bin` in `.zshrc`, which a
/// non-interactive login shell does not read, hence the known folders after it.
package actor LoginShellClaudeLocator: ClaudeLocator {
    private static let log = Logger(subsystem: "dev.drakkar", category: "claude")
    private static let lookupTimeout = Duration.seconds(10)
    private static let versionTimeout = Duration.seconds(5)

    private let runner: any ProcessRunner
    private let shell: String
    private let knownPaths: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private var lookup: Task<URL?, Never>?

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
        knownPaths = Self.knownPaths(home: home)
        self.isExecutable = isExecutable
    }

    /// Folders the installers put `claude` in, tried when the login shell does not find it.
    package static func knownPaths(home: URL) -> [String] {
        let homePath = ClaudeHome.plainPath(of: home)
        return [
            "\(homePath)/.local/bin/claude",
            "\(homePath)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
    }

    package func locate(configuredPath: String?) async -> ClaudeLocation {
        if let configuredPath, !configuredPath.isEmpty {
            let path = (configuredPath as NSString).expandingTildeInPath
            return isExecutable(path) ? .found(URL(filePath: path)) : .notFound(configuredPath: configuredPath)
        }
        let task = lookup ?? Task { await self.search() }
        lookup = task
        let found = await task.value
        // Only a found claude is kept: one installed after a failed search is found the next time.
        if found == nil, lookup == task { lookup = nil }
        return found.map(ClaudeLocation.found) ?? .notFound(configuredPath: nil)
    }

    package func forget() {
        lookup = nil
    }

    package func version(of claude: URL) async -> String? {
        let request = ProcessRequest(
            executable: claude.path(percentEncoded: false),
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
            arguments: ["-l", "-c", "command -v claude"],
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
