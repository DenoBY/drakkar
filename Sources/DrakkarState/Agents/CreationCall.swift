import DrakkarCore
import Foundation

/// One `create_workspaces` call: how far each of its tasks has got.
///
/// The call is answered once every task's worktree is added or its creation ended; the creations go on
/// in the project after that. The broker keeps the call for a while, so the same call repeated gets
/// these workspaces instead of new ones.
@MainActor
final class CreationCall {
    /// What makes two calls the same: the agent that asks, from the same workspace, the same tasks.
    struct Key: Hashable {
        let agentID: String
        let parent: ObjectIdentifier
        let requests: [ChildWorkspaceRequest]
    }

    /// How far one task has got.
    enum State {
        /// Its worktree is added; files are copied and the setup runs.
        case added(AddedChildWorkspace)
        case finished(ChildWorkspaceResult)

        /// True when a workspace exists for the task.
        var isMade: Bool {
            switch self {
            case .added: true
            case .finished(let result): (try? result.get()) != nil
            }
        }

        /// True while the task's workspace is still being prepared.
        var isInProgress: Bool {
            if case .added = self { return true }
            return false
        }
    }

    let count: Int
    /// The line about the uncommitted changes the new workspaces leave behind, `nil` for none.
    var leftBehind: String?
    /// When every creation of the call ended, `nil` while one runs.
    private(set) var endedAt: ContinuousClock.Instant?
    private var known: [Int: State] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(count: Int) {
        self.count = count
    }

    /// Each task's state in the order given; a task not heard of yet counts as not made.
    var states: [State] {
        (0..<count).map { known[$0] ?? .finished(.failure(.creation(.unavailable("The workspace was not created.")))) }
    }

    /// Starts the creations; they go on after the call is answered, until each ends.
    func start(project: ProjectStore, parent: WorkspaceModel, requests: [ChildWorkspaceRequest], asker: TabModel?) {
        let observer = ChildCreationObserver(
            added: { [weak self] index, child in self?.note(index, .added(child)) },
            finished: { [weak self] index, result in self?.note(index, .finished(result)) }
        )
        // Unstructured: the creations must outlive the MCP request, which is answered once they are added.
        Task { [weak self] in
            let results = await project.newChildWorkspaces(
                parent: parent,
                requests: requests,
                asker: asker,
                observer: observer
            )
            self?.end(results)
        }
    }

    /// Returns once every task's worktree is added or its creation ended.
    func answer() async {
        guard !isAnswered else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private var isAnswered: Bool {
        endedAt != nil || known.count == count
    }

    private func note(_ index: Int, _ state: State) {
        guard (0..<count).contains(index) else { return }
        // A report of the add may arrive after the end; it never takes the end back.
        if case .added = state, case .finished = known[index] { return }
        known[index] = state
        resumeIfAnswered()
    }

    private func end(_ results: [ChildWorkspaceResult]) {
        for (index, result) in results.enumerated() where index < count {
            known[index] = .finished(result)
        }
        endedAt = .now
        resumeIfAnswered()
    }

    private func resumeIfAnswered() {
        guard isAnswered else { return }
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}
