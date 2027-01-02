import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `move.*` group: one workspace moving between two machines, each host doing its side.
///
/// The method is `move.<case>`; its params are the call itself. Paths are the host's. A move is named by the id the
/// client gives it, and each host keeps its side in a journal under that id, so every step can be asked again after
/// a drop and does what is left of it.
package enum MoveCall: Codable, Hashable, Sendable {
    /// On the machine the workspace leaves, before a move: how much it would carry and what would stay
    /// (``MoveEstimate``); nothing is written.
    case estimate(workspace: URL, copy: [String])
    /// On the machine the workspace leaves: checks it can move and reads what it holds (``MoveSource``); the answer
    /// comes on a stream.
    case prepare(id: UUID, workspace: URL, copy: [String])
    /// On the machine it moves to: checks the project's place takes it (``MoveTargetCheck``).
    case check(id: UUID, source: MoveSource, project: URL, layout: WorktreeLayout)
    /// On the machine it leaves: packs the commits the other lacks, the index, the working copy and the files that
    /// are not git's (``MovePackage``); `known` names commits the other has, which stay out.
    case pack(id: UUID, known: [String])
    /// On the machine it leaves: the bytes of a part from `from` to its end, on a stream.
    case export(id: UUID, part: MovePart, from: UInt64)
    /// On the machine it moves to: takes the bytes of a part from `from` on the client's stream `upload`; the answer
    /// is a live stream of ``MoveImportLine``. A whole workspace part is then unpacked into the draft folder.
    case `import`(id: UUID, part: MovePart, package: MovePackage, from: UInt64, upload: UInt32)
    /// On the machine it moves to: checks that the draft holds what the workspace held (``MoveFingerprint``).
    case verify(id: UUID)
    /// On the machine it leaves: checks that the workspace still holds what was packed.
    case recheck(id: UUID)
    /// On the machine it moves to: the draft becomes the workspace, with the same id (``MoveArrival``); the agent of
    /// each session that came reads a note of the move with its next prompt there (``MoveNote``), `from` and `to`
    /// naming the machines as the user does.
    case commit(id: UUID, from: String, to: String)
    /// On the machine it leaves, once the other took the workspace: removes it there.
    case release(id: UUID)
    /// On either machine, before the move is committed: takes back what the move made and forgets it.
    case abort(id: UUID)
    /// On the machine it moved to, once the other released it: forgets the move.
    case finish(id: UUID)
    /// Where the move is on the host, `nil` for one it does not know.
    case status(id: UUID)
    /// The moves the host has not finished.
    case list

    /// The method's name.
    package var method: String {
        switch self {
        case .estimate: "move.estimate"
        case .prepare: "move.prepare"
        case .check: "move.check"
        case .pack: "move.pack"
        case .export: "move.export"
        case .import: "move.import"
        case .verify: "move.verify"
        case .recheck: "move.recheck"
        case .commit: "move.commit"
        case .release: "move.release"
        case .abort: "move.abort"
        case .finish: "move.finish"
        case .status: "move.status"
        case .list: "move.list"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .prepare, .check, .pack, .verify, .commit, .release, .abort, .finish: true
        case .estimate, .export, .import, .recheck, .status, .list: false
        }
    }
}

/// A part of a move's bytes, each its own file on both hosts.
package enum MovePart: String, Codable, Hashable, Sendable, CaseIterable {
    /// The commits, the index, the working copy and the files git does not track.
    case workspace
    /// The sessions of the workspace's agents (`sessions.export`).
    case sessions
}

