import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `projects.*` group: the projects of the host's machine, as a client that starts work there picks them.
///
/// The method is `projects.<case>`; its params are the call itself.
package enum ProjectsCall: Codable, Hashable, Sendable {
    /// ``HostProjectList``, on a stream.
    case list
    /// The main checkout of a project, then its workspaces: ``ProjectWorkspace``s, on a stream.
    case workspaces(project: ProjectID)
    /// The worktrees agents made under a workspace or the main checkout: ``AgentWorktree``s, on a stream.
    case agentWorktrees(under: WorkspaceAddress)
    /// Gives this Mac's host the projects its window lists, in place of those it told before. Only the window may.
    case tell(WindowProjects)
    /// Gives the host the tabs the client's window has open on its machine, in place of those it told before; `nil`
    /// once it has none to tell. The host keeps them while the connection lasts.
    case tellTabs(OpenTabs?)
    /// Gives this Mac's host the setups of the workspaces its window shows, in place of those it told before. The host
    /// keeps them while the connection lasts.
    case tellSetups([ToldSetup])
    /// Runs a workspace's setup again, starts the agent it holds or stops it, as the window does: only what
    /// ``WorkspaceSetup/actions`` offers. The topic `setups` tells what comes of it.
    case actOnSetup(WorkspaceAddress, WorkspaceSetup.Action)
    /// ``WorkspaceDeleteFactsAnswer``, on a stream.
    case deleteFacts(WorkspaceAddress)
    /// ``WorkspaceDeleteAnswer``, on a stream; answered once the workspace is gone.
    case deleteWorkspace(WorkspaceAddress, agreed: WorkspaceDeleteAgreement)
    /// ``WorkspaceUndoAnswer``, on a stream, of a workspace a device deleted.
    case undoDelete(id: UUID)
    /// Gives a workspace a name of the user's; its folder's own name takes that back.
    case renameWorkspace(WorkspaceAddress, name: String)

    package var method: String {
        switch self {
        case .list: "projects.list"
        case .workspaces: "projects.workspaces"
        case .agentWorktrees: "projects.agentWorktrees"
        case .tell: "projects.tell"
        case .tellTabs: "projects.tellTabs"
        case .tellSetups: "projects.tellSetups"
        case .actOnSetup: "projects.actOnSetup"
        case .deleteFacts: "projects.deleteFacts"
        case .deleteWorkspace: "projects.deleteWorkspace"
        case .undoDelete: "projects.undoDelete"
        case .renameWorkspace: "projects.renameWorkspace"
        }
    }

    package var changesState: Bool {
        switch self {
        case .tell, .deleteWorkspace, .undoDelete, .renameWorkspace, .actOnSetup: true
        // The host keeps these two for the connection that told them: a repeat on the next one has to run again.
        case .tellTabs, .tellSetups: false
        case .list, .workspaces, .agentWorktrees, .deleteFacts: false
        }
    }
}

extension ProjectsCall: NamedCall {}

package struct HostProjectList: Codable, Hashable, Sendable {
    /// Last opened first where the machine knows it.
    package var projects: [HostProject]
    /// The agents that can start there, the one to offer first at the start.
    package var agents: [AgentKind]

    package init(projects: [HostProject], agents: [AgentKind]) {
        self.projects = projects
        self.agents = agents
    }

    /// A project or an agent of a newer host this client does not know is left out.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decodeEach(HostProject.self, forKey: .projects)
        agents = try container.decodeEachIfPresent(AgentKind.self, forKey: .agents) ?? []
    }
}

package struct HostProject: Codable, Hashable, Sendable, Identifiable {
    package struct Obstacle: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// The Mac's window does not show it: a Mac's agents run in its tabs.
        package static let closedOnMac = Obstacle(rawValue: "closedOnMac")
        package static let folderMissing = Obstacle(rawValue: "folderMissing")
        /// No agent on the machine is installed and signed in.
        package static let noAgent = Obstacle(rawValue: "noAgent")
    }

    package var id: ProjectID
    package var name: String
    /// The main checkout, under which the other calls and events name the project.
    package var path: URL
    /// The repository of its `origin`, which groups the projects of machines that do not know each other.
    package var origin: RepositoryAddress?
    package var lastOpened: Date?
    /// `nil` when work can start in it.
    package var obstacle: Obstacle?

    package init(
        id: ProjectID,
        name: String,
        path: URL,
        origin: RepositoryAddress? = nil,
        lastOpened: Date? = nil,
        obstacle: Obstacle? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.origin = origin
        self.lastOpened = lastOpened
        self.obstacle = obstacle
    }
}

package struct ProjectWorkspace: Codable, Hashable, Sendable {
    /// `nil` for the main checkout (``AgentWorkspace/id``).
    package var id: UUID?
    package var folder: URL
    package var name: String
    package var branch: String?
    /// How many worktrees agents made under it; `nil` where the call does not count them.
    package var agentWorktrees: Int?

    package init(id: UUID?, folder: URL, name: String, branch: String?, agentWorktrees: Int? = nil) {
        self.agentWorktrees = agentWorktrees
        self.id = id
        self.folder = folder
        self.name = name
        self.branch = branch
    }
}

package struct WindowProjects: Codable, Hashable, Sendable {
    package struct Entry: Codable, Hashable, Sendable {
        package var id: ProjectID
        package var name: String
        package var path: URL
        package var lastOpened: Date?
        package var isOpen: Bool

        package init(id: ProjectID, name: String, path: URL, lastOpened: Date?, isOpen: Bool) {
            self.id = id
            self.name = name
            self.path = path
            self.lastOpened = lastOpened
            self.isOpen = isOpen
        }
    }

    /// A session of the Mac's Scratch, which its window keeps the list of.
    package struct ScratchSession: Codable, Hashable, Sendable {
        package var session: AgentSession
        package var folder: URL

        package init(session: AgentSession, folder: URL) {
            self.session = session
            self.folder = folder
        }
    }

    /// Those with a place on the Mac, last opened first.
    package var projects: [Entry]
    /// The agents installed on the Mac, the main one first.
    package var agents: [AgentKind]
    package var scratch: [ScratchSession]

    package init(projects: [Entry], agents: [AgentKind], scratch: [ScratchSession] = []) {
        self.projects = projects
        self.agents = agents
        self.scratch = scratch
    }
}
