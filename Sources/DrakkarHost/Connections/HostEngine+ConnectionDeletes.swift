import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The deletes of the user's Mac's connections whose Undo still works: the connection is out of the files, its values
/// stay until the window ends, its name is taken again or its Undo fails.
struct EngineConnectionDeletes {
    /// A deleted connection whose Undo works.
    struct Pending {
        var removed: RemovedConnection
        var until: Date
        /// Tells this deletion's end of the window from a later one's of the same name.
        var id: UUID
    }

    /// How long the Undo of a delete works.
    let window: Duration
    /// The deletions whose Undo works, by name.
    var pending: [String: Pending] = [:]
    /// The erasures of deleted connections' values under way, by name, each with why it failed: a new connection of
    /// that name waits for its end, so no value set for it goes with them.
    var erasures: [String: Task<ConnectionsBookError?, Never>] = [:]
    /// What the connections' file held when the topic last told a change: one that differs was made besides the
    /// engine.
    var file: Data?

    init(window: Duration) {
        self.window = window
    }
}

// The Undo of deleted connections on the user's Mac, for every client and the agents alike: the `connectionBook` topic
// tells each delete with the end of its Undo, which a notice offers, and each end.
extension HostEngine {
    /// Puts back, at the start, the values of renames a crash stopped halfway, then erases the values no connection
    /// names: a delete's whose Undo outlived the last launch.
    nonisolated func removeLeftConnectionValues() {
        guard let edits = connectionEdits else { return }
        background.run {
            await edits.recoverMoves()
            await edits.removeLeftValues()
        }
    }

    /// Tells the subscribers of `connectionBook` of each change of the connections' file that agents and editors make
    /// besides the engine.
    nonisolated func followConnectionsFile(watcher: (any FolderWatcher)?) {
        guard let file = connections?.connectionsFile, let watcher else { return }
        let changes = watcher.changes(under: file.deletingLastPathComponent(), latency: Self.connectionCallsLatency)
        background.follow { [weak self] in
            await self?.noteConnectionsFile()
            for await events in changes
            where events.contains(where: { $0.touches(file) }) {
                guard let self else { return }
                await connectionsFileChanged()
            }
        }
    }

    /// Tells a change of the connections' file that the engine did not tell yet.
    private func connectionsFileChanged() {
        guard readConnectionsFile() != connectionNews.deletes.file else { return }
        tellConnectionsChanged(renames: [], origin: nil)
    }

    /// Takes what the connections' file holds now as told.
    private func noteConnectionsFile() {
        connectionNews.deletes.file = readConnectionsFile()
    }

    private func readConnectionsFile() -> Data? {
        connections?.connectionsFile.flatMap { try? Data(contentsOf: $0) }
    }

    /// Deletes a connection, keeping it and its values for an Undo until the window ends.
    ///
    /// The engine's stop ends the Undo without erasing them: the next start erases values no connection names.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - author: The agent that deletes it, `nil` for the user.
    ///   - origin: The connection of the client whose call deletes it, `nil` for an agent's.
    ///   - stillAsked: Refuses the delete once what asked for it is gone, checked again right before it.
    /// - Returns: When its Undo ends.
    /// - Throws: ``ConnectionsBookError``.
    @discardableResult
    func deleteConnection(
        _ name: String,
        by author: AgentChangeAuthor?,
        origin: String?,
        stillAsked: () throws(ConnectionsBookError) -> Void = {}
    ) async throws(ConnectionsBookError) -> Date {
        let edits = try changingConnections()
        await edits.removeLeftValues()
        if let failure = await endConnectionDeletion(of: name) {
            throw ConnectionsBookError.deletedValuesStayed(name, failure)
        }
        try stillAsked()
        let removed = try await edits.remove(name)
        let window = connectionNews.deletes.window
        let until = Date() + window.timeInterval
        let id = UUID()
        connectionNews.deletes.pending[name] = EngineConnectionDeletes.Pending(removed: removed, until: until, id: id)
        noteConnectionsFile()
        background.follow { [weak self] in
            try? await Task.sleep(for: window)
            // Stopped: the values wait for the next start.
            guard !Task.isCancelled else { return }
            await self?.undoWindowEnded(of: name, id: id)
        }
        publish(.connectionDeleted(ConnectionDeletion(until: Timestamp(until), by: author, origin: origin)), key: name)
        return until
    }

