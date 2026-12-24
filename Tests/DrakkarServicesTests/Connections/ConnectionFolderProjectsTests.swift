import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Connections and folders bound to projects, in the files and at launch")
struct ConnectionFolderProjectsTests {
    private static let primrose = "/Users/dev/Projects/primrose"
    private static let shop = "/Users/dev/Projects/shop"
    private static let drakkar = "/Users/dev/Projects/drakkar"

    private let temp: TempFolder
    private let support: AppSupportFolder
    private let keychain = FakeKeychain()
    private let config: ConnectionsConfig

    init() throws {
        temp = try TempFolder()
        support = AppSupportFolder(url: temp.url)
        config = ConnectionsConfig(folder: support, keychain: keychain)
    }

    private var liveFile: URL { temp.url.appending(path: ConnectionsConfig.fileName) }
    private var allowedFile: URL { temp.url.appending(path: ConnectionsConfig.allowedFileName) }

    private let agent = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date(timeIntervalSince1970: 0))

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
    }

    /// `primrose.landing` and `primrose.API_KEY` in the folder primrose, `tracker` outside folders, all allowed.
    private func makeFolder() async throws {
        _ = try await config.saveFromForm(ssh("tracker"), replacing: nil)
        _ = try await config.saveFromForm(ssh("landing"), replacing: nil)
        _ = try await config.saveFromForm(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await config.addFolder("primrose", moving: "landing")
        try await config.file("API_KEY", in: "primrose")
    }

    private func json(_ file: URL) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
    }

    /// `tracker` and the folder primrose bound to all projects, then gone from `connections.json` by an edit outside
    /// Drakkar, with nothing allowed under their names.
    private func leaveBindings() async throws {
        let all = ConnectionBinding(allProjects: true)
        _ = try await config.saveFromForm(ssh("edge"), replacing: nil)
        let left = try json(liveFile)
        try await config.addFolder("primrose")
        try await config.bind(folder: "primrose", to: all)
        _ = try await config.ask(ssh("tracker"), by: agent)
        try await config.bind(connection: "tracker", to: all)
        try JSONEncoder().encode(left).write(to: liveFile)
        let bindings = await config.snapshot().bindings
        try #require(bindings.own("tracker").allProjects && bindings.folder("primrose").allProjects)
    }

    @Test("A name taken again starts bound to no one: by the form, an agent, a rename, a folder")
    func leftBindings() async throws {
        try await leaveBindings()
        _ = try await config.saveFromForm(ssh("tracker"), replacing: nil)
        #expect(await config.snapshot().binding(of: "tracker").isEmpty)
        try await config.addFolder("primrose")
        #expect(await config.snapshot().bindings.folder("primrose").isEmpty)
    }

    @Test("An agent's new connection and a rename take no binding left under the name")
    func leftBindingsOfAgents() async throws {
        try await leaveBindings()
        _ = try await config.ask(ssh("tracker"), by: agent)
        #expect(await config.snapshot().binding(of: "tracker").isEmpty)
        try await config.rename("edge", to: "primrose.edge")
        #expect(await config.snapshot().binding(of: "primrose.edge").isEmpty)
    }

    @Test("Bindings live in the copy alone, read back afresh, follow renames and go with what they bind")
    func storedAndReadBack() async throws {
        try await makeFolder()
        try await config.bind(folder: "primrose", to: ConnectionBinding(projects: [Self.primrose + "/"]))
        try await config.bind(connection: "primrose.landing", to: ConnectionBinding(projects: [Self.shop]))
        try await config.bind(connection: "tracker", to: ConnectionBinding(projects: [Self.drakkar]))

        #expect(try json(liveFile)["bound_to"] == nil)
        let stored = try json(allowedFile)["bound_to"]
        #expect(stored?["folders"]?["primrose"] == [.string(Self.primrose)])
        #expect(stored?["connections"]?["tracker"] == [.string(Self.drakkar)])

        let fresh = await ConnectionsConfig(folder: support, keychain: keychain).snapshot()
        #expect(fresh.binding(of: "primrose.landing") == ConnectionBinding(projects: [Self.primrose, Self.shop]))
        #expect(fresh.binding(of: "primrose.API_KEY") == ConnectionBinding(projects: [Self.primrose]))
        #expect(fresh.binding(of: "tracker") == ConnectionBinding(projects: [Self.drakkar]))

        try await config.renameFolder("primrose", to: "acme")
        var shown = await config.snapshot()
        #expect(shown.bindings.folder("acme") == ConnectionBinding(projects: [Self.primrose]))
        #expect(shown.bindings.own("acme.landing") == ConnectionBinding(projects: [Self.shop]))
        #expect(shown.bindings.folder("primrose").isEmpty)

        try await config.rename("acme.landing", to: "edge")
        shown = await config.snapshot()
        #expect(shown.binding(of: "edge") == ConnectionBinding(projects: [Self.shop]))

        try await config.remove("edge")
        #expect(await config.snapshot().bindings.own("edge").isEmpty)

        try await config.removeFolder("acme")
        shown = await config.snapshot()
        #expect(shown.bindings.folders.isEmpty)
        #expect(shown.binding(of: "API_KEY").isEmpty)
        await #expect(throws: ConnectionsConfigError.noSuchFolder("acme")) {
            try await config.bind(folder: "acme", to: ConnectionBinding(projects: [Self.drakkar]))
        }
    }

    @Test("Undo of a delete binds the connection again")
    func restoreBinds() async throws {
        try await makeFolder()
        try await config.bind(connection: "tracker", to: ConnectionBinding(projects: [Self.shop, Self.drakkar]))
        let entry = try #require(await config.snapshot().entry(named: "tracker"))
        try await config.remove("tracker")
        try await config.restore(entry, binding: ConnectionBinding(projects: [Self.shop, Self.drakkar]))
        #expect(
            await config.snapshot().binding(of: "tracker") == ConnectionBinding(projects: [Self.shop, Self.drakkar])
        )
    }

    @Test("connections.json can't bind anything: an agent's edit there gives no access")
    func editsOutside() async throws {
        try await makeFolder()
        guard case .object(var top) = try json(liveFile) else { return }
        top["bound_to"] = ["connections": ["tracker": [.string(Self.drakkar)]]]
        top["projects"] = ["primrose": .string(Self.drakkar)]
        try JSONEncoder().encode(JSONValue.object(top)).write(to: liveFile)
        let shown = await config.snapshot()
        #expect(shown.binding(of: "tracker").isEmpty)
        #expect(shown.bindings.folder("primrose").isEmpty)
        #expect(!shown.reaches("tracker", as: .agent(.project(Self.drakkar))))
    }

    @Test("An automation of a project takes only what is bound to its project; one of no project, everything")
    func launchRefuses() async throws {
        try await makeFolder()
        try await config.bind(folder: "primrose", to: ConnectionBinding(projects: [Self.primrose]))
        try await config.bind(connection: "tracker", to: ConnectionBinding(projects: [Self.shop]))
        func check(_ project: String?, _ names: [String]) async -> Bool {
            do throws(ConnectionRefusal) {
                try await config.checkReach(of: names, from: project)
                return true
            } catch {
                return false
            }
        }
        #expect(await check(Self.primrose, ["primrose.landing"]))
        #expect(!(await check(Self.drakkar, ["primrose.landing"])))
        #expect(await check(nil, ["primrose.landing"]))
        #expect(!(await check(Self.primrose, ["tracker"])))
        #expect(
            ConnectionRefusal.notBoundToProject("primrose.landing").description
                == "primrose.landing isn't bound to this automation's project"
        )

        try await config.bind(connection: "tracker", to: .none)
        #expect(!(await check(Self.drakkar, ["tracker"])))
        #expect(await check(nil, ["tracker"]))
    }
}
