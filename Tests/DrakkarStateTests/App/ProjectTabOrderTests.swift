import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Project tab order")
struct ProjectTabOrderTests {
    private static func folder(_ name: String) -> URL {
        URL(filePath: "/Users/me/Projects/\(name)", directoryHint: .isDirectory)
    }

    @Test("A project tab dragged along its window takes the new place, stays shown, and comes back there at launch")
    func reorder() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        await store.start(launchDirectory: nil)
        let drakkar = await store.opened(Self.folder("drakkar"))
        let window = try #require(store.appWindows.window(of: drakkar))
        _ = await store.opened(Self.folder("backend"), in: window)
        let meridian = await store.opened(Self.folder("meridian"), in: window)
        store.appWindows.select(meridian)

        store.appWindows.move(meridian, to: window, at: 0)
        #expect(window.projects.map(\.project.name) == ["meridian", "drakkar", "backend"])
        #expect(window.selectedProject === meridian)
        store.appWindows.move(drakkar, to: window, at: 2)
        #expect(window.projects.map(\.project.name) == ["meridian", "backend", "drakkar"])
        #expect(window.selectedProject === drakkar)
        #expect(store.appWindows.windows.count == 1)

        let state = store.stateKeeper.snapshot()
        let names = state.windows.map { $0.projects.map(\.root.lastPathComponent) }
        #expect(names == [["meridian", "backend", "drakkar"]])
        let again = Harness(repository: FakeRepository(isGit: false))
        for name in ["drakkar", "backend", "meridian"] { again.files.add(Self.folder(name), .folder) }
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.windows.first)
        #expect(restored.projects.map(\.project.name) == ["meridian", "backend", "drakkar"])
        #expect(restored.selectedProject?.project.name == "drakkar")
    }
}
