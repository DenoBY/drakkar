import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a server's agents' tools go by of the Mac's settings, as a client of the Mac last told the host
/// (`agent.settings`): the host keeps it, so its agents' tools go by it with no Mac connected.
package struct MacAgentSettings: Codable, Hashable, Sendable {
    /// Whether agents may create workspaces (`create_workspaces`, `add_workspace_project`).
    package var canCreateWorkspaces: Bool
    /// The branch types Settings offer, in their order: a new workspace's branch starts with one.
    package var branchTypes: [String]
    /// The Mac's preferences of the host's projects it shows, each under its root on the host: their setup, copy
    /// list and the commands the user approved or skipped.
    package var projects: [ProjectPreferences]
    /// The rights the agents of Scratch start with; `nil` from a Mac that does not tell.
    package var scratchRights: [AgentKind: AgentPermissionMode.Name]?
    package var mainAgent: AgentKind?
    package var deletedWorkspaceBranch: BranchChoice?

    package init(
        canCreateWorkspaces: Bool,
        branchTypes: [String],
        projects: [ProjectPreferences],
        scratchRights: [AgentKind: AgentPermissionMode.Name]? = nil,
        mainAgent: AgentKind? = nil,
        deletedWorkspaceBranch: BranchChoice? = nil
    ) {
        self.deletedWorkspaceBranch = deletedWorkspaceBranch
        self.scratchRights = scratchRights
        self.mainAgent = mainAgent
        self.canCreateWorkspaces = canCreateWorkspaces
        self.branchTypes = branchTypes
        self.projects = projects
    }

    /// The preferences of the project at `root`, `nil` for one the Mac told none of.
    package func preferences(of root: URL) -> ProjectPreferences? {
        let key = PathKey.normalized(root)
        return projects.last { PathKey.normalized($0.root) == key }
    }
}

extension RPCMethod where Params == MacAgentSettings, Result == Empty {
    /// Gives the host the Mac's settings its agents' tools go by, in place of the copy it keeps.
    package static var agentSettings: Self { Self("agent.settings", changesState: true) }
}

/// An agent the host started itself in a workspace one of its agents created, for a client to show as a tab of the
/// workspace.
package struct HostStartedAgent: Codable, Hashable, Sendable, Identifiable {
    /// Its pane, as `X-Drakkar-Agent` names it: a client shows it in a pane of this id.
    package var agentID: String
    package var agent: AgentKind
    /// Where it works.
    package var workspace: AgentWorkspace
    /// The terminal session it runs in, which the client attaches to.
    package var session: TerminalSessionID
    /// The agent's own session, which a restart resumes; `nil` for an agent that tells it only once it runs.
    package var sessionID: String?
    /// The pane of the agent that created the workspace: the workspaces it created are told together.
    package var requester: String?
    /// Where it runs when that is no workspace, which `workspace` then only stands in for.
    package var outside: Outside?

    package enum Outside: Codable, Hashable, Sendable {
        case scratch
        case inboxItem(UUID)
    }

    package var id: String { agentID }

    package init(
        agentID: String,
        agent: AgentKind,
        workspace: AgentWorkspace,
        session: TerminalSessionID,
        sessionID: String?,
        requester: String?,
        outside: Outside? = nil
    ) {
        self.outside = outside
        self.agentID = agentID
        self.agent = agent
        self.workspace = workspace
        self.session = session
        self.sessionID = sessionID
        self.requester = requester
    }
}

