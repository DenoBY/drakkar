import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The projects' preferences of this Mac's host in the app's `state.json`, kept through the store the app saves its
/// windows with, as the composition root wires them.
private struct StateFilePreferences: PreferencesBacking {
    let store: FileAppStateStore

    func loadPreferences() async -> [ProjectPreferences] {
        await store.loadPreferences()
    }

    func savePreferences(_ entries: [ProjectPreferences]) async {
        try? await store.savePreferences(entries)
    }
}

/// The workspaces of several repositories of this Mac's host in the app's `state.json`, as the composition root wires
/// them.
private struct StateFileGroups: WorkspaceGroupsBacking {
    let store: FileAppStateStore

    func loadGroups() async -> [WorkspaceGroup] {
        await store.loadGroups()
    }

    func saveGroups(_ groups: [WorkspaceGroup]) async {
        try? await store.saveGroups(groups)
    }
}

@Suite("This Mac's project preferences and workspace groups in state.json", .hangGuard)
struct ThisMacPreferencesTests {
    /// This Mac's host on `state.json` in a temporary folder, and the app's store of the file.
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
            if let state { try Data(state.utf8).write(to: folder.appending(path: "state.json")) }
            appState = FileAppStateStore(file: folder.appending(path: "state.json"))
            host = LocalHost.inProcess(
                storage: HostStorage(
                    folder: folder,
                    preferences: StateFilePreferences(store: appState),
                    groups: StateFileGroups(store: appState)
                )
            )
            try await host.client.connect(over: await host.connect())
            preferences = HostProjectPreferences(client: host.client, delay: .zero)
            groups = HostWorkspaceGroups(client: host.client)
        }

        var text: String? {
            FileManager.default.contents(atPath: folder.appending(path: "state.json").path(percentEncoded: false))
                .flatMap { String(bytes: $0, encoding: .utf8) }
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static let sundial = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/Users/dev/notes/", directoryHint: .isDirectory)

    @Test("Preferences the app kept in state.json, or none, are read and written after a change as it did")
    func asTheAppWroteThem() async throws {
        for (sample, expected) in [
            (StateSamples.withoutPreferences, StateSamples.withoutPreferencesChanged),
            (StateSamples.withPreferences, StateSamples.withPreferencesChanged),
        ] {
            let mac = try await Mac(state: sample)
            defer { mac.remove() }
            // The app reads the file first, as it restores its windows.
            _ = try await mac.appState.load()
            let read = try #require(await mac.preferences.load())
            let previous = read.last { $0.root == Self.sundial } ?? ProjectPreferences(root: Self.sundial)
            var entry = previous
            entry.lastBranchType = "fix"
            entry.favouriteSessions = []
            entry.setupCommand = nil
            mac.preferences.keep(entry, previous: previous)
            if let notes = read.last(where: { $0.root == Self.notes }) {
                mac.preferences.keep(ProjectPreferences(root: Self.notes), previous: notes)
            }
            await mac.preferences.flush()
            #expect(mac.text == expected)
        }
    }

    @Test("A broken state.json the host read for the preferences first is still reported to the app's read")
    func brokenStateReachesTheApp() async throws {
        let mac = try await Mac(state: "{ not json")
        defer { mac.remove() }
        #expect(await mac.preferences.load()?.isEmpty == true)
        await #expect(throws: PersistenceError.self) { try await mac.appState.load() }
        let aside = try FileManager.default.contentsOfDirectory(atPath: mac.folder.path(percentEncoded: false))
        #expect(aside.contains { $0.hasPrefix("state.broken") })
        // As after any broken file, the app then starts from nothing.
        #expect(try await mac.appState.load() == nil)
    }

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

    @Test("The app's save of its windows keeps the preferences the host wrote; the host's keeps the windows")
    func oneWriterForBoth() async throws {
        let mac = try await Mac(state: StateSamples.withoutPreferences)
        defer { mac.remove() }
        var state = try #require(try await mac.appState.load())
        let previous = ProjectPreferences(root: Self.sundial)
        var entry = previous
        entry.lastBranchType = "fix"
        mac.preferences.keep(entry, previous: previous)
        await mac.preferences.flush()
        state.groups = [ProjectGroup(name: "Work")]
        try await mac.appState.save(state)
        let file = FileAppStateStore(file: mac.folder.appending(path: "state.json"))
        let saved = try #require(try await file.load())
        #expect(saved.groups.map(\.name) == ["Work"])
        #expect(await file.loadPreferences().map(\.lastBranchType) == ["fix"])
        #expect(saved.projects.map(\.name) == ["sundial"])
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

    @Test("A workspace group the host keeps is written into state.json as the app wrote it, and read back")
    func groupsAsTheAppWroteThem() async throws {
        let mac = try await Mac(state: StateSamples.withoutPreferences)
        defer { mac.remove() }
        _ = try await mac.appState.load()
        #expect(await mac.groups.load() == [])
        let previous = ProjectPreferences(root: Self.sundial)
        var entry = previous
        entry.lastBranchType = "fix"
        entry.favouriteSessions = []
        entry.setupCommand = nil
        mac.preferences.keep(entry, previous: previous)
        await mac.preferences.flush()
        mac.groups.keep(Self.shop)
        await mac.groups.flush()
        #expect(mac.text == StateSamples.withoutPreferencesChangedWithGroup)
        let again = try await Mac(state: StateSamples.withoutPreferencesChangedWithGroup)
        defer { again.remove() }
        #expect(await again.groups.load() == [Self.shop])
        again.groups.forget(Self.shop.id)
        #expect(await again.groups.load() == [])
    }

    @Test("The app's save of its windows keeps the workspace groups the host wrote")
    func oneWriterForGroups() async throws {
        let mac = try await Mac(state: StateSamples.withoutPreferences)
        defer { mac.remove() }
        var state = try #require(try await mac.appState.load())
        mac.groups.keep(Self.shop)
        await mac.groups.flush()
        state.groups = [ProjectGroup(name: "Work")]
        try await mac.appState.save(state)
        let file = FileAppStateStore(file: mac.folder.appending(path: "state.json"))
        #expect(try await file.load()?.groups.map(\.name) == ["Work"])
        #expect(await file.loadGroups() == [Self.shop])
    }
}
