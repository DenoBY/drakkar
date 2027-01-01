import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol WorkspaceAddressesEngine: ToolProjectEngine {
    nonisolated var adapters: HostAgentAdapters { get }
    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func sessionOfOpenTab(_ agentID: String) -> AgentSession?
}

extension HostEngine: WorkspaceAddressesEngine {}

/// The folders behind the ids a client names: only those of the machine's projects and of its agents' panes.
struct WorkspaceAddresses: Sendable {
    let projects: EngineProjects
    let places: AgentPlaces
    let engine: EngineReach<any WorkspaceAddressesEngine>

    struct Found: Sendable {
        var project: ToolProject
        var workspace: ToolWorkspace
    }

    func find(_ address: WorkspaceAddress) async throws(HostError) -> Found {
        let found =
            switch address {
            case .main(let id): try await main(of: id)
            case .workspace(let project, let id): try await workspace(id, of: project)
            case .agent(let agentID): try await workspace(ofAgent: agentID)
            case .agentWorktree(let project, let id): try await agentWorktree(id, of: project)
            }
        guard DiskFiles.kind(of: found.workspace.path) == .folder else { throw .notFound }
        return found
    }

    func read(_ id: ProjectID) async throws(HostError) -> ToolProject {
        let project = try await projects.project(id)
        let root = PathKey.plain(project.path)
        return await read(AgentWorkspace(project: root, folder: root, projectName: project.name), on: try engine())
    }

    func read(_ place: AgentWorkspace) async throws(HostError) -> ToolProject {
        var place = place
        if place.projectName == nil { place.projectName = await projects.name(ofProjectAt: place.project) }
        return await read(place, on: try engine())
    }

    private func main(of id: ProjectID) async throws(HostError) -> Found {
        let project = try await read(id)
        return Found(project: project, workspace: project.main)
    }

    private func workspace(_ id: UUID, of projectID: ProjectID) async throws(HostError) -> Found {
        let project = try await read(projectID)
        guard let workspace = project.workspaces.first(where: { $0.id == id }) else { throw .notFound }
        return Found(project: project, workspace: workspace)
    }

    private func workspace(ofAgent agentID: String) async throws(HostError) -> Found {
        guard let place = places.workspace(of: agentID) else { throw .notFound }
        let project = try await read(place)
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        return Found(project: project, workspace: project.workspace(holding: folder))
    }

    private func agentWorktree(_ id: String, of projectID: ProjectID) async throws(HostError) -> Found {
        let project = try await read(projectID)
        guard let copy = project.agentWorktrees.first(where: { AgentWorktrees.id(ofRow: $0.path) == id }),
            copy.entry?.marker?.groupID == nil
        else { throw .notFound }
        return Found(project: project, workspace: copy)
    }

    private func read(_ place: AgentWorkspace, on engine: some WorkspaceAddressesEngine) async -> ToolProject {
        await engine.isolated { engine in
            var project = await ToolProject.read(of: place, listsUnlaidOut: true, on: engine)
            let preferences = await engine.preferences.entry(for: project.root)
            let open = placedAgents(ofProjectAt: project.root, on: engine)
            for entry in project.others.compactMap(\.entry) {
                let path = entry.worktree.path
                let key = PathKey.normalized(path)
                let maker = preferences.maker(ofUnmarkedAt: path)
                project.shownAsCopies[key] = maker.flatMap {
                    entry.shownAsCopy(of: $0, among: open, in: engine.adapters.registry)
                }
                project.agentOfWorktree[key] = (entry.marker?.requester ?? maker)?.holder(among: open.map(\.agent))
            }
            return project
        }
    }

    private func placedAgents(ofProjectAt root: URL, on engine: isolated some WorkspaceAddressesEngine)
        -> [PlacedAgent]
    {
        let key = PathKey.normalized(root)
        return places.all().compactMap { pane, place in
            guard PathKey.normalized(place.project) == key else { return nil }
            let (entry, tab) = (engine.turnEntry(of: pane), engine.sessionOfOpenTab(pane))
            guard let kind = entry?.kind ?? tab?.agent else { return nil }
            let agent = OpenAgent(
                pane: pane,
                session: entry?.turn.sessionID ?? tab?.id,
                hasExited: entry?.turn.exit != nil
            )
            let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
            return PlacedAgent(agent, kind: kind, workspace: folder)
        }
    }
}

extension ToolWorkspace {
    /// The id clients know it by; `nil` for the main checkout and a worktree Drakkar did not make.
    var id: UUID? { group?.id ?? entry?.marker?.id }
}

extension ProjectWorkspace {
    init(_ workspace: ToolWorkspace, of project: ToolProject) {
        self.init(
            id: workspace.id,
            folder: workspace.path,
            name: workspace.isMain ? workspace.branch ?? project.name : workspace.name,
            branch: workspace.branch
        )
    }
}
