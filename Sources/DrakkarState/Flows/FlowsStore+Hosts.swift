import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// A host the flows go to: this Mac's, or a server's of the machine list.
enum FlowsHost: Hashable {
    case thisMac
    case server(String)
}

/// What the store keeps of a host it sends the flows to.
struct FollowedFlowsHost {
    let client: HostClient
    /// The version of the copy the host last took since it connected, `nil` before one.
    private(set) var sent: String?
    /// How many times the host connected since the store followed it: a sending that began before the last connection
    /// may have reached the host that connection replaced.
    private(set) var connection = 0
    /// The sending under way, which the next waits for: the host takes the copies in the order they changed.
    var sending: Task<Void, Never>?
    /// Following the host's handshakes and its agents' proposals.
    let following: [Task<Void, Never>]
    /// The next sending after one the host refused, while it waits.
    var retry: Task<Void, Never>?
    /// The proposals of the host's agents the store took that the host was not told of yet.
    var untold: Set<UUID> = []

    init(client: HostClient, following: [Task<Void, Never>]) {
        self.client = client
        self.following = following
    }

    /// Notes that the host connected again: it may have lost its copy, or kept one the flows changed after.
    mutating func connected() {
        connection += 1
        sent = nil
    }

    /// Notes that the host took the copy `version` sent while ``connection`` was `connection`; one sent before the
    /// last connection says nothing of the host now.
    mutating func took(_ version: String, sentOn connection: Int) {
        guard connection == self.connection else { return }
        sent = version
    }
}

// Every host keeps a copy of the Mac's flows, which its checks, plugins and Always rules read with or without the Mac
// (`flows.sync`): the store sends it each time the flows change and each time a host connects, this Mac's host first,
// whose agents' starts wait for it. A host's agents' changes of the flows come back as proposals, which the store
// takes as changes of its own agents (``FlowsStore/take(_:from:)``).
extension FlowsStore {
    /// The flows as the hosts keep them.
    var copy: FlowsCopy {
        FlowsCopy(
            flows: flows,
            awaiting: awaitingApproval,
            defaultFlow: app?.settings.defaultFlow,
            // A server's agents change their project's own flow only while it is not shared, as this Mac's do.
            shared: sharedFlows,
            requests: Array(requests.values)
        )
    }

    /// Follows this Mac's host and every server of the machine list, as long as it is listed.
    func followHosts() {
        guard let app else { return }
        follow(.thisMac, client: app.machines.thisMac.client)
        followServers()
    }

    /// Stops following every host.
    func stopFollowingHosts() {
        for host in Array(hosts.keys) { stopFollowing(host) }
    }

    /// Waits until this Mac's host has the flows as they are now, as an agent's start does: its session's Always rules
    /// and its checks come from them.
    func sentToThisMac() async {
        await syncing?.value
        await hosts[.thisMac]?.sending?.value
    }

    /// Sends the flows to every host that does not have them, this Mac's first; waits for this Mac's host only.
    func sendToHosts() async {
        for host in hosts.keys where host != .thisMac {
            _ = send(to: host)
        }
        await send(to: .thisMac)?.value
    }

    private func followServers() {
        guard let machines = app?.machines else { return }
        let names = withObservationTracking {
            machines.servers.map(\.name)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followServers() }
        }
        for name in names {
            if let client = machines.link(of: name)?.client { follow(.server(name), client: client) }
        }
        for case .server(let name) in Array(hosts.keys) where !names.contains(name) {
            stopFollowing(.server(name))
        }
    }

    private func follow(_ host: FlowsHost, client: HostClient) {
        if let followed = hosts[host], followed.client === client { return }
        stopFollowing(host)
        let connections = Task { [weak self] in
            for await _ in await client.connections() {
                self?.hosts[host]?.connected()
                _ = self?.send(to: host)
                await self?.tellTaken(to: host)
            }
        }
        let proposals = Task { [weak self] in
            for await waiting in HostFlows(client: client).waiting() {
                await self?.take(waiting, from: host)
            }
        }
        hosts[host] = FollowedFlowsHost(client: client, following: [connections, proposals])
    }

    private func stopFollowing(_ host: FlowsHost) {
        guard let followed = hosts.removeValue(forKey: host) else { return }
        missingPrograms[host] = nil
        for task in followed.following { task.cancel() }
        followed.retry?.cancel()
    }

    /// Sends the flows to `host` after what was sent to it before, unless it has them.
    ///
    /// - Returns: The sending, `nil` for a host the store does not follow.
    @discardableResult
    private func send(to host: FlowsHost) -> Task<Void, Never>? {
        guard let followed = hosts[host] else { return nil }
        let previous = followed.sending
        let sending = Task { [weak self] in
            await previous?.value
            await self?.sendNow(to: host, client: followed.client)
        }
        hosts[host]?.sending = sending
        return sending
    }

    private func sendNow(to host: FlowsHost, client: HostClient) async {
        guard isLoaded, let followed = hosts[host], followed.client === client else { return }
        let copy = copy
        guard followed.sent != copy.version else { return }
        do {
            let missing = try await HostFlows(client: client).sync(copy)
            // Re-check after await: the host may have been replaced, or connected again meanwhile.
            if hosts[host]?.client === client {
                hosts[host]?.took(copy.version, sentOn: followed.connection)
                if missingPrograms[host] ?? [] != missing { missingPrograms[host] = missing }
            }
        } catch {
            Self.hostsLog.info("The flows did not reach a host", error: error)
            // An offline host, or one of another build, gets the flows when it connects again (``follow(_:client:)``);
            // one that refused them, a moment later.
            guard error != .offline, error != .versionMismatch, hosts[host]?.client === client,
                hosts[host]?.retry == nil
            else { return }
            hosts[host]?.retry = Task { [weak self] in
                try? await Task.sleep(for: FlowsStore.retryDelay)
                guard !Task.isCancelled else { return }
                self?.hosts[host]?.retry = nil
                _ = self?.send(to: host)
            }
        }
    }

    /// How long the store waits to send the flows again to a host that refused them.
    static let retryDelay = Duration.seconds(1)

    /// The programs the scripts of line `id` of `flow` need and a machine lacks: `myserver has no /usr/bin/python3`.
    package func missingPrograms(of id: String, in flow: String) -> [String] {
        let ref = FlowLineRef(flow: flow, line: id)
        return missingPrograms.flatMap { host, missing in
            let machine = if case .server(let name) = host { name } else { "this Mac" }
            return missing.filter { $0.line == ref }.map { "\(machine) has no \($0.program)" }
        }.sorted()
    }

    static let hostsLog = DrakkarLog(.flows)
}
