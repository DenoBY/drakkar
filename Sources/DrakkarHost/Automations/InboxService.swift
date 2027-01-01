import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `inbox.*` group: the machine's Inbox, one file per item, changed under the folder's lock as the scheduler
/// changes it.
struct InboxService: CallService {
    let parts: AutomationRunnerParts
    /// What this host moved to the trash, which only a restore may bring back.
    let trashed: TrashedFiles
    let addresses: WorkspaceAddresses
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
            if isArchived { try await dismissNotice(of: id) }
        case .markSeen(let id):
            try await change(id) { $0.isSeen = true }
            try await dismissNotice(of: id)
        case .rows(let list, let place):
            return .streamed(InboxPage(of: InboxFolder(places: parts.places).all(), in: list, after: place))
        case .delete(let id):
            if call.peer.device != nil { try await leaveAgents(of: id) }
            let reply = try await stored(request)
            try await dismissNotice(of: id)
            return reply
        case .takePoint, .freePoint:
            try await changePoint(as: request)
        case .list, .get, .add, .replace, .restore:
            return try await stored(request)
        }
        return .value(Empty())
    }

    private func changePoint(as request: InboxCall) async throws(HostError) {
        switch request {
        case .takePoint(let id, let point, let taker):
            let taken = try await taken(by: taker)
            try await changePoint(point, of: id) { $0.take(as: taken) }
        case .freePoint(let id, let point, let number):
            try await changePoint(point, of: id) { $0.free(fromBacklogTask: number) }
        default: break
        }
    }

    private func dismissNotice(of id: UUID) async throws(HostError) {
        await (try engine()).dismissNotice(subject: HostNotice.subject(ofInboxItem: id))
    }

    private func leaveAgents(of id: UUID) async throws(HostError) {
        if case .started(let task) = InboxFolder(places: parts.places).item(id)?.kind, task.holdsPlace {
            throw .busy(.agentRunning)
        }
        try await (try engine()).leaveInboxSession(of: id)
    }

    private func taken(by taker: InboxTaker) async throws(HostError) -> InboxPlanPoint.Taken {
        switch taker {
        case .backlogTask(let id, let number):
            let project = try await addresses.projects.project(id)
            guard await (try engine()).backlogTask(number, of: project.path) != nil else { throw .notFound }
            return InboxPlanPoint.Taken(
                project: project.name,
                backlogTask: number,
                projectPath: PathKey.plain(project.path)
            )
        case .agent(let address):
            let found = try await addresses.find(address)
            var taken = InboxPlanPoint.Taken(
                project: found.project.name,
                projectPath: PathKey.plain(found.project.root)
            )
            if case .agent(let agentID) = address {
                taken.paneID = UUID(uuidString: agentID)
                taken.sessionID = await (try engine()).sessionID(ofPane: agentID)
            }
            if !found.workspace.isMain {
                taken.workspace = found.workspace.name
                taken.workspacePath = PathKey.plain(found.workspace.path)
            } else if taken.paneID != nil {
                taken.mainCheckout = InboxPlanPoint.Taken.MainCheckout(branch: found.workspace.branch)
            } else {
                throw .notFound
            }
            return taken
        }
    }

    private func changePoint(
        _ index: Int,
        of id: UUID,
        _ change: @escaping @Sendable (inout InboxPlanPoint) -> Bool
    ) async throws(HostError) {
        let outcome = Mutex<HostError?>(.notFound)
        try await self.change(id) { item in
            guard case .report(var plan, let started) = item.kind, plan.indices.contains(index) else { return }
            let isChanged = change(&plan[index])
            outcome.withLock { $0 = isChanged ? nil : .conflict }
            item.kind = .report(plan: plan, startedTasks: started)
        }
        if let error = outcome.withLock({ $0 }) { throw error }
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

    private func replace(_ expected: InboxItem, with item: InboxItem) async throws(HostError) -> InboxReplacement {
        let inbox = InboxFolder(places: parts.places)
        // A file that changed meanwhile is not written again: the client changes what it holds now.
        guard let current = inbox.item(item.id), current == expected else {
            return InboxReplacement(replaced: false, current: inbox.item(item.id))
        }
        let written: InboxItem?
        do throws(AutomationStoreError) {
            written = try await inbox.update(item.id) { if $0 == expected { $0 = item } }
        } catch {
            throw .automation(error)
        }
        // The window marks an item as seen in this way.
        if written == item, item.isSeen || item.archivedAt != nil { try await dismissNotice(of: item.id) }
        return InboxReplacement(replaced: written == item, current: written)
    }

    // swiftlint:disable cyclomatic_complexity
    private func stored(_ request: InboxCall) async throws -> CallReply {
        if case .replace(let expected, let item) = request {
            return .streamed(try await replace(expected, with: item))
        }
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
            case .archive, .markSeen, .rows, .takePoint, .freePoint, .replace:
                break
            }
        } catch {
            throw HostError.automation(error)
        }
        return .value(Empty())
    }
    // swiftlint:enable cyclomatic_complexity
}

extension InboxPlanPoint {
    fileprivate mutating func take(as taken: Taken) -> Bool {
        guard self.taken == nil else { return false }
        self.taken = taken
        // Taken again: the Undo of the Delete that freed the point no longer has anything to bring back.
        released = nil
        return true
    }

    fileprivate mutating func free(fromBacklogTask number: Int) -> Bool {
        guard let taken else { return true }
        guard taken.backlogTask == number else { return false }
        self.taken = nil
        return true
    }
}
