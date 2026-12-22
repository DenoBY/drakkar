import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

private nonisolated let automationMachinesLog = DrakkarLog(.automations)

/// The automations of a server, as this Mac last read them.
struct ServerAutomations {
    /// The server's name, as the user knows it.
    var name: String
    /// The client of its host while it answers; `nil` while it does not, when its rows are the last read.
    var client: HostClient?
    /// Its rows as the server names them, by their folders' names.
    var entries: [AutomationEntry] = []
    /// Its runs under way, newest first.
    var running: [AutomationRun] = []
    /// True once its host answered a read this run.
    var isRead = false
    /// The reads started.
    var reads = 0
    /// The last read that shows: an older one landing later gives way to it.
    var shownRead = 0
    /// Follows its host's changes of the automations and the runs while it answers.
    var follow: [Task<Void, Never>] = []
}

/// Where the automation of a row lives: the store of its folders, the host of its runs, and its folder's name there.
struct AutomationHome {
    var store: any AutomationStore
    var host: HostAutomations
    /// Its folder's name on its machine.
    var slug: String
    /// Its server, `nil` for this Mac.
    var server: HostID?
}

/// The automations of the servers beside this Mac's: one list, each server's rows keyed with it and read-only while it
/// does not answer; every change and every run goes to the row's machine.
extension AutomationsStore {
    /// The key of a server's row in ``entries``: its folder's name and its machine, so folders of one name on two
    /// machines stay two rows.
    package static func rowKey(_ slug: String, on host: HostID) -> String {
        AutomationToolAnswers.rowKey(slug, onMachine: host.rawValue)
    }

    /// The server of the row `key`, `nil` for this Mac's.
    package func machine(ofRow key: String) -> HostID? {
        rowMachines[key]
    }

    /// The name of the folder of the row `key` on its machine.
    package func folderName(ofRow key: String) -> String {
        guard let host = rowMachines[key] else { return key }
        return String(key.dropLast(host.rawValue.count + 1))
    }

    /// The server of the automation `id`, `nil` for this Mac's and one not read.
    package func machine(ofAutomation id: UUID) -> HostID? {
        entry(id: id).flatMap { rowMachines[$0.slug] }
    }

    /// True when the row `key` is a server's that does not answer now: it shows as it was, and nothing goes to it.
    package func isOffline(_ key: String) -> Bool {
        guard let host = rowMachines[key] else { return false }
        return serverAutomations[host]?.client == nil
    }

    /// Why nothing goes to a server that does not answer.
    static func offlineRefusal(_ name: String) -> AutomationActionError {
        .refused(reason: "Read-only while \(name) is offline; changes aren't queued.")
    }

    /// Where the row `key` lives.
    ///
    /// - Throws: `AutomationActionError`: `.noSuchAutomation` without services or for a server not known,
    ///   `.refused` while its server does not answer.
    func home(ofRow key: String) throws(AutomationActionError) -> AutomationHome {
        guard let host = rowMachines[key] ?? server(inKey: key) else {
            guard let services else { throw .noSuchAutomation }
            return AutomationHome(store: services.store, host: services.host, slug: key, server: nil)
        }
        guard let source = serverAutomations[host] else { throw .noSuchAutomation }
        guard let client = source.client else { throw Self.offlineRefusal(source.name) }
        let automations = HostAutomations(client: client)
        let slug = String(key.dropLast(host.rawValue.count + 1))
        return AutomationHome(store: automations, host: automations, slug: slug, server: host)
    }

    /// Where the automation deleted from the row `key` was: a deleted row is no longer listed.
    func home(ofDeleted key: String) throws(AutomationActionError) -> AutomationHome {
        try home(ofRow: key)
    }

    /// The known server a row's key names after its folder's name; `nil` for this Mac's folder names, which hold
    /// no `@`.
    private func server(inKey key: String) -> HostID? {
        guard let at = key.lastIndex(of: "@") else { return nil }
        let host = HostID(rawValue: String(key[key.index(after: at)...]))
        return serverAutomations[host] != nil ? host : nil
    }

    /// Where the automation `id` lives: this Mac for one not read.
    func home(ofAutomation id: UUID) throws(AutomationActionError) -> AutomationHome {
        if let entry = entry(id: id), rowMachines[entry.slug] != nil { return try home(ofRow: entry.slug) }
        guard let services else { throw .noSuchAutomation }
        return AutomationHome(store: services.store, host: services.host, slug: entry(id: id)?.slug ?? "", server: nil)
    }

    /// The host of the runs of the automation `id`; `nil` while its server does not answer.
    func runHost(ofAutomation id: UUID) -> HostAutomations? {
        try? home(ofAutomation: id).host
    }

    /// Follows the automations of the servers that answer, and shows what was last read of those that do not.
    ///
    /// - Parameters:
    ///   - reached: The name and client of each server whose host answers now, by its host id.
    ///   - known: The name of every saved server, by its host id.
    ///   - cached: What was kept of each known server's automations, by its host id: shown while it does not answer.
    func syncServers(
        reached: [HostID: (name: String, client: HostClient)],
        known: [HostID: String],
        cached: [HostID: [AutomationEntry]]
    ) {
        guard services != nil else { return }
        for host in serverAutomations.keys where known[host] == nil {
            serverAutomations.removeValue(forKey: host)?.follow.forEach { $0.cancel() }
            serverAuthors[host] = nil
        }
        for (host, name) in known {
            var source = serverAutomations[host] ?? ServerAutomations(name: name, entries: cached[host] ?? [])
            source.name = name
            if source.entries.isEmpty, !source.isRead, let kept = cached[host] { source.entries = kept }
            let client = reached[host]?.client
            if source.client !== client {
                source.follow.forEach { $0.cancel() }
                source.follow = []
                source.client = client
                // What runs on a server that stopped answering is not known: none shows as running.
                if client == nil { source.running = [] }
                if let client { source.follow = follow(host, client) }
            }
            serverAutomations[host] = source
        }
        mergeMachines()
        mergeRuns()
    }