/// What the workspace holds on the machine it leaves, as `move.prepare` read it.
package struct MoveSource: Codable, Hashable, Sendable {
    /// The workspace's folder there.
    package var workspace: URL
    /// What Drakkar keeps of it; its id stays the workspace's on the other machine.
    package var marker: DrakkarWorktreeMarker
    /// The root commits of its branch: the other machine's project must have one.
    package var roots: [String]
    /// The home folder of the machine, which the agent's conversation may name.
    package var home: String
    /// What the other machine's copy must hold.
    package var fingerprint: MoveFingerprint
    /// Folders of the workspace git does not track that are repositories of their own: they do not move.
    package var left: [String]

    package init(
        workspace: URL,
        marker: DrakkarWorktreeMarker,
        roots: [String],
        home: String,
        fingerprint: MoveFingerprint,
        left: [String]
    ) {
        self.workspace = workspace
        self.marker = marker
        self.roots = roots
        self.home = home
        self.fingerprint = fingerprint
        self.left = left
    }
}

/// What a workspace's move would carry, as the machine it leaves reads it before the move (`move.estimate`): what
/// the machine it goes to needs room for, besides the commits it lacks (``WorkspaceMove/room(for:)``).
package struct MoveEstimate: Codable, Hashable, Sendable {
    /// The bytes of the files of the workspace that move: the changed, the new and the Copy files git ignores.
    package var bytes: UInt64
    /// The bytes of its sessions.
    package var sessions: UInt64
    /// Folders of the workspace git does not track that are repositories of their own: they would stay.
    package var left: [String]
    package var agentsLeft: [AgentKind]?

    package init(bytes: UInt64, sessions: UInt64 = 0, left: [String], agentsLeft: [AgentKind]? = nil) {
        self.bytes = bytes
        self.sessions = sessions
        self.left = left
        self.agentsLeft = agentsLeft
    }
}

/// What `move.check` found on the machine the workspace moves to.
package struct MoveTargetCheck: Codable, Hashable, Sendable {
    /// Where the workspace will be.
    package var workspace: URL
    /// The commits the machine's refs point at: what it has needs no bundle.
    package var known: [String]
    /// The bytes free on the disk of the workspace's folder, `nil` when the machine does not tell.
    package var freeBytes: Int64?

    package init(workspace: URL, known: [String], freeBytes: Int64?) {
        self.workspace = workspace
        self.known = known
        self.freeBytes = freeBytes
    }
}

/// The bytes of a part of a move, as the machine that packed them has them.
package struct MovePackage: Codable, Hashable, Sendable {
    package var size: UInt64
    /// The SHA-256 of all of them, hex.
    package var sha256: String

    package init(size: UInt64, sha256: String) {
        self.size = size
        self.sha256 = sha256
    }
}

/// A line of `move.import`.
package enum MoveImportLine: Codable, Hashable, Sendable {
    /// The host has this many bytes of the part.
    case received(UInt64)
    /// The part is whole, and a workspace part unpacked; the stream ends after it.
    case done
    /// The part could not be taken; the stream ends after it.
    case failed(HostError)
}

