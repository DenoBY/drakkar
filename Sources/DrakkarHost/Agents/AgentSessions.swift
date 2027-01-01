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
    /// Every folder the agent keeps sessions of, gone ones and copies of repositories too, in no order; one may come
    /// more than once.
    let folders: @Sendable () async -> [AgentProject]
    let mover: any AgentSessionMoving
    let transcript: @Sendable (_ sessionID: String) async -> URL?

    package init(
        store: any SessionStore,
        folders: @escaping @Sendable () async -> [AgentProject],
        mover: any AgentSessionMoving,
        transcript: @escaping @Sendable (_ sessionID: String) async -> URL? = { _ in nil }
    ) {
        self.store = store
        self.folders = folders
        self.mover = mover
        self.transcript = transcript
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
}

package struct AgentSessionFiles: Sendable {
    package let session: MovedSession
    /// By their path in the agent's folder.
    package let files: [String: URL]
    /// Files of other sessions it goes on from: they go along, and stay here too.
    package let borrowed: [String: URL]

    package init(session: MovedSession, files: [String: URL], borrowed: [String: URL] = [:]) {
        self.session = session
        self.files = files
        self.borrowed = borrowed
    }
}

/// What an agent knows of its sessions when their workspace moves to another machine; ``SessionMover`` packs, checks and
/// lays the files.
package protocol AgentSessionMoving: Sendable {
    /// The sessions that ran in the workspace at `workspace`, those of their subagents that are sessions of their own too.
    ///
    /// - Throws: When the agent does not tell: a session left out would stay behind.
    func sessions(of workspace: URL, workspaceID: UUID) async throws -> [AgentSessionFiles]

    func leavesSessions(of workspace: URL) async -> Bool

    func running(among sessions: [String]) async -> String?

    /// The files there now of the sessions `files` are of: one missing from `files` was written since.
    func filesNow(ofSessionsIn files: [URL]) -> [URL]

    func folder(for workspace: URL, workspaceID: UUID) -> URL

    /// True when the agent has a session of the id here, one put aside by ``remove(_:files:with:)`` left out.
    func has(_ session: String) -> Bool

    /// Where the moved file at `path` of the folder of the machine it left goes; `nil` for one that is no file of
    /// `sessions`, nor of a session they go on from: the other machine's word is not taken for it.
    func place(for path: String, of sessions: [String]) -> SessionFilePlace?

    /// The sessions among `sessions` put aside here by an earlier move, which ``bringBack(_:)`` makes ready to grow.
    func putAside(among sessions: [String]) -> [String]
    func bringBack(_ sessions: [String]) async throws
    func putAsideAgain(_ sessions: [String]) async

    /// Makes the sessions laid in `folder` those of the workspace that will be at `workspace`, and makes sure the agent
    /// opens them there.
    ///
    /// - Returns: The transcript of each session, by its id.
    func adopt(_ sessions: [MovedSession], in folder: URL, for workspace: URL) async throws -> [String: URL]

    func forget(_ sessions: [String]) async

    /// Removes sessions the other machine took; one that others here go on from is put aside instead.
    ///
    /// - Throws: `MoveRefusal.notRemoved` when one stays.
    func remove(_ sessions: [String], files: [URL], with disposal: SessionDisposal) async throws
}

extension AgentSessionMoving {
    package func leavesSessions(of workspace: URL) async -> Bool { false }
}

package struct SessionFilePlace: Sendable {
    package enum Conflict: Sendable {
        case refuse
        /// One that begins with the moved file stands for it.
        case mayStand
        /// As ``mayStand``, and one the moved file begins with grows into it.
        case mayGrow
    }

    let path: String
    let conflict: Conflict

    package init(path: String, conflict: Conflict) {
        self.path = path
        self.conflict = conflict
    }
}

package struct SessionDisposal: Sendable {
    let scratch: URL
    /// Moves a file or folder to the machine's trash; on a server whose trash does not take it, removes it.
    package let dispose: @Sendable (URL) throws -> Void
}
