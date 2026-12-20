import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import OSLog
import Testing

@testable import DrakkarState

/// The page's changes reach the servers that sync connections: what the user allowed and its values, never an SSH key,
/// a change waiting for Allow only once allowed, renames and deletes, a bound folder only where its project has a
/// place, and nothing once the user turned the sync off.
@MainActor
@Suite("Connections synced to servers", .serialized, .hangGuard)
struct ConnectionsSyncTests {
    /// A value no log may hold.
    private static let value = "sync-secret-4f1c9e"
    private static let changed = "sync-secret-changed-b72d"
    private static let key = "-----BEGIN OPENSSH PRIVATE KEY----- sync-key-93ad"
    private static let passphrase = "sync-passphrase-5e07"

    private func box(host: String) -> Connection {
        Connection(name: "box", kind: .ssh(SSHServer(host: host, user: "deploy", key: .stored)))
    }

    @Test func thePagesChangesReachTheServerAndLeaveNoValueInALog() async throws {
        let started = Date()
        // What the app logs reaches the system log through the backend its composition root installs.
        LogBackends.install(DarwinLogBackend(file: nil))
        let fixture = try AutomationsFixture(syncsConnections: true)
        let project = await fixture.harness.open()
        let app = fixture.app
        let store = fixture.connections
        let server = try await SyncServer(adding: app.machines)
        server.answer(app.machines)
        let runner = try #require(app.connectionsSync)
        #expect(await eventually { runner.outcomes[server.name] == .synced(0) })

        // Saved from the form, it runs at once: the server gets it and its value.
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.setValue(Self.value, for: "API_KEY", in: "API_KEY")
        let apiKey = SecretKey(connection: "API_KEY", name: "API_KEY")
        #expect(await eventually { try await server.holds([apiKey: Self.value]) })
        #expect(try await server.kept().map(\.name) == ["API_KEY"])

        // A new value replaces the one there.
        try await store.setValue(Self.changed, for: "API_KEY", in: "API_KEY")
        #expect(await eventually { try await server.holds([apiKey: Self.changed]) })

        // An SSH connection goes, its key and passphrase never.
        try await store.save(box(host: "box-1.example"), replacing: nil)
        try await store.setSSHKey(Self.key, passphrase: Self.passphrase, in: "box")
        #expect(await eventually { try await server.kept().map(\.name).sorted() == ["API_KEY", "box"] })
        #expect(try await server.holds([apiKey: Self.changed]))

        // An agent's change waits for Allow: the server keeps the allowed version until the user allows it.
        let outside = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        try await outside.propose(box(host: "box-2.example"))
        await store.refresh()
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await host(of: "box", on: server) == "box-1.example")
        try await store.allow("box", shown: box(host: "box-2.example"))
        #expect(await eventually { try await host(of: "box", on: server) == "box-2.example" })

        // A rename moves the connection and its value there too.
        try await store.rename("API_KEY", to: "STRIPE_KEY")
        let stripe = SecretKey(connection: "STRIPE_KEY", name: "STRIPE_KEY")
        #expect(await eventually { try await server.kept().map(\.name).sorted() == ["STRIPE_KEY", "box"] })
        #expect(await eventually { try await server.holds([stripe: Self.changed]) })

        // Bound to a project with no place on the server, it leaves it; a place there brings it back, bound to it.
        try await store.addFolder("pay", moving: "STRIPE_KEY")
        let root = project.project.root.path(percentEncoded: false)
        try await store.bind(folder: "pay", to: ConnectionBinding(projects: [root]), notifying: false)
        #expect(await eventually { try await server.kept().map(\.name) == ["box"] })
        #expect(try await server.secrets().isEmpty)
        let place = URL(filePath: "/home/dev/projects/pay", directoryHint: .isDirectory)
        app.knownProjects.addPlace(ProjectPlace(hostId: server.hostId, path: place), toProjectAt: project.project.root)
        #expect(
            await eventually {
                try await server.kept().first { $0.name == "pay.STRIPE_KEY" }?.binding.keyed
                    == ConnectionBinding(projects: ["/home/dev/projects/pay"])
            }
        )
        #expect(try await server.holds([SecretKey(connection: "pay.STRIPE_KEY", name: "STRIPE_KEY"): Self.changed]))

        // A delete removes it there.
        try await store.delete("box")
        #expect(await eventually { try await server.kept().map(\.name) == ["pay.STRIPE_KEY"] })

        // Sync off: nothing of this Mac's connections stays on the server.
        app.machines.update(server.name) { $0.syncConnections = false }
        #expect(await eventually { try await server.kept().isEmpty })
        #expect(try await server.secrets().isEmpty)

        let logs = try OSLogStore(scope: .currentProcessIdentifier)
        let messages = try logs.getEntries(at: logs.position(date: started))
            .compactMap { $0 as? OSLogEntryLog }.filter { $0.subsystem == "dev.drakkar" }
        #expect(messages.contains { $0.composedMessage.contains("Synced connections") })
        for value in [Self.value, Self.changed, Self.key, Self.passphrase] {
            #expect(!messages.contains { $0.composedMessage.contains(value) })
        }
    }

    /// The host of the SSH connection `name` as the server keeps it.
    private func host(of name: String, on server: SyncServer) async throws -> String? {
        try await server.kept().first { $0.name == name }?.definition["host"]?.stringValue
    }
}