/// Where a move is on one of its hosts.
package struct MoveStatus: Codable, Hashable, Sendable {
    /// Which side of the move the host is.
    package enum Role: String, Codable, Hashable, Sendable {
        case source
        case target
    }

    /// The last step the host finished, in their order.
    package enum Step: Int, Codable, Hashable, Sendable, Comparable {
        /// The source read the workspace.
        case prepared
        /// The target checked its place.
        case checked
        /// The source packed it.
        case packed
        /// The target has the whole workspace part, unpacked into its draft.
        case unpacked
        /// The target's draft holds what the source's workspace does.
        case verified
        /// The target took the workspace.
        case committed
        /// The source removed its workspace.
        case released

        package static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    package var id: UUID
    package var role: Role
    package var step: Step
    /// The workspace's folder on the host: where it is on the source, where it will be on the target.
    package var workspace: URL
    /// How many bytes of each part the target has, by the raw value of ``MovePart``.
    package var received: [String: UInt64]

    package init(id: UUID, role: Role, step: Step, workspace: URL, received: [String: UInt64] = [:]) {
        self.id = id
        self.role = role
        self.step = step
        self.workspace = workspace
        self.received = received
    }
}

/// The workspace as it arrived on the machine it moved to.
package struct MoveArrival: Codable, Hashable, Sendable {
    package var workspace: Workspace
    /// Its marker id, the one it had.
    package var id: UUID
    /// The ports it got there.
    package var ports: PortBlock?
    /// What the machine it left told of it.
    package var source: MoveSource

    package init(workspace: Workspace, id: UUID, ports: PortBlock?, source: MoveSource) {
        self.workspace = workspace
        self.id = id
        self.ports = ports
        self.source = source
    }
}

/// Why a host refused a step of a move.
package enum MoveRefusal: Error, Codable, Hashable, Sendable {
    /// The folder is no workspace of Drakkar's: a main checkout, or a worktree without a marker.
    case notAWorkspace
    /// The workspace has no branch checked out.
    case detachedHead
    /// A merge, rebase, cherry-pick, revert or bisect is under way there, by its name.
    case operationInProgress(String)
    /// The project on the other machine shares no root commit with the workspace's branch.
    case otherProject
    /// The other machine already has a workspace or folder of the name.
    case nameTaken(String)
    /// The other machine has a branch of the name at another commit.
    case branchTaken(String)
    /// The host knows no move of the id.
    case unknownMove
    /// The step needs one before it that the host has not finished.
    case outOfOrder
    /// The bytes do not hash as the machine that packed them said.
    case damaged
    /// The bytes could not be laid out, as git or the disk said.
    case unpackFailed(String)
    /// The draft differs from the workspace there, by the paths that differ.
    case mismatch([String])
    /// The workspace changed after it was packed, by the paths that changed: it stays.
    case changed([String])
    /// The move was committed: it can no longer be taken back.
    case committed
    /// The workspace could not be taken away from the machine it left, as the disk said: it stays there.
    case notRemoved(String)
    /// A session of the workspace is running there, by its id: its agent must stop first.
    case sessionRunning(String)
    /// The machine already has a session of the id: two copies would break resuming it.
    case sessionTaken(String)
    /// An agent did not tell its sessions of the workspace, as it said.
    case sessionsUnread(String)
    /// The agent there did not open a session that moved, as it said.
    case sessionNotOpened(String)
    /// A path of the workspace has a name that is not UTF-8, which the move cannot carry.
    case unreadableName
}

extension MoveRefusal: UserFacingError {
    package var sentence: String {
        workspaceSentence ?? stepSentence ?? sessionSentence
    }

    /// Why the workspace cannot move, or not there.
    private var workspaceSentence: String? {
        switch self {
        case .notAWorkspace: "It is not a workspace of Drakkar's."
        case .detachedHead: "The workspace has no branch checked out."
        case .operationInProgress(let operation): "A \(operation) is under way in the workspace."
        case .otherProject: "The project there shares no first commit with the workspace's branch."
        case .nameTaken(let name): "There is a workspace or folder named \(name) there already."
        case .branchTaken(let branch): "There is a branch \(branch) at another commit there already."
        default: nil
        }
    }

    /// Why a step of the move did not go.
    private var stepSentence: String? {
        switch self {
        case .unknownMove: "The machine knows no such move."
        case .outOfOrder: "A step before this one has not finished there."
        case .damaged: "The bytes arrived damaged."
        case .unpackFailed(let words): "The workspace could not be laid out there: \(words)."
        case .mismatch(let paths): "\(paths.joined(separator: ", ")) came out different there."
        case .changed(let paths): "\(paths.joined(separator: ", ")) changed during the move."
        case .committed: "The move went too far to be taken back."
        case .notRemoved(let words): "The workspace could not be removed there: \(words)."
        default: nil
        }
    }

    /// Why its sessions or its files could not go.
    private var sessionSentence: String {
        switch self {
        case .sessionRunning: "A session of the workspace is still running."
        case .sessionTaken: "The machine has this session already."
        case .sessionsUnread(let words): "The sessions of the workspace could not be read: \(words)"
        case .sessionNotOpened(let words): "A session could not be opened there: \(words)"
        default: "A file name in the workspace is not UTF-8."
        }
    }
}
