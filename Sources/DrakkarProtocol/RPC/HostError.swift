import DrakkarModel

/// Why a host call failed: the `data` of a JSON-RPC error with a code in `-32000…-32099`.
///
/// The host sends kinds and fields, never text: the client builds what the user reads from them.
package enum HostError: Error, Hashable, Sendable {
    /// The thing the call names does not exist on the host.
    case notFound
    /// The call lost a race with another change.
    case conflict
    /// The thing is in use.
    case busy(BusyReason)
    /// The call needs the user's approval in the window before the host runs it.
    case needsApproval
    /// The host will not do it.
    case refused(RefusalReason)
    /// The machine is not connected.
    case offline
    /// The builds or protocol versions of the client and the host differ.
    case versionMismatch
    /// The host does not accept this client.
    case unauthorized
    /// The caller cancelled the call.
    case cancelled
    /// A bug or an unexpected failure on either side.
    case `internal`
    /// A change went out and its answer did not come back, and the host no longer remembers its
    /// `requestKey`: it may or may not have run, so it is not sent again. Only the client reports it.
    case outcomeUnknown
    /// Git refused or failed on the host, as `GitError` tells: the client shows it as it would a local one.
    case git(GitError)
    /// A file operation failed on the host, as `ProjectFilesError` tells.
    case files(ProjectFilesError)
    /// Review's rollback of blocks failed on the host, as `BlockRollbackError` tells.
    case rollback(BlockRollbackError)
    /// Reading or renaming a session failed on the host, as `SessionStoreError` tells.
    case sessions(SessionStoreError)
    /// Writing a file of workspace settings failed on the host, as `WorkspaceFilesError` tells.
    case workspaceFiles(WorkspaceFilesError)
    /// Making a workspace failed on the host, as `WorktreeError` tells.
    case worktree(WorktreeError)
    /// A carry of a copy's synced files did not run on the host, as `AgentFilesError` tells.
    case agentFiles(AgentFilesError)
    /// Installing, setting up or signing in the host's agent of the kind failed, as `ClaudeSetupFailure` tells.
    case agentSetup(AgentKind, ClaudeSetupFailure)
    /// A step of moving a workspace between machines was refused, as `MoveRefusal` tells.
    case move(MoveRefusal)
    /// The automations' store refused a change or a read, as `AutomationStoreError` tells.
    case automation(AutomationStoreError)
    /// A call about a project's place on the host was refused, as `PlaceRefusal` tells.
    case place(PlaceRefusal)
    /// A step of moving an automation between machines was refused, as `AutomationMoveRefusal` tells.
    case automationMove(AutomationMoveRefusal)
    /// The machine's connections did not read or change, as `ConnectionsBookError` tells.
    case connections(ConnectionsBookError)

    /// The kind on the wire.
    package var kind: String {
        switch self {
        case .notFound: "notFound"
        case .conflict: "conflict"
        case .busy: "busy"
        case .needsApproval: "needsApproval"
        case .refused: "refused"
        case .offline: "offline"
        case .versionMismatch: "versionMismatch"
        case .unauthorized: "unauthorized"
        case .cancelled: "cancelled"
        case .internal: "internal"
        case .outcomeUnknown: "outcomeUnknown"
        case .git: "git"
        case .files: "files"
        case .rollback: "rollback"
        case .sessions: "sessions"
        case .workspaceFiles: "workspaceFiles"
        case .worktree: "worktree"
        case .agentFiles: "agentFiles"
        case .agentSetup: "agentSetup"
        case .move: "move"
        case .automation: "automation"
        case .place: "place"
        case .automationMove: "automationMove"
        case .connections: "connections"
        }
    }

    /// The JSON-RPC error code of the kind.
    package var code: Int {
        switch self {
        case .notFound: -32000
        case .conflict: -32001
        case .busy: -32002
        case .needsApproval: -32003
        case .refused: -32004
        case .offline: -32005
        case .versionMismatch: -32006
        case .unauthorized: -32007
        case .cancelled: -32008
        case .internal: -32009
        case .outcomeUnknown: -32010
        case .git: -32011
        case .files: -32012
        case .rollback: -32013
        case .sessions: -32014
        case .workspaceFiles: -32015
        case .worktree: -32016
        case .agentFiles: -32017
        case .agentSetup: -32018
        case .move: -32019
        case .automation: -32020
        case .place: -32021
        case .automationMove: -32022
        case .connections: -32023
        }
    }
}

