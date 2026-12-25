import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The tools Drakkar's MCP server lists for the agents of a machine: one list for a server's `/mcp` and this Mac's
/// window, which names only the tools the machine answers its agents.
struct AgentToolCatalog: Sendable {
    /// The machine, as the tools' words name it.
    let machine: AutomationToolMachine
    /// The agents whose synced files the descriptions name.
    let agents: AgentRegistry
    /// True when the machine runs automations.
    let hasAutomations: Bool
    /// True when the machine keeps connections its agents call.
    let hasConnections: Bool
    /// True when the machine's agents may propose and delete connections: only the user's Mac's.
    let editsConnections: Bool
    /// True when the agent of Scratch reaches the flows and the backlog of every project, which only the user's Mac
    /// keeps.
    let scratchHasProjectTools: Bool
    /// True when the agent of Scratch has the automation tools: the window of the user's Mac asks every machine for
    /// them, while a server's agent of Scratch calls its engine only for connections.
    let scratchHasAutomationTools: Bool

    /// The tools of the agent of a pane in a project.
    ///
    /// - Parameters:
    ///   - branchTypes: The branch types the Mac's Settings offer, which `create_workspaces` takes.
    ///   - agent: The pane's agent.
    ///   - workspaceTools: Whether it has the workspace tools.
    /// - Returns: The tools, in the order `tools/list` gives them.
    func projectTools(branchTypes: [String], agent: AgentKind, workspaceTools: Bool = true) -> [MCPTool] {
        let workspaces = workspaceTools ? DrakkarMCPTools.definitions(branchTypes: branchTypes, agents: agents) : []
        return workspaces + FlowMCPTools.definitions(for: agent) + WorkspaceSettingsMCPTools.definitions(agents: agents)
            + BacklogMCPTools.definitions() + automationTools(inScratch: false, automations: hasAutomations)
    }

    /// The tools of the agent of Scratch, away from every project.
    func scratchTools(agent: AgentKind) -> [MCPTool] {
        let projects =
            scratchHasProjectTools
            ? FlowMCPTools.definitions(for: agent, inScratch: true) + BacklogMCPTools.definitions(inScratch: true) : []
        return projects + automationTools(inScratch: true, automations: hasAutomations && scratchHasAutomationTools)
    }

    /// What the agent of Scratch is told.
    func scratchInstructions(projects: [ListedProject]?, connections: [ConnectionCatalog.Entry]) -> String {
        ScratchToolInstructions(
            machine: machine,
            hasAutomationTools: hasAutomations && scratchHasAutomationTools,
            hasConnectionTools: hasConnections,
            hasProjectTools: scratchHasProjectTools,
            projects: scratchHasProjectTools ? projects : nil,
            connections: connections
        ).text
    }

    /// The automation tools with `automations`, and the connection tools the machine answers.
    private func automationTools(inScratch: Bool, automations: Bool) -> [MCPTool] {
        let edits: Set<String> = [AutomationMCPTools.connectionSave, AutomationMCPTools.connectionDelete]
        return AutomationMCPTools.definitions(inScratch: inScratch, on: machine).filter { tool in
            if AutomationMCPTools.automationNames.contains(tool.name) { return automations }
            return edits.contains(tool.name) ? editsConnections : hasConnections
        }
    }
}

// What Drakkar's MCP server gives the agents of the machine (`AgentToolCatalog`): their tools and their instructions,
// for a server's agents through `/mcp` and for this Mac's through its window (`agent.toolList`), which tells what only it
// knows.
extension HostEngine {
    /// The machine's catalog as it is now.
    var toolCatalog: AgentToolCatalog {
        AgentToolCatalog(
            machine: role.machine,
            agents: deleter.agents,
            hasAutomations: tools.automations.automations.areServed,
            hasConnections: role.servesConnections,
            editsConnections: role.editsConnections,
            scratchHasProjectTools: role.servesScratchBacklogAndFlows,
            scratchHasAutomationTools: role.scratchHasAutomationTools
        )
    }

    /// The tools and instructions of the agent of the pane `agentID` for its own call to `/mcp`: those of a pane the
    /// engine placed in a project, of an agent of Scratch it started, none for any other.
    func toolList(forAgent agentID: String, agent: AgentKind) async -> AgentToolList {
        if let place = toolPlace(of: agentID) {
            let settings = flows.macSettings
            return await projectToolList(
                of: agentID,
                at: place,
                agent: turns[agentID]?.kind ?? agent,
                branchTypes: settings?.branchTypes ?? BranchName.defaultTypes,
                preferences: { settings?.preferences(of: $0) }
            )
        }
        guard turns.scratchFolders[agentID] != nil else { return .none }
        return await scratchToolList(agent: turns[agentID]?.kind ?? agent, projects: nil)
    }

