import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Host data files as the host wrote them before ``VersionedFile``: each reads from those bytes and is written back
/// as the same bytes; one a newer Drakkar wrote is neither read nor written over.
@Suite("Host data files: the samples")
struct HostFileSamplesTests {
    private static let moment = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func text(of file: URL) throws -> String? {
        String(bytes: try Data(contentsOf: file), encoding: .utf8)
    }

    /// The encoder of the host's readable files before ``VersionedFile``.
    private static func readable(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    @Test("The journal of connection calls reads as written, a note adds to it in one sorted line")
    func connectionCalls() async throws {
        let temp = try TempFolder()
        let journal = ConnectionCallJournal(inMachineFolder: temp.url, log: .silent)
        let file = journal.file
        try temp.write(#"{"shop/db":{"at":800000000,"caller":"claude in shop"}}"#, to: "connection-calls/calls.json")
        let shop = ConnectionCallRecord(at: Self.moment, failure: nil, caller: "claude in shop")
        #expect(journal.records() == ["shop/db": shop])

        await journal.note("logs", failure: nil, caller: "x", at: Self.moment + 100)
        #expect(
            try Self.text(of: file)
                == #"{"logs":{"at":800000100,"caller":"x"},"shop\/db":{"at":800000000,"caller":"claude in shop"}}"#
        )

        let newer = #"{"logs":{"at":800000100},"version":2}"#
        try Data(newer.utf8).write(to: file)
        #expect(journal.records().isEmpty)
        await journal.note("logs", failure: nil, caller: nil, at: Self.moment + 200)
        #expect(try Self.text(of: file) == newer)
    }

    @Test("The time of a request in a project's entry stays in seconds since 2001, whatever file holds the entry")
    func requestTimes() throws {
        let temp = try TempFolder()
        let change = try #require(WorkspaceCommandsChange([.setup: .set("make")]))
        let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Self.moment)
        let entry = ProjectPreferences(
            root: URL(filePath: "/srv/shop", directoryHint: .isDirectory),
            commandsRequest: WorkspaceCommandsRequest(by: author, change)
        )
        let settings = MacAgentSettings(canCreateWorkspaces: true, branchTypes: [], projects: [entry])
        try PreferencesFile.write([entry], in: temp.url)
        StateFiles(folder: temp.url, log: .silent)
            .write(FlowsKeeper.SettingsFile(settings: settings), to: FlowsKeeper.settingsFileName)
        for name in [PreferencesFile.fileName, FlowsKeeper.settingsFileName] {
            let text = try Self.text(of: temp.url.appending(path: name))
            #expect(text?.contains(#""saved_at" : 800000000"#) == true, "\(name): \(text ?? "nothing")")
        }
    }

    @Test("places.json reads as written and is written back the same")
    func places() throws {
        let sample = """
            {
              "drafts" : [
                "/srv/code/.drakkar-making-1"
              ],
              "places" : [

              ],
              "removed" : [

              ],
              "version" : 1
            }
            """
        let file = PlaceBookFile.file(in: URL(filePath: "/nowhere"))
        let book = try #require(file.decode(Data(sample.utf8)).content)
        #expect(book.drafts == ["/srv/code/.drakkar-making-1"])
        #expect(String(bytes: try file.encode(book), encoding: .utf8) == sample)
        #expect(file.decode(Data(#"{"places":[],"removed":[],"version":2}"#.utf8)).keepsFile)
    }

    private struct OldConnections: Encodable {
        var version = 1
        var connections: [SyncedConnection]
    }

    private struct OldSecret: Encodable {
        var version = 1
        var value: String
        var stamp: String
    }

