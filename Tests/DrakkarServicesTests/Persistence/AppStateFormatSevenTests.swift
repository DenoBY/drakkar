import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// `state.json` of format 7: the Scratch window has tabs, the one session it continued before is the only one.
@Suite("App state of format 7", .hangGuard)
struct AppStateFormatSevenTests {
    private static let here = URL(filePath: "/Users/me/scratch/", directoryHint: .isDirectory)
    private static let server = HostID(rawValue: "host-1")
    /// What the banners of the window without tabs named.
    private static let formerWindow = UUID(uuidString: "5C7A1E90-3BD4-4F62-9A11-C82E704DB635")

    private func upgraded(scratch: String) async throws -> ScratchState? {
        let folder = try TempFolder()
        let file = try folder.write(
            #"{"version": 6, "projects": [], "groups": [], "windows": [], "scratch": \#(scratch)}"#,
            to: "state.json"
        )
        return try #require(try await FileAppStateStore(file: file).load()).scratch
    }

    @Test("The session the window continued becomes its one tab, in front, with its machine and its title")
    func currentSession() async throws {
        let scratch = try #require(
            try await upgraded(
                scratch: #"""
                    {"currentSession": "s-1", "lastMachine": "host-1", "sessions": [
                     {"id": "s-0", "folder": "file:///Users/me/scratch/"},
                     {"id": "s-1", "folder": "file:///home/me/scratch/", "machine": "host-1",
                      "known": {"title": "Why is apt locked", "date": 800000000}}]}
                    """#
            )
        )
        let tab = try #require(scratch.tabs.first)
        #expect(scratch.tabs.count == 1)
        #expect(tab.id == Self.formerWindow)
        #expect(scratch.activeTab == tab.id)
        #expect(tab.kind == .agent)
        #expect(tab.session == "s-1")
        #expect(tab.machine == Self.server)
        #expect(tab.folder?.path(percentEncoded: false) == "/home/me/scratch/")
        #expect(tab.sessionTitle == "Why is apt locked")
        #expect(scratch.sessions.map(\.id) == ["s-0", "s-1"])
        #expect(scratch.lastMachine == Self.server)
    }

    @Test("A window without a session to continue, or with one it has no record of, has no tabs")
    func withoutSession() async throws {
        for current in ["", #""currentSession": "gone", "#] {
            let scratch = try #require(
                try await upgraded(scratch: "{\(current)\"sessions\": [{\"id\": \"s-0\", \"folder\": \"file:///n/\"}]}")
            )
            #expect(scratch.tabs.isEmpty)
            #expect(scratch.activeTab == nil)
            #expect(scratch.sessions.map(\.id) == ["s-0"])
        }
    }

    @Test("What v0.10.0 left opens on its session, with its history and machine")
    func releasedFile() async throws {
        let sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/DataFiles/v0.10.0/state.json")
        let folder = try TempFolder()
        let file = try folder.write(try String(contentsOf: sample, encoding: .utf8), to: "state.json")
        let scratch = try #require(try await FileAppStateStore(file: file).load()?.scratch)
        let tab = try #require(scratch.tabs.first)
        #expect(scratch.tabs.count == 1)
        #expect(tab.session == "3f8a2c1d-6b4e-4d7a-9c05-1e2f3a4b5c6d")
        #expect(tab.machine == Self.server)
        #expect(tab.sessionTitle == "Why is apt locked")
        #expect(scratch.sessions.count == 3)
        #expect(scratch.sessions.first?.known?.title == "Why is apt locked")
        #expect(scratch.lastMachine == Self.server)
    }

    @Test("What v0.11.1 left opens with its tabs, and its sessions are Claude's")
    func releasedTabs() async throws {
        let sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/DataFiles/v0.11.1/state.json")
        let folder = try TempFolder()
        let file = try folder.write(try String(contentsOf: sample, encoding: .utf8), to: "state.json")
        let scratch = try #require(try await FileAppStateStore(file: file).load()?.scratch)
        #expect(scratch.tabs.map(\.kind) == [.agent, .agent, .shell])
        #expect(scratch.tabs.map(\.session) == ["claude-1", "claude-2", nil])
        #expect(scratch.activeTab == scratch.tabs[1].id)
        #expect(scratch.sessions.map(\.id) == ["claude-2", "claude-1"])
        #expect(scratch.sessions.map(\.agent) == [.claude, .claude])
    }

    @Test("Tabs come back as they were saved, the file written the same again; one that does not read goes alone")
    func roundTrip() async throws {
        let folder = try TempFolder()
        let support = AppSupportFolder(url: folder.url)
        let shell = ScratchTabRecord(id: UUID(), kind: .shell, folder: Self.here, name: "build")
        let agent = ScratchTabRecord(
            id: UUID(),
            kind: .agent,
            session: "s-1",
            folder: Self.here,
            machine: Self.server,
            sessionTitle: "Regex for dates"
        )
        let state = AppState(scratch: ScratchState(tabs: [shell, agent], activeTab: agent.id))
        let file = folder.url.appending(path: "state.json")
        try await FileAppStateStore(folder: support).save(state)
        let written = try String(contentsOf: file, encoding: .utf8)
        let loaded = try #require(try await FileAppStateStore(folder: support).load())
        #expect(loaded == state)
        try await FileAppStateStore(folder: support).save(loaded)
        #expect(try String(contentsOf: file, encoding: .utf8) == written)

        let broken = written.replacing(#""kind" : "shell""#, with: #""kind" : "notes""#)
        _ = try folder.write(broken, to: "state.json")
        #expect(try await FileAppStateStore(folder: support).load()?.scratch?.tabs == [agent])
    }
}
