import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The sign-ins every machine has, on this Mac", .hangGuard)
struct MacSignInConformanceTests {
    @Test(arguments: SignInCheck.all)
    func theSignInsDoAsOnEveryMachine(_ check: SignInCheck) async throws {
        try await check.run(on: MacSignInMachine())
    }
}

private struct MacSignInMachine: SignInCheckMachine {
    func stand(_ setup: SignInSetup) async throws -> SignInStand {
        let support = AppSupportFolder(url: setup.folder)
        let services = ConnectionServices(
            folder: support,
            keychain: FakeKeychain(),
            client: MCPClient(),
            processes: TestProcesses()
        )
        let config = services.config
        let book = MacConnectionsBook(services: services, folder: support, removesLeftValues: false)
        let signIns = ConnectionSignIns(
            secrets: config.secrets,
            folder: support,
            lockWaitLimit: setup.lockWaitLimit,
            now: setup.now
        )
        let http = try await FakeHTTPServer { request in
            let ask = SignInSetup.Ask(path: request.path, body: String(bytes: request.body, encoding: .utf8) ?? "")
            let reply = setup.authorizationServer(ask)
            return FakeHTTPServer.Response(status: reply.status, body: reply.body, hold: reply.hold)
        }
        let url = http.url
        return SignInStand(
            serverURL: url,
            issuer: "http://127.0.0.1:\(http.port)",
            kept: http,
            add: { name in
                let server = MCPHTTPServer(url: url)
                _ = try await config.saveFromForm(Connection(name: name, kind: .mcpHTTP(server)), replacing: nil)
            },
            keep: { try await config.signIns.records.keep($0, of: $1, unlessRenamedSince: $2) },
            renames: { config.signIns.records.renames(of: $0) },
            lock: { await config.signIns.records.lock($0) },
            record: { try await signIns.record(of: $0) },
            authorization: { try await signIns.records.authorization(for: $0, serverURL: url, rejected: $1) },
            signOut: { try await signIns.signOut($0) },
            noteClientUnknown: { try await signIns.records.noteClientUnknown($0, of: $1) },
            rename: { try await config.rename($0, to: $1) },
            delete: { name in
                _ = try await book.remove(name, answering: nil)
                let background = TaskBag()
                try await book.eraseValues(of: name, revoking: background)
                await background.ended()
            }
        )
    }
}
