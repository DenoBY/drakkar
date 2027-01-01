import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension PlaceCall: NamedCall {}

/// The places of projects on one machine, through `places.*` of its host.
package struct HostPlaces: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// What the folder at `path` holds.
    package func info(_ path: String) async throws(HostError) -> PlaceFacts {
        try await value(.info(path: path), as: PlaceFacts.self)
    }

    /// The places the host keeps.
    package func list() async throws(HostError) -> [HostPlace] {
        let call = PlaceCall.list
        let opened = try await client.open(RPCMethod<PlaceCall, StreamedAnswer>(call.method, changesState: false), call)
        return try await StreamedAnswer.readOutcome([Lossy<HostPlace>].self, from: opened.stream).compactMap(\.value)
    }

    /// Takes the repository already at `path` as the place of `project`.
    package func open(_ project: ProjectID, at path: String) async throws(HostError) -> HostPlace {
        try await value(.open(project: project, path: path), as: HostPlace.self)
    }

    /// Clones `origin` into `path` as the place of `project`, telling git's share done and its line as they come.
    ///
    /// Cancelling the calling task stops the clone on the host, and the folder it made goes.
    ///
    /// - Throws: `HostError.place` when the host refused or git failed, `offline` when the connection dropped.
    package func clone(
        _ project: ProjectID,
        origin: String,
        at path: String,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws(HostError) -> HostPlace {
        let call = PlaceCall.clone(project: project, origin: origin, path: path)
        let opened = try await client.open(RPCMethod<PlaceCall, StreamedAnswer>(call.method, changesState: false), call)
        let client = client
        return try await Self.follow(
            opened.stream,
            progress: { line in
                if case .progress(let share, let text) = line { progress(share, text) }
            },
            stop: {
                let stop = PlaceCall.cancel(path: path)
                _ = try? await client.call(RPCMethod<PlaceCall, Empty>(stop.method, changesState: false), stop)
            }
        )
    }

    /// Packs the repository at `path` into a bundle kept under `id`.
    package func sendBundle(_ id: UUID, from path: String) async throws(HostError) -> PlaceBundle {
        try await value(.sendBundle(id: id, path: path), as: PlaceBundle.self)
    }

    /// The bytes of the bundle of `id` from `offset`.
    package func bundleBytes(_ id: UUID, from offset: UInt64) async throws(HostError) -> InboundStream {
        let call = PlaceCall.bundleBytes(id: id, from: offset)
        return try await client.open(RPCMethod<PlaceCall, StreamedAnswer>(call.method, changesState: false), call)
            .stream
    }

    /// Forgets the bundle of `id`.
    package func dropBundle(_ id: UUID) async throws(HostError) {
        _ = try await value(.dropBundle(id: id), as: Empty.self)
    }

    /// Starts taking a bundle and cloning `path` from it: the client writes the bytes on the outbound stream, the host
    /// answers with ``PlaceLine``s on the inbound one.
    package func receiveBundle(
        _ id: UUID,
        project: ProjectID,
        at path: String,
        origin: String?,
        bundle: PlaceBundle
    ) async throws(HostError) -> TwoWayStream {
        try await client.open { upload in
            let call = PlaceCall.receiveBundle(
                id: id,
                project: project,
                path: path,
                origin: origin,
                bundle: bundle,
                upload: upload
            )
            return (RPCMethod<PlaceCall, StreamedAnswer>(call.method, changesState: false), call)
        }
        .streams
    }

    /// Stops the clone or receipt making the folder at `path`.
    package func cancel(_ path: String) async throws(HostError) {
        _ = try await value(.cancel(path: path), as: Empty.self)
    }

    /// Takes the place at `path` away, held aside until ``purge(_:)`` or ``restore(_:)``.
    package func remove(_ path: String) async throws(HostError) -> PlaceRemoval {
        try await value(.remove(path: path), as: PlaceRemoval.self)
    }

    /// Puts a place taken away back.
    package func restore(_ id: UUID) async throws(HostError) -> HostPlace {
        try await value(.restore(id: id), as: HostPlace.self)
    }

    /// Lets a place taken away go for good.
    package func purge(_ id: UUID) async throws(HostError) {
        _ = try await value(.purge(id: id), as: Empty.self)
    }

    /// Reads the lines of a `places.clone` or `places.receiveBundle` answer to its last.
    ///
    /// - Parameters:
    ///   - stream: The answer's stream.
    ///   - progress: Gets each line before the last.
    ///   - stop: Tells the host to stop, when the calling task is cancelled.
    /// - Returns: The place the last line names.
    /// - Throws: The failure the last line names; `offline` when the stream broke off; `cancelled` when the caller was.
    static func follow(
        _ stream: InboundStream,
        progress: @Sendable (PlaceLine) -> Void,
        stop: @escaping @Sendable () async -> Void
    ) async throws(HostError) -> HostPlace {
        let outcome: Result<HostPlace, HostError> = await withTaskCancellationHandler {
            var line: [UInt8] = []
            let decoder = RPCCoding.decoder
            do {
                for try await chunk in stream {
                    var start = chunk.bytes.startIndex
                    while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                        line += chunk.bytes[start..<newline]
                        start = newline + 1
                        let decoded = try? decoder.decode(PlaceLine.self, from: Data(line))
                        line = []
                        switch decoded {
                        case .done(let place)?: return .success(place)
                        case .failed(let error)?: return .failure(error)
                        case let other?: progress(other)
                        case nil: break
                        }
                    }
                    line += chunk.bytes[start...]
                    if chunk.flags.contains(.end) { break }
                }
            } catch {
                return .failure(Task.isCancelled ? .cancelled : .offline)
            }
            return .failure(Task.isCancelled ? .cancelled : .offline)
        } onCancel: {
            Task { await stop() }
        }
        return try outcome.get()
    }

    private func value<Result: Codable & Sendable>(_ call: PlaceCall, as type: Result.Type) async throws(HostError)
        -> Result
    {
        try await client.call(RPCMethod<PlaceCall, Result>(call.method, changesState: call.changesState), call)
    }
}
