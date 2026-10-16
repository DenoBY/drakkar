import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Waits up to thirty seconds for `condition`: FSEvents, the refresh after it and real git run first.
@MainActor
private func eventuallyWatched(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<3000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// Merge, Push and Create pull request offered or refused with a reason, as the workspace menu, the
/// Review footer and its menu read them (``WorkspaceModel/mergeBlock``, ``WorkspaceModel/pushBlock``), on
/// real repositories whose changes reach the app only through FSEvents, as when the user commits, merges
/// or resets in a terminal.
@Suite("Finish gating end to end", .serialized)
@MainActor
struct FinishGatingEndToEndTests {
    /// The app on real git and a real file watcher, started, with `repositories` open.
    private struct Watched {
        let disk: DiskWorkspaces
        let projects: [ProjectStore]

        var project: ProjectStore { projects[0] }
        var repo: URL { disk.repo(projects[0].project.root.lastPathComponent) }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    private func watched(_ repositories: [String] = ["repo"]) async throws -> Watched {
        let disk = try await DiskWorkspaces(repositories: repositories, fileWatcher: SystemFileWatcher())
        await disk.app.start(launchDirectory: nil)
        var projects: [ProjectStore] = []
        for name in repositories { projects.append(await disk.open(disk.repo(name))) }
        return Watched(disk: disk, projects: projects)
    }

    /// Both blocks of `workspace`, the Merge one first.
    private func blocks(_ workspace: WorkspaceModel) -> [FinishBlock?] {
        [workspace.mergeBlock, workspace.pushBlock]
    }

    /// Makes `child` a child of `parent` as a person made it, the way its marker says so.
    private func adopt(_ child: WorkspaceModel, by parent: WorkspaceModel, disk: DiskWorkspaces) async throws {
        let markers = WorktreeMarkerStore(git: disk.client)
        var marker = try #require(try await markers.read(in: child.path))
        marker.parent = parent.path.path(percentEncoded: false)
        marker.parentBranch = parent.branch
        marker.createdBy = .user
        try await markers.write(marker, in: child.path)
    }

    /// A workspace with two commits, so its squash commit is not its tip again: one commit squashed in
    /// the same second as it was made gets the very same id.
    private func squashable(in project: ProjectStore, disk: DiskWorkspaces) async throws -> WorkspaceModel {
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        try disk.write("login.txt", "form\n", in: workspace.path)
        try await disk.commitAll("login form", in: workspace.path)
        try disk.write("login-test.txt", "test\n", in: workspace.path)
        try await disk.commitAll("login test", in: workspace.path)
        return workspace
    }

    // MARK: - One workspace

    @Test("Fresh: nothing offered; a new file asks for a commit; a commit offers all; a reset refuses again")
    func commitAndReset() async throws {
        let fixture = try await watched()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        #expect(blocks(workspace) == [.noCommits, .noCommits])

        try disk.write("login.txt", "form\n", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [.commitFirst, .commitFirst] })

        try await disk.commitAll("login form", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })

        try await disk.git("reset", "--hard", "--quiet", "main", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [.noCommits, .noCommits] })
    }

    @Test("Merge into main says Already merged, a new commit offers it again, a reset to main refuses it")
    func mergeInDrakkar() async throws {
        let fixture = try await watched()
        let (disk, project, review) = (fixture.disk, fixture.project, fixture.review)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        try disk.write("login.txt", "form\n", in: workspace.path)
        try await disk.commitAll("login form", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })

        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(workspace.isMerged)
        // Nothing of the branch is outside main: there is nothing to push or open a PR for either.
        #expect(blocks(workspace) == [.merged, .merged])

        try disk.write("more.txt", "more\n", in: workspace.path)
        try await disk.commitAll("more", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
        #expect(!workspace.isMerged)

        try await disk.git("reset", "--hard", "--quiet", "main", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [.noCommits, .noCommits] })
    }

    @Test("A squash merge says Already merged for Merge and still offers Push")
    func squashMerge() async throws {
        let fixture = try await watched()
        let (disk, project, review) = (fixture.disk, fixture.project, fixture.review)
        let workspace = try await squashable(in: project, disk: disk)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })

        await review.beginMerge(workspace)
        await review.runMerge(.squash, deleteAfter: false)
        #expect(blocks(workspace) == [.merged, nil])
        // A later refresh, as FSEvents brings after any change, keeps it.
        try disk.write("notes.txt", "n\n", in: project.project.root)
        await project.refreshGit()
        #expect(blocks(workspace) == [.merged, nil])
    }

    @Test("Undoing the merge in main offers Merge again")
    func mainResetAfterMerge() async throws {
        let fixture = try await watched()
        let (disk, project, review) = (fixture.disk, fixture.project, fixture.review)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        try disk.write("login.txt", "form\n", in: workspace.path)
        try await disk.commitAll("login form", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
        await review.beginMerge(workspace)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(blocks(workspace) == [.merged, .merged])

        try await disk.git("reset", "--hard", "--quiet", "HEAD~1", in: fixture.repo)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
        #expect(!workspace.isMerged)
    }

    @Test("Undoing a squash merge in main offers Merge again")
    func mainResetAfterSquash() async throws {
        let fixture = try await watched()
        let (disk, project, review) = (fixture.disk, fixture.project, fixture.review)
        let workspace = try await squashable(in: project, disk: disk)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
        await review.beginMerge(workspace)
        await review.runMerge(.squash, deleteAfter: false)
        #expect(blocks(workspace) == [.merged, nil])

        try await disk.git("reset", "--hard", "--quiet", "HEAD~1", in: fixture.repo)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
        #expect(!workspace.isMerged)
        // Delete no longer takes the commits for squashed into main: "when merged" keeps the branch
        // instead of `branch -D`.
        await review.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(!facts.isSquashedAtTip)
        #expect(!facts.removed.mergedIntoBase)
        #expect(facts.removed.uniqueCommits == 2)
    }

    @Test("A merge into main from a terminal says Already merged; undoing it offers Merge again")
    func mergeInTerminal() async throws {
        let fixture = try await watched()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        let branch = try #require(workspace.branch)
        try disk.write("login.txt", "form\n", in: workspace.path)
        try await disk.commitAll("login form", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })

        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge login", branch, in: fixture.repo)
        #expect(await eventuallyWatched { blocks(workspace) == [.merged, .merged] })

        try await disk.git("reset", "--hard", "--quiet", "HEAD~1", in: fixture.repo)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })
    }

    @Test("A fast-forward of main to the workspace from a terminal says Already merged")
    func fastForwardInTerminal() async throws {
        let fixture = try await watched()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        let branch = try #require(workspace.branch)
        try disk.write("login.txt", "form\n", in: workspace.path)
        try await disk.commitAll("login form", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [nil, nil] })

        try await disk.git("merge", "--ff-only", "--quiet", branch, in: fixture.repo)
        #expect(await eventuallyWatched { blocks(workspace) == [.merged, .merged] })
    }

    @Test("Main moving ahead of a fresh workspace keeps No commits yet")
    func mainMovesAhead() async throws {
        let fixture = try await watched()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, name: "login")
        try disk.write("main.txt", "main\n", in: fixture.repo)
        try await disk.commitAll("main moves", in: fixture.repo)
        try disk.write("noise.txt", "n\n", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [.commitFirst, .commitFirst] })
        try FileManager.default.removeItem(at: workspace.path.appending(path: "noise.txt"))
        #expect(await eventuallyWatched { blocks(workspace) == [.noCommits, .noCommits] })
        // Taking main in by a fast-forward is not work of its own.
        try await disk.git("merge", "--ff-only", "--quiet", "main", in: workspace.path)
        try disk.write("noise.txt", "n\n", in: workspace.path)
        #expect(await eventuallyWatched { blocks(workspace) == [.commitFirst, .commitFirst] })
        try FileManager.default.removeItem(at: workspace.path.appending(path: "noise.txt"))
        #expect(await eventuallyWatched { blocks(workspace) == [.noCommits, .noCommits] })
        #expect(!workspace.isMerged)
    }

    // MARK: - Children

    @Test("A child measures against its parent: fresh it offers nothing, its commit offers Merge into the parent")
    func childAgainstParent() async throws {
        let fixture = try await watched()
        let (disk, project, review) = (fixture.disk, fixture.project, fixture.review)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        try disk.write("parent.txt", "p\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try await adopt(child, by: parent, disk: disk)
        await project.refreshGit()
        #expect(review.mergeTarget(of: child).isParent)
        // The parent's commit is not the child's: against main it would count.
        #expect(blocks(child) == [.noCommits, .noCommits])
        #expect(blocks(parent) == [nil, nil])

        try disk.write("child.txt", "c\n", in: child.path)
        #expect(await eventuallyWatched { blocks(child) == [.commitFirst, .commitFirst] })
        try await disk.commitAll("child work", in: child.path)
        #expect(await eventuallyWatched { blocks(child) == [nil, nil] })

        await review.beginMerge(child)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        #expect(blocks(child) == [.merged, .merged])
        // The parent got the child's commit and a merge commit: more of its own for main.
        #expect(blocks(parent) == [nil, nil])

        try await disk.git("reset", "--hard", "--quiet", "HEAD~1", in: parent.path)
        #expect(await eventuallyWatched { blocks(child) == [nil, nil] })
    }

    @Test("A child merged into its parent from the parent's terminal says Already merged")
    func childMergedInTerminal() async throws {
        let fixture = try await watched()
        let (disk, project) = (fixture.disk, fixture.project)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "parent")
        try disk.write("parent.txt", "p\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let child = try await disk.newWorkspace(in: project, type: "feature", name: "child", base: "feature/parent")
        try await adopt(child, by: parent, disk: disk)
        await project.refreshGit()
        try disk.write("child.txt", "c\n", in: child.path)
        try await disk.commitAll("child work", in: child.path)
        #expect(await eventuallyWatched { blocks(child) == [nil, nil] })

        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge child", "feature/child", in: parent.path)
        #expect(await eventuallyWatched { blocks(child) == [.merged, .merged] })
    }

    // MARK: - Linked workspaces

    @Test("Each half of a linked workspace has its own reasons against its own base")
    func linkedHalves() async throws {
        let fixture = try await watched(["backend", "frontend"])
        let (disk, backend, frontend) = (fixture.disk, fixture.projects[0], fixture.projects[1])
        // frontend's half starts from develop, which is ahead of main.
        try await disk.git("checkout", "--quiet", "-b", "develop", in: disk.repo("frontend"))
        try disk.write("develop.txt", "d\n", in: disk.repo("frontend"))
        try await disk.commitAll("develop", in: disk.repo("frontend"))
        try await disk.git("checkout", "--quiet", "main", in: disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"), base: "develop")]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let back = try #require(backend.workspaces.first)
        let front = try #require(frontend.workspaces.first)
        #expect(disk.app.link(of: back) != nil)
        #expect(blocks(back) == [.noCommits, .noCommits])
        #expect(blocks(front) == [.noCommits, .noCommits])

        try disk.write("api.txt", "api\n", in: back.path)
        try await disk.commitAll("api", in: back.path)
        try disk.write("form.txt", "form\n", in: front.path)
        #expect(await eventuallyWatched { blocks(back) == [nil, nil] })
        #expect(await eventuallyWatched { blocks(front) == [.commitFirst, .commitFirst] })

        try await disk.commitAll("form", in: front.path)
        #expect(await eventuallyWatched { blocks(front) == [nil, nil] })
        #expect(blocks(back) == [nil, nil])
    }
}
