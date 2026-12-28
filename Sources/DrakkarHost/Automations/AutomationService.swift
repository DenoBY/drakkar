import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `automation.*` group: the machine's automations, their runs and what its scheduler is asked, on the same files
/// the scheduler reads.
struct AutomationService: CallService {
    let parts: AutomationRunnerParts
    let store: FileAutomationStore
    /// What this host moved to the trash, which only a restore may bring back.
    let trashed: TrashedFiles
    /// Follows what a run prints.
    let follower: any FileFollower
    /// The follows under way, by the id their client gave.
    let watches: Watches

    init(
        parts: AutomationRunnerParts,
        store: FileAutomationStore,
        trashed: TrashedFiles,
        follower: any FileFollower,
        watches: Watches
    ) {
        self.parts = parts
        self.trashed = trashed
        self.follower = follower
        self.watches = watches
        self.store = store
    }

    var group: String { "automation" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(AutomationCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        // A slug is the client's word: it names one folder of `automations/`, nothing past it.
        if let slug = request.slug, !Self.isFolderName(slug) {
            throw HostError.automation(.refused(reason: "\(slug) isn't an automation's folder."))
        }
        if let reply = try await move(request, call: call) { return reply }
        do throws(AutomationStoreError) {
            if let reply = try await answerRequest(request, call: call) { return reply }
            return try await answer(request)
        } catch {
            throw HostError.automation(error)
        }
    }

    /// Answers the calls that move an automation to another machine; `nil` for any other.
    ///
    /// The folder watch tells of the change as well; the events go here too, for a host that watches nothing.
    private func move(_ request: AutomationCall, call: HostCall) async throws(HostError) -> CallReply? {
        switch request {
        case .export(let slug):
            return .streamed(AutomationExport(package: try await store.export(slug)))
        case .exportSize(let slug):
            return .value(try await store.exportSize(slug))
        case .import(let package, let projectPath):
            let imported = try await store.importPackage(package, projectPath: projectPath, log: parts.log)
            call.changed(.automations, key: "")
            if !package.runs.isEmpty { call.changed(.runs, key: "") }
            return .value(imported)
        case .delete(let slug, let exported?):
            let deletion = try await store.deleteMoved(slug, exported: exported, log: parts.log)
            trashed.keep(deletion.trashed, as: "automations/\(slug)")
            call.changed(.automations, key: "")
            return .value(deletion)
        default:
            return nil
        }
    }

    /// Answers the calls about what an agent asks for; `nil` for any other.
    ///
    /// Requests lie outside the folders whose changes the host tells: each change of one is told here.
    private func answerRequest(_ request: AutomationCall, call: HostCall) async throws(AutomationStoreError)
        -> CallReply?
    {
        let reply: CallReply
        switch request {
        case .allowRequest(let slug, let id, let shown):
            reply = .value(try await store.allowRequest(id, in: slug, shown: shown))
        case .declineRequest(let slug, let id):
            let deletion = try await store.declineRequest(id, in: slug)
            if let deletion { trashed.keep(deletion.trashed, as: "automations/\(slug)") }
            reply = .value(deletion)
        case .followRenames(let slug, let renames):
            try await store.followRenames(renames, in: slug)
            reply = .value(Empty())
        default: return nil
        }
        call.changed(.automations, key: "")
        return reply
    }

    /// True for a name of one folder: no separator, not hidden, not `.` or `..`.
    static func isFolderName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.hasPrefix(".") && !name.contains("\0")
    }