    private func follow(_ host: HostID, _ client: HostClient) -> [Task<Void, Never>] {
        let automations = HostAutomations(client: client)
        let changes = automations.changes()
        let runChanges = automations.runChanges()
        return [
            Task { [weak self] in
                await self?.reloadServer(host)
                for await _ in changes { await self?.reloadServer(host) }
            },
            Task { [weak self] in
                await self?.reloadServerRuns(host)
                for await _ in runChanges { await self?.reloadServerRuns(host) }
            },
        ]
    }

    /// Reads a server's automations again.
    func reloadServer(_ host: HostID) async {
        guard let client = serverAutomations[host]?.client else { return }
        serverAutomations[host]?.reads += 1
        let current = serverAutomations[host]?.reads ?? 0
        let automations = HostAutomations(client: client)
        // A host that did not answer leaves the rows as they were.
        guard let read = await automations.listIfRead() else { return }
        let waiting = Self.waitingVersions(read)
        let found = waiting.isEmpty ? [:] : await automations.authors(of: waiting)
        // Re-check after await: the server may have gone, or stopped answering, or a later read shown meanwhile.
        guard var source = serverAutomations[host], source.client === client, current > source.shownRead else { return }
        let isFirstRead = !source.isRead
        source.entries = read
        source.isRead = true
        source.shownRead = current
        serverAutomations[host] = source
        mergeMachines()
        if serverAuthors[host] != found { serverAuthors[host] = found }
        keep(read, of: host)
        app?.inboxOfAutomations.noteAutomationsChanged()
        await tellOfChanges(in: read, on: host, automations, isFirstRead: isFirstRead)
    }

    /// Tells once of each version of a server's automations that waits for Allow, as of this Mac's: the server keeps
    /// which the window told, and which its scheduler took note of while no window was there.
    private func tellOfChanges(
        in read: [AutomationEntry],
        on host: HostID,
        _ automations: HostAutomations,
        isFirstRead: Bool
    ) async {
        let fresh = read.filter { entry in
            guard let id = entry.automation?.id, let request = entry.allowRequest else { return false }
            return toldChanges[id] != request.hash
        }
        guard !fresh.isEmpty else { return }
        let versions = Self.waitingVersions(fresh)
        // A server that did not answer tells nothing now: its next read asks again.
        guard let told = await automations.told(versions, includingScheduler: isFirstRead) else { return }
        for entry in fresh {
            guard let id = entry.automation?.id, let hash = versions[id], toldChanges[id] != hash else { continue }
            toldChanges[id] = hash
            if told.contains(id) { continue }
            await noteTold(id, hash: hash, on: automations)
            app?.noticeCenter.post(
                .automation(.changed(automation: id, name: entry.displayName)),
                category: .needsYou,
                in: app?.settingsOrAppNoticeWindow
            )
        }
    }

    /// Notes on a server that the user knows version `hash` of its automation `id`: it tells of it no more.
    func noteTold(_ id: UUID, hash: String, on automations: HostAutomations) async {
        toldChanges[id] = hash
        do throws(AutomationStoreError) {
            try await automations.noteTold(id, hash: hash)
        } catch {
            let words = ErrorText.of(error)
            automationMachinesLog.error("A change's note was not kept on the server", detail: words)
        }
    }

    /// Reads a server's runs under way again.
    func reloadServerRuns(_ host: HostID) async {
        guard let client = serverAutomations[host]?.client else { return }
        // A host that did not answer leaves the runs as they were.
        guard let read = await HostAutomations(client: client).running() else { return }
        guard var source = serverAutomations[host], source.client === client else { return }
        source.running = read.sorted { $0.startedAt > $1.startedAt }
        serverAutomations[host] = source
        mergeRuns()
        runsRevision += 1
        app?.inboxOfAutomations.noteRunsChanged()
    }

    /// Keeps what was read of a server's automations, for while it does not answer.
    private func keep(_ read: [AutomationEntry], of host: HostID) {
        guard let machines = app?.machinesApp else { return }
        var cache = machines.machines.caches[host] ?? MachineCache()
        guard cache.automations != read else { return }
        cache.automations = read
        machines.machines.caches[host] = cache
        machines.keepCacheSoon(of: host)
    }

    /// Brings this Mac's rows and the servers' into one list: this Mac's first, then each server's by its name.
    func mergeMachines() {
        var merged = ownEntries
        var machines: [String: HostID] = [:]
        for (host, source) in serversInOrder {
            for var entry in source.entries {
                entry.slug = Self.rowKey(entry.slug, on: host)
                machines[entry.slug] = host
                merged.append(entry)
            }
        }
        if machines != rowMachines { rowMachines = machines }
        if merged != entries { entries = merged }
    }

    /// The servers whose automations the list shows, in its order after this Mac's.
    var serversInOrder: [(host: HostID, source: ServerAutomations)] {
        serverAutomations.sorted { ($0.value.name, $0.key.rawValue) < ($1.value.name, $1.key.rawValue) }
            .map { ($0.key, $0.value) }
    }

    /// Brings the runs under way of every machine into one list, newest first.
    func mergeRuns() {
        let merged = (ownRunning + serverAutomations.values.flatMap(\.running)).sorted { $0.startedAt > $1.startedAt }
        if merged != running { running = merged }
    }

    /// Stops following the servers' automations.
    func stopServers() {
        for source in serverAutomations.values { source.follow.forEach { $0.cancel() } }
    }
}
