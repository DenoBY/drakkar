import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Project removal")
struct ProjectRemovalTests {
    private func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    private func removal(in store: AppStore) -> RemovedProject? {
        store.noticeCenter.history.compactMap { notice -> RemovedProject? in
            if case .projectRemoved(let removed) = notice.content { removed } else { nil }
        }.last
    }

    @Test("Remove from list takes only the row; Undo puts it back where it was and in its group, made again if gone")
    func removeAndUndo() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects = [
            Project(root: folder("/p/a")), Project(root: folder("/p/b"), name: "Bee", group: "Clients"),
            Project(root: folder("/p/c")),
        ]
        store.groups = [ProjectGroup(name: "Clients")]
        let removed = try #require(store.removeKnownProject(folder("/p/b")))
        #expect(store.knownProjects.map(\.name) == ["a", "c"])
        #expect(removed.title == "Bee removed from the list")
        #expect(removal(in: store) == removed)
        #expect(store.canAct(on: .projectRemoved(removed)))
        store.deleteGroup("Clients")
        store.undoProjectRemoval(removed)
        #expect(store.knownProjects.map(\.name) == ["a", "Bee", "c"])
        #expect(store.knownProjects[1].group == "Clients")
        #expect(store.groupNames == ["Clients"])
        #expect(!store.canAct(on: .projectRemoved(removed)))
    }

    @Test("Remove from list closes an open project first")
    func removeClosesOpen() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        _ = await harness.store.open(harness.root)
        harness.store.removeKnownProject(harness.root)
        #expect(harness.store.project(at: harness.root) == nil)
        #expect(harness.store.knownProject(at: harness.root) == nil)
    }

    @Test("Move to Trash hides the row and keeps a record for the purge; Undo gives it back whole")
    func trashAndUndo() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects = [Project(root: folder("/p/a")), Project(root: folder("/p/b"), group: "Work")]
        let facts = ProjectTrashFacts(root: folder("/p/b"), name: "b", workspaces: [folder("/w/1"), folder("/w/2")])
        let removed = try #require(store.moveProjectToTrash(facts))
        #expect(store.knownProjects.map(\.name) == ["a"])
        #expect(store.snapshot().trashedProjects.map(\.id) == [removed.id])
        #expect(removed.title == "b moved to the Trash")
        #expect(removed.detail == "2 workspaces with it.")
        store.undoProjectRemoval(removed)
        #expect(store.knownProjects.map(\.name) == ["a", "b"])
        #expect(store.knownProjects[1].group == "Work")
        #expect(store.trashedProjects.isEmpty)
    }

    @Test("A project with a place on a server stays listed as a project of that server; Undo brings the original back")
    func trashKeepsServerPlace() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let server = HostID(rawValue: "dev-1")
        let original = Project(
            root: folder("/p/a"),
            name: "Alpha",
            group: "Work",
            places: [ProjectPlace(hostId: server, path: folder("/home/me/a"))]
        )
        store.knownProjects = [original]
        var facts = ProjectTrashFacts(root: folder("/p/a"), name: "Alpha")
        facts.keptOn = "dev-1"
        let removed = try #require(store.moveProjectToTrash(facts))
        let stays = try #require(store.knownProjects.first)
        #expect(stays.root == folder("/home/me/a"))
        #expect(stays.rootHost == server)
        #expect(stays.name == "Alpha" && stays.group == "Work" && stays.projectId == original.projectId)
        #expect(stays.places.isEmpty)
        #expect(removed.title == "Alpha moved to the Trash on this Mac")
        store.undoProjectRemoval(removed)
        #expect(store.knownProjects == [original])
    }

    @Test("A purge shows in the corner while it runs and leaves it at its end, which the hook hears")
    func purgeActivity() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let gone = Project(root: folder("/nowhere/gone"))
        var steps: [ProjectPurgeProgress.Step] = []
        var shown: [String] = []
        store.onProjectPurge = { progress in
            steps.append(progress.step)
            shown += store.activities.activities.map(\.title)
        }
        store.trashedProjects = [TrashedProjectRecord(project: gone, index: 0, purgeAt: Date(timeIntervalSince1970: 0))]
        store.schedulePurges()
        #expect(await eventually { store.trashedProjects.isEmpty })
        #expect(steps == [.ended])
        #expect(shown == ["Erasing gone"])
        #expect(store.activities.activities.isEmpty)
    }

    @Test("A purge whose project was opened again meanwhile leaves everything and drops its record")
    func purgeOfReopened() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let project = Project(root: harness.root)
        store.knownProjects = [project]
        store.trashedProjects = [
            TrashedProjectRecord(project: project, index: 0, purgeAt: Date(timeIntervalSince1970: 0))
        ]
        store.schedulePurges()
        #expect(await eventually { store.trashedProjects.isEmpty })
        #expect(store.knownProjects == [project])
    }
}
