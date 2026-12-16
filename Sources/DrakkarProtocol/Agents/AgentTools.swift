import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The params of `agent.tool`: a call of one of Drakkar's MCP tools by the agent of a pane, which the host answers.
///
/// The caller is the pane only (SEC-5): nothing in `arguments` says who calls. The window's facts say only that the
/// pane is its Scratch's agent, which the host believes of no pane it placed in a project.
package struct AgentToolParams: Codable, Hashable, Sendable {
    /// The pane, as `X-Drakkar-Agent` named it.
    package var agentID: String
    package var tool: String
    /// The `arguments` object as the agent sent it, unchecked.
    package var arguments: [String: JSONValue]
    /// What the asking window knows of an automation tool's call that the engine does not; `nil` from the agent's own
    /// call to `/mcp`.
    package var automation: AutomationToolFacts?
    /// What this Mac's window knows of a `workspace_settings` call that the engine does not; `nil` from the agent's own
    /// call to `/mcp`.
    package var settings: SettingsToolFacts?
    /// What this Mac's window knows of a flow tool's call that the engine does not; `nil` from the agent's own call to
    /// `/mcp`.
    package var flow: FlowToolFacts?
    /// What this Mac's window knows of a backlog tool's call by the agent of its Scratch; `nil` from any other caller.
    package var backlog: BacklogToolFacts?
    /// What this Mac's window knows of a `workspace_info` call that the engine does not; `nil` from the agent's own call
    /// to `/mcp`.
    package var workspaceInfo: WorkspaceInfoFacts?
    /// What this Mac's window shows of the workspaces of the caller's project, for `list_workspaces`,
    /// `workspace_status`, `add_workspace_project`, `run_workspace_setup`, `try_workspace_setup`, `create_workspaces`
    /// and `delete_workspace`, and with the report of what it applied; `nil` from the agent's own call to `/mcp`.
    package var rows: WorkspaceRowsFacts?
    /// What this Mac's window knows of a `create_workspaces` call that the engine does not; `nil` from the agent's own
    /// call to `/mcp`.
    package var creation: CreationToolFacts?
    /// What came of what the engine's answer to the same call had this Mac's window apply; `nil` for the call itself.
    package var applied: WorkspaceToolApplied?
    /// What this Mac's window knows of the Merge or Delete a `merge_workspace` or `delete_workspace` call asks for;
    /// `nil` from the agent's own call to `/mcp`, and when the window's Review is not ready or it finds no workspace the
    /// call names.
    package var change: WorkspaceChangeFacts?

    package init(
        agentID: String,
        tool: String,
        arguments: [String: JSONValue],
        automation: AutomationToolFacts? = nil,
        settings: SettingsToolFacts? = nil,
        flow: FlowToolFacts? = nil,
        backlog: BacklogToolFacts? = nil,
        workspaceInfo: WorkspaceInfoFacts? = nil,
        rows: WorkspaceRowsFacts? = nil,
        creation: CreationToolFacts? = nil,
        applied: WorkspaceToolApplied? = nil,
        change: WorkspaceChangeFacts? = nil
    ) {
        self.agentID = agentID
        self.tool = tool
        self.arguments = arguments
        self.automation = automation
        self.settings = settings
        self.flow = flow
        self.backlog = backlog
        self.workspaceInfo = workspaceInfo
        self.rows = rows
        self.creation = creation
        self.applied = applied
        self.change = change
    }
}

/// What this Mac's window tells the engine of a `create_workspaces` call: the user's Settings, which the Mac keeps, and
/// the names it makes of the tasks.
package struct CreationToolFacts: Codable, Hashable, Sendable {
    /// Whether the Settings let agents create workspaces.
    package var canCreate: Bool
    /// The branch types the Settings offer, in their order.
    package var branchTypes: [String]
    /// The name the window makes of each task's `name`, else of its `task`, in the call's order.
    ///
    /// The window spells other scripts in Latin letters, which the engine cannot. Empty when the call's tasks do not
    /// read.
    package var names: [String]

    package init(canCreate: Bool, branchTypes: [String], names: [String]) {
        self.canCreate = canCreate
        self.branchTypes = branchTypes
        self.names = names
    }
}

/// What this Mac's window tells the engine of a `workspace_info` call that the engine does not know.
///
/// What it last found in the caller's workspace. The preferences and the last runs the window sent this Mac's host before it asks, and
/// what it runs there with its dialogs (`workspace.dialogs`).
package struct WorkspaceInfoFacts: Codable, Hashable, Sendable {
    /// Whether the window's last check found synced files of the caller's workspace's own.
    package var syncsFiles: Bool

    package init(syncsFiles: Bool) {
        self.syncsFiles = syncsFiles
    }
}

