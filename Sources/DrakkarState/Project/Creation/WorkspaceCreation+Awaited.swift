import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceCreation {
    var awaitedAgents: [AwaitedAgentRecord] {
        let held = agentTasks.values.map { task in
            AwaitedAgentRecord(
                workspace: task.workspace.path,
                agent: task.agent,
                model: task.model,
                prompt: task.prompt,
                title: task.title,
                device: task.device
            )
        }
        return (pending.compactMap(\.awaited) + held + awaitedToRestore).sorted {
            $0.workspace.path(percentEncoded: false) < $1.workspace.path(percentEncoded: false)
        }
    }

    func noteAdded(
        at folder: URL,
        workspaceID: UUID?,
        of id: PendingWorkspace.ID,
        for request: NewWorkspaceRequest
    ) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].addedFolder = folder
        pending[index].workspaceID = workspaceID
        guard request.startsWithTask, request.agent.isAgent, let task = request.task else { return }
        pending[index].awaited = AwaitedAgentRecord(
            workspace: folder,
            agent: request.agent,
            model: request.model,
            prompt: task,
            title: request.branchName ?? pending[index].name,
            device: request.device
        )
        app?.scheduleSave()
    }

    func restore(_ awaited: [AwaitedAgentRecord]) {
        guard !awaited.isEmpty else { return }
        awaitedToRestore = awaited
        holdRestored()
    }

    func holdRestored() {
        guard !awaitedToRestore.isEmpty, holdingRestored == nil, placeAnswers else { return }
        holdingRestored = Task { [weak self, services] in
            // How the setups ended is in the log, which may still be on its way.
            await services.workspaceRuns.saved()
            for record in self?.awaitedToRestore ?? [] {
                let isFolder = await services.files.isFolder(record.workspace)
                await self?.hold(record, isFolder: isFolder)
            }
            self?.holdingRestored = nil
            self?.holdThoseListedMeanwhile()
        }
    }

    private var placeAnswers: Bool { !model.isServerPlace || delegate?.isPlaceLive == true }

    private func holdThoseListedMeanwhile() {
        if awaitedToRestore.contains(where: { listedWorkspace(at: $0.workspace) != nil }) { holdRestored() }
    }

    private func listedWorkspace(at folder: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(folder)
        return model.workspaces.first { PathKey.normalized($0.path) == key }
    }

    private func isKnownGone(_ folder: URL, isFolder: Bool?) -> Bool {
        guard isFolder == false, watch.copiesWereListed, watch.entry(at: folder) == nil else { return false }
        let key = PathKey.normalized(folder)
        return !groups.workspaceGroups.contains { PathKey.normalized($0.folder) == key }
    }

    private func hold(_ record: AwaitedAgentRecord, isFolder: Bool?) async {
        guard placeAnswers else { return }
        let key = PathKey.normalized(record.workspace)
        let workspace = listedWorkspace(at: record.workspace)
        guard workspace != nil || isKnownGone(record.workspace, isFolder: isFolder) else { return }
        awaitedToRestore.removeAll { $0 == record }
        guard let workspace, agentTasks[key] == nil,
            !model.tabs(for: workspace).flatMap(\.orderedPanes).contains(where: \.kind.isAgent)
        else { return }
        agentTasks[key] = AgentTask(
            agent: record.agent,
            prompt: record.prompt,
            model: record.model,
            title: record.title,
            device: record.device,
            workspace: workspace
        )
        await setups.holdAgent(record.agent, of: workspace)
    }
}
