import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Folders of connections bound to a project, in the files and at launch")
struct ConnectionFolderProjectsTests {
    private static let primrose = "/Users/dev/Projects/primrose"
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

    /// Sets the project of a folder in connections.json behind Drakkar's back, as an agent's shell or an editor does.
    private func editLiveProject(of folder: String, to project: String?) throws {
        guard case .object(var top) = try json(liveFile), case .array(let folders)? = top["folders"] else {
            Issue.record("connections.json has no folders")
            return
        }
        top["folders"] = .array(
            folders.map { item in
                guard case .object(var fields) = item, fields["name"]?.stringValue == folder else { return item }
                fields["project"] = project.map(JSONValue.string) ?? .null
                return .object(fields)
            }
        )
        try JSONEncoder().encode(JSONValue.object(top)).write(to: liveFile)
    }

    private func json(_ file: URL) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
    }

    @Test("A binding is kept in both files, read back afresh, follows a rename of its folder and goes with it")
    func storedAndReadBack() async throws {
        try await makeFolder()
        try await config.bind(folder: "primrose", to: Self.primrose + "/")

        let live = try json(liveFile)
        let folder = try #require(live["folders"]?.arrayValue?.first { $0["name"]?.stringValue == "primrose" })
        #expect(folder["project"]?.stringValue == Self.primrose)
        #expect(try json(allowedFile)["projects"]?["primrose"]?.stringValue == Self.primrose)

        let fresh = await ConnectionsConfig(folder: support, keychain: keychain).snapshot()
        #expect(fresh.project(ofFolder: "primrose") == Self.primrose)
        #expect(fresh.allowedProjects == ["primrose": Self.primrose])
        #expect(!fresh.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(fresh.reaches("tracker", as: .project(Self.drakkar)))

        // A change that has nothing to do with it keeps it in both files.
        _ = try await config.saveFromForm(ssh("jira"), replacing: nil)
        #expect(await config.snapshot().allowedProjects == ["primrose": Self.primrose])

        try await config.renameFolder("primrose", to: "acme")
        var shown = await config.snapshot()
        #expect(shown.project(ofFolder: "acme") == Self.primrose)
        #expect(shown.allowedProjects == ["acme": Self.primrose])
        #expect(shown.folders.first { $0.name == "acme" }?.project == Self.primrose)

        try await config.bind(folder: "acme", to: nil)
        shown = await config.snapshot()
        #expect(shown.project(ofFolder: "acme") == nil)
        #expect(try json(allowedFile)["projects"] == nil)

        try await config.bind(folder: "acme", to: Self.drakkar)
        try await config.removeFolder("acme")
        shown = await config.snapshot()
        #expect(shown.allowedProjects.isEmpty)
        #expect(shown.reaches("landing", as: .project(Self.primrose)))
        await #expect(throws: ConnectionsConfigError.noSuchFolder("acme")) {
            try await config.bind(folder: "acme", to: Self.drakkar)
        }
    }

    @Test("Files from before bindings read as shared folders and are written without any")
    func earlierFiles() async throws {
        let live = #"""
            {"version":2,"connections":[{"name":"primrose.API_KEY","kind":"secret"}],
            "folders":[{"name":"primrose","connections":["primrose.API_KEY"]}]}
            """#
        try live.write(to: liveFile, atomically: true, encoding: .utf8)
        try #"{"version":2,"connections":[{"name":"primrose.API_KEY","kind":"secret"}]}"#
            .write(to: allowedFile, atomically: true, encoding: .utf8)

        let shown = await config.snapshot()
        #expect(shown.fileProblem == nil)
        #expect(shown.project(ofFolder: "primrose") == nil)
        #expect(shown.reaches("primrose.API_KEY", as: .project(nil)))
        _ = try await config.saveFromForm(ssh("tracker"), replacing: nil)
        #expect(!(try String(contentsOf: liveFile, encoding: .utf8)).contains("project"))
        #expect(!(try String(contentsOf: allowedFile, encoding: .utf8)).contains("projects"))
    }

    @Test("An edit of connections.json binds a folder at once but can't unbind one the user bound")
    func editsOutside() async throws {
        try await makeFolder()
        try await config.bind(folder: "primrose", to: Self.primrose)

        // The edit takes the binding out of connections.json: the copy's still holds.
        try editLiveProject(of: "primrose", to: nil)
        var shown = await config.snapshot()
        #expect(shown.folders.first { $0.name == "primrose" }?.project == nil)
        #expect(!shown.reaches("primrose.landing", as: .project(Self.drakkar)))
        await #expect(throws: ConnectionRefusal.boundElsewhere("primrose.landing", project: Self.primrose)) {
            try await config.checkReach(of: ["primrose.landing"], from: Self.drakkar)
        }

        // One that binds it to another project leaves it to neither.
        try editLiveProject(of: "primrose", to: Self.drakkar)
        shown = await config.snapshot()
        #expect(!shown.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(!shown.reaches("primrose.landing", as: .project(Self.primrose)))

        // The user's choice in Settings sets both files again.
        try await config.bind(folder: "primrose", to: Self.drakkar)
        #expect(await config.snapshot().reaches("primrose.landing", as: .project(Self.drakkar)))
    }

    @Test("A run of another project, or of none, gets no server of a bound folder and no secret_from of it")
    func launchRefuses() async throws {
        try await makeFolder()
        try await config.bind(folder: "primrose", to: Self.primrose)
        func servers(of project: String?, tools: [String]) async throws -> [String] {
            let automation = Automation(id: UUID(), name: "Logs", projectPath: project, tools: tools)
            let servers = try await AutomationAgentServers.servers(
                of: automation,
                run: UUID(),
                folder: support,
                connections: config,
                program: "/App/Drakkar"
            )
            return servers.map(\.name)
        }
        let tools = ["tracker.exec", "primrose.landing.exec"]
        #expect(try await servers(of: Self.primrose, tools: tools).contains("primrose.landing"))
        for project in [Self.drakkar, nil] {
            await #expect(throws: ConnectionRefusal.boundElsewhere("primrose.landing", project: Self.primrose)) {
                _ = try await servers(of: project, tools: tools)
            }
            #expect(try await servers(of: project, tools: ["tracker.exec"]).contains("tracker"))
        }
        #expect(
            ConnectionRefusal.boundElsewhere("primrose.landing", project: Self.primrose).description
                == "primrose.landing is bound to another project"
        )

        let secret = Automation(id: UUID(), name: "Deploy", projectPath: Self.drakkar, secretFrom: "primrose.API_KEY")
        await #expect(throws: ConnectionRefusal.boundElsewhere("primrose.API_KEY", project: Self.primrose)) {
            try await AutomationAgentServers.checkReach(of: secret, connections: config)
        }
        var own = secret
        own.projectPath = Self.primrose
        try await AutomationAgentServers.checkReach(of: own, connections: config)
    }
}
