import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The engine of the user's Mac over its own book, on a test's folder and a fake Keychain, with a client that keeps
/// every byte the engine sent it.
struct MacBookEngine {
    static let root = "/Users/u/shop"

    let temp: TempFolder
    let keychain: FakeKeychain
    let services: ConnectionServices
    let macBook: MacConnectionsBook
    let engine: HostEngine
    let client: HostClient
    /// Every byte the engine sent the client.
    let received: WireBytes

    var book: HostConnectionBook { HostConnectionBook(client: client) }
    var config: ConnectionsConfig { services.config }

    init(undoWindow: Duration = RemovedConnection.undoWindow, watcher: any FolderWatcher = FSEventsWatcher())
        async throws
    {
        temp = try TempFolder()
        keychain = FakeKeychain()
        let folder = AppSupportFolder(url: temp.url)
        services = ConnectionServices(
            folder: folder,
            keychain: keychain,
            client: MCPClient(),
            processes: TestProcesses()
        )
        macBook = MacConnectionsBook(services: services, folder: folder, removesLeftValues: false)
        engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: DarwinPlatform(processes: TestProcesses(), watcher: watcher),
            storage: .inMemory,
            adapters: Self.adapters,
            connections: macBook,
            seams: HostEngine.TestSeams(connectionUndoWindow: undoWindow)
        )
        client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        let recording = RecordingTransport(await engine.connectInMemory())
        received = recording.received
        try await client.connect(over: recording)
    }

    /// An agent adapter with no agent's files.
    static var adapters: HostAgentAdapters {
        HostAgentAdapters([
            ClaudeHostAdapter(
                folders: ClaudeFolders(
                    root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID())")
                )
            )
        ])
    }

    /// Saves `connection` as the user would, allowed, with `values` in Keychain.
    func add(_ connection: Connection, values: [String: String] = [:]) async throws {
        _ = try await config.saveFromForm(connection, replacing: nil)
        for (secret, value) in values { try await config.secrets.set(value, for: secret, in: connection.name) }
    }

    func value(_ secret: String, in connection: String) -> String? {
        keychain.items["\(connection)/\(secret)"]
    }
}

/// The bytes one side of a connection got.
final class WireBytes: Sendable {
    private let bytes = Mutex<[UInt8]>([])

    func append(_ chunk: [UInt8]) {
        bytes.withLock { $0 += chunk }
    }

    /// Whether `text` is somewhere in them.
    func contains(_ text: String) -> Bool {
        let needle = Array(text.utf8)
        return bytes.withLock { bytes in
            guard bytes.count >= needle.count else { return false }
            return (0...(bytes.count - needle.count)).contains { bytes[$0..<$0 + needle.count].elementsEqual(needle) }
        }
    }

    var isEmpty: Bool { bytes.withLock { $0.isEmpty } }
}

/// A transport that keeps every byte it brings in.
final class RecordingTransport: HostTransport {
    let incoming: AsyncStream<[UInt8]>
    let received = WireBytes()
    private let inner: any HostTransport

    init(_ inner: any HostTransport) {
        self.inner = inner
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        incoming = stream
        let received = received
        Task {
            for await chunk in inner.incoming {
                received.append(chunk)
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        try await inner.send(bytes)
    }

    func close() async {
        await inner.close()
    }
}

/// `connectionBook.*`: what Settings › Connections reads and changes of the Mac's connections through its engine, each
/// call over the wire as the window makes it.
@Suite(.hangGuard)
struct ConnectionBookCallTests {
    private static let tracker = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp", headers: ["Authorization": "Bearer ${TOKEN}"]))
    )
    private static let box = Connection(name: "ops.box", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))

