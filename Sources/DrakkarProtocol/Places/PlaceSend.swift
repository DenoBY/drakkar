import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a send of a project's repository from one machine to another is.
package enum PlaceSendStage: Hashable, Sendable {
    /// The machine the project is on packs its refs into a bundle.
    case packing
    /// The bytes of the bundle the other machine has, of all of them.
    case sending(sent: UInt64, total: UInt64)
    /// The other machine clones from the bundle: git's share done and its line.
    case cloning(Double, String)
}

/// Why a send of a project's repository failed, by the machine that failed it.
package enum PlaceSendFailure: Error, Hashable, Sendable {
    /// The machine the project is on, which packs and sends the bundle.
    case source(HostError)
    /// The machine that takes it.
    case target(HostError)
}

/// Sends a project's repository from a machine it is on to another that has no place of it yet, when that one cannot
/// fetch origin itself: `git bundle create --all` on the first, the bytes over the client, a clone from the bundle on
/// the other with origin set to the same URL.
///
/// The client runs it between the two hosts, which do not see each other; a send cut short starts over.
package struct PlaceSend: Sendable {
    private let source: HostPlaces
    private let target: HostPlaces

    package init(from source: HostClient, to target: HostClient) {
        self.source = HostPlaces(client: source)
        self.target = HostPlaces(client: target)
    }

    /// Sends the repository at `repository` on the first machine to `path` on the other, as the place of `project`;
    /// paths as `places.*` takes them.
    ///
    /// Cancelling the calling task stops it on both machines; what the other made goes.
    ///
    /// - Parameters:
    ///   - repository: The project's place on the machine it is on.
    ///   - project: The project.
    ///   - path: The folder of the new place.
    ///   - origin: The URL the new place's origin gets; `nil` for a project without one.
    ///   - progress: Where the send is, as it goes.
    /// - Returns: The new place.
    /// - Throws: `PlaceSendFailure` with the machine that failed and why; `.target(.cancelled)` when the caller was.
    package func run(
        _ repository: String,
        as project: ProjectID,
        to path: String,
        origin: String?,
        progress: @escaping @Sendable (PlaceSendStage) -> Void
    ) async throws(PlaceSendFailure) -> HostPlace {
        let id = UUID()
        // Whatever becomes of the send, the source's bundle goes: dropping one never packed does nothing.
        defer {
            let source = source
            Task { try? await source.dropBundle(id) }
        }
        progress(.packing)
        let bundle: PlaceBundle
        do {
            bundle = try await source.sendBundle(id, from: repository)
        } catch {
            throw .source(error)
        }
        let streams: TwoWayStream
        do {
            streams = try await target.receiveBundle(id, project: project, at: path, origin: origin, bundle: bundle)
        } catch {
            throw .target(error)
        }
        let source = source
        let pump = Task { () -> HostError? in
            await Self.pump(id, from: source, into: streams.outbound)
        }
        let target = target
        let total = bundle.size
        let outcome: Result<HostPlace, HostError> = await {
            do throws(HostError) {
                return .success(
                    try await HostPlaces.follow(
                        streams.inbound,
                        progress: { line in
                            switch line {
                            case .received(let count): progress(.sending(sent: count, total: total))
                            case .progress(let share, let text): progress(.cloning(share, text))
                            case .done, .failed: break
                            }
                        },
                        stop: { try? await target.cancel(path) }
                    )
                )
            } catch {
                return .failure(error)
            }
        }()
        pump.cancel()
        let pumped = await pump.value
        switch outcome {
        case .success(let place):
            return place
        case .failure(let error):
            // The other machine ends its answer once the bytes end: one the source cut short is the source's failure.
            if let pumped, error == .offline { throw .source(pumped) }
            throw .target(error)
        }
    }

    /// Copies the bundle's bytes into the upload, then ends it.
    ///
    /// - Returns: Why the source failed, `nil` when it sent them all.
    private static func pump(_ id: UUID, from source: HostPlaces, into upload: OutboundStream) async -> HostError? {
        var offset: UInt64 = 0
        var failure: HostError?
        do {
            let bytes = try await source.bundleBytes(id, from: 0)
            do {
                for try await chunk in bytes {
                    if !chunk.bytes.isEmpty {
                        try await upload.write(chunk.bytes, at: offset)
                        offset += UInt64(chunk.bytes.count)
                    }
                    await bytes.processed(chunk)
                    if chunk.flags.contains(.end) { break }
                }
            } catch is CancellationError {
                return nil
            } catch {
                failure = .offline
            }
        } catch {
            failure = error
        }
        // Ends the upload where it got to: the other machine then tells whether it has all of it.
        try? await upload.write([], at: offset, flags: .end)
        return failure
    }
}
