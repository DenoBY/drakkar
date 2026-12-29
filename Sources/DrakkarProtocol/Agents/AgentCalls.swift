import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace an agent runs in, as the client that placed it names it.
package struct AgentWorkspace: Codable, Hashable, Sendable {
    /// The main checkout of the workspace's project.
    package var project: String
    /// The folder of the agent's tab: the main checkout, a worktree, an agent's copy, the folder of a workspace of
    /// several repositories or one of its projects' worktrees; a gone workspace's tab keeps its folder.
    package var folder: String
    /// The id of the workspace's marker, `nil` for the main checkout and any folder without one.
    package var id: String?
    /// The folders its agent reads beside `folder` (`--add-dir`), such as the main checkouts a workspace of several
    /// repositories leaves out; `nil` for none, and from a client that tells none.
    package var addedFolders: [String]?
    /// The project's name as the client lists it, which Drakkar's tools tell the agent; `nil` goes by its folder's.
    package var projectName: String?

    package init(
        project: String,
        folder: String,
        id: String? = nil,
        addedFolders: [String]? = nil,
        projectName: String? = nil
    ) {
        self.project = project
        self.folder = folder
        self.id = id
        self.addedFolders = addedFolders
        self.projectName = projectName
    }
}

/// Where a client runs an agent: its pane and the workspace that pane belongs to.
///
/// The host keeps it from the agent's start, or from its terminal's open for an agent a shell pane may run, until
/// `agent.forget`: the workspace of an agent is its pane's, not the folder its hooks say it is in, which it may leave.
package struct AgentPlacement: Codable, Hashable, Sendable {
    /// The pane, as `X-Drakkar-Agent` names it in the agent's hooks.
    package var agentID: String
    /// The workspace, `nil` for a pane outside every project, such as Scratch's.
    package var workspace: AgentWorkspace?
    /// The Inbox item whose session goes on in the pane; a pane with neither is Scratch's.
    package var inboxItem: UUID?

    package init(agentID: String, workspace: AgentWorkspace?, inboxItem: UUID? = nil) {
        self.agentID = agentID
        self.workspace = workspace
        self.inboxItem = inboxItem
    }
}

/// The params of `agent.forget`: a pane that closed.
package struct AgentForgetParams: Codable, Hashable, Sendable {
    /// The pane.
    package var agentID: String

    package init(agentID: String) {
        self.agentID = agentID
    }
}

/// The params of `agent.turn`: a fact about the turn of a pane's agent that the client learned, such as the exit of
/// its process.
package struct AgentTurnParams: Codable, Hashable, Sendable {
    /// The pane.
    package var agentID: String
    package var fact: AgentTurnFact

    package init(agentID: String, fact: AgentTurnFact) {
        self.agentID = agentID
        self.fact = fact
    }
}

/// How far a workspace an agent created is from its agent's start, as the window that prepares it knows: it holds that
/// agent meanwhile, and a failed setup is its report.
package enum ChildSetupState: Codable, Hashable, Sendable {
    /// Being created, its setup runs or waits for "Run this setup?".
    case preparing
    /// Its setup failed with `output`, the end of what it printed: its agent never runs.
    case failed(output: String)
}

/// The params of `agent.childSetup`: the setup of the workspace at `workspace`, `nil` once it is over and its agent
/// starts, or it was never to run.
package struct AgentChildSetupParams: Codable, Hashable, Sendable {
    /// The workspace's folder.
    package var workspace: String
    package var setup: ChildSetupState?

    package init(workspace: String, setup: ChildSetupState?) {
        self.workspace = workspace
        self.setup = setup
    }
}

/// The params of `agent.report`: the workspace at `workspace`, whose report the agent in the pane `agentID` reads.
package struct AgentReportParams: Codable, Hashable, Sendable {
    package var workspace: String
    package var agentID: String

    package init(workspace: String, agentID: String) {
        self.workspace = workspace
        self.agentID = agentID
    }
}

/// The answer of `agent.report`: the workspace's last report, `nil` before its work first ended or paused.
package struct AgentReportReply: Codable, Hashable, Sendable {
    package var report: WorkspaceReport?

    package init(report: WorkspaceReport?) {
        self.report = report
    }

    /// A report a newer host words in a way this client does not know, such as another outcome, reads as none.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        report = try? container.decodeIfPresent(WorkspaceReport.self, forKey: .report)
    }
}

/// The params of `agent.start`: an agent's program as its adapter launches it, which the host runs in a terminal of
/// its own machine.
package struct AgentStartParams: Codable, Hashable, Sendable {
    /// The agent.
    package var agent: AgentKind
    package var sessionID: String?
    /// The folder it starts in.
    package var cwd: String
    /// The program and its arguments, which a session of a server runs.
    package var command: [String]
    /// The same as a command line for a shell, which a surface of this Mac runs.
    package var commandLine: String
    /// Variables the program gets on top of the host's own for a terminal.
    package var environment: [String: String]
    /// The size of the surface that shows it.
    package var size: TerminalSize
    /// Its pane and workspace, which the host keeps until `agent.forget`; `nil` from a client that places none.
    package var placement: AgentPlacement?
    /// True when the agent's prompt goes with its start, so it starts until that prompt is submitted; `nil` from a
    /// client that does not tell.
    package var withPrompt: Bool?
    package var liveSourceAddress: String?
    package var endsWhenIdle: Bool?

    package init(
        agent: AgentKind,
        sessionID: String?,
        cwd: String,
        command: [String],
        commandLine: String,
        environment: [String: String],
        size: TerminalSize,
        placement: AgentPlacement? = nil,
        withPrompt: Bool? = nil,
        liveSourceAddress: String? = nil,
        endsWhenIdle: Bool? = nil
    ) {
        self.liveSourceAddress = liveSourceAddress
        self.endsWhenIdle = endsWhenIdle
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.command = command
        self.commandLine = commandLine
        self.environment = environment
        self.size = size
        self.placement = placement
        self.withPrompt = withPrompt
    }

    /// The terminal the agent runs in.
    package var terminal: TerminalOpenParams {
        TerminalOpenParams(
            cwd: cwd,
            command: command,
            commandLine: commandLine,
            environment: environment,
            size: size,
            placement: placement
        )
    }
}

