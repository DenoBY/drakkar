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
extension EngineConnections {
    /// Puts back, at the start, the values of renames a crash stopped halfway, then erases the values no connection
    /// names: a delete's whose Undo outlived the last launch.
    static func removeLeftValues(for engine: some ConnectionsEngine) {
        guard let edits = engine.connectionEdits else { return }
        engine.background.run {
            await edits.recoverMoves()
            await edits.removeLeftValues()
        }
    }

    /// Tells the subscribers of `connectionBook` of each change of the connections' file that agents and editors make
    /// besides the engine.
    static func followFile(for engine: some ConnectionsEngine, watcher: (any FolderWatcher)?) {
        guard let file = engine.connectionsBook?.connectionsFile, let watcher else { return }
        let changes = watcher.changes(under: file.deletingLastPathComponent(), latency: callsLatency)
        engine.background.follow { [weak engine] in
            await engine?.isolated { $0.connections.noteFile(on: $0) }
            for await events in changes
            where events.contains(where: { $0.touches(file) }) {
                guard let engine else { return }
                await engine.isolated { $0.connections.fileChanged(on: $0) }
            }
        }
    }

    /// Tells a change of the connections' file that the engine did not tell yet.
    private func fileChanged(on engine: isolated some ConnectionsEngine) {
        guard readFile(on: engine) != deletes.file else { return }
        tellChanged(ConnectionBookChange(), on: engine)
    }

    /// Takes what the connections' file holds now as told.
    private func noteFile(on engine: isolated some ConnectionsEngine) {
        deletes.file = readFile(on: engine)
    }

    private func readFile(on engine: isolated some ConnectionsEngine) -> Data? {
        engine.connectionsBook?.connectionsFile.flatMap { try? Data(contentsOf: $0) }
    }

