import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `files.*` group: each ``FilesCall`` runs on the host's own disk; `files.watch` follows a folder with
/// the platform's watcher.
struct FilesService: CallService {
    let files: DiskFiles
    /// `nil` on a machine that cannot follow folders yet: a watch is refused there.
    let watcher: (any FolderWatcher)?
    let watches: Watches
    /// Hashes the files Send to <machine> compares.
    let sha256: SHA256Source

    var group: String { "files" }

    /// Events a watch keeps for a client that does not read; past them it sends one rescan of the root.
    static let pendingLimit = 10_000

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(FilesCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do {
            return try await run(request, call)
        } catch let error as ProjectFilesError {
            throw HostError.files(error)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func run(_ request: FilesCall, _ call: HostCall) async throws -> CallReply {
        switch request {
        case .list(let root, let isRepository, let excluded):
            return .streamed(try await files.list(in: root, isRepository: isRepository, excluded: excluded))
        case .listLeavingOut(let root, let folders, let excluded):
            return .streamed(try await files.list(in: root, leavingOut: folders, excluded: excluded))
        case .entries(let folder):
            return .streamed(try await files.entries(of: folder))
        case .nestedRepositories(let folder):
            return .streamed(NestedRepositories.firstLevel(in: folder))
        case .kind(let path):
            return .value(DiskFiles.kind(of: path))
        case .ignoredFiles(let entries, let root, let limit, let excluded):
            return .streamed(try await files.ignoredFiles(entries, in: root, limit: limit, excluded: excluded))
        case .read(let file):
            return .streamed(try await files.read(file))
        case .readPrefix(let file, let limit):
            return .streamed(await files.read(file, limit: limit))
        case .size(let file):
            return .value(try await files.size(of: file))
        case .folderSize(let folder):
            return .value(files.folderSize(of: folder))
        case .modificationDate(let file):
            return .value(try await files.modificationDate(of: file))
        case .snapshot(let file, let limit):
            return .streamed(try await files.snapshot(file, readingAtMost: limit))
        case .write(let file, let expected, let upload):
            let data = Data(try await call.upload(upload))
            return .streamed(try await files.write(data, to: file, ifHolding: expected))
        case .createFile(let file):
            try await files.createFile(file)
            return .value(Empty())
        case .move(let source, let destination):
            try await files.move(source, to: destination)
            return .value(Empty())
        case .trash(let item):
            try await files.trash(item)
            return .value(Empty())
        case .watch(let root, let latency, let id):
            guard let watcher, watcher.canWatch else { throw HostError.refused(.notOnThisMachine) }
            // Known before the answer goes: an unwatch that comes before the stream starts still stops it.
            await watches.expect(id)
            let changes = watcher.changes(under: root, latency: .milliseconds(latency))
            let watches = watches
            return .live { stream in
                let work = Task { await Self.forward(changes, root: root.path(percentEncoded: false), to: stream) }
                guard await watches.add(id, work) else {
                    work.cancel()
                    await work.value
                    return
                }
                await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                await watches.remove(id, work)
            }
        case .unwatch(let id):
            await watches.stop(id)
            return .value(Empty())
        case .sendList(let root, let path):
            return .streamed(try files.sendList(path, in: root, sha256: sha256))
        case .sendFacts(let root, let paths):
            return .streamed(try files.sendFacts(paths, in: root, sha256: sha256))
        case .receive(let root, let path, let executable, let expected, let upload):
            let data = Data(try await call.upload(upload))
            return .streamed(
                try await files.receive(data, at: path, in: root, executable: executable, ifHolding: expected)
            )
        }
    }

    /// Sends the batches of `changes` on `stream`, a JSON array a line, until it is stopped.
    ///
    /// Batches that come while the client has a window unconfirmed join the next line; past
    /// ``pendingLimit`` events they give way to one rescan of `root`, so a client that does not read
    /// costs the host no more memory.
    private static func forward(_ changes: AsyncStream<[FileEvent]>, root: String, to stream: LiveStream) async {
        let pending = Mutex<[FileEvent]>([])
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let reader = Task {
            for await batch in changes {
                pending.withLock { events in
                    if events.count + batch.count > pendingLimit {
                        events = [FileEvent(path: root, flags: .mustRescan)]
                    } else {
                        events += batch
                    }
                }
                signal.yield()
            }
            signal.finish()
        }
        for await _ in signals {
            let batch = pending.withLock { events in
                defer { events = [] }
                return events
            }
            guard !batch.isEmpty, let line = try? RPCCoding.encoder.encode(batch) else { continue }
            do {
                try await stream.write(Array(line) + [UInt8(ascii: "\n")])
            } catch {
                break
            }
        }
        reader.cancel()
        stream.finish()
    }
}

/// The watches of a host by the id their client gave, so `files.unwatch` stops the right one on any
/// connection.
actor Watches {
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Watches answered whose stream has not started yet.
    private var expected: Set<UUID> = []
    /// Expected watches an unwatch stopped before their stream started.
    private var stopped: Set<UUID> = []

    /// Notes a watch about to be answered.
    func expect(_ id: UUID) {
        expected.insert(id)
    }

    /// Adds the work of a watch whose stream started.
    ///
    /// - Returns: False when an unwatch already stopped it: the work must not run.
    func add(_ id: UUID, _ task: Task<Void, Never>) -> Bool {
        expected.remove(id)
        guard stopped.remove(id) == nil else { return false }
        running[id] = task
        return true
    }

    /// Drops the work of a watch that ended, unless another watch took its id meanwhile.
    func remove(_ id: UUID, _ task: Task<Void, Never>) {
        if running[id] == task { running[id] = nil }
    }

    func stop(_ id: UUID) {
        if let task = running.removeValue(forKey: id) {
            task.cancel()
        } else if expected.remove(id) != nil {
            stopped.insert(id)
        }
    }
}

/// The `search.*` group: Find in files on the host's disk.
struct SearchService: CallService {
    let files: DiskFiles

    var group: String { "search" }

    func answer(_ call: HostCall) async throws -> CallReply {
        guard call.method == TextSearchCall.method else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
        let request = try call.params(TextSearchCall.self)
        do {
            return .streamed(
                try await files.search(
                    request.request,
                    in: request.root,
                    isRepository: request.isRepository,
                    limit: request.limit
                )
            )
        } catch let error as ProjectFilesError {
            throw HostError.files(error)
        }
    }
}

/// The `review.*` group: Review's rollback of blocks on the host's files and git, and its notes.
struct ReviewService: CallService {
    let rollbacker: BlockRollbacker
    let notes: ReviewNotesService

    var group: String { "review" }

    func answer(_ call: HostCall) async throws -> CallReply {
        if ReviewNotesCall.isOne(call.method) {
            let request = try call.params(ReviewNotesCall.self)
            guard request.method == call.method else {
                throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
            }
            return await notes.answer(request, call)
        }
        guard call.method == ReviewCall.rollbackHunk else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
        let request = try call.params(BlockRollbackRequest.self)
        // A rollback that reached the file or git may have changed the status even when it failed.
        defer { call.changed(.git, key: request.repository.path(percentEncoded: false)) }
        do {
            return .value(try await rollbacker.rollBack(request))
        } catch let error as BlockRollbackError {
            throw HostError.rollback(error)
        } catch let error as GitError {
            throw HostError.git(error)
        } catch let error as ProjectFilesError {
            throw HostError.files(error)
        }
    }
}