extension RPCMethod where Params == AgentStartParams, Result == TerminalLaunch {
    /// Starts an agent in a terminal of the host: a command the surface runs, or a session it attaches to.
    package static var agentStart: Self { Self("agent.start", changesState: true) }
}

/// What a host gives an agent it launches itself (`agent.run`).
package enum AgentRunProfile: Codable, Hashable, Sendable {
    /// Drakkar's tools, the project's flows and folders, in the agent's own permission mode.
    case regular
    /// What reports its status to Drakkar and Drakkar's tools, which for a pane outside every project hold no
    /// workspaces, in `permissionMode`: no flows and no folders besides its own, as Scratch's agent runs.
    case clean(permissionMode: AgentPermissionMode.Name)
    /// What the run of the Inbox item `item` had, as `Continue in terminal` goes on with its session in the
    /// automation's folder: its tools, its connections, its model and its project to read, without a sandbox; the
    /// host checks the item, the session and the automation first.
    case automationSession(item: UUID)
}

/// The params of `agent.run`: an agent the host launches itself, with its own program, the files its agents start
/// with and their environment, in a session of its machine.
///
/// A server's agent needs what only its host knows (where its Claude Code is, its hook port and token, its flow
/// plugins); the client tells the session, the folder and the pane.
package struct AgentRunParams: Codable, Hashable, Sendable {
    /// The agent.
    package var agent: AgentKind
    /// The session it starts, resumes or forks.
    package var session: AgentStart
    /// The folder it starts in.
    package var cwd: String
    /// Variables of the pane's workspace, such as its ports, on top of the host's own for its agents.
    package var environment: [String: String]
    /// The size of the surface that shows it.
    package var size: TerminalSize
    /// Its pane and workspace, which the host keeps until `agent.forget`: the folders the agent reads beside `cwd`
    /// and the project whose flows it loads come from it.
    package var placement: AgentPlacement
    /// What the host gives it; `nil`, from a client that does not tell, is ``AgentRunProfile/regular``.
    package var profile: AgentRunProfile?
    /// Whether a person is there to answer the agent's question about trusting the folder; `nil`, from a client that
    /// does not tell, is no.
    package var asksTrust: Bool?
    package var model: String?

    package init(
        agent: AgentKind,
        session: AgentStart,
        cwd: String,
        environment: [String: String],
        size: TerminalSize,
        placement: AgentPlacement,
        profile: AgentRunProfile? = nil,
        asksTrust: Bool? = nil,
        model: String? = nil
    ) {
        self.model = model
        self.agent = agent
        self.session = session
        self.cwd = cwd
        self.environment = environment
        self.size = size
        self.placement = placement
        self.profile = profile
        self.asksTrust = asksTrust
    }
}

extension RPCMethod where Params == AgentRunParams, Result == TerminalLaunch {
    /// Launches an agent with the host's own program and files in a session of its machine, which the client attaches
    /// to; a host that launches no agents of its own answers `notOnThisMachine`.
    package static var agentRun: Self { Self("agent.run", changesState: true) }
}

extension RPCMethod where Params == AgentPlacement, Result == Empty {
    /// Places an agent a pane may run without a start of its own, such as one typed in a shell pane whose surface
    /// runs its shell itself; a pane placed again moves to the workspace it names.
    package static var agentPlace: Self { Self("agent.place", changesState: false) }
}

extension RPCMethod where Params == AgentForgetParams, Result == Empty {
    /// Forgets the placement of a pane that closed.
    package static var agentForget: Self { Self("agent.forget", changesState: false) }
}

extension RPCMethod where Params == AgentTurnParams, Result == Empty {
    /// Tells the host a fact about the turn of a pane's agent that the client learned, such as the exit of its process
    /// or the deletion of its workspace: the host's turn of the agent takes it after the events read before it.
    package static var agentTurn: Self { Self("agent.turn", changesState: false) }
}

extension RPCMethod where Params == AgentChildSetupParams, Result == Empty {
    /// Tells the host how far a workspace an agent created is from its agent's start while the window prepares it, in
    /// order with the agents' starts: the host counts it as holding that agent, and makes a failed setup its report.
    package static var agentChildSetup: Self { Self("agent.childSetup", changesState: false) }
}

extension RPCMethod where Params == AgentReportParams, Result == AgentReportReply {
    /// Reads the last report of a workspace for a tool of an agent, such as `workspace_status`: the agent that created
    /// the workspace has it given then, and its end of turn is not woken with it again.
    package static var agentReport: Self { Self("agent.report", changesState: false) }
}
