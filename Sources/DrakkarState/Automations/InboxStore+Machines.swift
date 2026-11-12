import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The Inbox of a server, as this Mac last read it.
struct ServerInbox {
    /// The client of its host while it answers; `nil` while it does not, when its items are the last read.
    var client: HostClient?
    /// Its items, newest first.
    var items: [InboxItem] = []
    /// How far its clock is ahead of this Mac's, as its handshake told.
    var offset: TimeInterval = 0
    /// The items read before, so a new one is told once.
    var known: Set<UUID> = []
    /// True once its host answered a read this run: what comes after is new.
    var isRead = false
    /// Follows its host's changes of the Inbox while it answers.
    var follow: Task<Void, Never>?
}

/// The Inboxes of the servers beside this Mac's: one list, each server's items marked with it and greyed while it
/// does not answer; Answer, Archive and Delete go to the item's machine.
extension InboxStore {
    /// The machine of item `id`: its server's host id, `nil` for this Mac's.
    package func machine(of id: UUID) -> HostID? {
        itemMachines[id]
    }

    /// The Inbox of the machine of item `id`: this Mac's for its own items and for an item it does not know.
    func inbox(of id: UUID) -> HostInbox? {
        guard let host = itemMachines[id] else { return hostInbox }
        return serverInboxes[host]?.client.map(HostInbox.init(client:))
    }

    /// True when item `id` is a server's that does not answer now: it shows as it was, and nothing goes to it.
    func isOffline(_ id: UUID) -> Bool {
        guard let host = itemMachines[id] else { return false }
        return serverInboxes[host]?.client == nil
    }

    /// Follows the Inboxes of the servers that answer, and shows what was last read of those that do not.
    ///
    /// - Parameters:
    ///   - reached: The client of each server whose host answers now, by its host id.
    ///   - cached: What was kept of each known server's Inbox, by its host id: shown while it does not answer.
    func syncServers(reached: [HostID: HostClient], cached: [HostID: [InboxItem]]) {
        guard services != nil else { return }
        let known = Set(reached.keys).union(cached.keys)
        for host in serverInboxes.keys where !known.contains(host) {
            serverInboxes.removeValue(forKey: host)?.follow?.cancel()
        }
        for host in known {
            var source = serverInboxes[host] ?? ServerInbox(items: cached[host] ?? [])
            if source.items.isEmpty, !source.isRead, let kept = cached[host] { source.items = kept }
            let client = reached[host]
            if source.client !== client {
                source.follow?.cancel()
                source.follow = nil
                source.client = client
                if let client { source.follow = follow(host, client) }
            }
            serverInboxes[host] = source
        }
        mergeMachines()
    }

    private func follow(_ host: HostID, _ client: HostClient) -> Task<Void, Never> {
        let changes = HostInbox(client: client).changes()
        return Task { [weak self] in
            // The handshake's time against this Mac's tells how far the server's clock is off.
            if case .connected(let result, _) = await client.state {
                self?.serverInboxes[host]?.offset = result.hostTime.date.timeIntervalSinceNow
            }
            await self?.reloadServer(host)
            for await _ in changes { await self?.reloadServer(host) }
        }
    }

    /// Reads a server's Inbox again and tells of what is new.
    func reloadServer(_ host: HostID) async {
        guard let client = serverInboxes[host]?.client else { return }
        guard let read = await HostInbox(client: client).all() else { return }
        // Re-check after await: the server may have gone, or stopped answering, meanwhile.
        guard var source = serverInboxes[host], source.client === client else { return }
        let sorted = read.sorted(by: InboxStore.isNewer)
        let news = source.isRead ? sorted.filter { !source.known.contains($0.id) } : []
        source.items = sorted
        source.known = Set(sorted.map(\.id))
        source.isRead = true
        serverInboxes[host] = source
        mergeMachines()
        keep(sorted, of: host)
        news.forEach(tellOf)
        pickVisible()
    }

