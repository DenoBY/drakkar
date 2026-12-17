import Foundation

/// The children of one `create_workspaces` call the window makes: how far each has got.
///
/// The call is answered once every child's worktree is added or its creation ended; the creations go on
/// in the project after that.
@MainActor
final class CreationCall {
    /// How far one child has got.
    enum State {
        /// Its worktree is added; files are copied and the setup runs.
        case added(AddedChildWorkspace)
        case finished(ChildWorkspaceResult)
    }

    let count: Int
    private var ended = false
    private var known: [Int: State] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(count: Int) {
        self.count = count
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
            added: { [weak self] index, child in self?.note(index, .added(child)) },
            finished: { [weak self] index, result in self?.note(index, .finished(result)) }
        )
        // Unstructured: the creations must outlive the MCP request, which is answered once they are added.
        Task { [weak self] in
            let results = await project.newChildWorkspaces(
                parent: parent,
                requests: requests,
                checksAgentSetting: false,
                asker: asker,
                requester: requester,
                observer: observer
            )
            self?.end(results)
        }
    }

    /// Returns once every child's worktree is added or its creation ended.
    func answer() async {
        guard !isAnswered else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private var isAnswered: Bool {
        ended || known.count == count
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
        ended = true
        resumeIfAnswered()
    }

    private func resumeIfAnswered() {
        guard isAnswered else { return }
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}
