import DrakkarModel
import DrakkarProtocol
import Synchronization

struct ChangesService: CallService {
    let reader: ChangesReader
    let log: DrakkarLog
    let reads = ChangeReads()

    var group: String { "changes" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ChangesCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        let read = try reads.begin(on: call.connection, atMost: call.peer.mostChangeReads)
        let answer = try await encoded(request)
        // Until the client took it all: answers nobody takes would fill the memory.
        return .live { stream in
            try? await stream.write(answer)
            read.end()
            stream.finish()
        }
    }

    private func encoded(_ request: ChangesCall) async throws -> [UInt8] {
        do {
            switch request {
            case .summary(let address): return try Self.bytes(await reader.summary(of: address))
            case .list(let address): return try Self.bytes(await reader.list(of: address))
            case .diff(let address, let path): return try Self.bytes(await reader.diff(of: path, in: address))
            case .content(let address, let path): return try Self.bytes(await reader.content(of: path, in: address))
            }
        } catch let error as GitError {
            // Its words hold the machine's paths and what the repository's filters print.
            log.error("Reading a folder's changes failed", error: error)
            throw HostError.internal
        }
    }

    private static func bytes(_ value: some Encodable) throws -> [UInt8] {
        Array(try RPCCoding.encoder.encode(value))
    }
}

/// How many reads of changes each connection has under way: each runs several gits and may hold megabytes.
final class ChangeReads: Sendable {
    final class Read: Sendable {
        private let release: @Sendable () -> Void
        private let isOver = Atomic(false)

        fileprivate init(release: @escaping @Sendable () -> Void) { self.release = release }

        // An answer whose client went away before it began.
        deinit { end() }

        func end() {
            if !isOver.exchange(true, ordering: .acquiringAndReleasing) { release() }
        }
    }

    private let counts = Mutex<[ObjectIdentifier: Int]>([:])

    func begin(on connection: FrameConnection, atMost limit: Int) throws(HostError) -> Read {
        let key = ObjectIdentifier(connection)
        let isTaken = counts.withLock { counts in
            guard counts[key, default: 0] < limit else { return false }
            counts[key, default: 0] += 1
            return true
        }
        guard isTaken else { throw .refused(.tooMuchAtOnce) }
        return Read { [weak self] in
            self?.counts.withLock { counts in
                let left = counts[key, default: 1] - 1
                counts[key] = left > 0 ? left : nil
            }
        }
    }
}
