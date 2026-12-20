import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Renaming a local branch here and on origin", .serialized, .hangGuard)
struct GitBranchRenameTests {
    /// A repository on `main` with an `origin` in a bare repository the test made next to it.
    ///
    /// - `feature/a`: a commit of its own, pushed, tracking `origin/feature/a`;
    /// - `spike`: on no remote;
    /// - `gone`: tracking `origin/gone`, which origin deleted since;
    /// - `forked`: tracking `fork/forked`, on another remote.
    private struct Fixture {
        let disk: DiskWorkspaces
        let repo: URL
        let remote: URL
        let fork: URL
        let project: ProjectStore
        let log: GitLogStore

        /// The local branches of `folder`, a repository or a bare one.
        func branches(in folder: URL) async throws -> [String] {
            let listed = try await disk.git("for-each-ref", "--format=%(refname:short)", "refs/heads", in: folder)
            return listed.split(separator: "\n").map(String.init)
        }

        func upstream(of branch: String) async throws -> String {
            try await disk.git("config", "branch.\(branch).merge", in: repo)
        }

        /// Makes origin refuse every push while `on`.
        func refusePushes(_ on: Bool) throws {
            let flag = remote.appending(path: "refuse")
            if on {
                try Data().write(to: flag)
            } else {
                try FileManager.default.removeItem(at: flag)
            }
        }
    }

    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let remote = try await bareRepository("remote.git", in: disk)
        let fork = try await bareRepository("fork.git", in: disk)
        try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: repo)
        try await disk.git("remote", "add", "fork", fork.path(percentEncoded: false), in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)

        try await disk.git("switch", "--quiet", "--create", "feature/a", in: repo)
        try disk.write("a.txt", "a\n", in: repo)
        try await disk.commitAll("a", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "feature/a", in: repo)
        try await disk.git("switch", "--quiet", "main", in: repo)
        try await disk.git("branch", "spike", in: repo)
        try await disk.git("branch", "gone", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "gone", in: repo)
        try await disk.git("push", "--quiet", "origin", "--delete", "gone", in: repo)
        try await disk.git("branch", "forked", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "fork", "forked", in: repo)

        // Every push and delete below goes to these bare repositories the test made, never anywhere else.
        let origin = try await disk.git("remote", "get-url", "origin", in: repo)
        try #require(origin == remote.path(percentEncoded: false))
        try #require(try await disk.git("rev-parse", "--is-bare-repository", in: remote) == "true")

        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let log = GitLogStore(project: project, services: GitScreenServices(details: disk.client, files: NoFiles()))
        await log.reload()
        return Fixture(disk: disk, repo: repo, remote: remote, fork: fork, project: project, log: log)
    }

    /// A bare repository in the test's folder whose pre-receive hook refuses while a `refuse` file is in it.
    private func bareRepository(_ name: String, in disk: DiskWorkspaces) async throws -> URL {
        let bare = disk.base.appending(path: name, directoryHint: .isDirectory)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", bare.path(), in: disk.base)
        let hook = bare.appending(path: "hooks/pre-receive")
        let flag = bare.appending(path: "refuse").path(percentEncoded: false)
        try Data("#!/bin/sh\nif [ -f '\(flag)' ]; then echo 'pushes are off' >&2; exit 1; fi\n".utf8).write(to: hook)
        let executable: [FileAttributeKey: Any] = [.posixPermissions: 0o755]
        try FileManager.default.setAttributes(executable, ofItemAtPath: hook.path(percentEncoded: false))
        return bare
    }

    private static func local(_ name: String, in project: String? = nil) -> BranchKey {
        BranchKey(project: project, ref: "refs/heads/\(name)")
    }

    /// The form for `name`, loaded, with `newName` typed and checked.
    private func form(_ fixture: Fixture, _ name: String, to newName: String, onOrigin: Bool = true) async
        -> BranchRenameStore
    {
        let store = BranchRenameStore(log: fixture.log, key: Self.local(name))
        await store.load()
        store.name = newName
        store.renamesOnOrigin = onOrigin
        await store.recheck()
        return store
    }

    @Test("A branch on no remote is renamed here only, without the box")
    func withoutUpstream() async throws {
        let fixture = try await fixture()
        let store = BranchRenameStore(log: fixture.log, key: Self.local("spike"))
        await store.load()
        #expect(!store.offersOrigin)
        #expect(store.upstream == nil)
        #expect(store.isUnchanged)
        #expect(!store.canRename)
        #expect(store.problem == nil)
        store.name = "  "
        #expect(store.problem == "Type a name for the branch.")
        store.name = "feature/a"
        await store.recheck()
        #expect(store.check == .takenLocally(suggestion: "feature/a-2", project: nil))
        #expect(!store.canRename)
        store.name = "spike-2"
        await store.recheck()
        #expect(store.canRename)

        let result = try #require(await store.rename())
        #expect(result.ends.map(\.origin) == [.notOnOrigin])
        #expect(result.title == "Renamed to spike-2")
        #expect(result.detail == "Was spike · here only")
        #expect(result.retry == nil)
        let branches = try await fixture.branches(in: fixture.repo)
        #expect(branches.contains("spike-2") && !branches.contains("spike"))
        #expect(fixture.log.refs.contains { $0.name == "spike-2" })
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("Rename right after typing checks the name first: a taken one stops it, a free one is renamed")
    func renameBeforeTheCheck() async throws {
        let fixture = try await fixture()
        let store = BranchRenameStore(log: fixture.log, key: Self.local("spike"))
        await store.load()
        store.name = "feature/a"
        #expect(store.check == nil)
        #expect(store.canRename)
        #expect(await store.rename() == nil)
        #expect(store.problem != nil)
        #expect(!store.canRename)
        store.name = "spike-2"
        #expect(store.check == nil)

        let result = try #require(await store.rename())
        #expect(result.title == "Renamed to spike-2")
        let branches = try await fixture.branches(in: fixture.repo)
        #expect(branches.contains("spike-2") && !branches.contains("spike") && branches.contains("feature/a"))
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("With the box the new name goes to origin and is tracked, and the old one is deleted there")
    func onOrigin() async throws {
        let fixture = try await fixture()
        let store = await form(fixture, "feature/a", to: "feature/b")
        #expect(store.offersOrigin)
        #expect(store.originBranch == "feature/a")
        #expect(store.upstream == "origin/feature/a")
        #expect(store.keptMain == nil)
        #expect(store.canRename)

        let result = try #require(await store.rename())
        #expect(result.ends.map(\.origin) == [.renamed])
        #expect(result.title == "Renamed to feature/b")
        #expect(result.detail == "Was feature/a · here and on origin")
        #expect(result.alert == nil)
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/b", "main"])
        #expect(try await fixture.upstream(of: "feature/b") == "refs/heads/feature/b")
        #expect(!(try await fixture.branches(in: fixture.repo)).contains("feature/a"))
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("Without the box the branch still tracks its old name, which origin keeps; origin's names do not count")
    func boxOff() async throws {
        let fixture = try await fixture()
        try await fixture.disk.git("push", "--quiet", "origin", "main:taken", in: fixture.repo)
        try await fixture.disk.git("fetch", "--quiet", "origin", in: fixture.repo)
        let store = await form(fixture, "feature/a", to: "taken")
        #expect(store.check == .takenOnOrigin(suggestion: "taken-2", project: nil))
        store.renamesOnOrigin = false
        await store.recheck()
        #expect(store.check == .free)
        store.name = "feature/b"
        await store.recheck()

        let result = try #require(await store.rename())
        #expect(result.ends.map(\.origin) == [.kept(upstream: "origin/feature/a")])
        #expect(result.detail == "Was feature/a · here only; it still tracks origin/feature/a")
        #expect(try await fixture.upstream(of: "feature/b") == "refs/heads/feature/a")
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "main", "taken"])
        withExtendedLifetime(fixture.disk) {}
    }

    /// Pushes a commit to origin's `feature/a` from another clone, as a colleague would, and returns it.
    private func pushTheirs(_ fixture: Fixture) async throws -> String {
        let disk = fixture.disk
        let theirs = disk.base.appending(path: "theirs", directoryHint: .isDirectory)
        try await disk.git("clone", "--quiet", fixture.remote.path(), theirs.path(), in: disk.base)
        try await disk.git("switch", "--quiet", "feature/a", in: theirs)
        try disk.write("theirs.txt", "theirs\n", in: theirs)
        try await disk.commitAll("theirs", in: theirs)
        try await disk.git("push", "--quiet", "origin", "feature/a", in: theirs)
        return try await disk.git("rev-parse", "HEAD", in: theirs)
    }

    @Test("Commits pushed to the old branch keep it on origin; Retry pushes them under the new name, then deletes it")
    func oldBranchAhead() async throws {
        let fixture = try await fixture()
        let disk = fixture.disk
        let commit = try await pushTheirs(fixture)

        let result = try await fixture.log.renameBranch(Self.local("feature/a"), to: "feature/b", onOrigin: true)
        #expect(result.ends.map(\.origin) == [.oldAhead])
        #expect(result.title == "Renamed to feature/b")
        #expect(result.detail == "Was feature/a · origin has commits feature/a doesn't have")
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "feature/b", "main"])
        let retry = try #require(result.retry)

        // Brought in here only: origin's feature/b does not have the commit yet.
        try await disk.git("switch", "--quiet", "feature/b", in: fixture.repo)
        try await disk.git("merge", "--quiet", "--ff-only", "origin/feature/a", in: fixture.repo)
        let again = try await fixture.log.retryRenameOnOrigin(retry)
        #expect(again.ends.map(\.origin) == [.renamed])
        #expect(again.retry == nil)
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/b", "main"])
        let contains = ["branch", "--format=%(refname:short)", "--contains", commit]
        let holding = try await disk.git(contains, in: fixture.remote)
        #expect(holding == "feature/b")
        withExtendedLifetime(disk) {}
    }

    @Test("Retry before the branch has the commits pushed to the old one refuses and does nothing on origin")
    func retryWithoutTheirCommits() async throws {
        let fixture = try await fixture()
        let disk = fixture.disk
        _ = try await pushTheirs(fixture)
        let result = try await fixture.log.renameBranch(Self.local("feature/a"), to: "feature/b", onOrigin: true)
        let retry = try #require(result.retry)
        let pushed = try await disk.git("rev-parse", "feature/b", in: fixture.remote)
        // A commit of its own, but not theirs.
        try await disk.git("switch", "--quiet", "feature/b", in: fixture.repo)
        try disk.write("ours.txt", "ours\n", in: fixture.repo)
        try await disk.commitAll("ours", in: fixture.repo)

        await #expect(throws: BranchRenameError.self) { try await fixture.log.retryRenameOnOrigin(retry) }
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "feature/b", "main"])
        #expect(try await disk.git("rev-parse", "feature/b", in: fixture.remote) == pushed)
        withExtendedLifetime(disk) {}
    }

    @Test("A branch made from origin/main tracks it; origin's main is never renamed: no box, the upstream stays")
    func tracksOriginMain() async throws {
        let fixture = try await fixture()
        try await fixture.disk.git("branch", "--quiet", "--track", "fix", "origin/main", in: fixture.repo)
        await fixture.project.refreshGit()
        await fixture.log.reload()
        for defaultBranch in ["main", nil] {
            fixture.project.gitState.defaultBranch = defaultBranch
            let store = BranchRenameStore(log: fixture.log, key: Self.local("fix"))
            await store.load()
            #expect(!store.offersOrigin)
            #expect(store.upstream == "origin/main")
            #expect(store.keptMain == "origin/main")
        }

        let result = try await fixture.log.renameBranch(Self.local("fix"), to: "fix-2", onOrigin: true)
        #expect(result.ends.map(\.origin) == [.kept(upstream: "origin/main")])
        #expect(result.detail == "Was fix · here only; it still tracks origin/main")
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "main"])
        #expect(try await fixture.upstream(of: "fix-2") == "refs/heads/main")
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("No box for an upstream origin deleted or on another remote: the branch is renamed here only")
    func noBoxWithoutOriginBranch() async throws {
        let fixture = try await fixture()
        let gone = BranchRenameStore(log: fixture.log, key: Self.local("gone"))
        await gone.load()
        #expect(!gone.offersOrigin)
        #expect(gone.upstream == "origin/gone")
        let forked = BranchRenameStore(log: fixture.log, key: Self.local("forked"))
        await forked.load()
        #expect(!forked.offersOrigin)
        #expect(forked.upstream == "fork/forked")

        let result = try await fixture.log.renameBranch(Self.local("forked"), to: "forked-2", onOrigin: true)
        #expect(result.ends.map(\.origin) == [.notOnOrigin])
        #expect(try await fixture.branches(in: fixture.fork) == ["forked"])
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "main"])
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("A push origin refuses leaves the rename here only; Retry on origin finishes it")
    func pushRefusedThenRetry() async throws {
        let fixture = try await fixture()
        try fixture.refusePushes(true)
        let result = try await fixture.log.renameBranch(Self.local("feature/a"), to: "feature/b", onOrigin: true)
        guard case .failed(_, let pushed) = result.ends.first?.origin else {
            Issue.record("origin took the push: \(result)")
            return
        }
        #expect(!pushed)
        #expect(result.title == "Renamed to feature/b here only")
        #expect(result.detail == "Was feature/a · origin still has feature/a")
        #expect(result.alert == "The remote refused the push: pushes are off")
        #expect(try await fixture.upstream(of: "feature/b") == "refs/heads/feature/a")
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "main"])

        try fixture.refusePushes(false)
        let retry = try #require(result.retry)
        let again = try await fixture.log.retryRenameOnOrigin(retry)
        #expect(again.ends.map(\.origin) == [.renamed])
        #expect(again.detail == "Was feature/a · here and on origin")
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/b", "main"])
        #expect(try await fixture.upstream(of: "feature/b") == "refs/heads/feature/b")
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("Retry after the branch was renamed again refuses and does nothing on origin")
    func retryAfterAnotherRename() async throws {
        let fixture = try await fixture()
        try fixture.refusePushes(true)
        let result = try await fixture.log.renameBranch(Self.local("feature/a"), to: "feature/b", onOrigin: true)
        let retry = try #require(result.retry)
        try fixture.refusePushes(false)
        try await fixture.disk.git("branch", "--move", "feature/b", "feature/c", in: fixture.repo)

        await #expect(throws: BranchRenameError.self) { try await fixture.log.retryRenameOnOrigin(retry) }
        #expect(try await fixture.branches(in: fixture.remote) == ["feature/a", "main"])
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("The main branch is not renamed, before origin's HEAD is read too")
    func mainBranch() async throws {
        let fixture = try await fixture()
        let key = Self.local("main")
        #expect(fixture.log.renameRefusal(of: key) == .mainBranch("main"))
        #expect(fixture.log.renameRefusal(of: key)?.note == "main branch")
        fixture.project.gitState.defaultBranch = nil
        #expect(fixture.log.renameRefusal(of: key) == .mainBranch("main"))
        await #expect(throws: BranchRenameError.self) {
            try await fixture.log.renameBranch(key, to: "trunk", onOrigin: false)
        }
        #expect(try await fixture.branches(in: fixture.repo).contains("main"))
        // Another current branch may be renamed.
        try await fixture.disk.git("switch", "--quiet", "spike", in: fixture.repo)
        await fixture.project.refreshGit()
        #expect(fixture.log.renameRefusal(of: Self.local("spike")) == nil)
        _ = try await fixture.log.renameBranch(Self.local("spike"), to: "spike-2", onOrigin: false)
        #expect(try await fixture.disk.git("branch", "--show-current", in: fixture.repo) == "spike-2")
        withExtendedLifetime(fixture.disk) {}
    }

    @Test("A workspace's branch is renamed in it and its marker follows; not while its agent works")
    func workspaceBranch() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let branch = try #require(workspace.branch)
        await fixture.log.reload()
        let key = Self.local(branch)
        let tab = project.tabState.addTab(in: workspace.path, kind: .claude, start: nil, activating: false)
        let pane = try #require(tab.agentPane)
        #expect(fixture.log.renameRefusal(of: key) == .agent(workspace: workspace.name, needsYou: false))
        #expect(fixture.log.renameRefusal(of: key)?.note == "agent is working")
        pane.isStarting = false
        pane.status = .needsYou
        #expect(fixture.log.renameRefusal(of: key)?.note == "agent needs you")
        await #expect(throws: BranchRenameError.self) {
            try await fixture.log.renameBranch(key, to: "feature/login-2", onOrigin: false)
        }
        pane.status = .idle
        #expect(fixture.log.renameRefusal(of: key) == nil)

        let store = BranchRenameStore(log: fixture.log, key: key)
        await store.load()
        #expect(store.workspaceName == workspace.name)
        store.name = "feature/login-2"
        await store.recheck()
        _ = try #require(await store.rename())
        #expect(workspace.branch == "feature/login-2")
        #expect(try await disk.git("branch", "--show-current", in: workspace.path) == "feature/login-2")
        let marker = try await WorktreeMarkerStore(git: disk.client).read(in: workspace.path)
        #expect(marker?.branch == "feature/login-2")
        withExtendedLifetime(disk) {}
    }

    @Test("A star on the branch and on its origin branch, and the Branch filter, move to the new name")
    func starAndFilterMove() async throws {
        let fixture = try await fixture()
        let (project, log) = (fixture.project, fixture.log)
        for name in ["feature/a", "origin/feature/a"] {
            project.gitState.toggleFavourite(try #require(log.refs.first { $0.name == name }))
        }
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "feature/a"), LogBranch(ref: "main")]
        log.filters = filters

        _ = try await log.renameBranch(Self.local("feature/a"), to: "feature/b", onOrigin: true)
        #expect(log.filters.branches == [LogBranch(ref: "feature/b"), LogBranch(ref: "main")])
        #expect(project.gitState.branchFavourites.starred == ["refs/heads/feature/b", "refs/remotes/origin/feature/b"])
        let renamed = try #require(log.refs.first { $0.name == "feature/b" })
        #expect(project.gitState.isFavourite(renamed))
        withExtendedLifetime(fixture.disk) {}
    }
}