    /// Puts back a deleted connection whose Undo works: what was allowed runs again, what waited for Allow waits.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - origin: The connection of the client whose call puts it back.
    /// - Throws: ``ConnectionsBookError``; a name taken meanwhile ends the Undo, its values erased.
    func undoConnectionDelete(_ name: String, origin: String?) async throws(ConnectionsBookError) {
        let edits = try changingConnections()
        guard let pending = connectionNews.deletes.pending.removeValue(forKey: name) else {
            throw ConnectionsBookError("The Undo of \(name) is over.")
        }
        do throws(ConnectionsBookError) {
            try await edits.restore(pending.removed)
        } catch {
            // The Undo is spent: values left under the name would go to the next connection given it.
            eraseValues(of: name)
            tellDeleteEnded(of: name, undone: false)
            if let failure = await endConnectionDeletion(of: name) {
                platform.log.error("A deleted connection's values stayed", error: failure)
            }
            throw error
        }
        tellDeleteEnded(of: name, undone: true)
    }

    /// Ends the deletion of `name` now, if its Undo works: the Undo goes and its values are erased; an erasure under
    /// way is waited for.
    ///
    /// A new connection of that name calls it before it is written, so it starts with none of those values.
    ///
    /// - Returns: Why the values stayed; `nil` when they are gone or there were none.
    func endConnectionDeletion(of name: String) async -> ConnectionsBookError? {
        if connectionNews.deletes.pending.removeValue(forKey: name) != nil {
            eraseValues(of: name)
            tellDeleteEnded(of: name, undone: false)
        }
        guard let erasure = connectionNews.deletes.erasures[name] else { return nil }
        let failure = await erasure.value
        if connectionNews.deletes.erasures[name] == erasure { connectionNews.deletes.erasures[name] = nil }
        return failure
    }

    /// Clears the names a change of the connections gives, ending their deletions first.
    var freeingDeletedNames: ConnectionNamesFreeing {
        { [weak self] names throws(ConnectionsBookError) in
            for name in names {
                if let failure = await self?.endConnectionDeletion(of: name) {
                    throw ConnectionsBookError.deletedValuesStayed(name, failure)
                }
            }
        }
    }

    /// The snapshot of `connectionBook`: the deletions whose Undo works.
    func connectionBookSnapshot() -> JSONValue {
        let deleting = connectionNews.deletes.pending.sorted { $0.key < $1.key }.map {
            ConnectionBookSnapshot.Deleting(name: $0.key, until: Timestamp($0.value.until))
        }
        return (try? JSONValue(encoding: ConnectionBookSnapshot(deleting: deleting))) ?? .null
    }

    /// Tells the subscribers of `connectionBook` that the connections changed, with the new names.
    func tellConnectionsChanged(renames: [ConnectionRename], origin: String?) {
        noteConnectionsFile()
        publish(.connectionsChanged(ConnectionBookChange(renames: renames, origin: origin)), key: "")
    }

    /// What changes the machine's connections.
    ///
    /// - Throws: ``ConnectionsBookError`` on a machine other than the user's Mac (``Role/editsConnections``).
    func changingConnections() throws(ConnectionsBookError) -> any ConnectionsBookEdits {
        guard let connectionEdits else { throw ConnectionsBookError(ConnectionToolRules.onlyOnTheMac) }
        return connectionEdits
    }

    private func undoWindowEnded(of name: String, id: UUID) async {
        guard connectionNews.deletes.pending[name]?.id == id else { return }
        if let failure = await endConnectionDeletion(of: name) {
            platform.log.error("A deleted connection's values stayed", error: failure)
        }
    }

    private func eraseValues(of name: String) {
        guard let edits = connectionEdits else { return }
        connectionNews.deletes.erasures[name] = background.run { [background] () -> ConnectionsBookError? in
            do throws(ConnectionsBookError) {
                try await edits.eraseValues(of: name, revoking: background)
                return nil
            } catch {
                return error
            }
        }
    }

    private func tellDeleteEnded(of name: String, undone: Bool) {
        noteConnectionsFile()
        publish(.connectionDeleteEnded(ConnectionDeleteEnd(undone: undone)), key: name)
    }
}
