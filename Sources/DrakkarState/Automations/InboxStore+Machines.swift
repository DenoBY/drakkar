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
    /// Follows the requests its runs leave for the window while it answers: tasks to start.
    var requests: Task<Void, Never>?
    /// True while the window takes its requests; another look waits for that one.
    var isTakingRequests = false
    /// A change of its requests came while they were taken: they are looked at once more.
    var takeAgain = false

    /// Stops following its host.
    func stopFollowing() {
        follow?.cancel()
        requests?.cancel()
    }
}

/// The Inboxes of the servers beside this Mac's: one list, each server's items marked with it and greyed while it
/// does not answer; Answer, Archive and Delete go to the item's machine.
extension InboxStore {
    /// The machine of item `id`: its server's host id, `nil` for this Mac's.
    package func machine(of id: UUID) -> HostID? {
        itemMachines[id]
    }

    /// The client of the host of the server `host` while it answers.
    func client(ofServer host: HostID) -> HostClient? {
        serverInboxes[host]?.client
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
            serverInboxes.removeValue(forKey: host)?.stopFollowing()
        }
        for host in known {
            var source = serverInboxes[host] ?? ServerInbox(items: cached[host] ?? [])
            if source.items.isEmpty, !source.isRead, let kept = cached[host] { source.items = kept }
            let client = reached[host]
            if source.client !== client {
                source.stopFollowing()
                source.follow = nil
                source.requests = nil
                source.client = client
                if let client {
                    source.follow = follow(host, client)
                    source.requests = followRequests(host, client)
                }
            }
            serverInboxes[host] = source
        }
        noteLoading()
        mergeMachines()
    }

    /// Notes the servers whose Inbox loads: their host answers, and it was not read yet.
    private func noteLoading() {
        let loading = Set(serverInboxes.filter { $0.value.client != nil && !$0.value.isRead }.keys)
        if loadingServers != loading { loadingServers = loading }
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
        // A change made here, such as a task's card, is in the files before they are read.
        await writesEnded()
        guard let client = serverInboxes[host]?.client else { return }
        let changes = localChanges
        guard let read = await HostInbox(client: client).all() else { return }
        // Re-check after await: the server may have gone, or stopped answering, meanwhile.
        guard var source = serverInboxes[host], source.client === client else { return }
        // A change made meanwhile may not be in this read.
        guard changes == localChanges else { return await reloadServer(host) }
        let sorted = read.sorted(by: InboxStore.isNewer)
        let isFirst = !source.isRead
        let news = isFirst ? [] : sorted.filter { !source.known.contains($0.id) }
        source.items = sorted
        source.known = Set(sorted.map(\.id))
        source.isRead = true
        serverInboxes[host] = source
        noteLoading()
        mergeMachines()
        keep(sorted, of: host)
        news.forEach(tellOf)
        pickVisible()
        guard isFirst else { return }
        // Its tasks a Drakkar that quit left are known now; then the requests waiting there are taken.
        failTasksLeftBehind(on: host)
        await takeServerRequests(host)
    }

    private func followRequests(_ host: HostID, _ client: HostClient) -> Task<Void, Never> {
        let changes = HostAutomations(client: client).requestChanges()
        return Task { [weak self] in
            for await _ in changes { await self?.takeServerRequests(host) }
        }
    }

    /// Takes the requests a server's runs left for the window, once its Inbox was read: a task to start there, an
    /// item to show.
    ///
    /// Each is removed as it is taken, and checked: anything with a shell there can write that folder.
    func takeServerRequests(_ host: HostID) async {
        guard let source = serverInboxes[host], source.isRead, let client = source.client else { return }
        guard !source.isTakingRequests else {
            serverInboxes[host]?.takeAgain = true
            return
        }
        serverInboxes[host]?.isTakingRequests = true
        defer { serverInboxes[host]?.isTakingRequests = false }
        let automations = HostAutomations(client: client)
        repeat {
            serverInboxes[host]?.takeAgain = false
            let waiting = (await automations.pendingRequests() ?? []).filter { !$0.action.isForBackgroundProgram }
            for request in waiting {
                // Taken once: a request another look took meanwhile is not done twice.
                guard await automations.take(request.id) else { continue }
                switch request.action {
                case .startTask(let task):
                    await accept(task, on: host)
                case .showItem(let id):
                    if isFresh(request, on: host) { _ = await showFromBanner(id) }
                default:
                    break
                }
            }
        } while serverInboxes[host]?.takeAgain == true
    }

    /// Keeps what was read of a server's Inbox, for while it does not answer.
    private func keep(_ items: [InboxItem], of host: HostID) {
        guard let machines = app?.machinesApp else { return }
        var cache = machines.machines.caches[host] ?? MachineCache()
        guard cache.inbox != items else { return }
        cache.inbox = items
        machines.machines.caches[host] = cache
        machines.keepCacheSoon(of: host)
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
            return .blocked(InboxResumeBlock(reason: "Your answer did not reach the agent: \(ErrorText.of(error))"))
        }
        return .sent
    }

    /// Stops following the servers' Inboxes.
    func stopServers() {
        for source in serverInboxes.values { source.stopFollowing() }
    }
}
