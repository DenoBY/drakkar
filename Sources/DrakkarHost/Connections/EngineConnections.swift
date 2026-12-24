import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `connectionBook.*` group: Settings › Connections of the user's Mac reading and changing its connections through
/// the engine, which only an engine whose book changes them serves.
struct ConnectionBookService: CallService {
    let engine: EngineReach<any ConnectionBookEngine>

    var group: String { "connectionBook" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ConnectionBookCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        let engine = try self.engine()
        do throws(ConnectionsBookError) {
            return try await engine.answerConnectionBook(request, origin: call.origin)
        } catch {
            throw HostError.connections(error)
        }
    }
}

/// Values a form wrote before its save, kept until the client commits or takes them back.
struct EngineConnectionStagings {
    enum Staged: Sendable {
        /// Connections to add, their values written.
        case additions([Connection])
        /// An SSH connection's settings with a new key, the key's values written and what they had kept.
        case key(connection: Connection, replacing: Connection?, before: SecretValuesBefore)
    }

    var staged: [UUID: Staged] = [:]
}

/// What the engine keeps of the machine's connections between their changes, and what it does with them: the deletes
/// whose Undo works, the values forms wrote before their save and what the clients were last told.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EngineConnections {
    /// The deleted connections whose Undo works.
    var deletes: EngineConnectionDeletes
    /// The values forms of Settings › Connections wrote before their save.
    private(set) var stagings = EngineConnectionStagings()
    /// The last call of each connection as the clients were last told it.
    var toldCalls: [String: ConnectionCallRecord] = [:]
    /// The server's sign-ins as the clients were last told them, by connection.
    var toldSignIns: [String: ConnectionSignInState] = [:]

    /// - Parameter undoWindow: How long the Undo of a delete works.
    init(undoWindow: Duration) {
        deletes = EngineConnectionDeletes(window: undoWindow)
    }

    /// The services of the machine's connections: on a server `connection.*` of the copy of the Mac's, which the Mac's
    /// sync changes; on the user's Mac `connectionBook.*` of its book, which Settings › Connections changes.
    static func services(
        for role: HostEngine.Role,
        replica: ConnectionStore?,
        processes: any ProcessRunner,
        link: EngineLink
    ) -> [any CallService] {
        switch role {
        case .server:
            replica.map { [ConnectionService(store: $0, processes: processes, engine: link.narrowed { $0 })] } ?? []
        case .userMac: [ConnectionBookService(engine: link.narrowed { $0 })]
        case .scheduler: []
        }
    }
}

// What Settings › Connections does through the engine: every change of the files and of Keychain goes through the
// book; no answer carries a value.
extension EngineConnections {
    /// Answers a call of `connectionBook.*`.
    ///
    /// - Parameters:
    ///   - call: The call.
    ///   - origin: The connection of the client that made it, which the events it causes name.
    ///   - engine: The engine whose connections these are.
    /// - Returns: How to answer it.
    /// - Throws: ``ConnectionsBookError`` with why the book refused.
    func answer(_ call: ConnectionBookCall, origin: String, on engine: isolated some ConnectionsEngine)
        async throws(ConnectionsBookError) -> CallReply
    {
        let edits = try changing(on: engine)
        switch call {
        case .view:
            return .streamed(try await engine.connectionsBook?.snapshot() ?? ConnectionsSnapshot())
        case .secretsSet(let secrets):
            return .value(await engine.connectionsBook?.secretsSet(of: secrets) ?? [:])
        case .noteCalls(let calls, let machine):
            let kept = await edits.noteCalls(calls, madeOn: machine)
            // Told at once: a call noted again later may be the same as one told before these.
            tellCalls(on: engine)
            return .value(kept)
        case .rename, .addFolder, .renameFolder, .deleteFolder, .file, .move:
            return .value(try await relocate(call, edits: edits, origin: origin, on: engine))
        case .stageAdditions, .stageKey, .commit, .takeBack, .importConnection:
            return try await answerValues(call, edits: edits, origin: origin, on: engine)
        case .allowRequest, .declineRequest:
            return .value(try await answerRequest(call, edits: edits, origin: origin, on: engine))
        case .save, .allow, .bind, .delete, .undoDelete, .setValues:
            return try await answerChange(call, edits: edits, origin: origin, on: engine)
        }
    }