    @Test("A server's connections and secrets read as written and are written back the same")
    func connections() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: ConnectionStore.folderName)
        let logs = SyncedConnection(name: "logs", definition: .object(["url": .string("https://l.example/mcp")]))
        let shop = SyncedConnection(name: "shop/db", definition: .object(["command": .string("/bin/db")]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "connections.json")
        try Self.readable(OldConnections(connections: [shop])).write(to: file)
        let secrets = folder.appending(path: "secrets/shop", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: true)
        try Self.readable(OldSecret(value: "s3cret", stamp: "a1")).write(to: secrets.appending(path: "TOKEN.json"))

        let store = ConnectionStore(folder: folder, log: .silent)
        #expect(try await store.list() == [shop])
        #expect(try await store.value(of: SecretKey(connection: "shop", name: "TOKEN")) == "s3cret")

        try await store.put(logs)
        #expect(try Data(contentsOf: file) == Self.readable(OldConnections(connections: [logs, shop])))
        try await store.putSecret(SecretKey(connection: "shop", name: "KEY"), value: "k", stamp: "b2")
        #expect(
            try Data(contentsOf: secrets.appending(path: "KEY.json"))
                == Self.readable(OldSecret(value: "k", stamp: "b2"))
        )
    }

    @Test("The proxy and the instructions of a server's agents read as written and are written back the same")
    func claudeSetup() async throws {
        let temp = try TempFolder()
        let folders = ClaudeSetupFolders(
            AgentSetupFolders(
                root: temp.url.appending(path: "claude"),
                secrets: temp.url.appending(path: "secrets"),
                home: temp.url.path(percentEncoded: false),
                machine: "m"
            )
        )
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "p/w", bypass: "corp")
        let proxyFile = folders.agent.secrets.appending(path: "claude-proxy.json")
        try FileManager.default.createDirectory(at: folders.agent.secrets, withIntermediateDirectories: true)
        try Self.readable(proxy).write(to: proxyFile)
        let keeper = HostAgentProxy(secrets: folders.agent.secrets, hostEnvironment: [:])
        #expect(keeper.kept() == proxy)
        try keeper.keep(proxy)
        #expect(try Data(contentsOf: proxyFile) == Self.readable(proxy))

        let list = ["CLAUDE.md": String(repeating: "a", count: 64)]
        try FileManager.default.createDirectory(at: folders.agent.root, withIntermediateDirectories: true)
        try Self.readable(list).write(to: folders.agent.instructionsList)
        #expect(await AgentInstructionsSync(folders: folders.agent, holds: ClaudeInstructions.holds).listed() == list)
    }

    @Test("The note of a move reads as written and is written as one line")
    func moveNote() throws {
        let temp = try TempFolder()
        let notes = MoveNotes(folder: temp.url)
        let session = "6f1c2a9e-3b7d-4e0a-9c55-1d2e3f4a5b6c"
        let sample = #"{"text":"Moved from the Mac to \/srv"}"#
        try notes.write("Moved from the Mac to /srv", for: [session])
        #expect(try Self.text(of: temp.url.appending(path: "\(session).json")) == sample)
        #expect(notes.take(session, log: .silent) == "Moved from the Mac to /srv")
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "\(session).json").path))
    }

    @Test("workspace-runs.json of a newer Drakkar is left as it is; the log starts empty")
    func newerWorkspaceRuns() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: WorkspaceRunFile.fileName)
        let newer = #"{"removed":{},"version":2,"workspaces":{}}"#
        try Data(newer.utf8).write(to: file)
        let log = WorkspaceRunFile(folder: temp.url, log: .silent)
        #expect(await log.load().workspaces.isEmpty)
        await log.change(.forget(workspace: "/usr"))
        let run = WorkspaceCommandRun(
            command: "make",
            started: Self.moment,
            duration: 1,
            result: .succeeded,
            output: ""
        )
        await log.change(.record(run, as: .setup, workspace: "/usr"))
        #expect(try Self.text(of: file) == newer)
    }

    @Test("An automation state file of a newer Drakkar reads as empty and is not written over")
    func newerAutomationState() throws {
        let temp = try TempFolder()
        let places = AutomationPlaces(folder: temp.url)
        let newer = #"{"enabled":["x"],"version":2}"#
        try Data(newer.utf8).write(to: places.ticks.url)
        #expect(places.ticks.read().enabled.isEmpty)
        #expect(throws: AutomationStoreError.self) {
            try places.ticks.update { $0.set(true, for: UUID(), at: Self.moment) }
        }
        #expect(try Self.text(of: places.ticks.url) == newer)
    }

    @Test("A workspace.json that states a newer version is not edited")
    func newerWorkspaceConfig() async throws {
        let temp = try TempFolder()
        let newer = #"{"setup": "make", "version": 2}"# + "\n"
        let file = try temp.write(newer, to: WorkspaceConfig.relativePath)
        let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)
        let edit = WorkspaceConfigEdit(setup: .set("npm ci"), teardown: .unchanged, copy: .unchanged)
        await #expect(throws: WorkspaceFilesError.self) {
            try await disk.write(.replace(edit, expecting: Data(newer.utf8)), in: temp.url)
        }
        #expect(try Self.text(of: file) == newer)
    }
}
