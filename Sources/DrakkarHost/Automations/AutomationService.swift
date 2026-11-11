import DrakkarModel
import DrakkarProtocol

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
            return try await answer(request)
        } catch {
            throw HostError.automation(error)
        }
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
        case .files(let slug): return .value(try await store.files(of: slug))
        case .read(let slug, let path): return .streamed(try await store.read(path, in: slug))
        case .writeData(let slug, let path, let data): try await store.writeData(data, path: path, in: slug)
        case .delete(let slug): return .value(try await store.delete(slug))
        case .restore(let deletion): try await store.restore(deletion)
        case .runs(let id): return .streamed(runs.runs(of: id))
        case .running: return .value(runs.running())
        case .output(let run): return .streamed(runs.output(of: run))
        case .result(let run): return .value(runs.result(of: run))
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

    var group: String { "inbox" }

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
            case .add(let item): try inbox.write(item)
            case .replace(let expected, let item):
                let current = try await inbox.update(item.id) { if $0 == expected { $0 = item } }
                return .value(InboxReplacement(replaced: current == item, current: current))
            case .delete(let id):
                let trashed = try await inbox.trash(id, with: parts.trash)
                return .value(InboxDeletion(trashed: trashed?.path(percentEncoded: false)))
            case .restore(let id, let trashed):
                // Only a file of the item's own name comes back: the path is the client's word.
                let file = URL(filePath: trashed)
                guard file.lastPathComponent.hasPrefix(id.uuidString.lowercased()) else {
                    throw AutomationStoreError.refused(reason: "That is not the item's file.")
                }
                try await inbox.restore(id, from: file)
            }
        } catch {
            throw HostError.automation(error)
        }
        return .value(Empty())
    }
}