/// What this Mac's window tells the engine of a backlog tool's call by the agent of its Scratch, which no host places
/// and which names the project: the projects on its list, and the one the call names as the window holds it open.
package struct BacklogToolFacts: Codable, Hashable, Sendable {
    /// The projects on the window's list, in its order.
    package var projects: [ListedProject]
    /// The project the call names, while the window has it open; `nil` for a closed one, whose workspaces it does not
    /// know.
    package var open: OpenProject?

    /// An open project as the window holds it.
    package struct OpenProject: Codable, Hashable, Sendable {
        /// Its main checkout.
        package var root: String
        /// The tools' name of each of its workspaces on this Mac, by normalized path.
        package var workspaces: [String: String]
        /// The workspaces of the project on any of its machines, normalized: each holds its task.
        package var listed: [String]
        /// The repositories of a folder of several, its own left out, in the folder's order; empty for any other
        /// project.
        package var projectNames: [String]

        package init(root: String, workspaces: [String: String], listed: [String], projectNames: [String]) {
            self.root = root
            self.workspaces = workspaces
            self.listed = listed
            self.projectNames = projectNames
        }
    }

    package init(projects: [ListedProject], open: OpenProject?) {
        self.projects = projects
        self.open = open
    }

    /// The open project at `root`, `nil` while the window has it closed.
    package func open(at root: String) -> OpenProject? {
        guard let open, Self.key(open.root) == Self.key(root) else { return nil }
        return open
    }

    private static func key(_ path: String) -> String {
        PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
    }
}

/// What this Mac's window tells the engine of a flow tool's call that the engine does not know.
///
/// Whether the caller is the agent of its Scratch, which no host places, and the projects that chose each flow. Which
/// flow the caller's project names the engine reads in the preferences the window sent it first.
package struct FlowToolFacts: Codable, Hashable, Sendable {
    /// Whether the caller is the agent of the window's Scratch: it reaches every flow and names the one it means.
    package var inScratch: Bool
    /// The names of the projects that chose a flow, by its slug: only the agent of Scratch is told them.
    package var chosenBy: [String: [String]]?

    package init(inScratch: Bool, chosenBy: [String: [String]]? = nil) {
        self.inScratch = inScratch
        self.chosenBy = chosenBy
    }
}

