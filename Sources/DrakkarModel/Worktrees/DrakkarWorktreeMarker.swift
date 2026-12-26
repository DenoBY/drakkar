#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Who asked for a worktree: the user in Drakkar, an agent through Drakkar's tools, or Claude Code
/// through Drakkar's `WorktreeCreate` hook.
package enum WorkspaceCreator: String, Sendable, Hashable, Codable {
    case user
    case agent
    /// A copy the `worktree-create` hook made for a subagent, `claude -w` or EnterWorktree: an
    /// agent's copy, not a workspace.
    case subagent
}

/// The note Drakkar leaves in a workspace's gitdir (`.git/worktrees/<id>/drakkar.json`).
///
/// It lives in the gitdir, not the checkout, so agents and `git status` never see it, and it
/// survives the folder moving or going missing.
package struct DrakkarWorktreeMarker: Sendable, Hashable, Codable {
    package var version: Int
    package var id: UUID
    /// Absolute path of the main checkout of the project the workspace belongs to.
    package var projectRoot: String
    package var name: String
    package var branch: String
    /// The ref the branch was made from; Review compares against it.
    package var base: String
    /// Absolute path of the worktree this one was made from, when it is not the main checkout.
    package var parent: String?
    /// The marker id of ``parent``.
    ///
    /// A workspace made later at the same path is not the parent. Markers written before the field,
    /// and children of the main checkout, have none.
    package var parentID: UUID?
    /// The branch of ``parent`` when this one was made; Merge goes back into it.
    package var parentBranch: String?
    /// Absolute path of the workspace or main checkout an agent's copy made inside another agent's copy
    /// belongs to; `nil` when ``parent`` is that already.
    ///
    /// The copy it was made in may be removed first.
    package var root: String?
    /// The workspace of a folder of several repositories this worktree is a project of
    /// (``WorkspaceGroup/id``); `nil` for a workspace of one repository.
    package var groupID: UUID?
    /// What the workspace was made to do, as its creator wrote it.
    package var task: String?
    /// Who asked for it.
    ///
    /// Markers written before the field, and a creator a newer Drakkar knows, read as the user's: Drakkar never removes
    /// those by itself.
    package var createdBy: WorkspaceCreator
    /// The name the agent gave a subagent's copy (``SubagentCopyNames``), such as `agent-<agent_id>`.
    package var agentName: String?
    /// The session whose agent asked for a subagent's copy or, with `create_workspaces`, for a child workspace.
    ///
    /// It outlives a relaunch, which resumes the session in a pane with a new id. In markers of version 1 a child
    /// workspace's is the last session its agent went on to.
    package var sessionID: String?
    /// The Drakkar pane (`DRAKKAR_AGENT_ID`) whose agent asked for a subagent's copy or for a child
    /// workspace.
    ///
    /// Markers written before the field have none.
    package var paneID: String?
    package var standIn: AgentSeat?
    /// The Drakkar whose `worktree-create` hook made an agent's copy, by the path of its support folder.
    ///
    /// Another Drakkar on the same repository does not hear that copy's agent, so it leaves the copy
    /// alone. Markers written before the field have none.
    package var instance: String?
    /// The first port of the workspace's block; markers written before ports have none.
    package var portBase: Int?
    /// How many ports the block holds.
    package var portCount: Int?
    /// The first port of the block of the workspace of several repositories this worktree is a project of.
    ///
    /// Each project of the folder has its ten there, in the folder's order, and ``ports`` is this one's.
    /// Markers written before the field have none: every project of such a workspace shares ``ports``.
    package var groupPortBase: Int?
    /// How many ports the block of the workspace of several repositories holds.
    package var groupPortCount: Int?
    /// True once the worktree came back from the trash.
    ///
    /// The user wants it, so Drakkar no longer removes it by itself when it is merged. Markers written before the
    /// field read as false.
    package var cameBackFromTrash = false

    /// The marker format this version of Drakkar writes.
    ///
    /// A marker of a higher version is never changed: written again, it would lose what this version does not know.
    /// A new field or creator an older Drakkar must not lose raises it.
    package static let currentVersion = 2
    /// Name of the marker file inside the gitdir.
    package static let fileName = "drakkar.json"

    package init(
        version: Int = currentVersion,
        id: UUID,
        projectRoot: String,
        name: String,
        branch: String,
        base: String,
        parent: String? = nil,
        parentID: UUID? = nil,
        parentBranch: String? = nil,
        root: String? = nil,
        groupID: UUID? = nil,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        agentName: String? = nil,
        sessionID: String? = nil,
        paneID: String? = nil,
        instance: String? = nil,
        ports: PortBlock? = nil,
        groupPorts: PortBlock? = nil
    ) {
        self.version = version
        self.id = id
        self.projectRoot = projectRoot
        self.name = name
        self.branch = branch
        self.base = base
        self.parent = parent
        self.parentID = parentID
        self.parentBranch = parentBranch
        self.root = root
        self.groupID = groupID
        self.task = task
        self.createdBy = createdBy
        self.agentName = agentName
        self.sessionID = sessionID
        self.paneID = paneID
        self.instance = instance
        portBase = ports?.base
        portCount = ports?.count
        groupPortBase = groupPorts?.base
        groupPortCount = groupPorts?.count
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        id = try container.decode(UUID.self, forKey: .id)
        projectRoot = try container.decode(String.self, forKey: .projectRoot)
        name = try container.decode(String.self, forKey: .name)
        branch = try container.decode(String.self, forKey: .branch)
        base = try container.decode(String.self, forKey: .base)
        parent = try container.decodeIfPresent(String.self, forKey: .parent)
        parentID = try container.decodeIfPresent(UUID.self, forKey: .parentID)
        parentBranch = try container.decodeIfPresent(String.self, forKey: .parentBranch)
        root = try container.decodeIfPresent(String.self, forKey: .root)
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
        task = try container.decodeIfPresent(String.self, forKey: .task)
        let creator = try container.decodeIfPresent(String.self, forKey: .createdBy)
        createdBy = creator.flatMap(WorkspaceCreator.init) ?? .user
        cameBackFromTrash = try container.decodeIfPresent(Bool.self, forKey: .cameBackFromTrash) ?? false
        agentName = try container.decodeIfPresent(String.self, forKey: .agentName)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        paneID = try container.decodeIfPresent(String.self, forKey: .paneID)
        standIn = try container.decodeIfPresent(AgentSeat.self, forKey: .standIn)
        instance = try container.decodeIfPresent(String.self, forKey: .instance)
        portBase = try container.decodeIfPresent(Int.self, forKey: .portBase)
        portCount = try container.decodeIfPresent(Int.self, forKey: .portCount)
        groupPortBase = try container.decodeIfPresent(Int.self, forKey: .groupPortBase)
        groupPortCount = try container.decodeIfPresent(Int.self, forKey: .groupPortCount)
    }

    package var requester: AgentRequester {
        AgentRequester(pane: paneID, session: sessionID, standIn: standIn)
    }

    /// The workspace's block of ports, `nil` until one is given.
    package var ports: PortBlock? {
        get {
            guard let portBase, let portCount, portCount > 0 else { return nil }
            return PortBlock(base: portBase, count: portCount)
        }
        set {
            portBase = newValue?.base
            portCount = newValue?.count
        }
    }

    /// The block of the workspace of several repositories this worktree is a project of: the block its
    /// marker keeps, or the one ``ports`` every project shares in a workspace made before the field; `nil`
    /// for any other worktree and until ports are given.
    package var groupPorts: PortBlock? {
        get {
            guard groupID != nil, createdBy != .subagent else { return nil }
            guard let groupPortBase, let groupPortCount, groupPortCount > 0 else { return ports }
            return PortBlock(base: groupPortBase, count: groupPortCount)
        }
        set {
            groupPortBase = newValue?.base
            groupPortCount = newValue?.count
        }
    }

    /// Decodes a marker; `nil` when the data is not one.
    package static func decode(_ data: Data) -> DrakkarWorktreeMarker? {
        // A marker another version wrote badly only costs the workspace its kind, not the list.
        try? JSONDecoder().decode(DrakkarWorktreeMarker.self, from: data)
    }

    /// Encodes the marker with sorted keys, so rewriting an unchanged marker changes no bytes.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