    /// Deletes a connection, keeping it and its values for an Undo until the window ends.
    ///
    /// The engine's stop ends the Undo without erasing them: the next start erases values no connection names.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - author: The agent that deletes it, `nil` for the user.
    ///   - origin: The connection of the client whose call deletes it, `nil` for an agent's.
    ///   - shown: The agent's request the user answers with it, refused when it or the connection changed since.
    ///   - stillAsked: Refuses the delete once what asked for it is gone, checked again right before it.
    ///   - engine: The engine whose connections these are.
    /// - Returns: When its Undo ends.
    /// - Throws: ``ConnectionsBookError``.
    @discardableResult
    func delete(
        _ name: String,
        by author: AgentChangeAuthor?,
        origin: String?,
        answering shown: ShownConnectionRequest? = nil,
        stillAsked: () throws(ConnectionsBookError) -> Void = {},
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> Date {
        let edits = try changing(on: engine)
        await edits.removeLeftValues()
        if let failure = await endDeletion(of: name, on: engine) {
            throw ConnectionsBookError.deletedValuesStayed(name, failure)
        }
        try stillAsked()
        let removed = try await edits.remove(name, answering: shown)
        let window = deletes.window
        let until = Date() + window.timeInterval
        let id = UUID()
        deletes.pending[name] = EngineConnectionDeletes.Pending(removed: removed, until: until, id: id)
        noteFile(on: engine)
        engine.background.follow { [weak engine] in
            try? await Task.sleep(for: window)
            // Stopped: the values wait for the next start.
            guard !Task.isCancelled else { return }
            await engine?.isolated { await $0.connections.undoWindowEnded(of: name, id: id, on: $0) }
        }
        engine.publish(
            .connectionDeleted(ConnectionDeletion(until: Timestamp(until), by: author, origin: origin)),
            key: name
        )
        return until
    }

    /// Puts back a deleted connection whose Undo works: what was allowed runs again, what waited for Allow waits.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - origin: The connection of the client whose call puts it back.
    ///   - engine: The engine whose connections these are.
    /// - Throws: ``ConnectionsBookError``; a name taken meanwhile ends the Undo, its values erased.
    func undoDelete(_ name: String, origin: String?, on engine: isolated some ConnectionsEngine)
        async throws(ConnectionsBookError)
    {
        let edits = try changing(on: engine)
        guard let pending = deletes.pending.removeValue(forKey: name) else {
            throw ConnectionsBookError("The Undo of \(name) is over.")
        }
        do throws(ConnectionsBookError) {
            try await edits.restore(pending.removed)
        } catch {
            // The Undo is spent: values left under the name would go to the next connection given it.
            eraseValues(of: name, on: engine)
            tellDeleteEnded(of: name, undone: false, on: engine)
            if let failure = await endDeletion(of: name, on: engine) {
                engine.log.error("A deleted connection's values stayed", error: failure)
            }
            throw error
        }
        tellDeleteEnded(of: name, undone: true, on: engine)
    }

    /// Ends the deletion of `name` now, if its Undo works: the Undo goes and its values are erased; an erasure under
    /// way is waited for.
    ///
    /// A new connection of that name calls it before it is written, so it starts with none of those values.
    ///
    /// - Returns: Why the values stayed; `nil` when they are gone or there were none.
    func endDeletion(of name: String, on engine: isolated some ConnectionsEngine) async -> ConnectionsBookError? {
        if deletes.pending.removeValue(forKey: name) != nil {
            eraseValues(of: name, on: engine)
            tellDeleteEnded(of: name, undone: false, on: engine)
        }
        guard let erasure = deletes.erasures[name] else { return nil }
        let failure = await erasure.value
        if deletes.erasures[name] == erasure { deletes.erasures[name] = nil }
        return failure
    }

    /// Clears the names a change of the connections gives, ending their deletions first.
    func freeingDeletedNames(on engine: isolated some ConnectionsEngine) -> ConnectionNamesFreeing {
        { [weak engine] names throws(ConnectionsBookError) in
            for name in names {
                let failure = await engine?.isolated { await $0.connections.endDeletion(of: name, on: $0) }
                if let failure {
                    throw ConnectionsBookError.deletedValuesStayed(name, failure)
                }
            }
        }
    }

    /// The snapshot of `connectionBook`: the deletions whose Undo works.
    var bookSnapshot: JSONValue {
        let deleting = deletes.pending.sorted { $0.key < $1.key }.map {
            ConnectionBookSnapshot.Deleting(name: $0.key, until: Timestamp($0.value.until))
        }
        return (try? JSONValue(encoding: ConnectionBookSnapshot(deleting: deleting))) ?? .null
    }

    func tellChanged(_ change: ConnectionBookChange, on engine: isolated some ConnectionsEngine) {
        noteFile(on: engine)
        engine.publish(.connectionsChanged(change), key: "")
    }

    /// What changes the machine's connections.
    ///
    /// - Throws: ``ConnectionsBookError`` on a machine other than the user's Mac (``HostEngine/connectionEdits``).
    func changing(on engine: isolated some ConnectionsEngine) throws(ConnectionsBookError) -> any ConnectionsBookEdits {
        guard let edits = engine.connectionEdits else { throw ConnectionsBookError(ConnectionToolRules.onlyOnTheMac) }
        return edits
    }

    private func undoWindowEnded(of name: String, id: UUID, on engine: isolated some ConnectionsEngine) async {
        guard deletes.pending[name]?.id == id else { return }
        if let failure = await endDeletion(of: name, on: engine) {
            engine.log.error("A deleted connection's values stayed", error: failure)
        }
    }

    private func eraseValues(of name: String, on engine: isolated some ConnectionsEngine) {
        guard let edits = engine.connectionEdits else { return }
        deletes.erasures[name] = engine.background.run { [background = engine.background] () -> ConnectionsBookError? in
            do throws(ConnectionsBookError) {
                try await edits.eraseValues(of: name, revoking: background)
                return nil
            } catch {
                return error
            }
        }
    }

    private func tellDeleteEnded(of name: String, undone: Bool, on engine: isolated some ConnectionsEngine) {
        noteFile(on: engine)
        engine.publish(.connectionDeleteEnded(ConnectionDeleteEnd(undone: undone)), key: name)
    }
}