    /// Answers a call that changes the files or the values in place.
    private func answerChange(
        _ call: ConnectionBookCall,
        edits: any ConnectionsBookEdits,
        origin: String,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> CallReply {
        switch call {
        case .save(let connection, let shown):
            if shown == nil { try await freeingDeletedNames(on: engine)([connection.name]) }
            let result = try await edits.save(connection, replacing: shown)
            tellChanged(ConnectionBookChange(origin: origin), on: engine)
            return .value(result)
        case .allow(let name, let shown):
            try await edits.allow(name, shown: shown)
            tellChanged(ConnectionBookChange(origin: origin), on: engine)
        case .bind(let target, let binding):
            switch target {
            case .connection(let name): try await edits.bind(connection: name, to: binding)
            case .folder(let name): try await edits.bind(folder: name, to: binding)
            }
            tellChanged(ConnectionBookChange(origin: origin), on: engine)
        case .delete(let name):
            let until = try await delete(name, by: nil, origin: origin, on: engine)
            return .value(ConnectionDeletion(until: Timestamp(until), by: nil, origin: origin))
        case .undoDelete(let name):
            try await undoDelete(name, origin: origin, on: engine)
        case .setValues(let connection, let values):
            try await edits.setValues(values, in: connection)
        default:
            break
        }
        return .value(Empty())
    }

    private func answerRequest(
        _ call: ConnectionBookCall,
        edits: any ConnectionsBookEdits,
        origin: String,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> ConnectionDeletion? {
        let answered: ShownConnectionRequest
        switch call {
        case .allowRequest(let shown, let users):
            answered = shown
            guard shown.request.change.kind == .delete else {
                try await edits.allowRequest(shown)
                tellChanged(ConnectionBookChange(origin: origin), on: engine)
                return nil
            }
            try ConnectionToolRules.checkUnusedToAllow(shown.entry.name, users: users)
        case .declineRequest(let shown):
            answered = shown
            guard shown.request.change.isAddition, shown.entry.allowed == nil else {
                try await edits.declineRequest(shown)
                tellChanged(ConnectionBookChange(origin: origin), on: engine)
                return nil
            }
        default: return nil
        }
        let until = try await delete(answered.entry.name, by: nil, origin: origin, answering: answered, on: engine)
        return ConnectionDeletion(until: Timestamp(until), by: nil, origin: origin)
    }

    /// Runs a change that gives connections new names and tells it with them.
    private func relocate(
        _ call: ConnectionBookCall,
        edits: any ConnectionsBookEdits,
        origin: String,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> [ConnectionRename] {
        // Values the start erases would go with a name that moves before it ends.
        await edits.removeLeftValues()
        let freeing = freeingDeletedNames(on: engine)
        let renames: [ConnectionRename]
        switch call {
        case .rename(let name, let newName): renames = try await edits.rename(name, to: newName, freeing: freeing)
        case .addFolder(let name, let moving):
            renames = try await edits.addFolder(name, moving: moving, freeing: freeing)
        case .renameFolder(let name, let newName):
            renames = try await edits.renameFolder(name, to: newName, freeing: freeing)
        case .deleteFolder(let name): renames = try await edits.removeFolder(name, freeing: freeing)
        case .file(let connection, let folder):
            renames = try await edits.move(connection, toFolder: folder, freeing: freeing)
        case .move(let item, let place): renames = try await edits.move(item, to: place, freeing: freeing)
        default: renames = []
        }
        tellChanged(ConnectionBookChange(renames: renames, origin: origin), on: engine)
        return renames
    }

    /// Answers the calls that write values: Import, and the stagings of a form that Keychain keeps only with its save.
    private func answerValues(
        _ call: ConnectionBookCall,
        edits: any ConnectionsBookEdits,
        origin: String,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> CallReply {
        switch call {
        case .stageAdditions(let additions):
            return .value(try await stage(additions, edits: edits, on: engine))
        case .stageKey(let connection, let shown, let values):
            let before = try await edits.values(of: values.keys.sorted(), in: connection.name)
            do throws(ConnectionsBookError) {
                try await edits.setValues(values, in: connection.name)
            } catch {
                await edits.putBack(before)
                throw error
            }
            return .value(keepStaged(.key(connection: connection, replacing: shown, before: before), on: engine))
        case .commit(let id):
            guard let staged = stagings.staged.removeValue(forKey: id) else {
                throw ConnectionsBookError("The form waited too long: its values were taken back.")
            }
            try await commit(staged, edits: edits, origin: origin, on: engine)
        case .takeBack(let id):
            if let staged = stagings.staged.removeValue(forKey: id) {
                await takeBack(staged, edits: edits, on: engine)
            }
        case .importConnection(let connection, let values):
            await edits.removeLeftValues()
            try await freeingDeletedNames(on: engine)([connection.name])
            let secrets = ConnectionSecretSet(values: values.mapValues(\.revealed))
            try await edits.add(ImportedConnection(connection: connection, secrets: secrets))
            tellChanged(ConnectionBookChange(origin: origin), on: engine)
        default:
            break
        }
        return .value(Empty())
    }

    /// Writes the values of connections about to be added, under names nothing has; a failure takes back those written.
    private func stage(
        _ additions: [ConnectionAddition],
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) -> ConnectionStaging {
        await edits.removeLeftValues()
        let names = additions.map(\.connection.name)
        // Values are written before the settings: those of a connection that has the name would be overwritten.
        try await checkFree(names, on: engine)
        try await freeingDeletedNames(on: engine)(names)
        // A save meanwhile may have given one of them.
        try await checkFree(names, on: engine)
        do throws(ConnectionsBookError) {
            for addition in additions where !addition.values.isEmpty {
                try await edits.setValues(addition.values, in: addition.connection.name)
            }
        } catch {
            await eraseValues(of: names, edits: edits, on: engine)
            throw error
        }
        return keepStaged(.additions(additions.map(\.connection)), on: engine)
    }

    /// Refuses names a connection has.
    private func checkFree(_ names: [String], on engine: isolated some ConnectionsEngine)
        async throws(ConnectionsBookError)
    {
        let current = try await engine.connectionsBook?.snapshot() ?? ConnectionsSnapshot()
        if let taken = names.first(where: { current.entry(named: $0) != nil }) {
            throw ConnectionsBookError.nameTaken(taken)
        }
    }

    private func commit(
        _ staged: EngineConnectionStagings.Staged,
        edits: any ConnectionsBookEdits,
        origin: String,
        on engine: isolated some ConnectionsEngine
    ) async throws(ConnectionsBookError) {
        defer { tellChanged(ConnectionBookChange(origin: origin), on: engine) }
        switch staged {
        case .additions(let connections):
            for (index, connection) in connections.enumerated() {
                do throws(ConnectionsBookError) {
                    _ = try await edits.save(connection, replacing: nil)
                } catch {
                    await eraseValues(of: connections[index...].map(\.name), edits: edits, on: engine)
                    throw error
                }
            }
        case .key(let connection, let shown, let before):
            do throws(ConnectionsBookError) {
                _ = try await edits.save(connection, replacing: shown)
            } catch {
                await edits.putBack(before)
                throw error
            }
        }
    }

    private func takeBack(
        _ staged: EngineConnectionStagings.Staged,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionsEngine
    ) async {
        switch staged {
        case .additions(let connections): await eraseValues(of: connections.map(\.name), edits: edits, on: engine)
        case .key(_, _, let before): await edits.putBack(before)
        }
    }

    /// Keeps a staging for its commit, taking it back once ``ConnectionStaging/lifetime`` passes without one, or at the
    /// engine's stop: values never stay without the save they were written for, as a new SSH key would without the
    /// settings that use it.
    private func keepStaged(_ staged: EngineConnectionStagings.Staged, on engine: isolated some ConnectionsEngine)
        -> ConnectionStaging
    {
        let id = UUID()
        stagings.staged[id] = staged
        engine.background.follow { [weak engine] in
            // The stop cancels the wait, and the stop waits for what follows it.
            try? await Task.sleep(for: ConnectionStaging.lifetime)
            await engine?.isolated { await $0.connections.stagingOutlived(id, on: $0) }
        }
        return ConnectionStaging(id: id)
    }

    private func stagingOutlived(_ id: UUID, on engine: isolated some ConnectionsEngine) async {
        guard let staged = stagings.staged.removeValue(forKey: id), let edits = engine.connectionEdits else {
            return
        }
        await takeBack(staged, edits: edits, on: engine)
    }

    /// Removes every value of connections that were never added: nothing else has their names.
    private func eraseValues(
        of names: [String],
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionsEngine
    )
        async
    {
        for name in names {
            do throws(ConnectionsBookError) {
                try await edits.eraseValues(of: name, revoking: engine.background)
            } catch {
                // The next start removes values no connection names.
                engine.log.error("Values of a connection not added stayed", error: error)
            }
        }
    }
}
