import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The worktrees of a machine's repositories and its processes: the inventory, Forget, what keeps a worktree busy
/// and what agents left running, all of them the `workspace.*` calls its host answers.
///
/// A host that cannot be asked lists nothing and forgets nothing: its error comes back. It tells no reason a worktree
/// is busy and finds nothing left running, for what would remove a worktree is refused there all the same, and it
/// counts every process it was asked of as still running.
package struct HostWorktrees: WorktreeInventory, WorktreeOccupancy, LeftBehindProcesses {
    private let maker: HostWorkspaceMaker

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        maker = HostWorkspaceMaker(client: client)
    }

    package func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory
    {
        let call = WorkspaceCall.inventory(
            repository: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot
        )
        return try await streamed(call, as: Inventory.self)
    }

    /// The project's workspaces from `workspace.list`; a host that does not know the project, such as one started
    /// again since `workspace.layout` gave `layout`, is told the layout first.
    package func workspaces(of project: URL, layout: WorktreeLayout) async throws -> Inventory {
        try await list(of: project, layout: layout).inventory
    }

    /// The project's list from `workspace.list`, with how far the work of the workspaces its agents created is, as
    /// ``workspaces(of:layout:)`` reads it.
    package func list(of project: URL, layout: WorktreeLayout) async throws -> WorkspaceList {
        do {
            return try await streamed(.list(project: project), as: WorkspaceList.self)
        } catch HostError.refused(let reason) where reason == .notLaidOut {
            _ = try await maker.layout(
                for: project,
                root: layout.root,
                inRepositoryFolder: layout.inRepositoryFolder,
                isRepository: true
            )
            return try await streamed(.list(project: project), as: WorkspaceList.self)
        }
    }

    /// Lets go of the project on the host.
    ///
    /// The host stops following it once no client follows it; a host out of reach stopped with the connection.
    package func unfollow(_ project: URL) async {
        let _: Empty? = try? await maker.value(.unfollow(project: project))
    }

    private func streamed<Value: Decodable>(_ call: WorkspaceCall, as type: Value.Type) async throws -> Value {
        let client = maker.client
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<WorkspaceCall, StreamedAnswer>(call.method, changesState: call.changesState),
                call
            )
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }

    package func forgetEntry(gitdir: URL) async throws {
        let forgotten: ForgottenEntry = try await maker.value(.forgetEntry(gitdir: gitdir))
        if let refusal = forgotten.refusal { throw refusal }
    }

    package func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        guard let busy: [BusyWorktree] = try? await maker.value(.busy(worktrees: worktrees, own: own)) else {
            return Dictionary(worktrees.map { ($0.worktree.path, [BusyReason.unchecked]) }) { first, _ in first }
        }
        var reasons = Dictionary(worktrees.map { ($0.worktree.path, [BusyReason]()) }) { first, _ in first }
        for entry in busy { reasons[entry.worktree] = entry.reasons }
        return reasons
    }

    package func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        guard !pids.isEmpty else { return [] }
        guard let running: [Int32] = try? await maker.value(.runningProcesses(pids: pids.sorted())) else { return pids }
        return Set(running)
    }

    package func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async
        -> Set<Int32>
    {
        guard !pids.isEmpty, !values.isEmpty else { return [] }
        let call = WorkspaceCall.markedProcesses(pids: pids.sorted(), variable: variable, values: values.sorted())
        let marked: [Int32] = (try? await maker.value(call)) ?? []
        return Set(marked)
    }

    package func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        guard !pids.isEmpty, !values.isEmpty else { return [] }
        let call = WorkspaceCall.stopProcesses(pids: pids.sorted(), variable: variable, values: values.sorted())
        guard let running: [Int32] = try? await maker.value(call) else { return pids }
        return Set(running)
    }
}
