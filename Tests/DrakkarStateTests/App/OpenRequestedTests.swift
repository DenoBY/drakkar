import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Folders a launch asks for")
struct OpenRequestedTests {
    @Test("Each folder opens once as a project, the last one in front; files and missing paths are passed over")
    func opensFolders() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        await harness.store.start(launchDirectory: nil)
        let other = URL(filePath: "/projects/other/", directoryHint: .isDirectory)
        let file = URL(filePath: "/projects/notes.txt", directoryHint: .notDirectory)
        harness.files.add(other, .folder)
        harness.files.add(file, .file)
        let missing = URL(filePath: "/projects/gone/", directoryHint: .isDirectory)
        await harness.store.openRequested([harness.root, file, other, missing])
        let window = try #require(harness.store.appWindows.windows.first)
        #expect(harness.store.appWindows.windows.count == 1)
        #expect(window.projects.map(\.project.root) == [harness.root, other])
        #expect(window.selectedProject?.project.root == other)
        await harness.store.openRequested([harness.root])
        #expect(window.projects.count == 2)
        #expect(window.selectedProject?.project.root == harness.root)
    }

    @Test("A project still loading does not take the window back from the open one asked for after it")
    func laterRequestKeepsTheWindow() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        await harness.store.start(launchDirectory: nil)
        let other = URL(filePath: "/projects/other/", directoryHint: .isDirectory)
        harness.files.add(other, .folder)
        await harness.store.openRequested([harness.root])
        let window = try #require(harness.store.appWindows.windows.first)

        harness.files.slowNested.holdNext()
        let loading = Task { await harness.store.openRequested([other]) }
        #expect(await eventually { harness.files.slowNested.isHolding })
        #expect(window.selectedProject?.project.root == other)
        await harness.store.openRequested([harness.root])
        #expect(window.selectedProject?.project.root == harness.root)

        harness.files.slowNested.release()
        await loading.value
        #expect(window.projects.map(\.project.root) == [harness.root, other])
        #expect(window.selectedProject?.project.root == harness.root)
    }
}
