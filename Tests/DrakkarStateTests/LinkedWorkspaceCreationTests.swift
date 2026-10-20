import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// `FileProbe` on the real disk.
private struct DiskProbe: FileProbe {
    func kind(of url: URL) -> FileKind? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder) else {
            return nil
        }
        return isFolder.boolValue ? .folder : .file
    }
}

/// Two repositories on disk, `backend` on `main` and `frontend` with a `develop` branch, opened in one
/// app store on the real git client; workspaces go to `~/.drakkar/worktrees` of a home inside the
/// temporary folder.
@MainActor
private final class TwoRepositories {
    static let environment: [String: String] = {
        var environment = TestEnvironment.inherited
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test Author"
        environment["GIT_AUTHOR_EMAIL"] = "author@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test Author"
        environment["GIT_COMMITTER_EMAIL"] = "author@example.com"
        return environment
    }()

    let base: URL
    let backend: URL
    let frontend: URL
    let runner = SystemProcessRunner(environment: TwoRepositories.environment)
    let client: CLIGitClient
    let worktrees: RemovalSpy
    let app: AppStore
    let center: ReviewCenter

    init() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-linked-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // git prints real paths; /var is a symlink to /private/var, which Foundation keeps.
        let real =
            realpath(folder.path(percentEncoded: false), nil).map { path in
                defer { free(path) }
                return String(cString: path)
            } ?? folder.path(percentEncoded: false)
        base = URL(filePath: real, directoryHint: .isDirectory)
        backend = base.appending(path: "backend", directoryHint: .isDirectory)
        frontend = base.appending(path: "frontend", directoryHint: .isDirectory)
        client = CLIGitClient(runner: runner)
        worktrees = RemovalSpy(GitWorktreeManager(git: client, runner: runner, shell: "/bin/sh", home: base))
        app = AppStore(
            services: StoreServices(
                git: client,
                worktrees: worktrees,
                claudeLocator: FakeLocator(),
                hookServer: FakeHookServer(),
                sessions: FakeSessions(),
                settings: FakeSettings(),
                appState: FakeAppState(),
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                files: DiskProbe(),
                writeHookSettings: { _ in HookFiles(settings: URL(filePath: "/hooks.json")) },
                environment: [:],
                inventory: GitWorktreeInventory(
                    git: client,
                    claudeHome: ClaudeHome(root: base.appending(path: "claude", directoryHint: .isDirectory)),
                    home: base
                )
            )
        )
        center = ReviewCenter(
            services: ReviewServices(
                github: ReviewGitHub(),
                trash: { _ in },
                readFile: { _ in nil },
                fileSize: { _ in nil },
                rollBackBlocks: { _ in .changedOnDisk }
            )
        )
        for repo in [backend, frontend] {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try await git("init", "--quiet", "--initial-branch=main", in: repo)
            try "one\n".write(to: repo.appending(path: "shared.txt"), atomically: true, encoding: .utf8)
            try await git("add", ".", in: repo)
            try await git("commit", "--quiet", "-m", "initial", in: repo)
        }
        try await git("branch", "develop", in: frontend)
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    /// Opens both projects, backend first.
    func open() async -> (backend: ProjectStore, frontend: ProjectStore) {
        await app.start(launchDirectory: nil)
        let backendProject = await app.open(backend)
        let frontendProject = await app.open(frontend)
        await backendProject.refreshGit()
        await frontendProject.refreshGit()
        return (backendProject, frontendProject)
    }

    /// A linked workspace `feature/login` from backend, frontend based on `develop`.
    func request(frontendBase: String = "develop") -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: "login",
            agent: .shell,
            alsoIn: [AlsoIn(projectRoot: frontend, base: frontendBase)]
        )
    }

    /// The folder of one repository of linked workspace `name`.
    func linkFolder(_ name: String, _ repository: String) -> URL {
        base.appending(path: ".drakkar/worktrees/links/\(name)/\(repository)", directoryHint: .isDirectory)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    @discardableResult
    func git(_ arguments: String..., in folder: URL) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder)
        )
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments.joined(separator: " "),
                status: result.status,
                message: result.stderrText
            )
        }
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@Suite("Linked workspace across two repositories", .serialized)
@MainActor
struct LinkedWorkspaceCreationTests {
    private func linkedModel(in project: ProjectStore) -> WorkspaceModel? {
        project.workspaces.first { $0.linkID != nil }
    }

