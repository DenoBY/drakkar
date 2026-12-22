import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The sign-ins every machine has, on a server", .hangGuard)
struct ServerSignInConformanceTests {
    @Test(arguments: SignInCheck.all)
    func theSignInsDoAsOnEveryMachine(_ check: SignInCheck) async throws {
        try await check.run(on: ServerSignInMachine())
    }
}

private struct ServerSignInMachine: SignInCheckMachine {
    private static let url = "https://mcp.example.test/mcp"

    func stand(_ setup: SignInSetup) async throws -> SignInStand {
        let store = ConnectionStore(
            folder: setup.folder.appending(path: ConnectionStore.folderName, directoryHint: .isDirectory),
            log: .silent,
            signInLockWaitLimit: setup.lockWaitLimit,
            now: setup.now
        )
        let curl = FakeCurl { request in
            let ask = SignInSetup.Ask(path: URL(string: request.url)?.path ?? "", body: request.body)
            let reply = setup.authorizationServer(ask)
            return FakeCurl.Answer(status: reply.status, body: reply.body, hold: reply.hold)
        }
        let signIns = store.machineSignIns(processes: curl, folder: setup.folder)
        let background = TaskBag()
        return SignInStand(
            serverURL: Self.url,
            issuer: "https://auth.example.test",
            add: { name in
                let server: JSONValue = ["url": .string(Self.url)]
                let definition: JSONValue = ["name": .string(name), "kind": "mcp", "server": server]
                try await store.put(SyncedConnection(name: name, definition: definition, binding: .none))
            },
            keep: { try await signIns.keep($0, of: $1, unlessRenamedSince: $2) },
            renames: { signIns.renames(of: $0) },
            lock: { await signIns.lock($0) },
            record: { await store.signIns.signIn(of: $0) },
            authorization: { try await signIns.authorization(for: $0, serverURL: Self.url, rejected: $1) },
            signOut: { try await signIns.signOut($0) },
            noteClientUnknown: { try await signIns.noteClientUnknown($0, of: $1) },
            rename: { try await signIns.rename(from: $0, to: $1) },
            delete: { name in
                try await store.delete([name])
                try await signIns.signOutDeleted([name], revoking: background)
                await background.ended()
            }
        )
    }
}
