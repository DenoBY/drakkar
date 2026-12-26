import DrakkarModel
import Foundation

/// The children of one `create_workspaces` call the window makes: how far each has got.
///
/// The call is answered once every child's worktree is added or its creation ended; the creations go on
/// in the project after that, and a child reported added whose creation fails after is told to `failedLate`.
@MainActor
final class CreationCall {
    /// How far one child has got.
    enum State {
        /// Its worktree is added; files are copied and the setup runs.
        case added(AddedChildWorkspace)
        case finished(ChildWorkspaceResult)
    }

    let count: Int
    /// Hears of the folder of a child reported added whose creation failed after, and why.
    private let failedLate: (URL, String) -> Void
    private var ended = false
    private var reported = false
    private var known: [Int: State] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(count: Int, failedLate: @escaping (URL, String) -> Void) {
        self.count = count
        self.failedLate = failedLate
    }

    /// Each child's state in the order given; a child not heard of yet counts as not made.
    var states: [State] {
        (0..<count).map { known[$0] ?? .finished(.failure(.creation(.unavailable("The workspace was not created.")))) }
    }

    /// Starts the creations, which the host checked; they go on after the call is answered, until each ends.
    func start(
        project: ProjectStore,
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        asker: TabModel?,
        requester: AgentRequester
    ) {
        let observer = ChildCreationObserver(
            added: { [weak self] index, child in
                self?.note(index, .added(AddedChildWorkspace(project: project, child: child)))
            },
            finished: { [weak self] index, result in self?.note(index, .finished(result)) }
        )
        // Unstructured: the creations must outlive the MCP request, which is answered once they are added. It holds
        // the call until they end, for a failure after the report.
        Task {
            let results = await project.creations.newChildWorkspaces(
                parent: parent,
                requests: requests,
                checksAgentSetting: false,
                asker: asker,
                requester: requester,
                observer: observer
            )
            self.end(results)
        }
    }

    /// Returns each child's state in the order given once every child's worktree is added or its creation ended.
    func report() async -> [State] {
        if !isAnswered { await withCheckedContinuation { waiters.append($0) } }
        reported = true
        return states
    }

    private var isAnswered: Bool {
        ended || known.count == count
    }

    private func note(_ index: Int, _ state: State) {
        guard (0..<count).contains(index) else { return }
        // A report of the add may arrive after the end; it never takes the end back.
        if case .added = state, case .finished = known[index] { return }
        tellIfLate(index, state)
        known[index] = state
        resumeIfAnswered()
    }

    private func end(_ results: [ChildWorkspaceResult]) {
        for (index, result) in results.enumerated() where index < count {
            tellIfLate(index, .finished(result))
            known[index] = .finished(result)
        }
        ended = true
        resumeIfAnswered()
    }

    /// Tells `failedLate` of the child at `index` when `state` is the failure of one reported added.
    private func tellIfLate(_ index: Int, _ state: State) {
        guard reported, case .added(let child) = known[index], case .finished(.failure(let failure)) = state else {
            return
        }
        failedLate(child.path, failure.messageAfterAdd(at: child.path))
    }

    private func resumeIfAnswered() {
        guard isAnswered else { return }
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}
