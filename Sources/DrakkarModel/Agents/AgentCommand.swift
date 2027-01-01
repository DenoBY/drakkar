#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar gives an agent it starts.
package enum AgentLaunchProfile: Sendable, Hashable {
    /// Drakkar's tools, flows and copies, in the agent's own permission mode.
    case regular
    /// What reports its status to Drakkar and Drakkar's tools, which for this agent hold no workspaces, in
    /// `permissionMode`: no flows, no copies, no folders besides its own, and otherwise the agent runs as the user's
    /// own.
    case clean(permissionMode: AgentPermissionMode.Name)
    /// What a run of an automation had and what reports its status, in the agent's usual permission mode: the session
    /// goes on in a terminal, with the automation's model; `nil` for the agent's default.
    case automationSession(tools: [AgentHeadlessTool], files: AgentOwnValue, model: String?)

    package var endsWhenIdle: Bool {
        switch self {
        case .automationSession: true
        case .regular, .clean: false
        }
    }
}

/// One start of an agent in a pane, as this Mac's launcher and a server's host both ask its command of the agent.
package struct AgentCommandRequest: Sendable, Hashable {
    /// The session it starts, resumes or forks, with the prompt it sends.
    package var session: AgentStart
    /// The folders it may read besides its own, which a clean start does not take.
    ///
    /// The projects a workspace of a folder of several left out, or the project a session of an automation reads.
    package var addedFolders: [String]
    package var filesReadWithoutAsking: [String]
    /// What Drakkar gives the agent.
    package var profile: AgentLaunchProfile
    package var folder: String?
    /// The folders the agent's flow packaging built from the project's flow, which only a regular start gets.
    package var flowFolders: [String]
    package var asksTrust: Bool
    /// `nil` for the agent's own choice; a session of an automation has the model of its profile.
    package var model: String?
    package var files: AgentOwnValue
    /// The workspace whose id names the folder of the session to resume, where a move put it; `nil` for a session that
    /// lies where the agent itself looks for it.
    package var movedWorkspace: UUID?
    /// The pane's agent, which every hook names.
    package var agentID: String
    /// Where the hooks post.
    package var hookURL: String
    /// The token every hook and tool call carries.
    package var token: String

    var modelArgument: String? { model.flatMap { AgentModelName.isUsable($0) ? $0 : nil } }

    package init(
        session: AgentStart,
        addedFolders: [String],
        filesReadWithoutAsking: [String] = [],
        profile: AgentLaunchProfile,
        folder: String? = nil,
        flowFolders: [String],
        asksTrust: Bool = false,
        model: String? = nil,
        files: AgentOwnValue,
        movedWorkspace: UUID? = nil,
        agentID: String,
        hookURL: String,
        token: String
    ) {
        self.session = session
        self.model = model
        self.addedFolders = addedFolders
        self.filesReadWithoutAsking = filesReadWithoutAsking
        self.profile = profile
        self.folder = folder
        self.flowFolders = flowFolders
        self.asksTrust = asksTrust
        self.files = files
        self.movedWorkspace = movedWorkspace
        self.agentID = agentID
        self.hookURL = hookURL
        self.token = token
    }
}

/// What starts an agent after its program.
package struct AgentCommand: Sendable, Hashable {
    /// The script that starts the agent's program, whose path is its first argument; `nil` when the program starts
    /// itself.
    package var starter: String?
    /// The program the files of a session name for it; `nil` for the one the machine found.
    package var program: String?
    package var arguments: [String]
    /// What the start sets on top of the environment the machine gives the agent: where its hooks reach Drakkar,
    /// over what the files of a session of an automation hold.
    package var environment: [String: String]
    package var liveSourceAddress: String?

    package init(
        starter: String? = nil,
        program: String? = nil,
        arguments: [String],
        environment: [String: String],
        liveSourceAddress: String? = nil
    ) {
        self.starter = starter
        self.program = program
        self.arguments = arguments
        self.environment = environment
        self.liveSourceAddress = liveSourceAddress
    }

    package func line(of found: URL) -> [String] {
        (starter.map { [$0] } ?? []) + [program ?? found.path(percentEncoded: false)] + arguments
    }
}

package enum AgentLaunchError: Error, Sendable, Hashable {
    /// The files this start needs were not written, such as those of a clean start, which would bring Drakkar's tools
    /// with the regular ones.
    case filesMissing
}
