import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The folders the page files connections in", .hangGuard)
struct ConnectionsStoreFolderTests {
    private static let tracker = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/mcp"))
    )

    @Test("Folders are made, filled, renamed and deleted through the store, which shows each change at once")
    func changes() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)

        #expect(try await store.addFolder("Prod", moving: "tracker") == [.init(from: "tracker", to: "prod.tracker")])
        #expect(store.snapshot.folder(of: "prod.tracker") == "prod")
        try await store.addFolder("Empty")
        await #expect(throws: AutomationActionError.self) { try await store.addFolder("EMPTY") }

        try await store.move("prod.tracker", to: "empty")
        #expect(store.snapshot.folder(of: "empty.tracker") == "empty")
        try await store.renameFolder("empty", to: "Stage")
        #expect(store.snapshot.folder(of: "stage.tracker") == "stage")
        try await store.rename("stage.tracker", to: "stage.issues")
        #expect(store.snapshot.folder(of: "stage.issues") == "stage")

        try await store.deleteFolder("stage")
        #expect(store.snapshot.folders.map(\.name) == ["prod"])
        #expect(store.entry(named: "issues") != nil && store.snapshot.folder(of: "issues") == nil)
        store.stop()
    }

    @Test("Undo of a delete puts the connection back in its folder, where it stood there")
    func undoKeepsPlace() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let logs = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/logs")))
        try await store.save(Self.tracker, replacing: nil)
        try await store.save(logs, replacing: nil)
        try await store.addFolder("prod", moving: "tracker")
        try await store.move("logs", to: "prod")

        try await store.delete("prod.tracker")
        #expect(store.snapshot.folders == [ConnectionFolder(name: "prod", connections: ["prod.logs"])])
        try await store.undoDelete("prod.tracker")
        #expect(
            store.snapshot.folders == [ConnectionFolder(name: "prod", connections: ["prod.tracker", "prod.logs"])]
        )
        store.stop()
    }

    @Test("Remove from Folder puts the row right under its folder; a drag's move reaches the list at once")
    func outOfFolder() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let logs = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/logs")))
        try await store.save(Self.tracker, replacing: nil)
        try await store.save(logs, replacing: nil)
        try await store.addFolder("prod", moving: "tracker")
        try await store.move(.folder("prod"), to: ConnectionListPlace(before: .connection("logs")))
        #expect(store.snapshot.order == [.folder("prod"), .connection("logs")])

        try await store.move("prod.tracker", to: nil)
        #expect(store.snapshot.order == [.folder("prod"), .connection("tracker"), .connection("logs")])
        store.stop()
    }

    @Test("A move, a rename of its folder and a delete of its folder take the automations that use a connection along")
    func automationsFollow() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let ssh = Connection(name: "landing", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        try await store.save(ssh, replacing: nil)
        try await store.save(Connection(name: "API_KEY", kind: .secret), replacing: nil)
        let slug = try await fixture.automations.create(
            Automation(id: UUID(), name: "Deploy", secretFrom: "API_KEY", tools: ["landing.exec", "bash"]),
            prompt: "Deploy."
        ).slug

        try await store.addFolder("primrose", moving: "landing")
        try await store.move("API_KEY", to: "primrose")
        var automation = try #require(fixture.automations.entries.first { $0.slug == slug }?.automation)
        #expect(automation.tools == ["primrose.landing.exec", "bash"])
        #expect(automation.secretFrom == "primrose.API_KEY")

        try await store.renameFolder("primrose", to: "acme")
        automation = try #require(fixture.automations.entries.first { $0.slug == slug }?.automation)
        #expect(automation.tools == ["acme.landing.exec", "bash"])
        #expect(automation.secretFrom == "acme.API_KEY")
        #expect(store.automations(using: "acme.landing") == [automation.name])
        // A tool's connection and the one it takes its secret from both count; a tool of no connection does not.
        #expect(Set(store.connections(usedBy: automation)) == ["acme.landing", "acme.API_KEY"])
        #expect(store.connections(usedBy: Automation(id: UUID(), name: "Plain", tools: ["bash"])).isEmpty)

        try await store.deleteFolder("acme")
        automation = try #require(fixture.automations.entries.first { $0.slug == slug }?.automation)
        #expect(automation.tools == ["landing.exec", "bash"])
        #expect(automation.secretFrom == "API_KEY")
        store.stop()
    }

    @Test("Folders of a Drakkar from before they were in names move in once: automations follow, a notice tells")
    func movesFoldersIntoNames() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let slug = try await fixture.automations.create(
            Automation(id: UUID(), name: "Deploy", secretFrom: "API_KEY", tools: ["landing.exec"]),
            prompt: "Deploy."
        ).slug
        store.stop()
        let ssh = #"{"name":"landing","kind":"ssh","host":"h","port":22,"user":"u"}"#
        let secret = #"{"name":"API_KEY","kind":"secret"}"#
        let folders = #"[{"name":"My servers","connections":["landing","API_KEY"]}]"#
        let file = fixture.support.file(ConnectionsConfig.fileName)
        try FileManager.default.createDirectory(at: fixture.support.url, withIntermediateDirectories: true)
        try #"{"version":1,"connections":[\#(ssh),\#(secret)],"folders":\#(folders)}"#
            .write(to: file, atomically: true, encoding: .utf8)
        try #"{"version":1,"connections":[\#(ssh),\#(secret)]}"#
            .write(to: fixture.support.file(ConnectionsConfig.allowedFileName), atomically: true, encoding: .utf8)

        await store.start()
        #expect(
            store.snapshot.folders == [
                ConnectionFolder(name: "my-servers", connections: ["my-servers.landing", "my-servers.API_KEY"])
            ]
        )
        let automation = try #require(fixture.automations.entries.first { $0.slug == slug }?.automation)
        #expect(automation.tools == ["my-servers.landing.exec"])
        #expect(automation.secretFrom == "my-servers.API_KEY")
        let renamed = [ConnectionRename(from: "My servers", to: "my-servers")]
        #expect(
            fixture.told.contains(
                .foldersRenamed(renamed, example: "my-servers.landing.exec", automationsFollowed: true)
            )
        )
        let words = AutomationNotice.foldersRenamed(
            renamed,
            example: "my-servers.landing.exec",
            automationsFollowed: true
        ).words
        #expect(words.title == "1 folder renamed")
        #expect(
            words.detail
                == "My servers → my-servers. Their tools now start with the folder, like my-servers.landing.exec; "
                + "automations were updated."
        )
        store.stop()
    }

    @Test("Automations that did not follow the move of folders into names yet follow it on a later start")
    func automationsFollowLater() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let ssh = Connection(name: "primrose.landing", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        try await store.save(ssh, replacing: nil)
        let slug = try await fixture.automations.create(
            Automation(id: UUID(), name: "Deploy", tools: ["landing.exec"]),
            prompt: "Deploy."
        ).slug
        store.stop()
        let follow = fixture.support.file("connections-to-follow.json")
        try #"[{"from":"landing","to":"primrose.landing"}]"#.write(to: follow, atomically: true, encoding: .utf8)

        await store.start()
        let automation = try #require(fixture.automations.entries.first { $0.slug == slug }?.automation)
        #expect(automation.tools == ["primrose.landing.exec"])
        #expect(!FileManager.default.fileExists(atPath: follow.path(percentEncoded: false)))
        store.stop()
    }
}