    /// Keeps what was read of a server's Inbox, for while it does not answer.
    private func keep(_ items: [InboxItem], of host: HostID) {
        guard let app else { return }
        var cache = app.machines.caches[host] ?? MachineCache()
        guard cache.inbox != items else { return }
        cache.inbox = items
        app.machines.caches[host] = cache
        app.keepCacheSoon(of: host)
    }

    /// Brings this Mac's items and the servers' into one list: each machine's newest first, the machines' by time.
    func mergeMachines() {
        let own = items.filter { itemMachines[$0.id] == nil }
        var sources = [MachineMerge.Source(machine: "", items: own)]
        var machines: [UUID: HostID] = [:]
        for (host, source) in serverInboxes.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            sources.append(MachineMerge.Source(machine: host.rawValue, offset: source.offset, items: source.items))
            for item in source.items { machines[item.id] = host }
        }
        if machines != itemMachines { itemMachines = machines }
        let merged = MachineMerge.newestFirst(sources, time: \.createdAt)
        if merged != items { items = merged }
    }

    /// Merges this Mac's items as read with the servers'.
    func mergedWithServers(_ own: [InboxItem]) -> [InboxItem] {
        guard !serverInboxes.isEmpty else { return own }
        var sources = [MachineMerge.Source(machine: "", items: own)]
        for (host, source) in serverInboxes.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            sources.append(MachineMerge.Source(machine: host.rawValue, offset: source.offset, items: source.items))
        }
        return MachineMerge.newestFirst(sources, time: \.createdAt)
    }

    /// Changes a server's item as it was read too, so a merge before the next read keeps the change.
    func changeServerCopy(_ id: UUID, _ edit: (inout InboxItem) -> Void) {
        guard let host = itemMachines[id], var source = serverInboxes[host],
            let index = source.items.firstIndex(where: { $0.id == id })
        else { return }
        edit(&source.items[index])
        serverInboxes[host] = source
    }

    /// Takes a server's item out of what was read of it, as Delete does here.
    func removeServerCopy(_ id: UUID) {
        guard let host = itemMachines[id] else { return }
        serverInboxes[host]?.items.removeAll { $0.id == id }
    }

    /// Puts a server's item whose file came back among what was read of it.
    func putBack(_ item: InboxItem, on host: HostID) {
        guard var source = serverInboxes[host] else { return }
        source.known.insert(item.id)
        if !source.items.contains(where: { $0.id == item.id }) {
            let place = source.items.firstIndex { Self.isNewer(item, than: $0) } ?? source.items.endIndex
            source.items.insert(item, at: place)
        }
        serverInboxes[host] = source
        itemMachines[item.id] = host
    }

    /// Answers a server's question on its host: the automation's run there goes on with it.
    func answer(_ id: UUID, label: String, on host: HostID) async -> InboxActionOutcome {
        guard let client = serverInboxes[host]?.client else {
            let reason = "This question's machine does not answer; try again once it does."
            return .blocked(InboxResumeBlock(reason: reason))
        }
        pendingAnswers[id] = label
        do throws(AutomationStoreError) {
            _ = try await HostAutomations(client: client).request(.answer(itemID: id, label: label))
        } catch {
            pendingAnswers[id] = nil
            return .blocked(InboxResumeBlock(reason: "Your answer did not reach the agent: \(error)"))
        }
        return .sent
    }

    /// Why Drakkar can't go on from a server's item here, as it can from this Mac's: Continue in terminal, Run again
    /// and the agents of a report's points run where the automation does; `nil` for this Mac's item.
    func serverBlock(of id: UUID) -> InboxResumeBlock? {
        guard itemMachines[id] != nil else { return nil }
        return InboxResumeBlock(reason: "This item is from a server: going on from it comes with automations there.")
    }

    /// Stops following the servers' Inboxes.
    func stopServers() {
        for source in serverInboxes.values { source.follow?.cancel() }
    }
}
