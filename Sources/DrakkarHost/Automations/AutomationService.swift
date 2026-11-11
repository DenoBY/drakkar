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
    /// The folders this host moved to the trash, which only a restore may bring back.
    let trashed = TrashedFiles()

    init(parts: AutomationRunnerParts) {
        self.parts = parts
        store = parts.store()
    }

    var group: String { "automation" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(AutomationCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do throws(AutomationStoreError) {
            // A slug is the client's word: it names one folder of `automations/`, nothing past it.
            if let slug = request.slug, !Self.isFolderName(slug) {
                throw .refused(reason: "\(slug) isn't an automation's folder.")
            }
            return try await answer(request)
        } catch {
            throw HostError.automation(error)
        }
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
        case .propose(let automation, let prompt): return .value(try await store.propose(automation, prompt: prompt))
        case .edit(let slug, let shown, let edits):
            return .value(try await store.edit(slug, shown: shown, edits: edits))
        case .allow(let slug, let shown): return .value(try await store.allow(slug, shown: shown))
        case .setEnabled(let id, let isEnabled): try await store.setEnabled(isEnabled, for: id)
        case .files(let slug): return .streamed(try await store.files(of: slug))
        case .read(let slug, let path): return .streamed(try await store.read(path, in: slug))
        case .writeData(let slug, let path, let data): try await store.writeData(data, path: path, in: slug)
        case .delete(let slug):
            let deletion = try await store.delete(slug)
            trashed.keep(deletion.trashed, as: slug)
            return .value(deletion)
        case .restore(let deletion):
            guard trashed.take(deletion.trashed, as: deletion.slug) else {
                throw .refused(reason: "The Trash no longer holds \(deletion.name).")
            }
            try await store.restore(deletion)
        case .runs(let id): return .streamed(runs.runs(of: id))
        case .running: return .value(runs.running())
        case .output(let run): return .streamed(runs.output(of: run))
        case .result(let run): return .streamed(runs.result(of: run))
        case .mode: return .value(AutomationModeStore(places: places).read())
        case .setMode(let mode): try AutomationModeStore(places: places).write(mode)
        case .request(let action):
            return .value(try AutomationRequestFolder(places: places, log: parts.log).submit(action, now: parts.now()))
        }
        return .value(Empty())
    }
    // swiftlint:enable cyclomatic_complexity
}

/// The `inbox.*` group: the machine's Inbox, one file per item, changed under the folder's lock as the scheduler
/// changes it.
struct InboxService: CallService {
    let parts: AutomationRunnerParts
    /// The items this host moved to the trash, which only a restore may bring back.
    let trashed = TrashedFiles()

    var group: String { "inbox" }

    // swiftlint:disable cyclomatic_complexity
    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(InboxCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        let inbox = InboxFolder(places: parts.places)
        do throws(AutomationStoreError) {
            switch request {
            case .list: return .streamed(inbox.all())
            case .get(let id): return .value(inbox.item(id))
            case .add(let item):
                // A new item only: one there already carries what the scheduler or a client changed since.
                guard inbox.item(item.id) == nil else {
                    throw AutomationStoreError.refused(reason: "That item is there.")
                }
                try inbox.write(item)
            case .replace(let expected, let item):
                // A file that changed meanwhile is not written again: the client changes what it holds now.
                guard let current = inbox.item(item.id), current == expected else {
                    return .value(InboxReplacement(replaced: false, current: inbox.item(item.id)))
                }
                let written = try await inbox.update(item.id) { if $0 == expected { $0 = item } }
                return .value(InboxReplacement(replaced: written == item, current: written))
            case .delete(let id):
                let file = try await inbox.trash(id, with: parts.trash)
                if let file { trashed.keep(file, as: id.uuidString) }
                return .value(InboxDeletion(trashed: file?.path(percentEncoded: false)))
            case .restore(let id, let path):
                // The path is the client's word: only one this host gave for the item comes back.
                let file = URL(filePath: path)
                guard trashed.take(file, as: id.uuidString) else {
                    throw AutomationStoreError.refused(reason: "The Trash no longer holds the item.")
                }
                try await inbox.restore(id, from: file)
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
/// What the host gave before it started again is not known, so its Undo is over.
final class TrashedFiles: Sendable {
    private let files = Mutex<[String: URL]>([:])

    /// Remembers where the trash holds what `key` named.
    func keep(_ file: URL, as key: String) {
        files.withLock { $0[key] = file }
    }

    /// Forgets `file` of `key` and says whether it was the one kept.
    func take(_ file: URL, as key: String) -> Bool {
        files.withLock { files in
            guard files[key]?.standardizedFileURL == file.standardizedFileURL else { return false }
            files[key] = nil
            return true
        }
    }
}
