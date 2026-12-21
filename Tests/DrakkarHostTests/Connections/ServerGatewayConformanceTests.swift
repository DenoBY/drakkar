import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The gateway of connections every machine has, on a server", .hangGuard)
struct ServerGatewayConformanceTests {
    @Test(arguments: GatewayCheck.all)
    func theGatewayDoesAsOnEveryMachine(_ check: GatewayCheck) async throws {
        try await check.run(on: ServerGatewayMachine())
    }
}

private struct ServerGatewayMachine: GatewayMachine {
    /// Runs `ssh` as the check plays it, `curl` as ``FakeCurl`` does and a server as the tests run programs.
    private struct Processes: ProcessRunner {
        let ssh: any ProcessRunner
        let curl: FakeCurl

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            request.arguments.first == "ssh" ? ssh.stream(request) : curl.stream(request)
        }
    }

    func stand(_ setup: GatewaySetup) async throws -> GatewayStand {
        let store = ConnectionStore(folder: nil, log: .silent)
        let journal = ConnectionCallJournal(inMachineFolder: setup.folder, log: .silent)
        let curl = FakeCurl { request in
            let message = try? JSONDecoder().decode(JSONValue.self, from: Data(request.body.utf8))
            let reply = setup.http(
                GatewaySetup.HTTPAsk(authorization: request.headers["Authorization"], message: message)
            )
            return FakeCurl.Answer(status: reply.status, headers: reply.headers, body: reply.body)
        }
        let gateway = MachineConnectionGateway.server(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: .silent),
            processes: Processes(ssh: setup.ssh, curl: curl),
            environment: ["PATH": "/usr/bin:/bin"],
            folder: setup.folder,
            home: setup.folder.path(percentEncoded: false),
            journal: journal,
            callLimit: setup.callLimit,
            idleLimit: setup.idleLimit
        )
        let address = "https://mcp.example.test/mcp"
        return GatewayStand(gateway: gateway, journal: journal, address: address) { connection, values, binding in
            var synced = try connection.synced(binding: binding)
            if case .ssh(let server) = connection.kind {
                synced.keyPath = "~/.ssh/app_ed25519"
                synced.machine = "dev-1"
                synced.knownHosts = ["\(server.host) ssh-ed25519 AAAA"]
            }
            try await store.put(synced)
            for (secret, value) in values {
                try await store.putSecret(
                    SecretKey(connection: connection.name, name: secret),
                    value: value,
                    stamp: value
                )
            }
        }
    }
}
