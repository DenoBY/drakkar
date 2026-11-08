import DrakkarModel
import Foundation
import os

/// `AgentCopyProbe` on Claude Code's session registry (`sessions/<pid>.json`), `ps` and the gitdir's
/// `CLAUDE_BASE`.
package struct ClaudeCopyProbe: AgentCopyProbe {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let home: ClaudeHome
    private let runner: any ProcessRunner
    private let isAlive: @Sendable (Int32) -> Bool

    /// Creates the probe.
    ///
    /// - Parameters:
    ///   - home: Claude Code's folder, whose session registry tells where a lock's holder works.
    ///   - runner: Runner for `ps`, which tells a reused pid from the process that took a lock.
    ///   - isAlive: Whether a process with the pid exists.
    package init(
        home: ClaudeHome = ClaudeHome(),
        runner: any ProcessRunner = SystemProcessRunner(),
        isAlive: @escaping @Sendable (Int32) -> Bool = ProcessLiveness.isAlive
    ) {
        self.home = home
        self.runner = runner
        self.isAlive = isAlive
    }

    /// Returns whether the Claude Code process that took the lock still runs.
    ///
    /// The lock's `start` is its `ps -o lstart=` time in UTC; when given, a process with the same pid that
    /// started at another time is a reused pid, not the lock's holder.
    package func isHolderAlive(_ lock: AgentLock) async -> Bool {
        guard let pid = Int32(exactly: lock.pid), isAlive(pid) else {
            return false
        }
        guard let start = lock.start else {
            return true
        }
        let request = ProcessRequest(
            executable: "/bin/ps",
            arguments: ["-o", "lstart=", "-p", String(pid)],
            // Claude Code writes the start time in the C locale and UTC.
            environment: ["LC_ALL": "C", "TZ": "UTC"],
            timeout: .seconds(5)
        )
        do {
            let result = try await runner.run(request)
            guard result.succeeded else {
                // `ps` exits non-zero when the pid is gone by now.
                return false
            }
            return Self.normalizedTime(result.stdoutText) == Self.normalizedTime(start)
        } catch {
            // Keep the worktree protected when its holder cannot be checked.
            Self.log.error("ps failed for a Claude lock: \(error.localizedDescription, privacy: .public)")
            return true
        }
    }

    package func holderFolder(of lock: AgentLock) -> URL? {
        guard let pid = Int32(exactly: lock.pid), isAlive(pid), let session = readSession(pid: pid),
            let cwd = session.cwd
        else {
            return nil
        }
        // A registry file of a reused pid belongs to another process than the lock's holder.
        if let start = lock.start, let procStart = session.procStart,
            Self.normalizedTime(start) != Self.normalizedTime(procStart)
        {
            return nil
        }
        return URL(filePath: cwd, directoryHint: .isDirectory)
    }

    package func copyBase(gitdir: URL) -> String? {
        let file = gitdir.appending(path: ClaudeAgent.baseFileName)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        let base = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? nil : base
    }

    /// Collapses runs of spaces: `ps` pads the day of the month and the end of the line.
    static func normalizedTime(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The fields Drakkar needs from Claude Code's `sessions/<pid>.json`.
    private struct SessionRegistryFile: Decodable {
        var cwd: String?
        var procStart: String?
    }

    private func readSession(pid: Int32) -> SessionRegistryFile? {
        let file = home.sessions.appending(path: "\(pid).json")
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        // A file being rewritten reads again on the next scan; it must not fail the list.
        return try? JSONDecoder().decode(SessionRegistryFile.self, from: data)
    }
}
