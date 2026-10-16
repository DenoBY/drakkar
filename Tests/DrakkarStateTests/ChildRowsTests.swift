import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Child rows of a linked parent", .serialized)
@MainActor
struct ChildRowsTests {
    /// `backend` and `frontend` with a linked parent `login`: a pair `form`, `api` only in backend and
    /// `signup` only in frontend.
    private struct Fixture {
        let disk: DiskWorkspaces
        let backend: ProjectStore
        let frontend: ProjectStore
        let parent: WorkspaceModel
        let parentHalf: WorkspaceModel
    }

    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"])
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let parent = try #require(backend.workspaces.first)
        let parentHalf = try #require(frontend.workspaces.first)
        _ = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
        )
        await backend.newWorkspace(child("api", of: parent))
        await frontend.newWorkspace(child("signup", of: parentHalf))
        await backend.refreshGit()
        await frontend.refreshGit()
        return Fixture(disk: disk, backend: backend, frontend: frontend, parent: parent, parentHalf: parentHalf)
    }

    private func child(_ name: String, of parent: WorkspaceModel) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: name,
            base: parent.branch,
            agent: .shell,
            task: "Do \(name)",
            parent: parent.path,
            parentBranch: parent.branch,
            createdBy: .agent
        )
    }

    private func names(_ rows: [ChildRow]) -> [String] {
        rows.map { ($0.isElsewhere ? "~" : "") + $0.workspace.name }
    }

    @Test("Each project lists the pair once and the other repository's own children dimmed, primary first")
    func rowsInBothProjects() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let backendRows = app.childRows(of: fixture.parent, in: fixture.backend)
        #expect(names(backendRows) == ["form", "api", "~signup"])
        #expect(backendRows.last?.project === fixture.frontend)
        let frontendRows = app.childRows(of: fixture.parentHalf, in: fixture.frontend)
        #expect(names(frontendRows) == ["form", "~api", "signup"])
        #expect(frontendRows.first?.project === fixture.frontend)
        #expect(frontendRows[1].project === fixture.backend)
    }

    @Test("The other half is the linked member in the other project, with its own counts")
    func otherHalf() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("ui.txt", "one\ntwo\n", in: fixture.parentHalf.path)
        try await fixture.disk.commitAll("frontend work", in: fixture.parentHalf.path)
        await fixture.frontend.refreshGit()
        let half = try #require(fixture.disk.app.otherHalf(of: fixture.parent))
        #expect(half.project === fixture.frontend)
        #expect(half.workspace === fixture.parentHalf)
        #expect(half.workspace.additions == 2)
        #expect(fixture.disk.app.otherHalf(of: fixture.backend.children(of: fixture.parent)[1]) == nil)
    }

    @Test("A workspace that is not linked lists its own children only")
    func plainParent() async throws {
        let fixture = try await fixture()
        let api = try #require(fixture.backend.workspaces.first { $0.name == "api" })
        #expect(fixture.disk.app.childRows(of: api, in: fixture.backend).isEmpty)
        #expect(fixture.disk.app.childRows(of: fixture.backend.main, in: fixture.backend).isEmpty)
    }

    @Test("A click on a child that lives in the other project switches there and waits for its sidebar")
    func handedRowClick() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let signup = try #require(fixture.frontend.workspaces.first { $0.name == "signup" })
        app.select(fixture.backend)
        let tabs = fixture.frontend.tabs.count
        app.handRowClick(signup, to: fixture.frontend)
        #expect(app.window(of: fixture.frontend)?.selectedProject === fixture.frontend)
        #expect(fixture.frontend.mode == .workspaces)
        #expect(app.takeRowClick(in: fixture.backend) == nil)
        #expect(app.takeRowClick(in: fixture.frontend) === signup)
        #expect(app.takeRowClick(in: fixture.frontend) == nil)
        // The row click decides what opens; handing it over starts nothing.
        #expect(fixture.frontend.tabs.count == tabs)
    }
}

@Suite("Workspaces created notice")
@MainActor
struct WorkspacesCreatedNoticeTests {
    /// A project in the key window with workspace `ws-3`, its tab in front.
    private struct Opened {
        let harness: Harness
        let project: ProjectStore
        let parent: WorkspaceModel
        let tab: TabModel
    }

    private func open() async -> Opened {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        let parent = project.workspaces[0]
        let tab = project.addTab(in: parent.path, kind: .shell, start: nil)
        if let window = harness.store.window(of: project) { harness.store.keyWindowID = window.id }
        return Opened(harness: harness, project: project, parent: parent, tab: tab)
    }

    @Test("Looking at the parent's tab: no notice")
    func watching() async {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        #expect(harness.store.isWatching(parent, in: project))
        harness.store.notifyCreated(["form", "api"], parent: parent, in: project)
        #expect(harness.store.notices.isEmpty)
    }

    @Test("On another tab: a notice in the window that names the children, opening the parent's tab")
    func elsewhere() async throws {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        let tab = opened.tab
        project.newTab(.shell)
        #expect(!harness.store.isWatching(parent, in: project))
        harness.store.notifyCreated(["form", "api", "docs"], parent: parent, in: project)
        let notice = try #require(harness.store.notices.first)
        #expect(notice.kind == .workspacesCreated)
        #expect(notice.tabID == tab.id)
        #expect(notice.body == "claude created 3 workspaces · form, api, docs")
        harness.store.openNotice(notice)
        #expect(project.activeTabID == tab.id)
    }

    @Test("An agent in a background tab of main: the notice opens its tab though another main tab is in front")
    func askerInMain() async throws {
        let opened = await open()
        let (harness, project) = (opened.harness, opened.project)
        let asker = project.newTab(.shell)
        let front = project.newTab(.shell)
        #expect(project.activeTabID == front.id)
        harness.store.notifyCreated(["form"], parent: project.main, in: project, asker: asker)
        let notice = try #require(harness.store.notices.first)
        #expect(notice.tabID == asker.id)

        project.activate(asker)
        let count = harness.store.notices.count
        harness.store.notifyCreated(["api"], parent: project.main, in: project, asker: asker)
        #expect(harness.store.notices.count == count)
    }

    @Test("Drakkar in the background: a macOS notification")
    func inBackground() async {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        harness.store.isActive = false
        harness.store.notifyCreated(["form"], parent: parent, in: project)
        #expect(harness.store.notices.isEmpty)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
    }
}
