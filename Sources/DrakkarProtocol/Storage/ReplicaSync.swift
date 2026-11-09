import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What machines keep a replica of, each machine of a project one: its backlog or its shared settings.
package enum ReplicatedData: Sendable, Hashable {
    case backlog
    case sharedPreferences
}

/// One machine's replica of a project's data: the machine's client and the project there, as that host keys it (its
/// root on the machine for settings; the key its backlog is kept under).
package struct ReplicaPeer: Sendable {
    package var client: HostClient
    package var project: String

    package init(client: HostClient, project: String) {
        self.client = client
        self.project = project
    }
}

/// Brings the replicas of a project's data on several machines together through one client: what one machine
/// wrote reaches the others, field by field, the latest write winning (``Replica``).
///
/// Nothing is kept between runs: each asks every host how far its replica goes and sends it only what it lacks, so a
/// machine that was away catches up on its next run, and a run cut short loses nothing. Applying changes again
/// changes nothing, so a run may go any number of times, after a change or a reconnect.
package struct ReplicaSync: Sendable {
    package let data: ReplicatedData

    package init(_ data: ReplicatedData) {
        self.data = data
    }

    /// How far a machine's replica goes.
    ///
    /// - Throws: `HostError`.
    package func position(of peer: ReplicaPeer) async throws(HostError) -> ReplicaPosition {
        switch data {
        case .backlog:
            let call = BacklogCall.position(project: peer.project)
            return try await peer.client.call(
                RPCMethod<BacklogCall, ReplicaPosition>(call.method, changesState: false),
                call
            )
        case .sharedPreferences:
            let call = PreferencesCall.position(root: Self.root(peer))
            return try await peer.client.call(
                RPCMethod<PreferencesCall, ReplicaPosition>(call.method, changesState: false),
                call
            )
        }
    }

    /// The writes of a machine's replica that `position` does not cover.
    ///
    /// - Throws: `HostError`.
    package func changes(of peer: ReplicaPeer, since position: ReplicaPosition) async throws(HostError)
        -> ReplicaChanges
    {
        let opened =
            switch data {
            case .backlog:
                try await open(peer, BacklogCall.changes(project: peer.project, since: position), changesState: false)
            case .sharedPreferences:
                try await open(
                    peer,
                    PreferencesCall.changes(root: Self.root(peer), since: position),
                    changesState: false
                )
            }
        return try await StreamedAnswer.read(ReplicaChanges.self, from: opened.stream)
    }

    /// Lays changes over a machine's replica.
    ///
    /// - Returns: How far the replica goes after.
    /// - Throws: `HostError`; `outcomeUnknown` when the answer did not come, after which the changes may be sent
    ///   again.
    package func apply(_ changes: ReplicaChanges, to peer: ReplicaPeer) async throws(HostError) -> ReplicaPosition {
        let opened =
            switch data {
            case .backlog:
                try await open(peer, BacklogCall.apply(project: peer.project, changes: changes), changesState: true)
            case .sharedPreferences:
                try await open(
                    peer,
                    PreferencesCall.apply(root: Self.root(peer), changes: changes),
                    changesState: true
                )
            }
        return try await StreamedAnswer.readOutcome(ReplicaPosition.self, from: opened.stream)
    }

    /// Brings `hub` and every reachable spoke to the same replica: first the hub takes each spoke's writes, then each
    /// spoke takes what it lacks from the hub.
    ///
    /// A spoke that cannot be reached is left out with its error; it catches up on a later run, through the hub, with
    /// what other spokes wrote meanwhile.
    ///
    /// - Parameters:
    ///   - hub: The replica the others go through, such as this Mac's.
    ///   - spokes: The other machines' replicas.
    /// - Returns: The error of each spoke left out, in the order of `spokes`; `nil` for one brought up to date.
    /// - Throws: `HostError` when the hub cannot be read or changed: then nothing is brought together.
    @discardableResult
    package func run(hub: ReplicaPeer, spokes: [ReplicaPeer]) async throws(HostError) -> [HostError?] {
        var hubPosition = try await position(of: hub)
        var failures = [HostError?](repeating: nil, count: spokes.count)
        for (index, spoke) in spokes.enumerated() {
            let changes: ReplicaChanges
            do throws(HostError) {
                changes = try await self.changes(of: spoke, since: hubPosition)
            } catch {
                failures[index] = error
                continue
            }
            guard !changes.writes.isEmpty || !hubPosition.covers(changes.position) else { continue }
            hubPosition = try await apply(changes, to: hub)
        }
        let reached = spokes.indices.filter { failures[$0] == nil }
        let given = await withTaskGroup(of: (Int, HostError?).self) { group in
            for index in reached {
                let spoke = spokes[index]
                group.addTask { (index, await self.bring(spoke, from: hub)) }
            }
            var given: [(Int, HostError?)] = []
            for await result in group { given.append(result) }
            return given
        }
        for (index, failure) in given { failures[index] = failure }
        return failures
    }

    /// Gives a spoke what the hub holds and it lacks.
    ///
    /// - Returns: The error that stopped it, `nil` once the spoke is up to date.
    private func bring(_ spoke: ReplicaPeer, from hub: ReplicaPeer) async -> HostError? {
        do throws(HostError) {
            let position = try await position(of: spoke)
            let changes = try await self.changes(of: hub, since: position)
            guard !changes.writes.isEmpty || !position.covers(changes.position) else { return nil }
            _ = try await apply(changes, to: spoke)
            return nil
        } catch {
            return error
        }
    }

    private func open<Call: NamedCall>(_ peer: ReplicaPeer, _ call: Call, changesState: Bool)
        async throws(HostError) -> (result: StreamedAnswer, stream: InboundStream)
    {
        try await peer.client.open(RPCMethod<Call, StreamedAnswer>(call.method, changesState: changesState), call)
    }

    private static func root(_ peer: ReplicaPeer) -> URL {
        URL(filePath: peer.project, directoryHint: .isDirectory)
    }
}

extension BacklogCall: NamedCall {}
extension PreferencesCall: NamedCall {}
