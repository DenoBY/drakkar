import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host reads and moves of an agent's sessions on its machine, which `sessions.*` and `move.*` serve.
package struct AgentSessions: Sendable {
    /// The transcripts, the running processes and the renames.
    let store: any SessionStore
    /// The folders the agent worked in, newest first; copies under the configured root of workspaces left out.
    let projects: @Sendable (_ worktreesRoot: URL?) async -> [AgentProject]
    /// Moves the sessions of a workspace that moves to another machine.
    let mover: any AgentSessionMoving

    package init(
        store: any SessionStore,
        projects: @escaping @Sendable (_ worktreesRoot: URL?) async -> [AgentProject],
        mover: any AgentSessionMoving
    ) {
        self.store = store
        self.projects = projects
        self.mover = mover
    }
}

package struct AgentSessionsCache: Sendable {
    package let folder: URL
    package let build: String
}

/// What an adapter makes a machine's ``AgentSessions`` with.
package struct AgentSessionsMachine: Sendable {
    let platform: any HostPlatform
    /// `nil` keeps the cache of sessions in memory only; its file is each adapter's own.
    let cache: AgentSessionsCache?
    /// True on a server, whose agents keep a workspace's sessions in a folder named after its id, where a move lays
    /// them.
    let byWorkspaceID: Bool
    /// The folders of the machine's moves, where the sessions of one wait.
    let moves: MoveFolders
    let gates: MoveGates
}

/// Moves an agent's sessions with a workspace: packs them on the machine it leaves, lays them on the one it moves to.
package protocol AgentSessionMoving: Sendable {
    /// Packs the sessions that ran in the workspace at `workspace`.
    ///
    /// - Throws: `MoveRefusal.sessionRunning` while the agent of one of them runs.
    func export(_ move: UUID, workspace: URL, workspaceID: UUID) async throws -> SessionsExport

    /// How many bytes the sessions that ran in the workspace at `workspace` hold.
    func size(of workspace: URL, workspaceID: UUID) -> UInt64

    /// Lays the move's sessions where the agent reads those of the workspace that will be at `workspace`.
    ///
    /// - Throws: `MoveRefusal.sessionTaken` when the machine has a session of one of their ids already,
    ///   `MoveRefusal.mismatch` when a file does not hash as `files` says.
    func `import`(_ move: UUID, workspace: URL, workspaceID: UUID, files: [String: String]) async throws
        -> SessionsImport

    /// Removes the sessions the other machine took.
    ///
    /// - Throws: `MoveRefusal.changed` with the files that changed since they were packed.
    func release(_ move: UUID) async throws

    /// Takes back what `export` or `import` did.
    ///
    /// - Throws: `MoveRefusal.committed` once the sessions are the workspace's on the machine it moves to.
    func abort(_ move: UUID) async throws

    /// The sessions `move` laid on this machine, the one the workspace moves to.
    func sessions(laidBy move: UUID) -> [String]

    /// The files of the sessions `move` laid on this machine, the one the workspace moves to, that changed since.
    func changed(laidBy move: UUID) -> [String]

    /// Removes the files `move` laid on this machine, the one the workspace moves to, as the abort of a commit cut
    /// short does: from the commit on, ``abort(_:)`` leaves them to the workspace's. Sessions that changed since they
    /// were laid stay.
    func takeBack(laidBy move: UUID)
}