/// A workspace one of the host's agents created whose setup waits for the user's "Run this setup?": its agent starts
/// once a client of the Mac tells the host the commands are approved or skipped (`agent.settings`).
package struct HostSetupWait: Codable, Hashable, Sendable, Identifiable {
    /// The workspace's folder.
    package var workspace: String
    /// The root of its project's main checkout.
    package var project: String
    /// The commands an answer approves or skips, with the fingerprints of `.drakkar/workspace/`: their setup waits.
    package var commands: WorkspaceCommands
    /// Who wrote them.
    package var origin: SetupOrigin
    /// The folder of the workspace of several repositories `workspace` is a project's worktree of, `nil` for a
    /// workspace of one: the window asks one "Run this setup?" for all of the folder's projects that wait, and the
    /// workspace's agent starts once none waits.
    package var group: String?
    /// The agent's request (`ProjectPreferences.commandsRequest`) that adds them: the wait ends once it is gone,
    /// allowed or declined; `nil` for commands that end it by their approval.
    package var request: UUID?

    package var id: String { workspace }

    package init(
        workspace: String,
        project: String,
        commands: WorkspaceCommands,
        origin: SetupOrigin,
        group: String? = nil,
        request: UUID? = nil
    ) {
        self.workspace = workspace
        self.project = project
        self.commands = commands
        self.origin = origin
        self.group = group
        self.request = request
    }
}

/// A setup or full setup the host runs itself for its agents' tools or the workspaces they create, for the Mac's window to
/// know of as of its own.
package struct HostRunningSetup: Codable, Hashable, Sendable, Identifiable {
    /// The normalized path of the workspace, or of a project's worktree of a workspace of several repositories.
    package var workspace: String
    package var isFull: Bool
    /// The first line of its command.
    package var command: String

    package var id: String { workspace }

    package init(workspace: String, isFull: Bool, command: String) {
        self.workspace = workspace
        self.isFull = isFull
        self.command = command
    }
}

/// An agent's `save_workspace_settings` the host asks the Mac to make: the user keeps the project's settings there.
package struct AgentSettingsSave: Codable, Hashable, Sendable {
    /// Names the save in the answer.
    package var id: UUID
    /// The pane of the agent that called the tool.
    package var agentID: String
    /// The tool's arguments as the agent gave them.
    package var arguments: [String: JSONValue]
    /// The connection of the one client asked to make it (`HostClient.connectionID`): the others leave it, so two Macs
    /// that show the agent do not both save.
    package var client: String

    package init(id: UUID, agentID: String, arguments: [String: JSONValue], client: String) {
        self.id = id
        self.agentID = agentID
        self.arguments = arguments
        self.client = client
    }
}

/// A client's answer to an ``AgentSettingsSave``.
package struct AgentSettingsSaved: Codable, Hashable, Sendable {
    package var id: UUID
    /// The tool's answer for the agent; `nil` from a client that does not show the agent's pane.
    package var answer: AgentToolAnswer?

    package init(id: UUID, answer: AgentToolAnswer?) {
        self.id = id
        self.answer = answer
    }
}

extension RPCMethod where Params == AgentSettingsSaved, Result == Empty {
    /// Tells the host how a client made the save it asked for (``HostEventBody/settingsSave(_:)``).
    package static var agentSettingsSaved: Self { Self("agent.settingsSaved", changesState: true) }
}

/// Which setup the host runs itself `agent.setupStop` stops.
package struct AgentSetupStopParams: Codable, Hashable, Sendable {
    /// The normalized path of the workspace, as ``HostRunningSetup/workspace`` names it.
    package var workspace: String

    package init(workspace: String) {
        self.workspace = workspace
    }
}

extension RPCMethod where Params == AgentSetupStopParams, Result == Empty {
    /// Stops a setup the host runs itself (``HostEventBody/setupRunning(_:)``), as Stop setup of a client asks: it
    /// ends as a stopped setup does, with ``HostEventBody/setupEnded``.
    package static var agentSetupStop: Self { Self("agent.setupStop", changesState: true) }
}

package struct AgentHandParams: Codable, Hashable, Sendable {
    package var agentID: String
    package var text: String

    package init(agentID: String, text: String) {
        self.agentID = agentID
        self.text = text
    }
}

package struct AgentHandAnswer: Codable, Hashable, Sendable {
    package var isTaken: Bool

    package init(isTaken: Bool) {
        self.isTaken = isTaken
    }
}

extension RPCMethod where Params == AgentHandParams, Result == AgentHandAnswer {
    /// Hands an agent a text its own way, for one that takes none typed (``AgentDefinition/takesTypedText``).
    package static var agentHand: Self { Self("agent.hand", changesState: true) }
}
