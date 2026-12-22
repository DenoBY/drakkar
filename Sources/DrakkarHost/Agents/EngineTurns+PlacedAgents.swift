import DrakkarModel
import DrakkarProtocol

extension EngineTurns {
    /// The statuses of the agents placed in the folders at the normalized paths `folders` that work or wait, the pane
    /// `besides` left out.
    func busyStatuses(in folders: Set<String>, besides: String?) -> [AgentStatus] {
        places.all().compactMap { agentID, workspace -> AgentStatus? in
            guard agentID != besides, folders.contains(PathKey.normalized(workspace.folder)),
                let entry = kept[agentID], entry.isAgentPane, entry.turn.displayStatus.isBusy
            else { return nil }
            return entry.turn.displayStatus
        }
    }

    /// True when every pane placed in the folders `keys` is an agent's that neither works nor waits.
    ///
    /// It is what the engine knows of the tabs of clients that are not there. A shell may run anything, so one keeps
    /// the folder.
    func onlyIdleAgentsPlaced(in keys: Set<String>) -> Bool {
        places.all().allSatisfy { agentID, workspace in
            guard keys.contains(PathKey.normalized(workspace.folder)) else { return true }
            guard let entry = kept[agentID], entry.isAgentPane else { return false }
            return !entry.turn.displayStatus.isBusy
        }
    }

    /// The normalized paths of the folders panes are placed in.
    private func placedFolders() -> Set<String> {
        Set(places.all().values.map { PathKey.normalized($0.folder) })
    }

    /// What the engine's Delete reads of the agents.
    func deleteAgents(on engine: isolated some TurnsEngine) -> WorkspaceDeleter.Agents {
        WorkspaceDeleter.Agents(
            busy: { [weak engine] folders, besides in
                await engine?.isolated { $0.turns.busyStatuses(in: folders, besides: besides) } ?? []
            },
            tabFolders: { [weak engine] in await engine?.isolated { $0.turns.placedFolders() } ?? [] }
        )
    }

    /// What the engine's Merge reads of the agents.
    func mergeAgents(on engine: isolated some TurnsEngine) -> WorkspaceMerger.Agents {
        WorkspaceMerger.Agents(
            busy: { [weak engine] folders, besides in
                await engine?.isolated { $0.turns.busyStatuses(in: folders, besides: besides) } ?? []
            }
        )
    }
}
