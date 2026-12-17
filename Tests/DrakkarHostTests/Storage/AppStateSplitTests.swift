import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// This Mac's projects' preferences and workspace groups taken from the app's `state.json` of v0.4.0 into the files a
/// server's host keeps them in.
@Suite("This Mac's engine files taken from state.json", .hangGuard)
struct AppStateSplitTests {
    private static let release = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DataFiles/v0.4.0/state.json", directoryHint: .notDirectory)

    /// A data folder with `state` as its `state.json`.
    private struct Folder {
        let temp: TempFolder
        let state: URL

        init(state text: Data) throws {
            temp = try TempFolder()
            state = temp.url.appending(path: "state.json")
            try text.write(to: state)
        }

        var url: URL { temp.url }

        func take() -> Bool {
            HostStorage.takeSplit(in: url, from: state, log: .silent)
        }

        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
        }
    }

    /// The list under `key` of the release's `state.json`, as the host's records.
    private static func released<Value: Decodable>(_ key: String, as type: Value.Type) throws -> [Value] {
        let state = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: release))
        return try JSONDecoder().decode([Value].self, from: JSONEncoder().encode(try #require(state[key])))
    }

    @Test("The real file of v0.4.0 gives the host's files what it held, and stays as it was")
    func takenFromTheRelease() async throws {
        let sample = try Data(contentsOf: Self.release)
        let folder = try Folder(state: sample)
        #expect(folder.take())

        let preferences = try Self.released("projectPreferences", as: ProjectPreferences.self)
        let groups = try Self.released("workspaceGroups", as: WorkspaceGroup.self)
        #expect(!preferences.isEmpty && !groups.isEmpty)
        #expect(await PreferencesFile(folder: folder.url, log: .silent).loadPreferences() == preferences)
        #expect(await WorkspaceGroupsFile(folder: folder.url, log: .silent).loadGroups() == groups)
        #expect(try Data(contentsOf: folder.state) == sample)
        #expect(try folder.names() == ["project-preferences.json", "state.json", "workspace-groups.json"])
    }

    @Test("Emptied while state.json still holds them, the lists stay empty on the next run")
    func emptiedStaysEmpty() async throws {
        let folder = try Folder(state: try Data(contentsOf: Self.release))
        #expect(folder.take())

        let preferences = { PreferencesFile(folder: folder.url, splitFrom: folder.state, log: .silent) }
        let groups = { WorkspaceGroupsFile(folder: folder.url, splitFrom: folder.state, log: .silent) }
        await preferences().savePreferences([])
        await groups().saveGroups([])

        #expect(await preferences().loadPreferences() == [])
        #expect(await groups().loadGroups() == [])
    }

    @Test("The host reads state.json in place of files not taken yet, and writes its own on a change")
    func readInPlace() async throws {
        let folder = try Folder(state: try Data(contentsOf: Self.release))
        let preferences = PreferencesFile(folder: folder.url, splitFrom: folder.state, log: .silent)
        let read = await preferences.loadPreferences()
        #expect(read == (try Self.released("projectPreferences", as: ProjectPreferences.self)))
        await preferences.savePreferences(read + [ProjectPreferences(root: URL(filePath: "/Users/me/notes/"))])
        #expect(await PreferencesFile(folder: folder.url, log: .silent).loadPreferences().count == read.count + 1)
        let groups = WorkspaceGroupsFile(folder: folder.url, splitFrom: folder.state, log: .silent)
        #expect(await groups.loadGroups() == (try Self.released("workspaceGroups", as: WorkspaceGroup.self)))
    }

    @Test(
        "A part not written leaves state.json the only copy: the take says so",
        .enabled(if: getuid() != 0, "root writes whatever the permissions")
    )
    func notWritten() throws {
        let sample = try Data(contentsOf: Self.release)
        let folder = try Folder(state: sample)
        let path = folder.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

        #expect(!folder.take())
        #expect(try Data(contentsOf: folder.state) == sample)
        #expect(try folder.names() == ["state.json"])
    }

    @Test("A state.json after the split, or with no host's part, gives nothing and is no failure")
    func nothingToTake() async throws {
        let later = try Folder(state: Data(#"{"version": 5, "projectPreferences": [{"root": "file:///x/"}]}"#.utf8))
        #expect(later.take())
        #expect(try later.names() == ["state.json"])
        let reading = PreferencesFile(folder: later.url, splitFrom: later.state, log: .silent)
        #expect(await reading.loadPreferences().isEmpty)

        let without = try Folder(state: Data(#"{"version": 4, "projects": [], "workspaceGroups": 7}"#.utf8))
        let file = PreferencesFile.file(in: without.url, splitFrom: without.state)
        guard case (.content(let content, 1), true) = file.readNotingSplit() else {
            Issue.record("A state.json without preferences did not read as none")
            return
        }
        #expect(content.projectPreferences.isEmpty)
        #expect(without.take())
        #expect(await WorkspaceGroupsFile(folder: without.url, log: .silent).loadGroups().isEmpty)
    }

    @Test("A file of its own wins over state.json and is not written again")
    func ownFileWins() async throws {
        let folder = try Folder(state: try Data(contentsOf: Self.release))
        let own = [ProjectPreferences(root: URL(filePath: "/Users/me/own/"), setupCommand: "make")]
        try PreferencesFile.write(own, in: folder.url)
        let file = folder.url.appending(path: PreferencesFile.fileName)
        let written = try Data(contentsOf: file)

        #expect(folder.take())
        #expect(try Data(contentsOf: file) == written)
        let preferences = PreferencesFile(folder: folder.url, splitFrom: folder.state, log: .silent)
        #expect(await preferences.loadPreferences() == own)
    }
}