/// What this Mac's window tells the engine of a `workspace_settings` call that the engine does not know.
///
/// The projects it has read, the machines that hold each, and the workspaces it lists. The preferences and the last
/// runs the window sent this Mac's host before it asks, and what it runs in its workspaces with its dialogs
/// (`workspace.dialogs`).
package struct SettingsToolFacts: Codable, Hashable, Sendable {
    /// The caller's project and each project of its folder the window has read, by normalized root; one of the folder
    /// left out is one the window still reads.
    package var projects: [String: Project]

    /// One project as the window holds it.
    package struct Project: Codable, Hashable, Sendable {
        /// The machines that hold the project, when more than one does.
        package var machines: [String]
        /// Its workspaces, in the window's order.
        package var workspaces: [Workspace]
        /// Its worktrees in the folder's workspaces of several repositories, by the workspace's name.
        package var worktrees: [Workspace]

        package init(machines: [String] = [], workspaces: [Workspace] = [], worktrees: [Workspace] = []) {
            self.machines = machines
            self.workspaces = workspaces
            self.worktrees = worktrees
        }
    }

    /// A workspace, or a project's worktree in one, as the window shows it.
    package struct Workspace: Codable, Hashable, Sendable {
        /// Its name in Drakkar's tools.
        package var name: String
        /// Its folder, normalized: the run log keeps its last runs by it.
        package var path: String

        package init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    package init(projects: [String: Project]) {
        self.projects = projects
    }

    /// The project at `root` as the window holds it, `nil` while it reads it.
    package func project(at root: URL) -> Project? {
        projects[PathKey.normalized(root)]
    }
}

/// What a client's window tells the engine of an agent's automation tool: the agent of its Scratch, which no host
/// places, the projects on its list, and the automations it shows on its other machines.
package struct AutomationToolFacts: Codable, Hashable, Sendable {
    /// Whether the caller is the agent of the window's Scratch: it reaches every automation of the machine and names a
    /// project by the list.
    package var inScratch: Bool
    /// The engine's machine as the window knows it, `nil` when it is the window's own Mac: the window keys the rows of
    /// another by machine, and leaves their change to the machine's own agents.
    package var machine: Machine?
    /// The projects on the window's list, in its order.
    package var projects: [ListedProject]
    /// The names of the automations the window shows on its other machines, which a new name must not take.
    package var takenNames: [String]

    /// A machine as the window knows it.
    package struct Machine: Codable, Hashable, Sendable {
        /// What the window keys the machine's rows by.
        package var id: String
        /// The name the user knows it by.
        package var name: String

        package init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    package init(inScratch: Bool, machine: Machine? = nil, projects: [ListedProject], takenNames: [String]) {
        self.inScratch = inScratch
        self.machine = machine
        self.projects = projects
        self.takenNames = takenNames
    }

    /// Where what the agent saves is written, as its answers say.
    package var savedOn: AutomationToolMachine {
        machine == nil ? .mac : .server
    }
}

/// The answer to `agent.tool`: what the agent reads, and what the call changed that a client tells the user.
package struct AgentToolAnswer: Codable, Hashable, Sendable {
    /// The tool's answer as the agent reads it.
    package var text: String
    package var isError: Bool
    /// What the call did to a project's backlog that the user is told of; `nil` for none.
    package var backlog: BacklogAgentChange?
    /// The change of the flows the engine checked for this Mac's window, which applies it as its agent's change and
    /// answers the agent with what it did in place of ``text``; `nil` for none.
    package var flow: FlowProposalChange?
    /// What this Mac's window applies before the agent gets its answer, which the window asks for with
    /// ``AgentToolParams/applied``; ``text`` says what the agent reads should the window not get that far. `nil` for
    /// none.
    package var apply: WorkspaceToolApply?
    /// What the engine did for this Mac's window that the window shows as its own, before the agent gets ``text``;
    /// `nil` for none.
    package var change: WorkspaceToolChange?

    package init(
        text: String,
        isError: Bool = false,
        backlog: BacklogAgentChange? = nil,
        flow: FlowProposalChange? = nil,
        apply: WorkspaceToolApply? = nil,
        change: WorkspaceToolChange? = nil
    ) {
        self.text = text
        self.isError = isError
        self.backlog = backlog
        self.flow = flow
        self.apply = apply
        self.change = change
    }

    /// The result the agent gets.
    package var result: MCPToolResult {
        MCPToolResult(text: text, isError: isError)
    }
}

/// Changes of one kind an agent made to a project's backlog with Drakkar's tools, which the user is told of.
package struct BacklogAgentChange: Codable, Hashable, Sendable {
    /// What the agent did.
    package enum Kind: String, Codable, Hashable, Sendable {
        /// `backlog_add`.
        case added
        /// `backlog_update` that put a task in Done.
        case done
        /// `backlog_delete`.
        case deleted
    }

    /// A task it did it to.
    package struct Item: Codable, Hashable, Sendable {
        /// The task as the change left it; a deleted one as it was.
        package var task: BacklogTask
        /// Where a deleted task stood in the backlog, for Undo; `nil` for the other changes.
        package var index: Int?

        package init(task: BacklogTask, index: Int? = nil) {
            self.task = task
            self.index = index
        }
    }

    /// The backlog's project: the root a folder of several repositories keeps it at, normalized.
    package var project: String
    /// The pane of the agent that did it.
    package var agentID: String
    package var kind: Kind
    package var items: [Item]

    package init(project: String, agentID: String, kind: Kind, items: [Item]) {
        self.project = project
        self.agentID = agentID
        self.kind = kind
        self.items = items
    }
}

extension RPCMethod where Params == AgentToolParams, Result == StreamedAnswer {
    /// Runs one of Drakkar's MCP tools for the agent of a pane, as the host's `/mcp` does.
    ///
    /// This Mac's window asks it for the tools the host answers, and tells the user what changed. The
    /// ``AgentToolAnswer`` comes on the stream: a backlog's list or a project's settings can outgrow an RPC frame.
    package static var agentTool: Self { Self("agent.tool", changesState: true) }
}

extension HostClient {
    /// Runs one of Drakkar's MCP tools on the host for the agent of the pane `params` names (``RPCMethod/agentTool``).
    ///
    /// - Returns: The host's answer.
    /// - Throws: As ``open(_:_:requestKey:)``; `outcomeUnknown` when the answer was cut short, as the tool may have run.
    package func agentTool(_ params: AgentToolParams) async throws(HostError) -> AgentToolAnswer {
        let opened = try await open(.agentTool, params)
        return try await StreamedAnswer.readOutcome(AgentToolAnswer.self, from: opened.stream)
    }
}
