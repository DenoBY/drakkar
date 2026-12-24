import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("This Mac's project preferences and workspace groups, taken from state.json of format 4", .hangGuard)
struct ThisMacPreferencesTests {
    /// This Mac's host and the app's store of `state.json` on a temporary data folder, wired as the composition root
    /// wires them.
    private struct Mac {
        let folder: URL
        let appState: FileAppStateStore
        /// Holds the engine: the connections hold it weakly.
        let host: LocalHost
        let preferences: HostProjectPreferences
        let groups: HostWorkspaceGroups

        init(state: String?) async throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "this-mac-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "state.json")
            if let state { try Data(state.utf8).write(to: file) }
            let taken = HostStorage.takeSplit(in: folder, from: file, log: .silent)
            appState = FileAppStateStore(file: file, keepsFile: !taken)
            host = LocalHost.inProcess(storage: HostStorage.inFolder(folder, splitFrom: file, log: .silent))
            try await host.client.connect(over: await host.connect())
            preferences = HostProjectPreferences(client: host.client, delay: .zero)
            groups = HostWorkspaceGroups(client: host.client)
        }

        func text(of name: String) -> String? {
            FileManager.default.contents(atPath: folder.appending(path: name).path(percentEncoded: false))
                .flatMap { String(bytes: $0, encoding: .utf8) }
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static let sundial = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/Users/dev/notes/", directoryHint: .isDirectory)

    @Test("Preferences read as the app read them: keys of earlier builds and bad values")
    func preferencesRead() async throws {
        let mac = try await Mac(state: StateSamples.withPreferences)
        defer { mac.remove() }
        let read = try #require(await mac.preferences.load())
        #expect(read.map(\.root) == [Self.sundial, Self.notes])
        let sundial = try #require(read.first)
        #expect(sundial.setupCommand == "uv sync")
        #expect(sundial.approvedCommands.isEmpty)
        #expect(sundial.pendingLines == [".env"])
        #expect(sundial.workspaceNames == ["/Users/dev/Projects/sundial/.worktrees/ws-1": "fix noon"])
        #expect(read.last?.flow == "writing")
        #expect(read.last?.languageServersAllowed == false)
    }

    @Test("A change goes to the host's file; the app's save then writes state.json without the host's part")
    func changeAfterTheTake() async throws {
        let mac = try await Mac(state: StateSamples.withPreferences)
        defer { mac.remove() }
        var state = try #require(try await mac.appState.load())
        let read = try #require(await mac.preferences.load())
        let previous = try #require(read.first { $0.root == Self.sundial })
        var entry = previous
        entry.lastBranchType = "fix"
        mac.preferences.keep(entry, previous: previous)
        await mac.preferences.flush()
        #expect(mac.text(of: "state.json") == StateSamples.withPreferences)

        state.groups = [ProjectGroup(name: "Home")]
        try await mac.appState.save(state)
        let saved = try #require(mac.text(of: "state.json"))
        #expect(!saved.contains("projectPreferences") && saved.contains(#""version" : 7"#))
        #expect(mac.text(of: "state.v4.json") == StateSamples.withPreferences)
        let kept = await PreferencesFile(folder: mac.folder, log: .silent).loadPreferences()
        #expect(kept.first { $0.root == Self.sundial }?.lastBranchType == "fix")
        #expect(kept.count == 2)
    }

    @Test("A file of format 4 without preferences gives none, and a change makes the host's file")
    func withoutPreferences() async throws {
        let mac = try await Mac(state: StateSamples.withoutPreferences)
        defer { mac.remove() }
        #expect(await mac.preferences.load() == [])
        let previous = ProjectPreferences(root: Self.sundial)
        var entry = previous
        entry.lastBranchType = "fix"
        mac.preferences.keep(entry, previous: previous)
        await mac.preferences.flush()
        let kept = await PreferencesFile(folder: mac.folder, log: .silent).loadPreferences()
        #expect(kept.map(\.lastBranchType) == ["fix"])
        #expect(mac.text(of: "state.json") == StateSamples.withoutPreferences)
    }

    private static let shop = WorkspaceGroup(
        id: UUID(uuidString: "6D3B7C1E-0000-4000-8000-000000000001") ?? UUID(),
        name: "ws-1",
        branch: "drakkar/ws-1",
        root: URL(filePath: "/Users/dev/Projects/shop/", directoryHint: .isDirectory),
        folder: URL(filePath: "/Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/", directoryHint: .isDirectory),
        members: [
            WorkspaceGroup.Member(
                project: URL(filePath: "/Users/dev/Projects/shop/api/", directoryHint: .isDirectory),
                worktree: URL(
                    filePath: "/Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/api/",
                    directoryHint: .isDirectory
                ),
                base: "main"
            )
        ],
        task: "Fix the cart",
        createdBy: .agent
    )

    @Test("A workspace group of state.json of format 4 is the host's, kept in its file and forgotten there")
    func groupsTaken() async throws {
        let mac = try await Mac(state: StateSamples.withGroup)
        defer { mac.remove() }
        #expect(await mac.groups.load() == [Self.shop])
        #expect(await WorkspaceGroupsFile(folder: mac.folder, log: .silent).loadGroups() == [Self.shop])
        mac.groups.forget(Self.shop.id)
        #expect(await mac.groups.load() == [])
        await mac.groups.flush()
        #expect(await WorkspaceGroupsFile(folder: mac.folder, log: .silent).loadGroups() == [])
        #expect(mac.text(of: "state.json") == StateSamples.withGroup)
    }
}
