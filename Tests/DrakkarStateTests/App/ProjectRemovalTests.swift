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
        store.knownProjects.all = [
            Project(root: folder("/p/a")), Project(root: folder("/p/b"), name: "Bee", group: "Clients"),
            Project(root: folder("/p/c")),
        ]
        store.knownProjects.groups = [ProjectGroup(name: "Clients")]
        let removed = try #require(store.knownProjects.removeKnownProject(folder("/p/b")))
        #expect(store.knownProjects.all.map(\.name) == ["a", "c"])
        #expect(removed.title == "Bee removed from the list")
        #expect(removal(in: store) == removed)
        #expect(store.canAct(on: .projectRemoved(removed)))
        store.knownProjects.deleteGroup("Clients")
        store.projectTrash.undoProjectRemoval(removed)
        #expect(store.knownProjects.all.map(\.name) == ["a", "Bee", "c"])
        #expect(store.knownProjects.all[1].group == "Clients")
        #expect(store.knownProjects.groupNames == ["Clients"])
        #expect(!store.canAct(on: .projectRemoved(removed)))
    }

    @Test("Remove from list closes an open project first")
    func removeClosesOpen() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        _ = await harness.store.open(harness.root)
        harness.store.knownProjects.removeKnownProject(harness.root)
        #expect(harness.store.appWindows.project(at: harness.root) == nil)
        #expect(harness.store.knownProjects.knownProject(at: harness.root) == nil)
    }

    @Test("A project cannot go while the user's own work on it runs, or while the only server it is on is silent")
    func removalRefusals() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let root = folder("/p/a")
        store.knownProjects.all = [Project(root: root)]
        #expect(store.removalRefusal(ofProjectAt: root, onlyOn: nil, machines: nil) == nil)
        #expect(store.removalRefusal(ofProjectAt: root, onlyOn: "HardBox", machines: nil) == "HardBox is offline")
        let move = store.activities.begin(
            "Moving a",
            on: .thisMac,
            place: "a",
            by: .user,
            afterQuit: .startsOver,
            cancel: ActivityCancel(title: "Move cancelled") {}
        )
        #expect(
            store.removalRefusal(ofProjectAt: root, onlyOn: nil, machines: nil)
                == "Moving a runs; try again once it ends"
        )
        move.end()
        #expect(store.removalRefusal(ofProjectAt: root, onlyOn: nil, machines: nil) == nil)
    }

    @Test("Move to Trash hides the row and keeps a record for the purge; Undo gives it back whole")
    func trashAndUndo() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: folder("/p/a")), Project(root: folder("/p/b"), group: "Work")]
        var facts = ProjectTrashFacts(root: folder("/p/b"), name: "b", home: .homeDirectory)
        facts.workspaces = [folder("/w/1"), folder("/w/2")]
        let removed = try #require(store.projectTrash.moveProjectToTrash(facts))
        #expect(store.knownProjects.all.map(\.name) == ["a"])
        #expect(store.stateKeeper.snapshot().trashedProjects.map(\.id) == [removed.id])
        #expect(removed.title == "b moved to the Trash")
        #expect(removed.detail == "2 workspaces with it.")
        store.projectTrash.undoProjectRemoval(removed)
        #expect(store.knownProjects.all.map(\.name) == ["a", "b"])
        #expect(store.knownProjects.all[1].group == "Work")
        #expect(store.projectTrash.trashedProjects.isEmpty)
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
        store.knownProjects.all = [original]
        var facts = ProjectTrashFacts(root: folder("/p/a"), name: "Alpha", home: .homeDirectory)
        facts.keptOn = "dev-1"
        let removed = try #require(store.projectTrash.moveProjectToTrash(facts))
        let stays = try #require(store.knownProjects.all.first)
        #expect(stays.root == folder("/home/me/a"))
        #expect(stays.rootHost == server)
        #expect(stays.name == "Alpha" && stays.group == "Work" && stays.projectId == original.projectId)
        #expect(stays.places.isEmpty)
        #expect(removed.title == "Alpha moved to the Trash on this Mac")
        store.projectTrash.undoProjectRemoval(removed)
        #expect(store.knownProjects.all == [original])
    }

    @Test("The dialog names the session folders of every agent with sessions in the project, and none without any")
    func sessionsNote() {
        var facts = ProjectTrashFacts(root: folder("/p/a"), name: "a", home: .homeDirectory)
        #expect(facts.sessionsNote == nil)
        facts.sessionAgents = [.claude]
        #expect(facts.sessionsNote == "Claude Code’s sessions stay in ~/.claude/projects.")
        facts.sessionAgents = [.claude, .codex]
        #expect(
            facts.sessionsNote == "Sessions stay in ~/.claude/projects (Claude Code) and ~/.codex/sessions (Codex)."
        )
        facts.server = "dev-1"
        #expect(
            facts.sessionsNote
                == "Sessions on dev-1 stay in its ~/.claude/projects (Claude Code) and ~/.codex/sessions (Codex)."
        )
        facts.sessionAgents = [.claude]
        #expect(facts.sessionsNote == "Claude Code’s sessions on dev-1 stay in its ~/.claude/projects.")
    }

    @Test("A purge shows in the corner while it runs and leaves it at its end, which the hook hears")
    func purgeActivity() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let gone = Project(root: folder("/nowhere/gone"))
        var steps: [ProjectPurgeProgress.Step] = []
        var shown: [String] = []
        let purge = PurgeSteps { progress in
            steps.append(progress.step)
            shown += store.activities.activities.map(\.title)
        }
        store.projectTrash.purgeDelegate = purge
        store.projectTrash.trashedProjects = [
            TrashedProjectRecord(project: gone, index: 0, purgeAt: Date(timeIntervalSince1970: 0))
        ]
        store.projectTrash.schedulePurges()
        #expect(await eventually { withExtendedLifetime(purge) { store.projectTrash.trashedProjects.isEmpty } })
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
        store.knownProjects.all = [project]
        store.projectTrash.trashedProjects = [
            TrashedProjectRecord(project: project, index: 0, purgeAt: Date(timeIntervalSince1970: 0))
        ]
        store.projectTrash.schedulePurges()
        #expect(await eventually { store.projectTrash.trashedProjects.isEmpty })
        #expect(store.knownProjects.all == [project])
    }

    @Test("A project opened again after Move to Trash drops its record and its purge, saved too")
    func reopenDropsTrash() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: harness.root)]
        let facts = ProjectTrashFacts(root: harness.root, name: "project", home: .homeDirectory)
        let removed = try #require(store.projectTrash.moveProjectToTrash(facts))
        #expect(store.projectTrash.projectPurges[removed.id] != nil)
        #expect(await store.open(harness.root) != nil)
        #expect(store.projectTrash.trashedProjects.isEmpty)
        #expect(store.projectTrash.projectPurges.isEmpty)
        #expect(store.stateKeeper.snapshot().trashedProjects.isEmpty)
        #expect(!store.canAct(on: .projectRemoved(removed)))
        // Off the list later, it is not erased by the purge it had escaped.
        store.knownProjects.removeKnownProject(harness.root)
        #expect(store.projectTrash.trashedProjects.isEmpty)
    }

    @Test("A project opened on this Mac leaves the purge of a server's project at the same path waiting")
    func reopenLeavesOtherMachinesTrash() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let server = TrashedProjectRecord(
            project: Project(root: harness.root),
            index: 0,
            purgeAt: Date().addingTimeInterval(120),
            machine: HostID(rawValue: "dev-1")
        )
        store.projectTrash.trashedProjects = [server]
        #expect(await store.open(harness.root) != nil)
        #expect(store.projectTrash.trashedProjects.map(\.id) == [server.id])
    }

    @Test("Trash, open again, Trash again: only the second record and its purge wait")
    func trashAgainAfterReopen() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: harness.root)]
        let facts = ProjectTrashFacts(root: harness.root, name: "project", home: .homeDirectory)
        let first = try #require(store.projectTrash.moveProjectToTrash(facts))
        #expect(await store.open(harness.root) != nil)
        let second = try #require(store.projectTrash.moveProjectToTrash(facts))
        #expect(store.projectTrash.trashedProjects.map(\.id) == [second.id])
        #expect(Array(store.projectTrash.projectPurges.keys) == [second.id])
        #expect(!store.canAct(on: .projectRemoved(first)))
    }

    @Test("A purge whose repository's worktrees git could not list keeps the folder and says so")
    func purgeOfUnlistedRepository() async throws {
        let repository = try await TempRepository()
        let harness = Harness(root: repository.url)
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        harness.worktrees.failList.withLock { $0 = true }
        var steps: [ProjectPurgeProgress.Step] = []
        let purge = PurgeSteps { steps.append($0.step) }
        store.projectTrash.purgeDelegate = purge
        store.projectTrash.trashedProjects = [
            TrashedProjectRecord(
                project: Project(root: repository.url, name: "Primrose"),
                index: 0,
                purgeAt: Date(timeIntervalSince1970: 0)
            )
        ]
        store.projectTrash.schedulePurges()
        #expect(await eventually { withExtendedLifetime(purge) { store.projectTrash.trashedProjects.isEmpty } })
        // The folder never went for the Trash.
        #expect(steps == [.ended])
        #expect(FileManager.default.fileExists(atPath: repository.url.path(percentEncoded: false)))
        #expect(leftovers(in: store).map(\.folder) == [repository.url])
    }

    @Test("A purge of a folder without git, whose worktrees git cannot list, goes on to the folder")
    func purgeOfFolderWithoutGit() async throws {
        let folder = try await TempRepository(initialise: false)
        let harness = Harness(root: folder.url)
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        harness.worktrees.failList.withLock { $0 = true }
        var steps: [ProjectPurgeProgress.Step] = []
        let purge = PurgeSteps { steps.append($0.step) }
        store.projectTrash.purgeDelegate = purge
        store.projectTrash.trashedProjects = [
            TrashedProjectRecord(project: Project(root: folder.url), index: 0, purgeAt: Date(timeIntervalSince1970: 0))
        ]
        store.projectTrash.schedulePurges()
        #expect(await eventually { withExtendedLifetime(purge) { store.projectTrash.trashedProjects.isEmpty } })
        #expect(steps == [.folder, .ended])
    }

    @Test("A project listed again while its purge deletes its workspaces keeps the rest, its folder and its data")
    func reopenedDuringPurge() async throws {
        let disk = try await DiskWorkspaces()
        let app = disk.app
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspaces = [try await disk.newWorkspace(in: project), try await disk.newWorkspace(in: project)]
        app.appWindows.closeProject(project)
        let known = try #require(app.knownProjects.knownProject(at: repo))
        app.knownProjects.all.removeAll { PathKey.normalized($0.root) == PathKey.normalized(repo) }
        app.projectTrash.trashedProjects = [
            TrashedProjectRecord(project: known, index: 0, purgeAt: Date(timeIntervalSince1970: 0))
        ]
        let purge = PurgeSteps { progress in
            // By a way that does not ask for the record, as the second workspace's turn comes.
            if case .teardown(index: 2, _) = progress.step { app.knownProjects.all.append(known) }
        }
        app.projectTrash.purgeDelegate = purge
        app.projectTrash.schedulePurges()
        #expect(await eventually { withExtendedLifetime(purge) { app.projectTrash.trashedProjects.isEmpty } })
        #expect(workspaces.filter { disk.exists($0.path) }.count == 1)
        #expect(disk.exists(repo))
        #expect(app.knownProjects.knownProject(at: repo) != nil)
        // The folder never went for the Trash, which this Mac's host here refuses.
        #expect(leftovers(in: app).isEmpty)
    }

    @Test("Move to Trash tells, in git's words, of a workspace git could not read, and reads the others")
    func trashFactsUnread() async throws {
        let disk = try await DiskWorkspaces()
        let app = disk.app
        let repo = disk.repo()
        let project = await disk.open(repo)
        _ = try await disk.newWorkspace(in: project)
        let broken = try await disk.newWorkspace(in: project)
        let read = try #require(await app.projectTrash.projectTrashFacts(of: repo))
        #expect(read.workspaces.count == 2)
        #expect(read.unread.isEmpty)
        #expect(read.sessionAgents.isEmpty)
        try "gitdir: /nowhere/.git/worktrees/gone\n".write(
            to: broken.path.appending(path: ".git", directoryHint: .notDirectory),
            atomically: true,
            encoding: .utf8
        )
        let unread = try #require(await app.projectTrash.projectTrashFacts(of: repo))
        #expect(unread.workspaces.count == 2)
        #expect(unread.unread.count == 1)
        // The sentence is git's and changes with its version: "not a git repository", "gitfile does not point…".
        #expect(unread.unread.first?.hasPrefix("git: fatal: ") == true, "\(unread.unread)")
    }

    @Test("A project does not open while its purge runs: a notice says it is being moved to the Trash")
    func noOpenWhilePurging() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let record = TrashedProjectRecord(
            project: Project(root: harness.root, name: "Primrose"),
            index: 0,
            purgeAt: Date(timeIntervalSince1970: 0)
        )
        store.projectTrash.trashedProjects = [record]
        store.projectTrash.purgingProjects = [record.id]
        #expect(await store.open(harness.root) == nil)
        #expect(store.appWindows.project(at: harness.root) == nil)
        #expect(store.knownProjects.knownProject(at: harness.root) == nil)
        let told = notices(in: store).compactMap { notice -> String? in
            if case .message(let message) = notice.content { message.title } else { nil }
        }
        #expect(told == ["Primrose is being moved to the Trash"])
        store.projectTrash.purgingProjects = []
        #expect(await store.open(harness.root) != nil)
    }

    @Test("A purge whose folder did not go to the Trash says what stayed and where, with Show in Finder")
    func purgeLeftover() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.projectTrash.trashedProjects = [
            TrashedProjectRecord(
                project: Project(root: harness.root, name: "Primrose"),
                index: 0,
                purgeAt: Date(timeIntervalSince1970: 0)
            )
        ]
        store.projectTrash.schedulePurges()
        #expect(await eventually { store.projectTrash.trashedProjects.isEmpty })
        let path = String(harness.root.path(percentEncoded: false).dropLast())
        #expect(
            leftovers(in: store) == [
                ProjectPurgeLeftover(
                    project: "Primrose",
                    outcome: "not moved to the Trash",
                    detail: "Its folder stayed at \(path).",
                    folder: harness.root
                )
            ]
        )
    }

    /// The notices of every stack and of the history.
    private func notices(in store: AppStore) -> [Notice] {
        store.noticeCenter.stacks.values.flatMap(\.self) + store.noticeCenter.history
    }

    private func leftovers(in store: AppStore) -> [ProjectPurgeLeftover] {
        notices(in: store).compactMap { notice -> ProjectPurgeLeftover? in
            if case .purgeLeftover(let leftover) = notice.content { leftover } else { nil }
        }
    }
}

/// Hands each step of a purge to a test.
private final class PurgeSteps: ProjectPurgeDelegate {
    private let step: (ProjectPurgeProgress) -> Void

    init(_ step: @escaping (ProjectPurgeProgress) -> Void) {
        self.step = step
    }

    func projectPurge(_ progress: ProjectPurgeProgress) {
        step(progress)
    }
}