    @Test("The view holds the snapshot as the files read, with what an agent asks for")
    func view() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Connection(name: "OWN", kind: .secret), values: ["OWN": "v"])
        try await fixture.add(Self.tracker)
        try await fixture.add(Self.box)
        try await fixture.config.bind(connection: "OWN", to: ConnectionBinding(projects: [MacBookEngine.root]))
        let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date(timeIntervalSince1970: 1_000))
        let changed = Connection(name: "tracker", kind: .mcpHTTP(MCPHTTPServer(url: "https://other.example/mcp")))
        _ = try await fixture.macBook.ask(changed, by: author, asNew: false)

        let view = try await fixture.book.view()
        var local = await fixture.config.snapshot()
        local.fileChanged = view.fileChanged
        #expect(view == local)
        #expect(view.shownRequest(about: "tracker")?.request.author == author)
        await fixture.client.disconnect()
    }

    @Test("Only set or not: a value Keychain has is true, one it has not false")
    func secretsSet() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Self.tracker, values: ["TOKEN": "t"])
        try await fixture.add(Self.box)
        let set = try await fixture.book.secretsSet([
            "tracker": ["TOKEN"], "ops.box": [SSHServer.keySecretName],
        ])
        #expect(set == ["tracker": ["TOKEN": true], "ops.box": [SSHServer.keySecretName: false]])
        await fixture.client.disconnect()
    }

    @Test("Save adds and changes, Allow takes what was shown")
    func saveAndAllow() async throws {
        let fixture = try await MacBookEngine()
        #expect(try await fixture.book.save(Self.tracker, replacing: nil) == .allowed)
        var changed = Self.tracker
        changed.environment = .staging
        #expect(try await fixture.book.save(changed, replacing: Self.tracker) == .allowed)
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == changed)

        let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date())
        var proposed = changed
        proposed.kind = .mcpHTTP(MCPHTTPServer(url: "https://other.example/mcp"))
        try await fixture.config.editFile(proposed)
        try await fixture.book.allow("tracker", shown: proposed)
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.change == nil)

        _ = try await fixture.macBook.ask(changed, by: author, asNew: false)
        let shown = try #require(try await fixture.book.view().shownRequest(about: "tracker"))
        #expect(try await fixture.book.allow(shown, users: []) == nil)
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == changed)
        await #expect(throws: HostError.connections(.changedSinceShown("tracker"))) {
            _ = try await fixture.book.decline(shown)
        }

        await #expect(throws: HostError.self) { try await fixture.book.save(Self.tracker, replacing: nil) }
        await fixture.client.disconnect()
    }

    @Test("An agent's deletion the user allows is refused while an automation uses it, else gone with its Undo")
    func allowDeletion() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Self.tracker, values: ["TOKEN": "t"])
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date())
        _ = try await fixture.macBook.askDelete("tracker", by: author)
        let shown = try #require(try await fixture.book.view().shownRequest(about: "tracker"))
        for users in [nil, [ConnectionUser(name: "Nightly", projectPath: nil)]] {
            await #expect(throws: HostError.self) { _ = try await fixture.book.allow(shown, users: users) }
        }
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == Self.tracker)

        #expect(try await fixture.book.allow(shown, users: []) != nil)
        #expect(await fixture.config.snapshot().entry(named: "tracker") == nil)
        #expect(fixture.value("TOKEN", in: "tracker") == "t")
        try await fixture.book.undoDelete("tracker")
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == Self.tracker)
        await fixture.client.disconnect()
    }

    @Test("Declining a connection an agent added deletes it; its Undo puts it back waiting")
    func declineAddition() async throws {
        let fixture = try await MacBookEngine()
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date())
        let asked = try await fixture.macBook.ask(Self.tracker, by: author, asNew: true)
        try await fixture.config.bind(connection: "tracker", to: ConnectionBinding(projects: [MacBookEngine.root]))
        let shown = try #require(try await fixture.book.view().shownRequest(about: "tracker"))
        #expect(try await fixture.book.decline(shown) != nil)
        let declined = await fixture.config.snapshot()
        #expect(declined.entry(named: "tracker") == nil && declined.requests.isEmpty)
        #expect(declined.bindings.own("tracker") == .none)

        try await fixture.book.undoDelete("tracker")
        #expect(await fixture.config.snapshot().shownRequest(about: "tracker")?.request == asked)
        await fixture.client.disconnect()
    }

    @Test("Renames and folders give the new names and move the values")
    func namesAndFolders() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Connection(name: "OWN", kind: .secret), values: ["OWN": "v"])
        try await fixture.add(Self.tracker, values: ["TOKEN": "t"])

        #expect(try await fixture.book.rename("OWN", to: "MINE") == [ConnectionRename(from: "OWN", to: "MINE")])
        #expect(fixture.value("MINE", in: "MINE") == "v")
        #expect(
            try await fixture.book.addFolder("ops", moving: "tracker") == [
                ConnectionRename(from: "tracker", to: "ops.tracker")
            ]
        )
        #expect(fixture.value("TOKEN", in: "ops.tracker") == "t")
        #expect(try await fixture.book.addFolder("empty", moving: nil).isEmpty)
        #expect(
            try await fixture.book.renameFolder("ops", to: "dev") == [
                ConnectionRename(from: "ops.tracker", to: "dev.tracker")
            ]
        )
        #expect(
            try await fixture.book.file("dev.tracker", in: nil) == [
                ConnectionRename(from: "dev.tracker", to: "tracker")
            ]
        )
        #expect(
            try await fixture.book.move(.connection("tracker"), to: ConnectionListPlace(folder: "dev")) == [
                ConnectionRename(from: "tracker", to: "dev.tracker")
            ]
        )
        #expect(try await fixture.book.deleteFolder("dev") == [ConnectionRename(from: "dev.tracker", to: "tracker")])
        let snapshot = await fixture.config.snapshot()
        #expect(Set(snapshot.entries.map(\.name)) == ["MINE", "tracker"])
        #expect(snapshot.folderNames == ["empty"])
        #expect(fixture.value("TOKEN", in: "tracker") == "t")
        await fixture.client.disconnect()
    }

    @Test("Bind binds a connection and a folder")
    func bind() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Self.box)
        let binding = ConnectionBinding(projects: [MacBookEngine.root])
        try await fixture.book.bind(.connection("ops.box"), to: binding)
        try await fixture.book.bind(.folder("ops"), to: binding)
        let bindings = await fixture.config.snapshot().bindings
        #expect(bindings.own("ops.box") == binding)
        #expect(bindings.folder("ops") == binding)
        await fixture.client.disconnect()
    }

    @Test("Delete keeps the values for its Undo, which the topic lists, and Undo puts it back")
    func deleteAndUndo() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Connection(name: "OWN", kind: .secret), values: ["OWN": "v"])

        let until = try await fixture.book.delete("OWN")
        #expect(until > Date())
        #expect(await fixture.config.snapshot().entry(named: "OWN") == nil)
        #expect(try await Self.deleting(fixture) == ["OWN"])
        #expect(fixture.value("OWN", in: "OWN") == "v")

        try await fixture.book.undoDelete("OWN")
        #expect(await fixture.config.snapshot().entry(named: "OWN") != nil)
        #expect(try await Self.deleting(fixture).isEmpty)
        await #expect(throws: HostError.self) { try await fixture.book.undoDelete("OWN") }
        await fixture.client.disconnect()
    }

    /// The deleted connections whose Undo works, as a new subscriber to `connectionBook` is told.
    private static func deleting(_ fixture: MacBookEngine) async throws -> [String] {
        var deliveries = await fixture.client.events([.connectionBook]).makeAsyncIterator()
        guard case .snapshot(_, let topics)? = try await deliveries.next(),
            let payload = topics.first(where: { $0.topic == .connectionBook })?.payload
        else {
            Issue.record("No snapshot came")
            return []
        }
        return try payload.decode(ConnectionBookSnapshot.self).deleting.map(\.name)
    }

    @Test("A value set goes to Keychain only")
    func setValues() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Self.tracker)
        try await fixture.book.setValues(["TOKEN": SecretValue("new")], in: "tracker")
        #expect(fixture.value("TOKEN", in: "tracker") == "new")
        #expect(try await fixture.book.secretsSet(["tracker": ["TOKEN"]]) == ["tracker": ["TOKEN": true]])
        await fixture.client.disconnect()
    }

    @Test("Additions: values first, the settings with Commit; Take back leaves Keychain and the files as they were")
    func stagedAdditions() async throws {
        let fixture = try await MacBookEngine()
        let added = ConnectionAddition(connection: Self.tracker, values: ["TOKEN": SecretValue("t")])

        let dropped = try await fixture.book.stage([added])
        #expect(fixture.value("TOKEN", in: "tracker") == "t")
        #expect(await fixture.config.snapshot().entry(named: "tracker") == nil)
        try await fixture.book.takeBack(dropped)
        #expect(fixture.value("TOKEN", in: "tracker") == nil)
        await #expect(throws: HostError.self) { try await fixture.book.commit(dropped) }

        let kept = try await fixture.book.stage([added])
        try await fixture.book.commit(kept)
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == Self.tracker)
        #expect(fixture.value("TOKEN", in: "tracker") == "t")

        do {
            _ = try await fixture.book.stage([added])
            Issue.record("A taken name was staged")
        } catch {
            #expect(error == .connections(.nameTaken("tracker")))
        }
        await fixture.client.disconnect()
    }

    @Test("A new key: Commit saves it, Take back puts back the key there was")
    func stagedKey() async throws {
        let fixture = try await MacBookEngine()
        let key = SSHServer.keySecretName
        try await fixture.add(Self.box, values: [key: "old"])
        var changed = Self.box
        changed.kind = .ssh(SSHServer(host: "h2", user: "u", key: .stored))

        let dropped = try await fixture.book.stageKey([key: SecretValue("new")], of: changed, replacing: Self.box)
        #expect(fixture.value(key, in: "ops.box") == "new")
        try await fixture.book.takeBack(dropped)
        #expect(fixture.value(key, in: "ops.box") == "old")
        #expect(await fixture.config.snapshot().entry(named: "ops.box")?.allowed == Self.box)

        let kept = try await fixture.book.stageKey([key: SecretValue("new")], of: changed, replacing: Self.box)
        try await fixture.book.commit(kept)
        #expect(fixture.value(key, in: "ops.box") == "new")
        #expect(await fixture.config.snapshot().entry(named: "ops.box")?.allowed == changed)
        await fixture.client.disconnect()
    }

    @Test("Import adds the server with its values")
    func importConnection() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.book.importConnection(Self.tracker, values: ["TOKEN": SecretValue("t")])
        #expect(await fixture.config.snapshot().entry(named: "tracker")?.allowed == Self.tracker)
        #expect(fixture.value("TOKEN", in: "tracker") == "t")
        await fixture.client.disconnect()
    }

    @Test("Calls of a server are noted after its name unless older; the Mac's own as they come")
    func noteCalls() async throws {
        let fixture = try await MacBookEngine()
        try await fixture.add(Self.tracker)
        let at = Date(timeIntervalSince1970: 2_000)
        let kept = try await fixture.book.noteCalls(
            ["tracker": ConnectionCallRecord(at: at, failure: .keyNotAccepted, caller: "claude in shop")],
            madeOn: "box"
        )
        #expect(kept["tracker"]?.caller == "claude in shop on box")
        let older = try await fixture.book.noteCalls(
            ["tracker": ConnectionCallRecord(at: at - 10, failure: nil, caller: "x")],
            madeOn: "box"
        )
        #expect(older.isEmpty)
        let own = try await fixture.book.noteCalls(
            ["tracker": ConnectionCallRecord(at: Date(), failure: nil, caller: "a test")],
            madeOn: nil
        )
        #expect(own["tracker"]?.failure == nil)
        #expect(fixture.services.callJournal.records()["tracker"]?.caller == "a test")
        await fixture.client.disconnect()
    }

    @Test("A server's copy of the Mac's connections serves no connectionBook")
    func notOnACopy() async throws {
        let engine = HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "server"), build: "test"),
            platform: DarwinPlatform(processes: TestProcesses()),
            storage: .inMemory,
            adapters: MacBookEngine.adapters,
            seams: HostEngine.TestSeams(connectionsCopy: MemoryConnectionsBook())
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        do {
            _ = try await HostConnectionBook(client: client).view()
            Issue.record("A copy answered")
        } catch {
            #expect(error == .versionMismatch)
        }
        await client.disconnect()
    }
}
