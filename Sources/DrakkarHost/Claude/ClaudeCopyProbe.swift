import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `AgentCopyProbe` on Claude Code's session registry (`sessions/<pid>.json`), the machine's start of a process and
/// the gitdir's `CLAUDE_BASE`.
package struct ClaudeCopyProbe: AgentCopyProbe {
    private let home: ClaudeFolders
    private let processStart: @Sendable (Int32) -> ProcessStart
    private let isAlive: @Sendable (Int32) -> Bool

    /// Creates the probe.
    ///
    /// - Parameters:
    ///   - home: Claude Code's folder, whose session registry tells where a lock's holder works.
    ///   - processStart: When a process started, which tells a reused pid from the process that took a lock.
    ///   - isAlive: Whether a process with the pid exists.
    package init(
        home: ClaudeFolders,
        processStart: @escaping @Sendable (Int32) -> ProcessStart,
        isAlive: @escaping @Sendable (Int32) -> Bool = MachineProcesses.isAlive
    ) {
        self.home = home
        self.processStart = processStart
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
        // Without a start it reads, the pid is all there is to go by.
        guard let written = lock.start.flatMap(LiveSession.processStart) else {
            return true
        }
        switch processStart(pid) {
        case .at(let started): return abs(started.timeIntervalSince(written)) < Self.startSlack
        case .gone: return false
        // Keep the worktree protected when its holder cannot be checked.
        case .unknown: return true
        }
    }

    package func holderFolder(of lock: AgentLock) -> URL? {
        guard let pid = Int32(exactly: lock.pid), isAlive(pid),
            let data = FileManager.default.contents(
                atPath: home.sessions.appending(path: "\(pid).json").path(percentEncoded: false)
            ),
            // A file being rewritten reads again on the next scan; it must not fail the list.
            let session = try? LiveSession(json: data),
            let cwd = session.cwd
        else {
            return nil
        }
        // A registry file of a reused pid belongs to another process than the lock's holder.
        if let start = lock.start.flatMap(LiveSession.processStart), let written = session.processStart,
            start != written
        {
            return nil
        }
        return cwd
    }

    package func copyBase(gitdir: URL) -> String? {
        let file = gitdir.appending(path: ClaudeCopyFiles.base)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        let base = data.lossyUTF8.trimming(.whitespacesAndNewlines)
        return base.isEmpty ? nil : base
    }

    /// How far a start the machine tells may be from the lock's: `ps -o lstart=` has whole seconds.
    private static let startSlack: TimeInterval = 1.5
}