    // swiftlint:disable cyclomatic_complexity
    private func answer(_ request: AutomationCall) async throws(AutomationStoreError) -> CallReply {
        let places = parts.places
        let runs = AutomationRunStore(places: places, log: parts.log)
        switch request {
        case .list: return .streamed(await store.list())
        case .check(let id, let slug): return .value(await store.check(id, inFolder: slug))
        case .create(let automation, let prompt): return .value(try await store.create(automation, prompt: prompt))
        case .edit(let slug, let shown, let edits):
            return .value(try await store.edit(slug, shown: shown, edits: edits))
        case .allow(let slug, let shown): return .value(try await store.allow(slug, shown: shown))
        case .setEnabled(let id, let isEnabled): try await store.setEnabled(isEnabled, for: id)
        case .files(let slug): return .streamed(try await store.files(of: slug))
        case .read(let slug, let path): return .streamed(try await store.read(path, in: slug))
        case .writeData(let slug, let path, let data): try await store.writeData(data, path: path, in: slug)
        case .delete(let slug, _):
            let deletion = try await store.delete(slug)
            trashed.keep(deletion.trashed, as: "automations/\(slug)")
            return .value(deletion)
        case .restore(let deletion):
            let key = "automations/\(deletion.slug)"
            guard trashed.take(deletion.trashed, as: key) else {
                throw .refused(reason: "The Trash no longer holds \(deletion.name).")
            }
            do throws(AutomationStoreError) {
                try await store.restore(deletion)
            } catch {
                // Still in the trash: a later Undo may bring it back.
                trashed.keep(deletion.trashed, as: key)
                throw error
            }
        case .runs(let id): return .streamed(runs.runs(of: id))
        case .running: return .value(runs.running())
        case .find(let run): return .value(runs.find(run))
        case .follow(let run, let id): return await follow(runs.outputFile(of: run), id: id)
        case .stopFollowing(let id): await watches.stop(id)
        case .output(let run): return .streamed(runs.output(of: run))
        case .result(let run): return .streamed(runs.result(of: run))
        case .mode: return .value(AutomationModeStore(places: places).read())
        case .setMode(let mode): try AutomationModeStore(places: places).write(mode)
        case .setTimeZone(let zone): try AutomationModeStore(places: places).write(zone)
        case .request(let action):
            return .value(try AutomationRequestFolder(places: places, log: parts.log).submit(action, now: parts.now()))
        case .requests: return .streamed(AutomationRequestFolder(places: places, log: parts.log).pending())
        case .take(let id):
            let requests = AutomationRequestFolder(places: places, log: parts.log)
            // Only the window's: the scheduler takes its own.
            guard let request = requests.pending(where: { $0.id == id && !$0.action.isForBackgroundProgram }).first
            else { return .value(false) }
            // Only one of two takes at once removes the file: the other is told it was gone.
            return .value(requests.remove(request))
        case .sessionInUse(let run, let session):
            return .value(runs.holdsSession(run: run, session: session) && parts.schedulerIsAlive())
        case .told(let versions, let includingScheduler):
            let log = AutomationChangeLog(folder: places.folder)
            let told = versions.filter { version in
                log.toldByApp(version.id, hash: version.hash)
                    || (includingScheduler && log.toldByProgram(version.id, hash: version.hash))
            }
            return .value(told.map(\.id))
        case .noteTold(let id, let hash): try AutomationChangeLog(folder: places.folder).noteToldByApp(id, hash: hash)
        case .export, .exportSize, .import, .allowRequest, .declineRequest, .followRenames:
            // `move(_:call:)` and `answerRequest(_:call:)` answer them.
            break
        }
        return .value(Empty())
    }
    // swiftlint:enable cyclomatic_complexity
}

extension AutomationService {
    /// Sends what `file` holds and what is appended to it, an ``AutomationOutputPiece`` a line, until it goes or the
    /// follow of `id` is stopped.
    private func follow(_ file: URL, id: UUID) async -> CallReply {
        // Known before the answer goes: a stop that comes before the stream starts still stops it.
        await watches.expect(id)
        let watches = watches
        let appends = follower.appends(to: file, from: 0)
        return .live { stream in
            let task = Task {
                var at: UInt64 = 0
                do {
                    for try await append in appends {
                        guard case .appended(let data, _) = append else { continue }
                        let line = try RPCCoding.encoder.encode(AutomationOutputPiece(at: at, data: data))
                        try await stream.write(Array(line) + [UInt8(ascii: "\n")])
                        at += UInt64(data.count)
                    }
                } catch {
                    // The connection ended, or the file can no longer be read: the stream ends either way.
                }
                stream.finish()
            }
            guard await watches.add(id, task) else {
                task.cancel()
                await task.value
                return
            }
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            await watches.remove(id, task)
        }
    }
}

/// The `inbox.*` group: the machine's Inbox, one file per item, changed under the folder's lock as the scheduler
/// changes it.
struct InboxService: CallService {
    let parts: AutomationRunnerParts
    /// What this host moved to the trash, which only a restore may bring back.
    let trashed: TrashedFiles
    let engine: EngineReach<any InboxSessionsEngine>

