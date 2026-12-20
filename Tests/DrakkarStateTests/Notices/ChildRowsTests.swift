import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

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
        let tab = project.tabState.addTab(in: parent.path, kind: .shell, start: nil)
        if let window = harness.store.appWindows.window(of: project) {
            harness.store.appWindows.keyWindowID = window.id
        }
        return Opened(harness: harness, project: project, parent: parent, tab: tab)
    }

    @Test("Looking at the parent's tab: no notice")
    func watching() async {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        #expect(harness.store.appWindows.isWatching(parent, in: project))
        harness.store.appNotices.notifyCreated(["form", "api"], parent: parent, in: project)
        #expect(harness.store.notices.isEmpty)
    }

    @Test("On another tab: a notice in the window that names the children, opening the parent's tab")
    func elsewhere() async throws {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        let tab = opened.tab
        project.tabState.newTab(.shell)
        #expect(!harness.store.appWindows.isWatching(parent, in: project))
        harness.store.appNotices.notifyCreated(["form", "api", "docs"], parent: parent, in: project)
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
        let asker = project.tabState.newTab(.shell)
        let front = project.tabState.newTab(.shell)
        #expect(project.activeTabID == front.id)
        harness.store.appNotices.notifyCreated(["form"], parent: project.main, in: project, asker: asker)
        let notice = try #require(harness.store.notices.first)
        #expect(notice.tabID == asker.id)

        project.tabState.activate(asker)
        let count = harness.store.notices.count
        harness.store.appNotices.notifyCreated(["api"], parent: project.main, in: project, asker: asker)
        #expect(harness.store.notices.count == count)
    }

    @Test("Drakkar in the background: missed in the history; a macOS banner when its category asks for one")
    func inBackground() async throws {
        let opened = await open()
        let (harness, project, parent) = (opened.harness, opened.project, opened.parent)
        harness.store.appWindows.isActive = false
        harness.store.appNotices.notifyCreated(["form"], parent: parent, in: project)
        #expect(harness.store.notices.isEmpty)
        #expect(harness.store.noticeCenter.missedCount == 1)

        // The banner of this notice is the first to come: the one before posted none.
        harness.store.noticeCenter.settings[.projectChanged].macOS = true
        harness.store.appNotices.notifyCreated(["api"], parent: parent, in: project)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        let banner = try #require(harness.notifier.posted.withLock { $0.first })
        #expect(banner.category == .projectChanged)
        #expect(banner.notice == harness.store.noticeCenter.history.first?.id)
    }
}
