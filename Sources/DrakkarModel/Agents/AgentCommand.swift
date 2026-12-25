/// What Drakkar gives an agent it starts.
package enum AgentLaunchProfile: Sendable, Hashable {
    /// Drakkar's tools, flows and copies, in the agent's own permission mode.
    case regular
    /// What reports its status to Drakkar and Drakkar's tools, which for this agent hold no workspaces, in
    /// `permissionMode`: no flows, no copies, no folders besides its own, and otherwise the agent runs as the user's
    /// own.
    case clean(permissionMode: AgentPermissionMode)
    /// What a run of an automation had and what reports its status, in the agent's usual permission mode: the session
    /// goes on in a terminal, with the automation's model; `nil` for the agent's default.
    case automationSession(tools: [AgentHeadlessTool], files: AgentSessionFiles, model: String?)
}

/// One start of an agent in a pane, as this Mac's launcher and a server's host both ask its command of the agent.
package struct AgentCommandRequest: Sendable, Hashable {
    /// The session it starts, resumes or forks, with the prompt it sends.
    package var session: AgentSessionStart
    /// The folders it may read besides its own, which a clean start does not take.
    ///
    /// The projects a workspace of a folder of several left out, or the project a session of an automation reads.
    package var addedFolders: [String]
    /// What Drakkar gives the agent.
    package var profile: AgentLaunchProfile
    /// The project's folder of flow plugins, which only a regular start gets; `nil` for none.
    package var pluginFolders: [String]
    /// The agent's settings with its hooks; those that only report status for a clean start and a session of an
    /// automation.
    package var settings: String
    /// The config of Drakkar's MCP server, `nil` to start without Drakkar's tools; a session of an automation has
    /// its run's servers instead.
    package var mcpConfig: String?
    /// The pane's agent, which every hook names.
    package var agentID: String
    /// Where the hooks post.
    package var hookURL: String
    /// The token every hook and tool call carries.
    package var token: String

    package init(
        session: AgentSessionStart,
        addedFolders: [String],
        profile: AgentLaunchProfile,
        pluginFolders: [String],
        settings: String,
        mcpConfig: String?,
        agentID: String,
        hookURL: String,
        token: String
    ) {
        self.session = session
        self.addedFolders = addedFolders
        self.profile = profile
        self.pluginFolders = pluginFolders
        self.settings = settings
        self.mcpConfig = mcpConfig
        self.agentID = agentID
        self.hookURL = hookURL
        self.token = token
    }
}

/// What starts an agent after its program.
package struct AgentCommand: Sendable, Hashable {
    package var arguments: [String]
    /// What the start sets on top of the environment the machine gives the agent: where its hooks reach Drakkar,
    /// over what the files of a session of an automation hold.
    package var environment: [String: String]

    package init(arguments: [String], environment: [String: String]) {
        self.arguments = arguments
        self.environment = environment
    }
}
