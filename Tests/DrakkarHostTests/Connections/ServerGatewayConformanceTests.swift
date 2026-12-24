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

    @Test(
        .enabled(if: LoopbackHTTPServer.curlAvailable, "curl is not installed"),
        arguments: GatewayCheck.http + GatewayCheck.proxied
    )
    func theGatewayDoesSoOverRealHTTP(_ check: GatewayCheck) async throws {
        try await check.run(on: ServerGatewayMachine(realHTTP: true))
    }
}

private struct ServerGatewayMachine: GatewayMachine {
    private struct Processes: ProcessRunner {
        let ssh: any ProcessRunner
        let curl: any ProcessRunner

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            request.arguments.first == "ssh" ? ssh.stream(request) : curl.stream(request)
        }
    }

    var realHTTP = false

    func stand(_ setup: GatewaySetup) async throws -> GatewayStand {
        let store = ConnectionStore(folder: nil, log: .silent, proxy: setup.proxy)
        let journal = ConnectionCallJournal(inMachineFolder: setup.folder, log: .silent)
        let server = try realHTTP ? LoopbackHTTPServer { Self.reply(to: $0, by: setup) } : nil
        let curl: any ProcessRunner = server == nil ? Self.fakeCurl(setup) : TestProcesses()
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
        return GatewayStand(
            gateway: gateway,
            journal: journal,
            address: server?.address ?? "https://mcp.example.test/mcp",
            kept: server
        ) { connection, values, binding in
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

    private static func fakeCurl(_ setup: GatewaySetup) -> FakeCurl {
        FakeCurl { request in
            let ask = GatewaySetup.HTTPAsk(
                target: "/mcp",
                authorization: request.headers["Authorization"],
                message: message(in: Data(request.body.utf8))
            )
            let reply = setup.http(ask)
            return FakeCurl.Answer(status: reply.status, headers: reply.headers, body: reply.body)
        }
    }

    private static func reply(to request: LoopbackHTTPServer.Request, by setup: GatewaySetup)
        -> LoopbackHTTPServer.Reply
    {
        let ask = GatewaySetup.HTTPAsk(
            target: request.target,
            authorization: request.headersByLowercaseName["authorization"],
            proxyAuthorization: request.headersByLowercaseName["proxy-authorization"],
            message: message(in: request.body)
        )
        let reply = setup.http(ask)
        return LoopbackHTTPServer.Reply(status: reply.status, headers: reply.headers, body: reply.body)
    }

    private static func message(in body: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: body)
    }
}
