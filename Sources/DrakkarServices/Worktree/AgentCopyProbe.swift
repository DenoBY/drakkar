import Darwin
import DrakkarModel
import Foundation

/// What an agent's adapter reads about the process behind a lock it wrote and the copies it makes: the
/// worktree inventory and occupancy ask it by ``AgentLock/agent``.
package protocol AgentCopyProbe: Sendable {
    /// Returns whether the process that took `lock` still runs.
    ///
    /// - Parameter lock: A lock the agent wrote.
    /// - Returns: False only when the holder is surely gone; true when it cannot be told.
    func isHolderAlive(_ lock: AgentLock) async -> Bool

    /// Returns the working folder of the live process that holds `lock`, which tells the worktree the copy
    /// was made for; `nil` when the holder is gone or did not say.
    func holderFolder(of lock: AgentLock) -> URL?

    /// Returns the commit the agent made a copy from, read from the copy's gitdir; `nil` when it wrote none.
    func copyBase(gitdir: URL) -> String?
}

/// Tells whether a process exists.
package enum ProcessLiveness {
    /// Returns whether a process with `pid` exists, the user's own or not.
    package static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}
