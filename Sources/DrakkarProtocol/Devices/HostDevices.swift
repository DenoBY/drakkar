#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HostDevices: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// The current state first, and again whenever the following starts over.
    package func states() -> AsyncStream<DevicesState> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.devices], afterLag: .fromSnapshots) {
                    if let state = Self.state(in: delivery) { continuation.yield(state) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func state(in delivery: EventDelivery) -> DevicesState? {
        switch delivery {
        case .snapshot(_, let snapshots):
            return try? snapshots.first { $0.topic == .devices }?.payload.decode(DevicesState.self)
        case .event(let event):
            guard case .devices(let state) = event.body else { return nil }
            return state
        }
    }

    package func begin() async throws(HostError) -> DeviceCode {
        try await call(.begin)
    }

    package func connect(_ request: UUID) async throws(HostError) -> DevicesState {
        try await call(.connect(request: request))
    }

    package func cancel() async throws(HostError) -> DevicesState {
        try await call(.cancel)
    }

    package func remove(_ device: String) async throws(HostError) -> DevicesState {
        try await call(.remove(device: device))
    }

    package func unlock() async throws(HostError) -> DevicesState {
        try await call(.unlock)
    }

    package func setServers(_ servers: [DeviceServer]) async throws(HostError) -> DevicesState {
        try await call(.setServers(servers))
    }

    package func trust(of server: String) async throws(HostError) -> DeviceTrust {
        try await call(.trust(server: server))
    }

    package func serverKeeps(_ server: String, _ devices: [String]) async throws(HostError) -> DevicesState {
        try await call(.serverKeeps(server: server, devices: devices))
    }

    package func signature(of claim: DeviceWindowClaim) async throws(HostError) -> DeviceSignature {
        try await call(.proveWindow(claim))
    }

    private func call<Answer: Codable & Sendable>(_ call: DeviceCall) async throws(HostError) -> Answer {
        try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }
}

package struct HostServerDevices: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func challenge() async throws(HostError) -> DeviceChallenge {
        try await call(.challenge)
    }

    package func prove(owner: String, signature: String) async throws(HostError) {
        let _: Empty = try await call(.prove(owner: owner, signature: signature))
    }

    package func sync(_ trust: DeviceTrust) async throws(HostError) -> KeptDevices {
        try await call(.sync(trust))
    }

    /// None is sent again as a change: each holds only on the connection it was made for.
    private func call<Answer: Codable & Sendable>(_ call: ServerDeviceCall) async throws(HostError) -> Answer {
        try await client.call(RPCMethod(call.method, changesState: false), call)
    }
}
