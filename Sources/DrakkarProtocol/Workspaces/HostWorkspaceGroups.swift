import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspaces of several repositories of a machine: `workspace.groups.*` on its host, record by record.
///
/// Changes go out in the order they were made, `delay` after the first; one the host has not confirmed is laid over
/// what is read (``StoreChanges``).
package struct HostWorkspaceGroups: Sendable {
    /// The method whose events tell of these records.
    private static let changeMethod = WorkspaceCall.groupsChange(change: WorkspaceGroupsChange(put: [])).method

    private let outbox: ChangeOutbox<UUID, WorkspaceGroup?>
    private let sent: StoreChanges<WorkspaceCall, Empty>

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .zero, failed: @escaping CallFailure = { _, _ in }) {
        let sent = StoreChanges<WorkspaceCall, Empty>(client: client, method: \.method, failed: failed)
        self.sent = sent
        outbox = ChangeOutbox(delay: delay) { id, _, latest in
            let change =
                latest.map { WorkspaceGroupsChange(put: [$0]) } ?? WorkspaceGroupsChange(removed: [id])
            await sent.send(.groupsChange(change: change), key: id.uuidString)
        }
    }

    /// The workspaces the host keeps, with the changes it has not confirmed laid over them; `nil` when they could
    /// not be read.
    package func load() async -> [WorkspaceGroup]? {
        await outbox.flush()
        await sent.sendUnconfirmed()
        let call = WorkspaceCall.groupsLoad
        guard var groups = await sent.load(call, call.method, as: [WorkspaceGroup].self) else { return nil }
        for case .groupsChange(let change) in sent.unconfirmed(of: nil) {
            groups = change.applied(to: groups)
        }
        return groups
    }

    /// Keeps `group` in place of the record with its id, or after the rest.
    package func keep(_ group: WorkspaceGroup) {
        outbox.keep(group, key: group.id, previous: nil)
    }

    /// Drops the record `id`.
    package func forget(_ id: UUID) {
        outbox.keep(nil, key: id, previous: nil)
    }

    /// Sends what waits and returns once every change made before is sent.
    package func flush() async {
        await outbox.flush()
    }

    /// The changes another client made, record by record; `nil` when any may have changed, as when the following
    /// starts.
    package func changes() -> AsyncStream<UUID?> {
        // The topic's other events tell of projects' settings and workspaces, not of these records.
        let keys = sent.changes(of: .workspaces) { event in
            guard case .changed(_, Self.changeMethod, _) = event.body else { return nil }
            return event.key
        }
        return AsyncStream { continuation in
            let task = Task {
                for await key in keys {
                    continuation.yield(key.flatMap(UUID.init(uuidString:)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
