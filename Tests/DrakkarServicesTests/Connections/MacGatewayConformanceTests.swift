import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The gateway of connections every machine has, on this Mac", .hangGuard)
struct MacGatewayConformanceTests {
    @Test(arguments: GatewayCheck.all + GatewayCheck.proxied)
    func theGatewayDoesAsOnEveryMachine(_ check: GatewayCheck) async throws {
        try await check.run(on: MacGatewayMachine())
    }
}

private struct MacGatewayMachine: GatewayMachine {
    func stand(_ setup: GatewaySetup) async throws -> GatewayStand {
        let support = AppSupportFolder(url: setup.folder)
        let keychain = FakeKeychain()
        let config = ConnectionsConfig(folder: support, keychain: keychain, proxy: setup.proxy)
        let journal = ConnectionServices.callJournal(of: support)
        let http = try await FakeHTTPServer { request in
            let reply = setup.http(
                GatewaySetup.HTTPAsk(
                    target: request.path,
                    authorization: request.headers["authorization"],
                    proxyAuthorization: request.headers["proxy-authorization"],
                    message: request.json
                )
            )
            return FakeHTTPServer.Response(status: reply.status, headers: reply.headers, body: reply.body)
        }
        let gateway = MachineConnectionGateway.mac(
            config: config,
            client: MCPClient(environment: { ["PATH": "/usr/bin:/bin"] }, directory: setup.folder),
            ssh: SSHConnectionRunner(folder: support, connections: config, processes: setup.ssh),
            journal: journal,
            callLimit: setup.callLimit,
            idleLimit: setup.idleLimit
        )
        let hosts = SSHKnownHosts(folder: support, processes: setup.ssh)
        let save: GatewayStand.Save = { connection, values, binding in
            for (secret, value) in values { try await keychain.store(value, for: "\(connection.name)/\(secret)") }
            let current = await config.snapshot().entry(named: connection.name)?.current
            _ = try await config.saveFromForm(connection, replacing: current)
            try await config.bind(connection: connection.name, to: binding)
            if case .ssh(let server) = connection.kind {
                try hosts.confirm([SSHHostKey(line: "\(server.host) ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
            }
        }
        return GatewayStand(gateway: gateway, journal: journal, address: http.url, kept: http, save: save)
    }
}
