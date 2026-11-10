import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Merge, Push and pull requests of a workspace of a folder of several repositories: every project with
/// commits, all of them or none for Merge, each on its own for Push.
@MainActor
@Suite("Finishing a workspace of several repositories", .serialized)
struct GroupFinishTests {
    /// `ivroshe` without git holding `api` and `web`, with the workspace `feature/login` of both, a commit in
    /// each of its projects.
    private struct Setup {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let model: WorkspaceModel
        let review: ReviewStore

        var api: URL { disk.repo("ivroshe/api") }
        var web: URL { disk.repo("ivroshe/web") }
        func worktree(_ name: String) -> URL { model.path.appending(path: name) }
    }

    private func setup(
        change: [String: String] = ["api": "api\n", "web": "web\n"],
        rootFiles: [String: String] = [:],
        rootSync: [String]? = nil,
        serviceRunner: (any ProcessRunner)? = nil
    ) async throws -> Setup {
        // A runner that steps in reaches the git of this Mac's host too, which merges.
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web"],
            serviceRunner: serviceRunner,
            gitThroughHost: serviceRunner != nil
        )
        for (path, text) in rootFiles { try disk.write(path, text, in: disk.repo("ivroshe")) }
        let root = await disk.open(disk.repo("ivroshe"))
        if let rootSync { root.updatePreferences { $0.syncPaths = rootSync } }
        await root.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.workspaceError == nil)
        let model = try #require(root.workspaces.first { $0.groupID != nil })
        for (name, text) in change {
            let folder = model.path.appending(path: name)
            try disk.write("shared.txt", text, in: folder)
            _ = try await disk.commitAll("Change \(name)", in: folder)
        }
        await refresh(root)
        return Setup(disk: disk, root: root, model: model, review: disk.center.store(for: root))
    }

    private func refresh(_ root: ProjectStore) async {
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
    }

    /// Opens the Merge dialog and merges `way`.
    private func merge(_ setup: Setup, way: MergeWay = .mergeCommit) async throws -> GroupMergeFacts {
        await setup.review.beginGroupMerge(setup.model)
        guard case .groupMerge(let facts) = setup.review.dialog else {
            Issue.record("Merge did not open: \(String(describing: setup.review.notice))")
            throw CancellationError()
        }
        #expect(facts.refusal == nil)
        await setup.review.runGroupMerge(way, deleteAfter: false)
        return facts
    }

    /// Makes git refuse every commit in `repo`, a squash's too.
    private func refuseCommits(in repo: URL) throws {
        let hook = repo.appending(path: ".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
    }

    private func head(_ folder: URL, _ disk: DiskWorkspaces) async throws -> String {
        try await disk.git("rev-parse", "HEAD", in: folder)
    }

    /// Makes git refuse every merge commit in `repo`, after running `before`.
    private func refuseMerges(in repo: URL, before: String = "") throws {
        let hook = repo.appending(path: ".git/hooks/pre-merge-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n\(before)\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
    }

    @Test("Every project with commits goes into its own target; a project without commits is left out")
    func mergesEveryProject() async throws {
        let setup = try await setup()

        let facts = try await merge(setup)

        #expect(facts.projects.map(\.name) == ["api", "web"])
        #expect(try await setup.disk.git("log", "-1", "--format=%s", in: setup.api).hasPrefix("Merge"))
        #expect(try String(contentsOf: setup.web.appending(path: "shared.txt"), encoding: .utf8) == "web\n")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
        #expect(report.projects.map(\.line) == ["api → main · 1 commit", "web → main · 1 commit"])
    }

    @Test("Squash makes one commit in each project's target; the workspace then counts as merged")
    func squashesEveryProject() async throws {
        let setup = try await setup()
        let disk = setup.disk
        for name in ["api", "web"] {
            try disk.write("more.txt", "more\n", in: setup.worktree(name))
            _ = try await disk.commitAll("More \(name)", in: setup.worktree(name))
        }
        await refresh(setup.root)
        let apiBefore = try await head(setup.api, disk)
        let webBefore = try await head(setup.web, disk)

        _ = try await merge(setup, way: .squash)

        for (repo, before) in [(setup.api, apiBefore), (setup.web, webBefore)] {
            #expect(try await disk.git("rev-parse", "HEAD^1", in: repo) == before)
            let parents = try await disk.git("rev-list", "--parents", "-1", "HEAD", in: repo)
            #expect(parents.split(separator: " ").count == 2)
        }
        #expect(try String(contentsOf: setup.web.appending(path: "shared.txt"), encoding: .utf8) == "web\n")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)

        // The branches' own commits stay outside main after a squash; the rows say they went in.
        await refresh(setup.root)
        setup.review.review(setup.model)
        #expect(
            await eventually { !setup.review.isLoading && setup.review.projectsWithCommits.count == 2 },
            "\(setup.review.projects.map(\.project.name)) \(String(describing: setup.review.loadError))"
        )
        #expect(setup.review.groupMergeBlock(of: setup.model) == .merged)
        #expect(setup.review.groupPushBlock(of: setup.model) == nil)
    }

    @Test("Delete after a squash removes the workspace: its branches are in their targets at the squashed tips")
    func squashThenDelete() async throws {
        let setup = try await setup()
        for name in ["api", "web"] {
            try setup.disk.write("more.txt", "more\n", in: setup.worktree(name))
            _ = try await setup.disk.commitAll("More \(name)", in: setup.worktree(name))
        }
        await refresh(setup.root)
        await setup.review.beginGroupMerge(setup.model)

        await setup.review.runGroupMerge(.squash, deleteAfter: true)

        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
        #expect(report.kept == nil)
        #expect(report.deleted)
        #expect(!setup.disk.exists(setup.worktree("api")))
        await setup.disk.app.trash.purgeWaiting()
        for repo in [setup.api, setup.web] {
            #expect(try await setup.disk.git("branch", "--list", "feature/login", in: repo) == "")
        }
    }

    @Test("A squash that fails in the second project puts the first's squash commit back")
    func squashFailureAfterFirstPutsBack() async throws {
        let setup = try await setup()
        let disk = setup.disk
        try disk.write("notes.txt", "draft\n", in: setup.api)
        let apiBefore = try await head(setup.api, disk)
        let webBefore = try await head(setup.web, disk)
        try refuseCommits(in: setup.web)
        await refresh(setup.root)

        _ = try await merge(setup, way: .squash)

        #expect(try await head(setup.api, disk) == apiBefore)
        #expect(try await head(setup.web, disk) == webBefore)
        #expect(try await disk.git("status", "--porcelain", in: setup.web).isEmpty)
        #expect(try String(contentsOf: setup.api.appending(path: "shared.txt"), encoding: .utf8) == "one\n")
        #expect(try String(contentsOf: setup.api.appending(path: "notes.txt"), encoding: .utf8) == "draft\n")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.map(\.project) == ["api", "web"])
        #expect(report.projects.first?.state == .putBack)
        #expect(report.retry == .merge)
    }

    @Test("A rebase is never run for a workspace of several repositories")
    func refusesRebase() async throws {
        let setup = try await setup()
        let apiBefore = try await head(setup.api, setup.disk)

        _ = try await merge(setup, way: .rebase)

        #expect(try await head(setup.api, setup.disk) == apiBefore)
        guard case .groupMerge = setup.review.dialog else {
            Issue.record("The dialog closed: \(String(describing: setup.review.notice))")
            return
        }
    }

    @Test("Merge carries the edits of the root's synced files back into a root without git")
    func carriesRootAgentFiles() async throws {
        let setup = try await setup(rootFiles: ["CLAUDE.md": "root rules\n"])
        let copied = setup.model.path.appending(path: "CLAUDE.md")
        #expect(try String(contentsOf: copied, encoding: .utf8) == "root rules\n")
        try Data("root rules\nand the workspace's\n".utf8).write(to: copied)

        _ = try await merge(setup)

        let root = setup.disk.repo("ivroshe").appending(path: "CLAUDE.md")
        #expect(try String(contentsOf: root, encoding: .utf8) == "root rules\nand the workspace's\n")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
    }

    @Test("Merge carries the edits of a synced folder of a root without git back into it")
    func carriesRootSyncedFolder() async throws {
        let setup = try await setup(rootFiles: ["notes/todo.md": "todo\n"], rootSync: ["notes"])
        let notes = setup.model.path.appending(path: "notes")
        #expect(!RootLink.isLink("notes", in: setup.model.path, root: setup.disk.repo("ivroshe")))
        try Data("todo\nand the workspace's\n".utf8).write(to: notes.appending(path: "todo.md"))
        try Data("new\n".utf8).write(to: notes.appending(path: "new.md"))
        let root = setup.disk.repo("ivroshe").appending(path: "notes")
        // Until the merge the root's folder has none of it.
        #expect(try String(contentsOf: root.appending(path: "todo.md"), encoding: .utf8) == "todo\n")

        _ = try await merge(setup)

        #expect(
            try String(contentsOf: root.appending(path: "todo.md"), encoding: .utf8) == "todo\nand the workspace's\n"
        )
        #expect(try String(contentsOf: root.appending(path: "new.md"), encoding: .utf8) == "new\n")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
    }

    @Test("A conflict in the second project merges neither; the conflict names the project")
    func conflictInSecondMergesNone() async throws {
        let setup = try await setup()
        try setup.disk.write("shared.txt", "theirs\n", in: setup.web)
        _ = try await setup.disk.commitAll("Theirs", in: setup.web)
        let apiBefore = try await head(setup.api, setup.disk)
        let webBefore = try await head(setup.web, setup.disk)
        await refresh(setup.root)

        _ = try await merge(setup)

        #expect(try await head(setup.api, setup.disk) == apiBefore)
        #expect(try await head(setup.web, setup.disk) == webBefore)
        guard case .conflict(let conflict) = setup.review.dialog else {
            Issue.record("No conflict dialog: \(String(describing: setup.review.dialog))")
            return
        }
        #expect(conflict.project == "web")
        #expect(conflict.files.map(\.path) == ["shared.txt"])
        #expect(conflict.putBack.isEmpty)
        #expect(conflict.notMerged == ["api"])
        #expect(conflict.stoppedNote == "Merge stopped: conflict in web/shared.txt · api not merged")
        var later = conflict
        later.putBack = ["api"]
        later.notMerged = ["infra"]
        #expect(later.stoppedNote == "Merge stopped: conflict in web/shared.txt · api put back · infra not merged")
        #expect(setup.review.groupConflict(of: setup.model)?.project == "web")
        #expect(setup.review.shownGroupConflict(of: setup.model)?.project == "web")

        // Resolve myself goes on in web's own review, in its worktree.
        await setup.review.resolveMyself()

        let webStore = try #require(setup.root.members.first { $0.project.name == "web" })
        let webReview = setup.disk.center.store(for: webStore)
        guard case .conflicts(let conflicts) = webReview.dialog else {
            Issue.record("Conflicts did not open: \(String(describing: webReview.notice))")
            return
        }
        #expect(conflicts.workspace.path.lastPathComponent == "web")
        #expect(setup.review.dialog == nil)
        let merging = try await setup.disk.git(
            "rev-parse",
            "--verify",
            "--quiet",
            "MERGE_HEAD",
            in: setup.worktree("web")
        )
        #expect(!merging.isEmpty)
    }

    @Test("A merge that fails in the second project puts the first back where it was, its changes back after")
    func failureAfterFirstPutsBack() async throws {
        let setup = try await setup()
        let disk = setup.disk
        // The user's own stash and uncommitted change in api's main checkout.
        try disk.write("mine.txt", "stashed\n", in: setup.api)
        try await disk.git("stash", "push", "--include-untracked", "--quiet", "-m", "mine", in: setup.api)
        try disk.write("notes.txt", "draft\n", in: setup.api)
        let apiBefore = try await head(setup.api, disk)
        let webBefore = try await head(setup.web, disk)
        // Should the merge undo run on api's files with its change still there, git would refuse it.
        let check =
            "test -z \"$(cd '\(setup.api.path(percentEncoded: false))' && "
            + "env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE git status --porcelain)\" "
            + "&& touch '\(disk.base.path(percentEncoded: false))/api-clean'"
        try refuseMerges(in: setup.web, before: check)
        await refresh(setup.root)

        _ = try await merge(setup)

        // While web merged, api was merged and its change in the stash.
        #expect(disk.exists(disk.base.appending(path: "api-clean")))
        #expect(try await head(setup.api, disk) == apiBefore)
        #expect(try await head(setup.web, disk) == webBefore)
        #expect(try String(contentsOf: setup.api.appending(path: "shared.txt"), encoding: .utf8) == "one\n")
        #expect(try String(contentsOf: setup.api.appending(path: "notes.txt"), encoding: .utf8) == "draft\n")
        let stashes = try await disk.git("stash", "list", "--format=%s", in: setup.api)
        #expect(stashes.split(separator: "\n").map(String.init) == ["On main: mine"])
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.map(\.project) == ["api", "web"])
        #expect(report.projects.first?.state == .putBack)
        #expect(report.retry == .merge)
    }

    @Test("A target that moved since its merge stays as it is; the notice names its project")
    func movedTargetStays() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let move =
            "unset $(git rev-parse --local-env-vars); git -C '\(setup.api.path(percentEncoded: false))' "
            + "commit --quiet --allow-empty -m Moved"
        try refuseMerges(in: setup.web, before: move)
        await refresh(setup.root)

        _ = try await merge(setup)

        #expect(try await disk.git("log", "-1", "--format=%s", in: setup.api) == "Moved")
        #expect(try await disk.git("log", "-2", "--format=%s", in: setup.api).contains("Merge"))
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        let api = try #require(report.projects.first)
        #expect(api.project == "api")
        guard case .kept(let reason) = api.state else {
            Issue.record("api was not kept: \(api.state)")
            return
        }
        #expect(reason.hasPrefix("main moved on"))
        #expect(api.line.hasPrefix("api: stays merged into main"))
    }

    @Test("A commit the target takes right before git merges stays in it when the merge is put back")
    func commitBeforeMergeStays() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let setup = try await setup(serviceRunner: runner)
        let disk = setup.disk
        let api = setup.api
        let inner = runner.inner
        runner.stepIn(
            before: { request, arguments in
                arguments.starts(with: ["merge", "--no-ff"]) && SteppingInRunner.runs(request, in: api)
            },
            step: { request in
                var commit = request
                commit.arguments = ["commit", "--quiet", "--allow-empty", "-m", "Between"]
                commit.input = nil
                let made = try? await inner.run(commit)
                if made?.succeeded != true { Issue.record("No commit before the merge") }
            }
        )
        try refuseMerges(in: setup.web)
        await refresh(setup.root)

        _ = try await merge(setup)

        #expect(try await disk.git("log", "-1", "--format=%s", in: setup.api) == "Between")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.first?.state == .putBack)
    }

    @Test("A merge whose main checkout has uncommitted changes is refused while main's agent works; nothing goes in")
    func refusedWhileMainAgentWorks() async throws {
        let setup = try await setup()
        let disk = setup.disk
        try disk.write("notes.txt", "agent's draft\n", in: setup.api)
        let main = try #require(setup.root.newTab(.claude).agentPane)
        let apiBefore = try await head(setup.api, disk)
        let webBefore = try await head(setup.web, disk)
        await refresh(setup.root)
        disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "main", agentID: main.agentID))
        #expect(main.displayStatus.isBusy, "\(main.displayStatus)")

        let result = await setup.review.mergeGroupForAgent(setup.model, deleteAfter: false, caller: "pane-1")

        #expect(!result.isMerged)
        #expect(
            result.refusal
                == "main in api has uncommitted changes and an agent working there — the merge would put them aside "
                + "under it until every project is in. Try again when it stops"
        )
        #expect(try await head(setup.api, disk) == apiBefore)
        #expect(try await head(setup.web, disk) == webBefore)
        #expect(try String(contentsOf: setup.api.appending(path: "notes.txt"), encoding: .utf8) == "agent's draft\n")
        #expect(try await disk.git("stash", "list", in: setup.api).isEmpty)

        // The agent's own merge goes in: its working is the call itself.
        let own = await setup.review.mergeGroupForAgent(setup.model, deleteAfter: false, caller: main.agentID)
        #expect(own.isMerged, "\(String(describing: own.refusal)) \(own.projects)")
        #expect(try String(contentsOf: setup.api.appending(path: "notes.txt"), encoding: .utf8) == "agent's draft\n")
    }

    @Test("An agent's merge holds Review while this Mac's host reads it: no other run of Review starts meanwhile")
    func agentMergeHoldsReviewWhileReading() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let setup = try await setup(serviceRunner: runner)
        let review = setup.review
        let apiBefore = try await head(setup.api, setup.disk)
        let worktree = setup.worktree("api")
        let held = Mutex<Bool?>(nil)
        // The commits of api the merge takes, which the host reads: another run of Review would start now.
        runner.stepIn(
            before: { request, arguments in
                arguments.first == "log" && arguments.contains("main..feature/login")
                    && SteppingInRunner.runs(request, in: worktree)
            },
            step: { _ in
                let running = await MainActor.run { review.isRunning }
                held.withLock { $0 = $0 ?? running }
            }
        )

        let result = await review.mergeGroupForAgent(setup.model, deleteAfter: false, caller: "pane-1")

        #expect(held.withLock { $0 } == true)
        #expect(result.isMerged, "\(String(describing: result.refusal)) \(result.projects)")
        #expect(!review.isRunning)
        #expect(try await head(setup.api, setup.disk) != apiBefore)
    }

    @Test("Retry of pull requests overtaken by another run of Review while it reads opens none")
    func pullRequestRetryRechecksAfterReading() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let setup = try await setup(serviceRunner: runner)
        let review = setup.review
        let worktree = setup.worktree("api")
        runner.stepIn(
            before: { request, arguments in
                arguments.first == "log" && arguments.contains("main..feature/login")
                    && SteppingInRunner.runs(request, in: worktree)
            },
            step: { _ in
                await MainActor.run { review.isRunning = true }
            }
        )

        await review.retryGroupPullRequests(setup.model, prefixes: ["api/"], title: "Login", body: "")

        #expect(review.isRunning)
        #expect(review.notice == nil)
        review.isRunning = false
    }

    @Test("Push that fails in one project pushes the other; Retry pushes only the one that failed")
    func pushRetriesOnlyFailed() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let remote = disk.base.appending(path: "api.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
        try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: setup.api)

        await setup.review.pushGroup(setup.model)

        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.map(\.project) == ["api", "web"])
        #expect(report.projects.first?.state == .pushed(remoteBranch: "feature/login"))
        #expect(report.projects.last?.succeeded == false)
        #expect(report.retry == .push(prefixes: ["web/"]))
        #expect(try await disk.git("branch", "--list", "feature/login", in: remote).contains("feature/login"))

        // Gone from api's origin: a Retry that pushed api again would bring it back.
        try await disk.git("branch", "-D", "feature/login", in: remote)
        let webRemote = disk.base.appending(path: "web.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: webRemote, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: webRemote)
        try await disk.git("remote", "add", "origin", webRemote.path(percentEncoded: false), in: setup.web)
        setup.review.notice = nil

        await setup.review.pushGroup(setup.model, only: ["web/"])

        guard case .groupFinished(let retried)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(retried.projects.map(\.project) == ["web"])
        #expect(retried.succeeded)
        #expect(try await disk.git("branch", "--list", "feature/login", in: webRemote).contains("feature/login"))
        #expect(try await disk.git("branch", "--list", "feature/login", in: remote).isEmpty)
    }

    @Test("A child of a workspace of several repositories merges each project into its parent's worktree")
    func childMergesIntoParentProjects() async throws {
        let setup = try await setup(change: [:])
        let disk = setup.disk
        await setup.root.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "child",
                agent: .shell,
                projects: ["api", "web"].map { name in
                    GroupProject(
                        projectRoot: disk.repo("ivroshe/\(name)"),
                        base: "feature/login",
                        parent: setup.worktree(name),
                        parentBranch: "feature/login"
                    )
                },
                parent: setup.model.path,
                parentBranch: "feature/login"
            )
        )
        #expect(setup.root.workspaceError == nil)
        let child = try #require(setup.root.workspaces.first { $0.groupID != nil && $0 !== setup.model })
        let api = child.path.appending(path: "api")
        try disk.write("child.txt", "child\n", in: api)
        _ = try await disk.commitAll("Child api", in: api)
        await refresh(setup.root)
        let apiMain = try await head(setup.api, disk)

        let result = await setup.review.mergeGroupForAgent(child, deleteAfter: false, caller: "pane-1")

        #expect(result.isMerged, "\(result.answer)")
        #expect(result.projects.map(\.line) == ["api → feature/login · 1 commit"])
        #expect(result.leftOut == ["web"])
        #expect(disk.exists(setup.worktree("api").appending(path: "child.txt")))
        #expect(try await head(setup.api, disk) == apiMain)
        #expect(result.answer.hasPrefix("Merged "))
    }

    @Test("Create pull requests pushes each project with commits and opens one pull request in each")
    func pullRequestsByProject() async throws {
        let setup = try await setup()
        let disk = setup.disk
        for name in ["api", "web"] {
            let remote = disk.base.appending(path: "\(name).git", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
            try await disk.git(
                "remote",
                "add",
                "origin",
                remote.path(percentEncoded: false),
                in: disk.repo("ivroshe/\(name)")
            )
        }

        await setup.review.beginGroupPullRequests(setup.model)
        guard case .groupPullRequest(let facts) = setup.review.dialog else {
            Issue.record("Create pull requests did not open: \(String(describing: setup.review.notice))")
            return
        }
        #expect(facts.projects.map(\.name) == ["api", "web"])
        await setup.review.createGroupPullRequests(title: "Login", body: "Both", isDraft: false)

        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.title == "Created 2 pull requests")
        #expect(report.projects.map(\.line) == ["api #7 → main", "web #7 → main"])
        #expect(setup.review.dialog == nil)
    }

    @Test("A merge or rebase stopped in one project blocks Merge and names the project")
    func stoppedProjectBlocks() async throws {
        let setup = try await setup()
        let web = setup.worktree("web")
        try setup.disk.write("shared.txt", "theirs\n", in: setup.web)
        _ = try await setup.disk.commitAll("Theirs", in: setup.web)
        _ = try? await setup.disk.git("merge", "main", in: web)
        await refresh(setup.root)

        let block = setup.review.groupMergeBlock(of: setup.model)

        #expect(block?.reason == "Finish or abort the merge of main in web first")
        await setup.review.beginGroupMerge(setup.model)
        guard case .groupMerge(let facts) = setup.review.dialog else {
            Issue.record("Merge did not open")
            return
        }
        #expect(facts.refusal == "Finish or abort the merge of main in web first")
    }
}
