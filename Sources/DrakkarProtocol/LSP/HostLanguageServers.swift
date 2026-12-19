import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension LanguageServerCall: NamedCall {}

/// The language servers of a host, through `lsp.*`: this Mac's own host or a server's, the same for the editor.
package struct HostLanguageServers: LanguageServerMachine {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func find(_ programs: [String]) async throws -> LanguageServerSearch {
        try await call(.find(programs: programs), as: LanguageServerSearch.self)
    }

    package func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String)
        async throws -> String
    {
        try await call(
            .projectRoot(file: file, repositoryRoot: repositoryRoot, markers: markers, project: project),
            as: LanguageServerRoot.self
        ).root
    }

    package func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool {
        try await call(
            .projectIndex(language: language, root: root, project: project),
            as: LanguageServerProjectIndex.self
        ).ready
    }

    /// Starts a server on the host; its stdio goes both ways on the connection the call went out on.
    ///
    /// - Throws: ``LanguageServerStartFailure``, or `CancellationError` when the task is cancelled.
    package func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel {
        let id = UUID()
        let client = client
        let opened: TwoWayStream
        do {
            opened = try await client.open(sendingOn: { input in
                let call = LanguageServerCall.open(id: id, launch: launch, input: input)
                return (RPCMethod<LanguageServerCall, StreamedAnswer>(call.method, changesState: false), call)
            }).streams
        } catch {
            switch error {
            case .cancelled:
                // The host may have started it before the cancel reached it: nobody would stop it then.
                Task { _ = try? await Self.close(id, on: client) }
                throw CancellationError()
            case .refused(.notInstalled): throw LanguageServerStartFailure.notInstalled
            case .notFound: throw LanguageServerStartFailure.noFolder
            case .offline, .versionMismatch: throw LanguageServerStartFailure.unreachable
            default: throw LanguageServerStartFailure.failed
            }
        }
        return HostLanguageServerChannel(id: id, streams: opened, client: client)
    }

    fileprivate static func close(_ id: UUID, on client: HostClient) async throws(HostError) {
        let call = LanguageServerCall.close(id: id)
        _ = try await client.call(RPCMethod<LanguageServerCall, Empty>(call.method, changesState: false), call)
    }

    private func call<Result: Codable & Sendable>(_ call: LanguageServerCall, as type: Result.Type)
        async throws(HostError) -> Result
    {
        try await client.call(RPCMethod<LanguageServerCall, Result>(call.method, changesState: false), call)
    }
}

/// A server's stdio on a host's connection: its stdout from the host's stream as its consumer reads it, its stdin on
/// the client's, each chunk of it sent once the connection's window has room.
private final class HostLanguageServerChannel: LanguageServerChannel {
    let output: AsyncStream<Data>
    private let id: UUID
    private let client: HostClient
    private let input: AsyncStream<Data>.Continuation
    private let ended = OutputEnd()

    init(id: UUID, streams: TwoWayStream, client: HostClient) {
        self.id = id
        self.client = client
        let (pending, input) = AsyncStream.makeStream(of: Data.self)
        self.input = input
        let ended = ended
        // Read only as the consumer asks: a chunk counts as processed once the consumer, the client's RPC
        // connection, asks for the next, so the connection's window holds the server back when it falls behind.
        let reader = OutputReader(streams.inbound)
        output = AsyncStream {
            if let data = await reader.next() { return data }
            ended.flag.store(true, ordering: .releasing)
            input.finish()
            return nil
        }
        Task {
            let outbound = streams.outbound
            var offset: UInt64 = 0
            pumping: for await data in pending {
                let bytes = Array(data)
                for start in stride(from: 0, to: bytes.count, by: DataChunk.maximumBytes) {
                    let piece = Array(bytes[start..<min(start + DataChunk.maximumBytes, bytes.count)])
                    do {
                        try await outbound.write(piece, at: offset)
                    } catch {
                        break pumping
                    }
                    offset += UInt64(piece.count)
                }
            }
            // The end closes the server's stdin, after what was sent; a connection that ended takes it anyway.
            try? outbound.send([], at: offset, flags: .end)
        }
    }

    func send(_ bytes: Data) {
        input.yield(bytes)
    }

    func isRunning() -> Bool {
        !ended.flag.load(ordering: .acquiring)
    }

    func stop() async {
        input.finish()
        let id = id
        let client = client
        // Returns at once: the host stops it, and a host that is gone took the server with it.
        Task { _ = try? await HostLanguageServers.close(id, on: client) }
    }

    func errorTail(waitingUpTo wait: Duration) async -> String {
        let call = LanguageServerCall.stderr(id: id, waitMilliseconds: Int(wait.timeInterval * 1000))
        let errors = try? await client.call(
            RPCMethod<LanguageServerCall, LanguageServerErrors>(call.method, changesState: false),
            call
        )
        return errors?.text ?? ""
    }
}

/// Raised once a server's stdout ended: the server is gone, or the connection that carried it is.
private final class OutputEnd: Sendable {
    let flag = Atomic(false)
}

/// Reads a server's stdout from the host's stream one chunk at a time, as its consumer asks.
private actor OutputReader {
    private var chunks: InboundStream.Iterator?

    init(_ stream: InboundStream) {
        chunks = stream.makeAsyncIterator()
    }

    /// The next bytes of the server's stdout; `nil` once it ended, or the connection, which was the server's, did.
    func next() async -> Data? {
        while var current = chunks {
            let chunk: DataChunk?
            do {
                chunk = try await current.next(isolation: self)
            } catch {
                chunk = nil
            }
            chunks = chunk == nil ? nil : current
            if let chunk, !chunk.bytes.isEmpty { return Data(chunk.bytes) }
        }
        return nil
    }
}
