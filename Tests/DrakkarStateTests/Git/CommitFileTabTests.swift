import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("A file of a commit in a tab of its own")
struct CommitFileTabTests {
    private static let hash = "a41c9e2f00"
    private static let shown = Commit(
        hash: hash,
        parents: ["9f00", "p2"],
        author: "Novak.J",
        email: "d@drakkar.dev",
        date: Date(timeIntervalSince1970: 0),
        subject: "feat(daemon): ring buffer per session"
    )

    private static var repository: ReviewRepository {
        var repository = ReviewRepository()
        repository.commits = [commit("0ld0", "Older"), shown]
        repository.commitDiffs[hash] = [modifiedDiff("daemon/session.py"), modifiedDiff("daemon/ring_buffer.py")]
        repository.commitFiles["\(hash):daemon/ring_buffer.py"] = "one\nnew\nthree\n"
        return repository
    }

    private func diff(_ file: CommitFileTab, in project: ProjectStore) async -> CommitFileDiff.Phase {
        let model = CommitFileDiff(file, project: project)
        model.load()
        _ = await eventually { model.phase != .loading }
        return model.phase
    }

    @Test("A kept file has a tab at the end of the strip; the same file of the commit again brings that tab forward")
    func opensOnce() async throws {
        let (project, _) = await ReviewHarness(Self.repository).open()
        let shell = project.tabState.newTab(.shell)
        let file = CommitFileTab(commit: Self.shown, path: "daemon/session.py")
        let tab = project.tabState.openCommitFile(file, keeps: true)
        #expect(project.openTabs.last === tab)
        #expect(project.activeTab === tab)
        #expect(tab.commitFile == file)
        #expect(project.tabState.title(of: tab) == "session.py")
        project.tabState.activate(shell)
        let other = project.tabState.openCommitFile(CommitFileTab(commit: Self.shown, path: "daemon/ring_buffer.py"))
        #expect(project.tabState.openCommitFile(file) === tab)
        #expect(project.activeTab === tab)
        #expect(project.openTabs.map(\.id) == [shell.id, tab.id, other.id])
    }

    @Test("A file of a merge against another parent is another tab")
    func otherParent() async throws {
        let (project, _) = await ReviewHarness(Self.repository).open()
        let first = project.tabState.openCommitFile(
            CommitFileTab(commit: Self.shown, path: "daemon/session.py"),
            keeps: true
        )
        let second = project.tabState.openCommitFile(
            CommitFileTab(commit: Self.shown, path: "daemon/session.py", parent: "p2"),
            keeps: true
        )
        #expect(first !== second)
        #expect(second.commitFile?.parent == "p2")
        #expect(project.openTabs.count == 2)
    }

    @Test("From Sessions the window goes to Workspaces with the tab; the Inbox closes; the Git log stays open")
    func showsWorkspaces() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.store.appWindows.select(project)
        project.viewState.toggleGitLog()
        project.viewState.show(.sessions)
        project.viewState.openInbox()
        #expect(project.viewState.isInboxOpen)
        let tab = project.tabState.openCommitFile(CommitFileTab(commit: Self.shown, path: "daemon/session.py"))
        #expect(project.viewState.mode == .workspaces)
        #expect(project.activeTab === tab)
        #expect(!project.viewState.isInboxOpen)
        #expect(project.viewState.isGitLogOpen)
    }

    @Test("The tab reads the commit and the file's diff in it, with the lines the commit left")
    func readsDiff() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, _) = await harness.open()
        let phase = await diff(CommitFileTab(commit: Self.shown, path: "daemon/ring_buffer.py"), in: project)
        guard case .shown(let shown) = phase else {
            Issue.record("expected the diff, got \(phase)")
            return
        }
        #expect(shown.commit == Self.shown)
        #expect(shown.diff.change.path == "daemon/ring_buffer.py")
        #expect(shown.newFileLines == ["one", "new", "three"])
        #expect(shown.file.additions == 1 && shown.file.deletions == 1)
        #expect(harness.git.state.withLock { $0.diffTargets }.last == .commit(Self.hash))
    }

    @Test("A file of a merge's parent group reads the diff against that parent")
    func readsAgainstParent() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, _) = await harness.open()
        let file = CommitFileTab(commit: Self.shown, path: "daemon/session.py", parent: "p2")
        guard case .shown = await diff(file, in: project) else {
            Issue.record("expected the diff")
            return
        }
        #expect(harness.git.state.withLock { $0.diffTargets }.last == .commitAgainst(Self.hash, parent: "p2"))
    }

    @Test("A commit the repository no longer has says so")
    func missingCommit() async throws {
        var repository = Self.repository
        repository.missingCommits = [Self.hash]
        let (project, _) = await ReviewHarness(repository).open()
        let phase = await diff(CommitFileTab(commit: Self.shown, path: "daemon/session.py"), in: project)
        #expect(phase == .missing)
    }

    @Test("The tabs come back on the next launch in their order, the one shown in front; a gone commit's too")
    func restore() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, _) = await harness.open()
        project.tabState.newTab(.shell)
        let merge = CommitFileTab(commit: Self.shown, path: "daemon/session.py", parent: "p2")
        let buffer = CommitFileTab(commit: Self.shown, path: "daemon/ring_buffer.py")
        project.tabState.openCommitFile(buffer, keeps: true)
        project.tabState.openCommitFile(merge)
        let state = harness.store.stateKeeper.snapshot()
        let saved = try #require(state.windows.first?.projects.first)
        #expect(saved.diffs?.map(\.content) == [.commit(buffer.layout), .commit(merge.layout)])
        #expect(saved.diffs?.map(\.isPreview) == [false, true])
        #expect(saved.selectedDiff == 1)

        let appState = FakeAppState()
        appState.saved.withLock { $0 = state }
        var gone = Self.repository
        gone.missingCommits = [Self.hash]
        let (restored, _) = await ReviewHarness(gone, root: harness.root, appState: appState).open()
        let files = restored.openTabs.compactMap(\.commitFile)
        #expect(files.map(\.path) == ["daemon/ring_buffer.py", "daemon/session.py"])
        #expect(restored.openTabs.filter(\.isPreview).map(\.commitFile) == [merge])
        #expect(restored.activeTab?.commitFile == merge)
        #expect(restored.activeTab?.commitFile?.subject == Self.shown.subject)
        #expect(restored.openTabs.first?.content == .panes)
        #expect(await diff(merge, in: restored) == .missing)
    }

    @Test("Close tab of a gone commit's tab takes it out of the strip")
    func closeTab() async throws {
        let (project, _) = await ReviewHarness(Self.repository).open()
        let shell = project.tabState.newTab(.shell)
        let tab = project.tabState.openCommitFile(CommitFileTab(commit: Self.shown, path: "daemon/session.py"))
        project.tabState.requestClose(tab)
        #expect(!project.tabs.contains { $0 === tab })
        #expect(project.activeTab === shell)
        #expect(project.layout().diffs == nil)
    }
}
