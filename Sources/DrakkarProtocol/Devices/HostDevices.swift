package struct HostDevices: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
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