extension HostError: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, reason, git, files, rollback, sessions, workspaceFiles, worktree, agentFiles, move
        case agentSetup, agent
        /// The failure of the kind `claude`, Claude Code's `agentSetup` by its old name: the protocol changes only
        /// additively, so the old kind stays decoded.
        case claude
        case automation
        case place
        case automationMove
        case connections
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "busy": self = .busy(try container.decode(BusyReason.self, forKey: .reason))
        case "refused": self = .refused(try container.decode(RefusalReason.self, forKey: .reason))
        default:
            if let error = try Self.failure(kind, in: container) {
                self = error
            } else if let error = Self.withoutFields.first(where: { $0.kind == kind }) {
                self = error
            } else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "kind \(kind)")
            }
        }
    }

    /// The failure of a layer of the host that `kind` names, as `container` carries it; `nil` for any other kind.
    private static func failure(_ kind: String, in container: KeyedDecodingContainer<CodingKeys>) throws -> HostError? {
        switch kind {
        case "git": .git(try container.decode(GitError.self, forKey: .git))
        case "files": .files(try container.decode(ProjectFilesError.self, forKey: .files))
        case "rollback": .rollback(try container.decode(BlockRollbackError.self, forKey: .rollback))
        case "sessions": .sessions(try container.decode(SessionStoreError.self, forKey: .sessions))
        case "workspaceFiles": .workspaceFiles(try container.decode(WorkspaceFilesError.self, forKey: .workspaceFiles))
        case "worktree": .worktree(try container.decode(WorktreeError.self, forKey: .worktree))
        case "agentFiles": .agentFiles(try container.decode(AgentFilesError.self, forKey: .agentFiles))
        default: try refusal(kind, in: container)
        }
    }

    /// The refusal of a step on the host's machine that `kind` names: a setup, a move, a place; `nil` for any other.
    private static func refusal(_ kind: String, in container: KeyedDecodingContainer<CodingKeys>) throws -> HostError? {
        switch kind {
        case "agentSetup":
            .agentSetup(
                try container.decode(AgentKind.self, forKey: .agent),
                try container.decode(ClaudeSetupFailure.self, forKey: .agentSetup)
            )
        case "claude": .agentSetup(.claude, try container.decode(ClaudeSetupFailure.self, forKey: .claude))
        case "move": .move(try container.decode(MoveRefusal.self, forKey: .move))
        case "automation": .automation(try container.decode(AutomationStoreError.self, forKey: .automation))
        case "place": .place(try container.decode(PlaceRefusal.self, forKey: .place))
        case "automationMove":
            .automationMove(try container.decode(AutomationMoveRefusal.self, forKey: .automationMove))
        case "connections": .connections(try container.decode(ConnectionsBookError.self, forKey: .connections))
        default: nil
        }
    }

    private static let withoutFields: [HostError] = [
        .notFound, .conflict, .needsApproval, .offline, .versionMismatch, .unauthorized, .cancelled, .internal,
        .outcomeUnknown,
    ]

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .busy(let reason): try container.encode(reason, forKey: .reason)
        case .refused(let reason): try container.encode(reason, forKey: .reason)
        default: try encodeFailure(into: &container)
        }
    }

    /// Writes the failure of a layer of the host that the case carries; nothing for any other case.
    private func encodeFailure(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        switch self {
        case .git(let error): try container.encode(error, forKey: .git)
        case .files(let error): try container.encode(error, forKey: .files)
        case .rollback(let error): try container.encode(error, forKey: .rollback)
        case .sessions(let error): try container.encode(error, forKey: .sessions)
        case .workspaceFiles(let error): try container.encode(error, forKey: .workspaceFiles)
        case .worktree(let error): try container.encode(error, forKey: .worktree)
        case .agentFiles(let error): try container.encode(error, forKey: .agentFiles)
        default: try encodeRefusal(into: &container)
        }
    }

    /// Writes the refusal of a step on the host's machine that the case carries; nothing for any other case.
    private func encodeRefusal(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        switch self {
        case .agentSetup(let agent, let failure):
            try container.encode(agent, forKey: .agent)
            try container.encode(failure, forKey: .agentSetup)
        case .move(let refusal): try container.encode(refusal, forKey: .move)
        case .automation(let error): try container.encode(error, forKey: .automation)
        case .place(let refusal): try container.encode(refusal, forKey: .place)
        case .automationMove(let refusal): try container.encode(refusal, forKey: .automationMove)
        case .connections(let error): try container.encode(error, forKey: .connections)
        default: break
        }
    }
}

// Nested, so they do not clash with the model's `BusyReason` of a worktree in a file that imports both.
extension HostError {
    /// What keeps a thing busy; a reason this build does not know still decodes.
    package struct BusyReason: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// An agent is working there.
        package static let agentRunning = BusyReason(rawValue: "agentRunning")
        /// The workspace's setup is running.
        package static let setupRunning = BusyReason(rawValue: "setupRunning")
    }

    /// Why the host refused; the methods that refuse bring their reasons, and one this build does not
    /// know still decodes.
    package struct RefusalReason: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }
    }
}

extension HostError {
    /// The error as the operation threw it on the host: a `GitError`, `ProjectFilesError`, `BlockRollbackError`,
    /// `SessionStoreError`, `WorkspaceFilesError` or `WorktreeError` as is, a cancelled call as `CancellationError`,
    /// anything else as itself.
    package var asThrownOnHost: any Error {
        switch self {
        case .git(let error): error
        case .files(let error): error
        case .rollback(let error): error
        case .sessions(let error): error
        case .workspaceFiles(let error): error
        case .worktree(let error): error
        case .agentFiles(let error): error
        case .cancelled: CancellationError()
        default: self
        }
    }
}
