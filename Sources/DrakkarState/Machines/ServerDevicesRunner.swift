import DrakkarModel
import DrakkarProtocol
import Foundation

package struct ServerOwnerFailure: Error, Hashable, Sendable, UserFacingError {
    package let sentence: String

    package init(sentence: String) {
        self.sentence = sentence
    }
}

@MainActor
package protocol ServerOwners: AnyObject {
    func trust(_ owner: String, on server: String) async throws(ServerOwnerFailure) -> ServerDeviceKeys
    func forget(_ owner: String, on server: String) async throws(ServerOwnerFailure)
}

package final class ServerDevicesRunner {
    private final class Lane {
        struct Delivered {
            let trust: DeviceTrust
            var rooms: Set<String>
            let kept: [String]
        }

        var name: String
        let hostId: HostID
        let client: HostClient
        var owner: String?
        var isProven = false
        var forgotten: Set<String> = []
        var delivered: Delivered?
        var running: Task<Void, Never>?
        var retrying: Task<Void, Never>?
        var failures = 0
        var again = false

        init(name: String, hostId: HostID, client: HostClient) {
            self.name = name
            self.hostId = hostId
            self.client = client
        }

        var id: String { hostId.rawValue }
    }

    private static let log = DrakkarLog(.machines)
    private static let firstRetry: Duration = .seconds(30)
    private static let longestRetry: Duration = .seconds(5 * 60)

    package weak var owners: (any ServerOwners)?
    private let machines: MachineStore
    private let devices: HostDevices
    private var delivery: DeviceDelivery?
    private var lanes: [String: Lane] = [:]
    private var keys: [String: ServerDeviceKeys] = [:]
    /// One missing from the machine list is not enough: a list that does not read is empty.
    private var left: Set<String> = []
    private var ownersTold: [String: String] = [:]
    private var withdrawn: Set<String> = []
    private let pause: @Sendable (Duration) async -> Void
    private var following: Task<Void, Never>?
    private var telling: Task<Void, Never>?

    package init(
        machines: MachineStore,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.machines = machines
        self.pause = pause
        devices = HostDevices(client: machines.thisMac.client)
    }

    package func start() {
        guard following == nil else { return }
        let client = machines.thisMac.client
        following = Task { [weak self] in
            for await delivery in client.follow([.devices], afterLag: .fromSnapshots) {
                guard !Task.isCancelled else { return }
                self?.take(delivery)
            }
        }
    }

    package func stop() {
        following?.cancel()
        following = nil
        telling?.cancel()
        for name in Array(lanes.keys) { end(name) }
        delivery = nil
    }

    private func take(_ news: EventDelivery) {
        switch news {
        case .snapshot(_, let snapshots):
            let payload = snapshots.first { $0.topic == .devices }?.payload
            take((try? payload?.decode(DevicesState.self))?.delivery)
        case .event(let event):
            if case .devices(let state) = event.body { take(state.delivery) }
        }
    }

    private func take(_ delivery: DeviceDelivery?) {
        self.delivery = delivery
        // A room it was put out of and let in again since is news to a server that waits for it.
        for lane in lanes.values { lane.delivered?.rooms.formIntersection(rooms(of: lane.id)) }
        guard delivery != nil else { return }
        tellServers()
        let known = lanes
        reachChanged()
        for (name, lane) in known where lanes[name] === lane { schedule(lane) }
    }

    package func reachChanged() {
        for name in lanes.keys where machines.reached[name]?.hostId != lanes[name]?.hostId { end(name) }
        for (name, reach) in machines.reached where lanes[name] == nil {
            guard !withdrawn.contains(reach.hostId.rawValue), let client = machines.link(of: name)?.client else {
                continue
            }
            let lane = Lane(name: name, hostId: reach.hostId, client: client)
            lanes[name] = lane
            schedule(lane)
        }
    }

    func renamed(_ old: String, to new: String) {
        if let lane = lanes.removeValue(forKey: old) {
            lane.name = new
            lanes[new] = lane
        }
        tellServers()
    }

    func left(_ host: HostID) {
        withdrawn.remove(host.rawValue)
        guard firstServer(of: host.rawValue) == nil else { return }
        left.insert(host.rawValue)
        keys[host.rawValue] = nil
        ownersTold[host.rawValue] = nil
        tellServers()
    }

    package func withdraw(from name: String, isReached: Bool) async {
        guard let host = machines.server(named: name)?.hostId, firstServer(of: host) == name,
            let owner = ownersTold[host] ?? delivery?.owner
        else { return }
        withdrawn.insert(host)
        let running = lanes[name]?.running
        end(name)
        // A command still under way would bring the trust back after it is taken.
        await running?.value
        do throws(ServerOwnerFailure) {
            guard isReached, let owners, let name = firstServer(of: host) else {
                throw ServerOwnerFailure(sentence: "The server is not connected.")
            }
            try await owners.forget(owner, on: name)
        } catch {
            Self.log.error("Remove: a server still trusts this Mac's devices", error: error, context: name)
        }
    }

    private func end(_ name: String) {
        let lane = lanes.removeValue(forKey: name)
        lane?.running?.cancel()
        lane?.retrying?.cancel()
    }

    private func rooms(of host: String) -> Set<String> {
        delivery?.servers.first { $0.server.id == host }?.rooms ?? []
    }

    private var servers: [DeviceServer] {
        let all = knownServers
        guard all.count > DeviceLimits.servers else { return all }
        let told = Set((delivery?.servers ?? []).map(\.server.id))
        let inOrder = all.filter { told.contains($0.id) } + all.filter { !told.contains($0.id) }
        let kept = Set(inOrder.prefix(DeviceLimits.servers).map(\.id))
        return all.filter { kept.contains($0.id) }
    }

    private var knownServers: [DeviceServer] {
        let told = (delivery?.servers ?? []).map(\.server).filter { !left.contains($0.id) }
        let saved = machines.servers.compactMap { server -> DeviceServer? in
            guard let id = server.hostId, !left.contains(id), server.name == firstServer(of: id) else { return nil }
            let known = told.first { $0.id == id }.map { ServerDeviceKeys(link: $0.link, relay: $0.relay) }
            return (keys[id] ?? known).map {
                DeviceServer(id: id, name: PlainLine(server.name).text, link: $0.link, relay: $0.relay)
            }
        }
        let ids = Set(saved.map(\.id))
        return saved + told.filter { !ids.contains($0.id) }
    }

    /// A server that names the host of another as its own must not take its place on the devices.
    private func firstServer(of host: String) -> String? {
        machines.servers.first { $0.hostId == host }?.name
    }

    private func tellServers() {
        guard following != nil, delivery != nil, telling == nil else { return }
        telling = Task { [weak self] in
            await self?.tell()
        }
    }

    private func tell() async {
        defer { telling = nil }
        while let delivery, !Task.isCancelled {
            let servers = servers
            guard servers != delivery.servers.map(\.server) else { return }
            do throws(HostError) {
                take((try await devices.setServers(servers)).delivery)
                if servers == self.servers { return }
            } catch {
                Self.log.error("The servers are not told to this Mac's devices", error: error)
                return
            }
        }
    }

    private func schedule(_ lane: Lane) {
        guard following != nil, delivery != nil else { return }
        guard lane.running == nil else {
            lane.again = true
            return
        }
        lane.retrying?.cancel()
        lane.running = Task { [weak self] in
            await self?.run(lane)
        }
    }

    private func run(_ lane: Lane) async {
        var isDelivered = false
        do {
            try await deliver(over: lane)
            isDelivered = true
        } catch {
            if case HostError.unauthorized = error { (lane.owner, lane.isProven) = (nil, false) }
            if isOpen(lane) {
                Self.log.error("The devices are not delivered to a server", error: error, context: lane.name)
            }
        }
        lane.running = nil
        guard isOpen(lane) else { return }
        lane.failures = isDelivered ? 0 : lane.failures + 1
        if lane.again {
            lane.again = false
            schedule(lane)
        } else if !isDelivered {
            retry(lane)
        }
    }

    private func retry(_ lane: Lane) {
        let wait = min(Self.firstRetry * (1 << min(lane.failures - 1, 4)), Self.longestRetry)
        let pause = self.pause
        lane.retrying = Task { [weak self] in
            await pause(wait)
            guard let self, isOpen(lane) else { return }
            schedule(lane)
        }
    }

    private func isOpen(_ lane: Lane) -> Bool { !Task.isCancelled && lanes[lane.name] === lane }

    private func requireOpen(_ lane: Lane) throws {
        guard isOpen(lane) else { throw CancellationError() }
    }

    private func deliver(over lane: Lane) async throws {
        guard let delivery, let owners, firstServer(of: lane.id) == lane.name else { return }
        for lost in delivery.lostOwners where !lane.forgotten.contains(lost) {
            try await owners.forget(lost, on: lane.name)
            try requireOpen(lane)
            lane.forgotten.insert(lost)
        }
        if let owner = delivery.owner {
            if lane.owner != owner { try await trust(owner, over: lane, by: owners) }
            try await bring(owner, over: lane)
        } else {
            _ = try await devices.serverKeeps(lane.id, [])
        }
    }

    private func trust(_ owner: String, over lane: Lane, by owners: any ServerOwners) async throws {
        ownersTold[lane.id] = owner
        let given = try await owners.trust(owner, on: lane.name)
        try requireOpen(lane)
        // Checked here: the list of all servers would be refused for the keys of one.
        let others = knownServers.filter { $0.id != lane.id }
        let taken = Set(others.flatMap { [$0.link, $0.relay] })
        guard given.areTwoKeys, taken.isDisjoint(with: [given.link, given.relay]) else {
            throw ServerOwnerFailure(sentence: "The server's keys are not its own.")
        }
        (lane.owner, lane.isProven) = (owner, false)
        keys[lane.id] = given
        left.remove(lane.id)
    }

    private func bring(_ owner: String, over lane: Lane) async throws {
        tellServers()
        await telling?.value
        try requireOpen(lane)
        guard servers.contains(where: { $0.id == lane.id }) else {
            throw ServerOwnerFailure(sentence: "Devices reach no more than \(DeviceLimits.servers) servers.")
        }
        let rooms = rooms(of: lane.id)
        let trust = try await devices.trust(of: lane.id)
        try requireOpen(lane)
        if let delivered = lane.delivered, delivered.trust == trust, rooms.isSubset(of: delivered.rooms) {
            _ = try await devices.serverKeeps(lane.id, delivered.kept)
            return
        }
        if !lane.isProven {
            try await prove(owner, over: lane)
            try requireOpen(lane)
            lane.isProven = true
        }
        let kept = try await HostServerDevices(client: lane.client).sync(trust)
        try requireOpen(lane)
        lane.delivered = Lane.Delivered(trust: trust, rooms: rooms, kept: kept.devices)
        _ = try await devices.serverKeeps(lane.id, kept.devices)
    }

    private func prove(_ owner: String, over lane: Lane) async throws {
        let server = HostServerDevices(client: lane.client)
        let given = try await server.challenge()
        guard let run = await lane.client.run else { throw HostError.offline }
        // The host is the one this Mac knows, not one the server names: it could have another's number signed.
        let claim = DeviceWindowClaim(
            hostId: lane.hostId,
            run: run,
            connection: given.connection,
            challenge: given.challenge
        )
        let signed = try await devices.signature(of: claim)
        try await server.prove(owner: owner, signature: signed.signature)
    }
}