/// Rename of a branch in a folder of several repositories: each project's own, and the branch of a workspace of
/// several in every project at once.
extension GitBranchRenameTests {
    private struct GroupSetup {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let log: GitLogStore

        func branch(of folder: URL) async throws -> String {
            try await disk.git("branch", "--show-current", in: folder)
        }
    }

    private func setup() async throws -> GroupSetup {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = await disk.open(disk.repo("ivroshe"))
        let log = GitLogStore(project: root, services: GitScreenServices(details: disk.client, files: NoFiles()))
        await log.reload()
        return GroupSetup(disk: disk, root: root, log: log)
    }

    private func groupWorkspace(_ setup: GroupSetup) async throws -> WorkspaceModel {
        await setup.root.creations.newWorkspace(
            NewWorkspaceRequest(
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: setup.disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(setup.root.creations.error == nil)
        for member in setup.root.members { await member.refreshGit() }
        await setup.log.reload()
        return try #require(setup.root.workspaces.first { $0.groupID != nil })
    }

    @Test("The branch of a workspace of several is renamed in every project, from any project's row")
    func everyProject() async throws {
        let setup = try await setup()
        let model = try await groupWorkspace(setup)
        let old = try #require(model.branch)

        let result = try await setup.log.renameBranch(
            BranchKey(project: "web", ref: "refs/heads/\(old)"),
            to: "feature/login",
            onOrigin: true
        )
        #expect(result.ends.map(\.project) == ["api", "web"])
        #expect(result.ends.map(\.origin) == [.notOnOrigin, .notOnOrigin])
        #expect(try await setup.branch(of: model.path.appending(path: "api")) == "feature/login")
        #expect(try await setup.branch(of: model.path.appending(path: "web")) == "feature/login")
        #expect(model.branch == "feature/login")
        #expect(setup.disk.app.workspaceGroups.all.first?.branch == "feature/login")
        withExtendedLifetime(setup.disk) {}
    }

    @Test("A project git refuses to rename in puts the others back: the workspace keeps one branch")
    func allOrNone() async throws {
        let setup = try await setup()
        let model = try await groupWorkspace(setup)
        let old = try #require(model.branch)
        // git cannot take the lock of the new name in web.
        let web = setup.disk.repo("ivroshe/web")
        let locks = web.appending(path: ".git/refs/heads/feature", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        try Data().write(to: locks.appending(path: "login.lock"))

        await #expect(throws: BranchRenameError.self) {
            try await setup.log.renameBranch(
                BranchKey(project: "api", ref: "refs/heads/\(old)"),
                to: "feature/login",
                onOrigin: false
            )
        }
        #expect(try await setup.branch(of: model.path.appending(path: "api")) == old)
        #expect(try await setup.branch(of: model.path.appending(path: "web")) == old)
        #expect(model.branch == old)
        #expect(setup.disk.app.workspaceGroups.all.first?.branch == old)
        withExtendedLifetime(setup.disk) {}
    }

    @Test("A project's current branch is not renamed while an agent works in the folder's main tabs")
    func agentInTheFolder() async throws {
        let setup = try await setup()
        let api = setup.disk.repo("ivroshe/api")
        try await setup.disk.git("switch", "--quiet", "--create", "dev", in: api)
        for member in setup.root.members { await member.refreshGit() }
        await setup.log.reload()
        let key = BranchKey(project: "api", ref: "refs/heads/dev")
        #expect(setup.log.renameRefusal(of: key) == nil)

        let tab = setup.root.tabState.addTab(in: setup.root.main.path, kind: .claude, start: nil, activating: false)
        #expect(setup.log.renameRefusal(of: key) == .agent(workspace: setup.root.main.name, needsYou: false))
        await #expect(throws: BranchRenameError.self) {
            try await setup.log.renameBranch(key, to: "dev-2", onOrigin: false)
        }
        #expect(try await setup.branch(of: api) == "dev")
        withExtendedLifetime((setup.disk, tab)) {}
    }
}