    /// The tools and instructions of an agent of the window that asks, which tells what only it knows.
    ///
    /// A pane goes by where the engine placed it, with the preferences the window sent; the window's word that the
    /// caller is its Scratch's agent holds only for a pane the engine placed in no project.
    func toolList(_ params: AgentToolListParams) async -> AgentToolList {
        switch params.caller {
        case .pane(let branchTypes, listed: false):
            // A tab in a folder the project no longer lists: the window answers no workspace tool and tells it nothing
            // of a workspace.
            guard toolPlace(of: params.agentID) != nil else { return .none }
            let tools = toolCatalog.projectTools(branchTypes: branchTypes, agent: params.agent, workspaceTools: false)
            return AgentToolList(tools: tools, instructions: nil)
        case .pane(let branchTypes, listed: true):
            guard let place = toolPlace(of: params.agentID) else { return .none }
            return await projectToolList(
                of: params.agentID,
                at: place,
                agent: params.agent,
                branchTypes: branchTypes,
                preferences: { await self.preferences.entry(for: $0) }
            )
        case .scratch(let projects):
            guard places.workspace(of: params.agentID) == nil else { return .none }
            return await scratchToolList(agent: params.agent, projects: projects)
        }
    }

    private func scratchToolList(agent: AgentKind, projects: [ListedProject]?) async -> AgentToolList {
        let catalog = toolCatalog
        return AgentToolList(
            tools: catalog.scratchTools(agent: agent),
            instructions: catalog.scratchInstructions(
                projects: projects,
                connections: await tools.connections.catalog(for: .scratch, on: self)
            )
        )
    }

    /// The tools and instructions of the agent of the pane `agentID`, placed in `place`.
    ///
    /// - Parameters:
    ///   - agentID: The pane of the agent.
    ///   - place: Where the engine placed the pane.
    ///   - agent: The pane's agent.
    ///   - branchTypes: The branch types the Mac's Settings offer, which `create_workspaces` takes.
    ///   - preferences: The preferences of the project at a root, as the caller's machine has them; `nil` while they are
    ///     not known.
    /// - Returns: The list; none when the pane left `place` meanwhile.
    private func projectToolList(
        of agentID: String,
        at place: AgentWorkspace,
        agent: AgentKind,
        branchTypes: [String],
        preferences: (URL) async -> ProjectPreferences?
    ) async -> AgentToolList {
        let catalog = toolCatalog
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let project = await ToolProject.read(of: place, holding: folder, on: self)
        let workspace = project.workspace(holding: folder)
        var facts = WorkspaceToolInstructions(
            project: project.name,
            workspace: WorkspaceTools.instructionsPlace(of: workspace),
            folder: workspace.path,
            presetExamples: catalog.agents.presetExamples,
            ports: workspace.ports
        )
        facts.hasAutomationTools = catalog.hasAutomations
        facts.connections = await tools.connections.catalog(for: .project(place.project), on: self)
        if workspace.isMain {
            facts.mainProjects = project.rootProjects
        } else {
            facts.parent = WorkspaceTools.instructionsPlace(of: project.parent(of: workspace))
            facts.reportsToCreator = workspace.createdBy == .agent
            if let group = workspace.group { facts.group = WorkspaceTools.instructionsGroup(group, in: project) }
            let runs = await runLog.load()
            // A workspace of several repositories runs the full setup of each of its projects: there is no one line.
            if workspace.group == nil, let full = await allowedFullSetup(of: project, preferences: preferences) {
                facts.fullSetup = WorkspaceToolInstructions.FullSetup(
                    summary: full,
                    lastRun: runs.workspaces[workspace.key]?.fullSetup
                )
            }
            let places =
                workspace.group.map { group in group.members.map { ($0.project.lastPathComponent, $0.worktree) } }
                ?? [(project.name, workspace.path)]
            facts.failedSetups = places.compactMap { name, path in
                guard let run = runs.workspaces[PathKey.normalized(path)]?.setup, !run.succeeded,
                    run.result != .notApproved
                else { return nil }
                return name
            }
        }
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard toolPlace(of: agentID) == place else { return .none }
        return AgentToolList(
            tools: catalog.projectTools(branchTypes: branchTypes, agent: agent),
            instructions: facts.text
        )
    }

    /// The project's full setup on one line when it runs without asking; `nil` without one, or while it waits for the
    /// user or the preferences are not known.
    private func allowedFullSetup(of project: ToolProject, preferences: (URL) async -> ProjectPreferences?) async
        -> String?
    {
        guard let preferences = await preferences(project.root) else { return nil }
        let settings = await maker.settings(of: project.root, preferences: preferences)
        guard let full = settings.fullSetup,
            WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences).runsWithoutAsking
        else { return nil }
        return WorkspaceSettingsWords.summary(of: full)
    }
}