    var group: String { "inbox" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(InboxCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .archive(let id, let isArchived):
            if isArchived { try await (try engine()).leaveInboxSession(of: id) }
            try await change(id) { item in
                item.archivedAt = isArchived ? item.archivedAt ?? Date() : nil
            }
            return .value(Empty())
        case .markSeen(let id):
            try await change(id) { $0.isSeen = true }
            return .value(Empty())
        default:
            return try await stored(request)
        }
    }

    private func change(_ id: UUID, _ change: @Sendable (inout InboxItem) -> Void) async throws(HostError) {
        let written: InboxItem?
        do throws(AutomationStoreError) {
            written = try await InboxFolder(places: parts.places).update(id, change)
        } catch {
            throw .automation(error)
        }
        guard written != nil else { throw .notFound }
    }

    // swiftlint:disable cyclomatic_complexity
    private func stored(_ request: InboxCall) async throws -> CallReply {
        let inbox = InboxFolder(places: parts.places)
        do throws(AutomationStoreError) {
            switch request {
            case .list: return .streamed(inbox.all())
            case .get(let id): return .streamed(inbox.item(id))
            case .add(let item):
                // A new item only: one there already carries what the scheduler or a client changed since.
                guard inbox.item(item.id) == nil else {
                    throw AutomationStoreError.refused(reason: "That item is there.")
                }
                try inbox.write(item)
            case .replace(let expected, let item):
                // A file that changed meanwhile is not written again: the client changes what it holds now.
                guard let current = inbox.item(item.id), current == expected else {
                    return .streamed(InboxReplacement(replaced: false, current: inbox.item(item.id)))
                }
                let written = try await inbox.update(item.id) { if $0 == expected { $0 = item } }
                return .streamed(InboxReplacement(replaced: written == item, current: written))
            case .delete(let id):
                let file = try await inbox.trash(id, with: parts.trash)
                if let file { trashed.keep(file, as: "inbox/\(id.uuidString)") }
                return .value(InboxTrashedItem(trashed: file?.path(percentEncoded: false)))
            case .restore(let id, let path):
                // The path is the client's word: only one this host gave for the item comes back.
                let file = URL(filePath: path)
                let key = "inbox/\(id.uuidString)"
                guard trashed.take(file, as: key) else {
                    throw AutomationStoreError.refused(reason: "The Trash no longer holds the item.")
                }
                do throws(AutomationStoreError) {
                    try await inbox.restore(id, from: file)
                } catch {
                    // Still in the trash: a later Undo may bring it back.
                    trashed.keep(file, as: key)
                    throw error
                }
            case .archive, .markSeen:
                break
            }
        } catch {
            throw HostError.automation(error)
        }
        return .value(Empty())
    }
    // swiftlint:enable cyclomatic_complexity
}

/// The files a host moved to the machine's trash, by what they were, until a restore takes one back.
///
/// A restore moves a file from where the trash holds it: a path a client names is taken only when the host gave it.
/// What it gave is kept in `automation-trashed.json` as well, so an Undo still works after the host starts again.
final class TrashedFiles: Sendable {
    /// The most kept: an Undo is for what was deleted a moment ago.
    static let limit = 200

    private let file: AutomationStateFile<AutomationTrashedFiles>
    private let log: DrakkarLog
    /// Serializes the changes of the file: both groups keep theirs in it.
    private let lock = Mutex<Void>(())

    init(places: AutomationPlaces, log: DrakkarLog) {
        file = places.trashed
        self.log = log
    }

    /// Remembers where the trash holds what `key` named.
    func keep(_ trashed: URL, as key: String) {
        let path = PathKey.standard(trashed)
        lock.withLock { _ in
            // A failed write only ends that Undo: the item is in the trash all the same.
            try? file.update(log: log) { kept in
                kept.files = kept.files.filter { FileManager.default.fileExists(atPath: $0.value) }
                kept.files[key] = path
                kept.order.removeAll { $0 == key || kept.files[$0] == nil }
                kept.order.append(key)
                while kept.order.count > Self.limit { kept.files[kept.order.removeFirst()] = nil }
            }
        }
    }

    /// Forgets `trashed` of `key` and says whether it was the one kept.
    func take(_ trashed: URL, as key: String) -> Bool {
        let path = PathKey.standard(trashed)
        return lock.withLock { _ in
            guard file.read(log: log).files[key] == path else { return false }
            do throws(AutomationStoreError) {
                try file.update(log: log) { kept in
                    kept.files[key] = nil
                    kept.order.removeAll { $0 == key }
                }
            } catch {
                return false
            }
            return true
        }
    }
}
