import Foundation
import os

/// The environment of the user's login and interactive shell, applied to the app's own process.
///
/// An app started from the Dock gets launchd's environment, without what the user exports in
/// `.zprofile` or `.zshrc` (`PATH`, `HTTPS_PROXY`, tokens). Like kitty and VS Code, Drakkar asks
/// the shell once at startup and sets the result in its process, so every terminal, `claude`, git,
/// gh and language server it starts inherits it.
package enum ShellEnvironment {
    private static let log = Logger(subsystem: "dev.drakkar", category: "environment")

    /// Set for the resolving shell, so an rc file can skip slow or interactive parts.
    package static let resolvingVariable = "DRAKKAR_RESOLVING_ENVIRONMENT"

    /// Variables that describe the app's process, not the user's setup; the shell's values are dropped.
    ///
    /// `PWD`, `OLDPWD`, `SHLVL` and `_` are the resolving shell's own state. `TERM*` and
    /// `COLORTERM` would claim a terminal the app does not have; libghostty sets its own for panes.
    /// `XPC_*` and `__CF*` are launchd's and CoreFoundation's per-process values.
    package static let appNames: Set<String> = [
        "PWD", "OLDPWD", "SHLVL", "_", "COLORTERM", resolvingVariable,
    ]
    package static let appPrefixes = ["TERM", "XPC_", "__CF"]

    /// The variables printed between two `marker`s by `env -0`.
    ///
    /// - Parameters:
    ///   - output: The shell's stdout; rc files may print banners before and after.
    ///   - marker: The marker printed right before and right after the environment.
    /// - Returns: The variables, or `nil` when the output has no complete marked block.
    package static func parse(_ output: Data, marker: String) -> [String: String]? {
        let markerBytes = Data(marker.utf8)
        guard let start = output.range(of: markerBytes),
            let end = output.range(of: markerBytes, in: start.upperBound..<output.endIndex)
        else { return nil }
        var environment: [String: String] = [:]
        for entry in output[start.upperBound..<end.lowerBound].split(separator: 0) {
            guard let equals = entry.firstIndex(of: UInt8(ascii: "=")), equals > entry.startIndex else { continue }
            let name = Data(entry[entry.startIndex..<equals]).lossyUTF8
            environment[name] = Data(entry[(equals + 1)...]).lossyUTF8
        }
        return environment
    }

    /// The app's environment updated with the shell's, without app-only and Claude Code session variables.
    ///
    /// A workspace's variables go too, even ones the user exports: every workspace gets only its own.
    ///
    /// - Parameters:
    ///   - app: The running app's environment.
    ///   - shell: The environment the user's shell printed.
    /// - Returns: The environment the app's process should have.
    package static func merged(app: [String: String], shell: [String: String]) -> [String: String] {
        let userVariables = shell.filter { !isAppVariable($0.key) }
        return SessionEnvironment.cleaned(app.merging(userVariables) { _, shell in shell })
    }

    /// Runs the user's shell as a login and interactive shell and reads its environment.
    ///
    /// - Parameters:
    ///   - runner: Runs the shell.
    ///   - shell: The shell to ask, usually `$SHELL`.
    ///   - environment: Extra variables for the shell, on top of the runner's.
    ///   - timeout: Time after which the shell is killed and `nil` returned.
    /// - Returns: The shell's environment, or `nil` when it failed, timed out or printed no environment.
    package static func resolve(
        runner: any ProcessRunner,
        shell: String,
        environment: [String: String] = [:],
        timeout: Duration = .seconds(5)
    ) async -> [String: String]? {
        let marker = "__DRAKKAR_ENV_\(UUID().uuidString)__"
        let script = "printf '%s' '\(marker)'; /usr/bin/env -0; printf '%s' '\(marker)'"
        let request = ProcessRequest(
            executable: shell,
            arguments: ["-l", "-i", "-c", script],
            environment: environment.merging([resolvingVariable: "1"]) { _, new in new },
            timeout: timeout,
            // An interactive shell ignores SIGTERM; only SIGKILL ends a hung rc file.
            terminationGrace: .milliseconds(300)
        )
        do {
            let result = try await runner.run(request)
            guard let variables = parse(result.stdout, marker: marker) else {
                log.error("Shell printed no environment, status \(result.status, privacy: .public)")
                return nil
            }
            return variables
        } catch {
            log.error("Shell environment failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)")
            return nil
        }
    }

    /// Resolves the user's shell environment and sets it in this process.
    ///
    /// Must run before anything starts a child process, `setenv` racing with concurrent readers, and before
    /// libghostty starts, which keeps reading the environment block it found.
    /// On failure the environment stays as it is.
    /// - Parameter runner: Runs the shell.
    @MainActor
    package static func load(runner: any ProcessRunner = SystemProcessRunner()) async {
        let current = ProcessInfo.processInfo.environment
        let shell = current["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        guard let variables = await resolve(runner: runner, shell: shell) else { return }
        apply(merged(app: SessionEnvironment.cleaned(ProcessInfo.processInfo.environment), shell: variables))
        // Values are secrets (tokens, proxy passwords); only the count is logged.
        log.info("Shell environment applied: \(variables.count, privacy: .public) variables")
    }

    /// Sets the variables of `environment` that differ in this process.
    private static func apply(_ environment: [String: String]) {
        let current = ProcessInfo.processInfo.environment
        for (name, value) in environment where current[name] != value {
            setenv(name, value, 1)
        }
    }

    private static func isAppVariable(_ name: String) -> Bool {
        appNames.contains(name) || appPrefixes.contains { name.hasPrefix($0) }
    }
}
