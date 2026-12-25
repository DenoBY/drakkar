import Synchronization

/// The panes whose old session was told that its flow checks no longer run, since the host started.
final class RetiredFlowCheckNotices: Sendable {
    static let text = "Drakkar was updated: restart the session to get flow checks."

    private let told = Mutex<Set<String>>([])

    func isFirst(ofPane pane: String) -> Bool {
        told.withLock { $0.insert(pane).inserted }
    }
}
