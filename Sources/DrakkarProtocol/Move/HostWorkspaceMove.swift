import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension MoveCall: NamedCall {}

/// One host's side of moving a workspace, through `move.*` and the move's `sessions.*`.
///
/// Every change runs to its end whatever becomes of its caller: a step cut short is asked again, and the host does
/// only what is left of it.
package struct HostWorkspaceMove: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// How much the workspace's move would carry and what would stay, read before the move.
    package func estimate(workspace: URL, copy: [String]) async throws(HostError) -> MoveEstimate {
        try await value(MoveCall.estimate(workspace: workspace, copy: copy), as: MoveEstimate.self)
    }

    /// Checks that the workspace can leave this machine and reads what it holds.
    package func prepare(_ id: UUID, workspace: URL, copy: [String]) async throws(HostError) -> MoveSource {
        try await streamed(MoveCall.prepare(id: id, workspace: workspace, copy: copy), as: MoveSource.self)
    }

    /// Checks that the project here takes the workspace.
    package func check(_ id: UUID, source: MoveSource, project: URL, layout: WorktreeLayout) async throws(HostError)
        -> MoveTargetCheck
    {
        try await streamed(
            MoveCall.check(id: id, source: source, project: project, layout: layout),
            as: MoveTargetCheck.self
        )
    }

    /// Packs the workspace, the commits under `known` left out.
    package func pack(_ id: UUID, known: [String]) async throws(HostError) -> MovePackage {
        try await value(MoveCall.pack(id: id, known: known), as: MovePackage.self)
    }

    /// The bytes of a part from `offset`.
    package func export(_ id: UUID, part: MovePart, from offset: UInt64) async throws(HostError) -> InboundStream {
        let call = MoveCall.export(id: id, part: part, from: offset)
        return try await client.open(RPCMethod<MoveCall, StreamedAnswer>(call.method, changesState: false), call)
            .stream
    }

    /// Starts taking the bytes of a part from `offset`: the client writes them on the outbound stream, and the host
    /// answers with ``MoveImportLine``s on the inbound one.
    package func `import`(_ id: UUID, part: MovePart, package: MovePackage, from offset: UInt64) async throws(HostError)
        -> TwoWayStream
    {
        var stream: UInt32?
        do {
            return try await client.open { upload in
                stream = upload
                let call = MoveCall.import(id: id, part: part, package: package, from: offset, upload: upload)
                return (RPCMethod<MoveCall, StreamedAnswer>(call.method, changesState: false), call)
            }
            .streams
        } catch .cancelled {
            // The host may be reading the upload already, and holds the move's other steps until it ends.
            if let stream { try? await client.send(DataChunk(stream: stream, offset: 0, flags: .end, bytes: [])) }
            throw .cancelled
        }
    }

    /// Checks that the draft holds what the workspace held.
    package func verify(_ id: UUID) async throws(HostError) {
        _ = try await value(MoveCall.verify(id: id), as: Empty.self)
    }

    /// Checks that the workspace still holds what was packed.
    package func recheck(_ id: UUID) async throws(HostError) {
        _ = try await value(MoveCall.recheck(id: id), as: Empty.self)
    }

    /// Makes the draft the workspace; the agents of its sessions read that they moved from `from` to `to` with their
    /// next prompt.
    package func commit(_ id: UUID, from: String, to: String) async throws(HostError) -> MoveArrival {
        try await value(MoveCall.commit(id: id, from: from, to: to), as: MoveArrival.self)
    }

    /// Removes the workspace the other machine took.
    package func release(_ id: UUID) async throws(HostError) {
        _ = try await value(MoveCall.release(id: id), as: Empty.self)
    }

    /// Takes back what the move made here.
    package func abort(_ id: UUID) async throws(HostError) {
        _ = try await value(MoveCall.abort(id: id), as: Empty.self)
    }

    /// Forgets a finished move.
    package func finish(_ id: UUID) async throws(HostError) {
        _ = try await value(MoveCall.finish(id: id), as: Empty.self)
    }

    /// Where the move is here, `nil` when the host does not know it.
    package func status(_ id: UUID) async throws(HostError) -> MoveStatus? {
        try await value(MoveCall.status(id: id), as: MoveStatus?.self)
    }

    /// The moves the host has not finished.
    package func list() async throws(HostError) -> [MoveStatus] {
        try await streamed(MoveCall.list, as: [MoveStatus].self)
    }

    // MARK: - Sessions

    /// Packs the sessions that ran in the workspace.
    package func exportSessions(_ id: UUID, workspace: URL, workspaceID: UUID) async throws(HostError)
        -> SessionsExport
    {
        try await streamed(
            SessionsCall.export(move: id, workspace: workspace, workspaceID: workspaceID),
            as: SessionsExport.self
        )
    }

    /// Lays the move's sessions out for the workspace that will be at `workspace`.
    package func importSessions(_ id: UUID, workspace: URL, workspaceID: UUID, parts: [MovedAgentSessions])
        async throws(HostError) -> SessionsImport
    {
        try await streamed(
            SessionsCall.import(move: id, workspace: workspace, workspaceID: workspaceID, parts: parts),
            as: SessionsImport.self
        )
    }

    /// Removes the sessions the other machine took.
    package func releaseSessions(_ id: UUID) async throws(HostError) {
        _ = try await value(SessionsCall.release(move: id), as: Empty.self)
    }

    /// Takes back what the move did to the sessions here.
    package func abortSessions(_ id: UUID) async throws(HostError) {
        _ = try await value(SessionsCall.abort(move: id), as: Empty.self)
    }

    // MARK: - Calls

    private func value<Call: NamedCall & Hashable, Result: Codable & Sendable>(_ call: Call, as type: Result.Type)
        async throws(HostError) -> Result
    {
        let client = client
        let method = RPCMethod<Call, Result>(call.method, changesState: Self.changesState(call))
        do {
            return try await toItsEnd { try await client.call(method, call) }
        } catch let error as HostError {
            throw error
        } catch {
            throw .internal
        }
    }

    private func streamed<Call: NamedCall & Hashable, Result: Codable & Sendable>(_ call: Call, as type: Result.Type)
        async throws(HostError) -> Result
    {
        let client = client
        let method = RPCMethod<Call, StreamedAnswer>(call.method, changesState: Self.changesState(call))
        do {
            return try await toItsEnd {
                let opened = try await client.open(method, call)
                return try await StreamedAnswer.readOutcome(type, from: opened.stream)
            }
        } catch let error as HostError {
            throw error
        } catch {
            throw .internal
        }
    }

    private static func changesState(_ call: some NamedCall) -> Bool {
        switch call {
        case let call as MoveCall: call.changesState
        case let call as SessionsCall: call.changesState
        default: true
        }
    }
}