    private func deleteFacts(_ review: ReviewStore) throws -> DeleteFacts {
        guard case .delete(let facts) = review.dialog else {
            throw CancellationError()
        }
        return facts
    }

    @Test("Create makes both worktrees on one branch, keeps the link and opens the tab in the primary project")
    func createsPair() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        #expect(backend.workspaceError == nil)
        let link = try #require(repos.app.links.first)
        #expect(link.name == "ws-1")
        #expect(link.branch == "feature/login")
        #expect(link.members.map(\.base) == ["main", "develop"])
        #expect(link.members.map(\.worktree.lastPathComponent) == ["backend", "frontend"])
        #expect(repos.exists(repos.linkFolder("ws-1", "frontend")))
        #expect(
            try await repos.git("rev-parse", "--abbrev-ref", "HEAD", in: repos.linkFolder("ws-1", "frontend"))
                == "feature/login"
        )

        let primary = try #require(linkedModel(in: backend))
        let other = try #require(linkedModel(in: frontend))
        #expect(primary.linkID == link.id && other.linkID == link.id)
        #expect(primary.folderName == "ws-1")
        #expect(backend.tabs(for: primary).count == 1)
        #expect(frontend.tabs(for: other).isEmpty)
        #expect(repos.app.isLinkPrimary(primary))
        #expect(!repos.app.isLinkPrimary(other))
        #expect(repos.app.primaryWorkspace(of: other)?.workspace === primary)
        #expect(repos.app.linkedDirectories(for: primary).map(\.lastPathComponent) == ["frontend"])

        // A refresh reads the members from git and their markers, and finds the link whole.
        await backend.refreshGit()
        await frontend.refreshGit()
        #expect(linkedModel(in: frontend)?.folderName == "ws-1")
        #expect(repos.app.state(of: link) == .linked)
    }

    @Test("When the second repository refuses, the first one's copy is removed and the card says so")
    func secondFails() async throws {
        let repos = try await TwoRepositories()
        let (backend, _) = await repos.open()
        await backend.newWorkspace(repos.request(frontendBase: "no-such-branch"))
        let card = try #require(backend.workspaceError)
        #expect(
            card.explanation == "frontend refused, so backend’s copy and branch were removed too. Nothing was created."
        )
        #expect(card.gitMessage?.hasPrefix("frontend: ") == true)
        #expect(card.leftBehind.isEmpty)
        #expect(repos.app.links.isEmpty)
        #expect(!repos.exists(repos.linkFolder("ws-1", "backend")))
        #expect(try await repos.git("branch", "--list", "feature/login", in: repos.backend).isEmpty)
        await backend.refreshGit()
        #expect(backend.workspaces.isEmpty)
    }

    @Test("A branch or name taken in either repository is a problem before anything is made")
    func takenInEither() async throws {
        let repos = try await TwoRepositories()
        let (backend, _) = await repos.open()
        try await repos.git("branch", "feature/login", in: repos.frontend)
        let others = [repos.frontend]
        #expect(
            await backend.branchNameProblem(type: "feature", name: "login", alsoIn: others)
                == .takenIn(branch: "feature/login", repository: "frontend")
        )
        #expect(await backend.branchNameProblem(type: "feature", name: "login") == nil)
        #expect(await backend.freeBranchName(type: "feature", name: "login", alsoIn: others) == "login-2")
        await backend.newWorkspace(repos.request())
        guard case .failure(_, let detail) = backend.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(detail == "Taken in frontend: branch feature/login exists")
        #expect(repos.app.links.isEmpty)

        try await repos.git("branch", "feature/signup", in: repos.backend)
        #expect(
            await backend.branchNameProblem(type: "feature", name: "signup", alsoIn: others)
                == .taken("feature/signup")
        )
        // ws-1 is a branch in frontend, so the linked workspace takes ws-2 in both.
        try await repos.git("branch", "ws-1", in: repos.frontend)
        #expect(await backend.suggestedLinkName(alsoIn: [AlsoIn(projectRoot: repos.frontend)]) == "ws-2")
    }

    @Test("A member whose folder disappears leaves the link unlinked; the record stays and --add-dir drops it")
    func unlinkedWhenMemberGone() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        let link = try #require(repos.app.links.first)
        let primary = try #require(linkedModel(in: backend))
        let gone = repos.linkFolder("ws-1", "frontend")
        try FileManager.default.removeItem(at: gone)
        await frontend.refreshGit()
        await backend.refreshGit()
        guard case .unlinked(let missing) = repos.app.state(of: link) else {
            Issue.record("expected the link to be unlinked")
            return
        }
        #expect(missing.map(\.lastPathComponent) == ["frontend"])
        #expect(repos.app.links.count == 1)
        #expect(repos.app.linkedDirectories(for: primary).isEmpty)
    }

    @Test("A closed member project git fails to list keeps the link; one whose folder is gone loses it")
    func listingFailureKeepsLink() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        let link = try #require(repos.app.links.first)
        let primary = try #require(linkedModel(in: backend))
        repos.app.closeProject(frontend)
        let gitFolder = repos.frontend.appending(path: ".git", directoryHint: .isDirectory)
        let away = repos.base.appending(path: "frontend-git", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: gitFolder, to: away)
        await backend.refreshGit()
        #expect(repos.app.state(of: link) == .linked)
        #expect(repos.app.linkedDirectories(for: primary).map(\.lastPathComponent) == ["frontend"])

        try FileManager.default.moveItem(at: away, to: gitFolder)
        let moved = repos.base.appending(path: "frontend-moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: repos.frontend, to: moved)
        await backend.refreshGit()
        #expect(repos.app.state(of: link) != .linked)
        #expect(repos.app.linkedDirectories(for: primary).isEmpty)
    }

    @Test("A member found gone leaves the link while another member's project git fails to list")
    func listingFailureKeepsOthersFresh() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        let link = try #require(repos.app.links.first)
        repos.app.closeProject(frontend)
        let gitFolder = repos.frontend.appending(path: ".git", directoryHint: .isDirectory)
        try FileManager.default.moveItem(
            at: gitFolder,
            to: repos.base.appending(path: "frontend-git", directoryHint: .isDirectory)
        )
        try FileManager.default.removeItem(at: repos.linkFolder("ws-1", "backend"))
        await backend.refreshGit()
        guard case .unlinked(let missing) = repos.app.state(of: link) else {
            Issue.record("expected the link to be unlinked")
            return
        }
        #expect(missing.map(\.lastPathComponent) == ["backend"])
    }

    @Test("Delete both asks first when a member holds work, then removes both and the link")
    func deleteBothConfirms() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        await frontend.refreshGit()
        try "draft\n".write(
            to: repos.linkFolder("ws-1", "frontend").appending(path: "draft.txt"),
            atomically: true,
            encoding: .utf8
        )
        let review = repos.center.store(for: backend)
        let workspace = try #require(linkedModel(in: backend))
        await review.beginDelete(workspace)
        let facts = try deleteFacts(review)
        #expect(facts.link?.name == "ws-1")
        #expect(facts.linkedMembers.map(\.repository) == ["frontend"])
        #expect(facts.linkedMembers.first?.removed.uncommitted == ["draft.txt"])
        guard case .needsConfirmation(let summary) = facts.outcomeDeletingBoth(for: facts.defaultChoice) else {
            Issue.record("expected Delete both to need a confirmation")
            return
        }
        #expect(summary.losesWork)

        await review.runLinkedDelete(.deleteBoth, choice: facts.defaultChoice)
        #expect(repos.exists(repos.linkFolder("ws-1", "frontend")))
        #expect(repos.exists(repos.linkFolder("ws-1", "backend")))
        #expect(repos.app.links.count == 1)

        var confirmed = try deleteFacts(review).defaultChoice
        confirmed.confirmedLosingWork = true
        await review.runLinkedDelete(.deleteBoth, choice: confirmed)
        #expect(!repos.exists(repos.linkFolder("ws-1", "frontend")))
        #expect(!repos.exists(repos.linkFolder("ws-1", "backend")))
        #expect(repos.app.links.isEmpty)
        #expect(backend.workspaces.isEmpty)
        #expect(frontend.workspaces.isEmpty)
    }

    @Test("Delete both keeps the claude of every member, in its own project and under its own name")
    func deleteBothRetiresAgents() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        await frontend.refreshGit()
        let primary = try #require(linkedModel(in: backend))
        let member = try #require(linkedModel(in: frontend))
        let backendTab = backend.addTab(in: primary.path, kind: .claude, start: nil)
        let frontendTab = frontend.addTab(in: member.path, kind: .claude, start: nil)
        let review = repos.center.store(for: backend)
        await review.beginDelete(primary)
        await review.runLinkedDelete(.deleteBoth, choice: try deleteFacts(review).defaultChoice)
        #expect(!repos.exists(repos.linkFolder("ws-1", "frontend")))
        #expect(!repos.exists(repos.linkFolder("ws-1", "backend")))
        #expect(backend.tabs.contains { $0 === backendTab })
        #expect(frontend.tabs.contains { $0 === frontendTab })
        #expect(backendTab.retirement?.title == "\(primary.name) deleted")
        #expect(frontendTab.retirement?.title == "\(member.name) deleted")
    }

    @Test("Delete both closes the tabs of every member before the first one is removed")
    func deleteBothClosesTabsFirst() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        await frontend.refreshGit()
        let primary = try #require(linkedModel(in: backend))
        let member = try #require(linkedModel(in: frontend))
        frontend.addTab(in: member.path, kind: .shell, start: nil)
        #expect(!backend.tabs(for: primary).isEmpty)
        #expect(!frontend.tabs(for: member).isEmpty)
        let openAtRemoval = Mutex<[Int]>([])
        repos.worktrees.beforeRemove.withLock {
            $0 = { _ in
                let open = await MainActor.run { backend.tabs(for: primary).count + frontend.tabs(for: member).count }
                openAtRemoval.withLock { $0.append(open) }
            }
        }
        let review = repos.center.store(for: backend)
        await review.beginDelete(primary)
        await review.runLinkedDelete(.deleteBoth, choice: try deleteFacts(review).defaultChoice)
        // frontend goes first while backend's own tabs would still be open without the fix.
        #expect(openAtRemoval.withLock { $0 } == [0, 0])
        #expect(!repos.exists(repos.linkFolder("ws-1", "frontend")))
        #expect(!repos.exists(repos.linkFolder("ws-1", "backend")))
    }

    @Test("After a squash only the verified member's branch goes with -D; the other keeps its unmerged branch")
    func deleteBothAfterSquash() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        let backendFolder = repos.linkFolder("ws-1", "backend")
        let frontendFolder = repos.linkFolder("ws-1", "frontend")
        for (folder, file) in [(backendFolder, "api.txt"), (frontendFolder, "page.txt")] {
            try "new\n".write(to: folder.appending(path: file), atomically: true, encoding: .utf8)
            try await repos.git("add", ".", in: folder)
            try await repos.git("commit", "--quiet", "-m", "work", in: folder)
        }
        try await repos.git("merge", "--squash", "feature/login", in: repos.backend)
        try await repos.git("commit", "--quiet", "-m", "squash", in: repos.backend)
        await backend.refreshGit()
        await frontend.refreshGit()
        let primary = try #require(linkedModel(in: backend))
        // As Drakkar's squash marks it: with the squash commit main holds. Without it a refresh finds main
        // lacking the tip and forgets the merge.
        primary.markMerged(
            tip: try await repos.git("rev-parse", "HEAD", in: backendFolder),
            commit: try await repos.git("rev-parse", "HEAD", in: repos.backend)
        )
        await backend.refreshGit()

        let review = repos.center.store(for: backend)
        await review.beginDelete(primary)
        let facts = try deleteFacts(review)
        #expect(facts.isSquashedAtTip)
        #expect(facts.defaultChoice.deleteBranch == .ifMerged)
        var choice = facts.defaultChoice
        choice.confirmedLosingWork = true
        choice.confirmedBusy = true
        await review.runLinkedDelete(.deleteBoth, choice: choice)
        #expect(!repos.exists(backendFolder))
        #expect(!repos.exists(frontendFolder))
        await repos.app.trash.purgeWaiting()
        #expect(try await repos.git("branch", "--list", "feature/login", in: repos.backend).isEmpty)
        #expect(try await repos.git("branch", "--list", "feature/login", in: repos.frontend).contains("feature/login"))
    }

    @Test("One Undo of Delete both brings both members back, linked again, with their ignored files")
    func undoDeleteBoth() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        let backendFolder = repos.linkFolder("ws-1", "backend")
        let frontendFolder = repos.linkFolder("ws-1", "frontend")
        try "SECRET=1\n".write(to: frontendFolder.appending(path: ".env"), atomically: true, encoding: .utf8)
        let linkID = try #require(repos.app.links.first?.id)
        let primary = try #require(linkedModel(in: backend))

        let review = repos.center.store(for: backend)
        await review.beginDelete(primary)
        var choice = try deleteFacts(review).defaultChoice
        // The untracked `.env` is work the dialog asks about.
        choice.confirmedLosingWork = true
        await review.runLinkedDelete(.deleteBoth, choice: choice)
        #expect(!repos.exists(backendFolder) && !repos.exists(frontendFolder))
        #expect(repos.app.links.isEmpty)
        #expect(!frontend.copies.contains { $0.path.lastPathComponent == "frontend" })
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }

        await review.undoDelete(undo)
        #expect(repos.exists(backendFolder) && repos.exists(frontendFolder))
        #expect(repos.exists(frontendFolder.appending(path: ".env")))
        #expect(repos.app.links.map(\.id) == [linkID])
        #expect(frontend.copies.contains { $0.linkID == linkID })
        #expect(try await repos.git("branch", "--list", "feature/login", in: repos.frontend).contains("feature/login"))
        await review.undoDelete(undo)
        #expect(review.notice.map { if case .failure = $0 { true } else { false } } == true)
    }

    @Test("Each project watches its own member folder of a linked workspace, not the other's")
    func watchesLinkedMembers() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        await frontend.refreshGit()
        let backendKey = PathKey.normalized(repos.linkFolder("ws-1", "backend"))
        let frontendKey = PathKey.normalized(repos.linkFolder("ws-1", "frontend"))
        #expect(backend.folderWatchTasks[backendKey] != nil)
        #expect(backend.folderWatchTasks[frontendKey] == nil)
        #expect(frontend.folderWatchTasks[frontendKey] != nil)
        #expect(frontend.folderWatchTasks[backendKey] == nil)
    }

    @Test("Unlink keeps both worktrees as ordinary workspaces and clears the link from their markers")
    func unlinkKeepsBoth() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        let review = repos.center.store(for: backend)
        let workspace = try #require(linkedModel(in: backend))
        await review.beginDelete(workspace)
        await review.runLinkedDelete(.unlink, choice: try deleteFacts(review).defaultChoice)
        #expect(review.dialog == nil)
        #expect(repos.app.links.isEmpty)
        #expect(repos.exists(repos.linkFolder("ws-1", "backend")))
        #expect(repos.exists(repos.linkFolder("ws-1", "frontend")))
        let markers = WorktreeMarkerStore(git: repos.client)
        #expect(try await markers.read(in: repos.linkFolder("ws-1", "frontend"))?.linkID == nil)
        #expect(try await markers.read(in: repos.linkFolder("ws-1", "backend"))?.linkID == nil)
        await backend.refreshGit()
        await frontend.refreshGit()
        #expect(backend.workspaces.count == 1 && backend.workspaces.allSatisfy { $0.linkID == nil })
        #expect(frontend.workspaces.count == 1 && frontend.workspaces.allSatisfy { $0.linkID == nil })
    }

    @Test("Relink after Unlink brings the record back and puts the link id in both markers again")
    func relinkAfterUnlink() async throws {
        let repos = try await TwoRepositories()
        let (backend, frontend) = await repos.open()
        await backend.newWorkspace(repos.request())
        await backend.refreshGit()
        await frontend.refreshGit()
        let link = try #require(repos.app.links.first)
        await repos.app.unlink(link.id)
        #expect(repos.app.links.isEmpty)

        await repos.app.relink(link)
        await repos.app.relink(link)
        #expect(repos.app.links.map(\.id) == [link.id])
        let markers = WorktreeMarkerStore(git: repos.client)
        #expect(try await markers.read(in: repos.linkFolder("ws-1", "frontend"))?.linkID == link.id)
        #expect(try await markers.read(in: repos.linkFolder("ws-1", "backend"))?.linkID == link.id)
        await backend.refreshGit()
        await frontend.refreshGit()
        #expect(backend.workspaces.count == 1 && backend.workspaces.allSatisfy { $0.linkID == link.id })
        #expect(frontend.workspaces.count == 1 && frontend.workspaces.allSatisfy { $0.linkID == link.id })
    }
}
