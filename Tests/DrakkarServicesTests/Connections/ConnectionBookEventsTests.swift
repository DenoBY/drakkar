import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// What this Mac's engine tells of its connections over the Mac's own book: the deletes and their Undo, never a value
/// of Keychain.
@Suite(.hangGuard)
struct ConnectionBookEventsTests {
    private static let value = "sk_live_sentinel_5f2c"

    @Test("A delete, its Undo and the end of another tell no value, and the values stay until the end")
    func noValueInAnyEvent() async throws {
        let temp = try TempFolder()
        let keychain = FakeKeychain()
        let folder = AppSupportFolder(url: temp.url)
        let services = ConnectionServices(
            folder: folder,
            keychain: keychain,
            client: MCPClient(),
            processes: TestProcesses()
        )
        for name in ["OWN", "FREE"] {
            _ = try await services.config.saveFromForm(Connection(name: name, kind: .secret), replacing: nil)
            try await services.config.secrets.set(Self.value + name, for: name, in: name)
        }
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: DarwinPlatform(processes: TestProcesses()),
            storage: .inMemory,
            adapters: HostAgentAdapters([
                ClaudeHostAdapter(
                    folders: ClaudeFolders(
                        root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID())")
                    )
                )
            ]),
            connections: MacConnectionsBook(services: services, folder: folder, removesLeftValues: true),
            connectionUndoWindow: .milliseconds(300)
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        var deliveries = await client.events([.connectionBook]).makeAsyncIterator()
        var told: [String] = []
        func take() async throws {
            let delivery = try #require(try await deliveries.next())
            told.append("\(delivery)")
        }
        try await take()

        try await engine.deleteConnection("OWN", by: nil, origin: nil)
        try await take()
        #expect(keychain.items.values.contains(Self.value + "OWN"))
        try await engine.undoConnectionDelete("OWN", origin: nil)
        try await take()
        try await engine.deleteConnection("FREE", by: nil, origin: nil)
        try await take()
        #expect(keychain.items.values.contains(Self.value + "FREE"))
        try await take()
        #expect(await eventually { !keychain.items.values.contains(Self.value + "FREE") })
        #expect(keychain.items.values.contains(Self.value + "OWN"))

        #expect(told.count == 5)
        #expect(!told.contains { $0.contains(Self.value) }, "\(told)")
        await client.disconnect()
    }
}
