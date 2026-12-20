import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Fetch and refresh of the Git log", .hangGuard)
struct GitLogFetchTests {
    /// Makes a bare `<name>.git` beside the disk's repositories, adds it to `repo` as `origin` and pushes `main`.
    ///
    /// - Returns: A clone of it that can push what `repo` has not fetched.
    private func addRemote(to repo: URL, named name: String, in disk: DiskWorkspaces) async throws -> URL {
        let remote = disk.base.appending(path: "\(name).git", directoryHint: .isDirectory)
        let theirs = disk.base.appending(path: "\(name)-theirs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
        try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)
        let from = remote.path(percentEncoded: false)
        try await disk.git("clone", "--quiet", from, theirs.path(percentEncoded: false), in: disk.base)
        return theirs
    }

    /// Pushes a commit `theirs` from `clone`.
    private func pushTheirs(from clone: URL, in disk: DiskWorkspaces) async throws {
        try disk.write("theirs.txt", "theirs\n", in: clone)
        try await disk.commitAll("theirs", in: clone)
        try await disk.git("push", "--quiet", "origin", "main", in: clone)
    }

    private func log(of disk: DiskWorkspaces, _ project: ProjectStore) -> GitLogStore {
        GitLogStore(project: project, services: GitScreenServices(details: disk.client, files: NoFiles()))
    }

    @Test("A click fetches now, even right after another fetch, and the log shows what came with its filters kept")
    func fetchesAndRereads() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let theirs = try await addRemote(to: repo, named: "origin", in: disk)
        let project = await disk.open(repo)
        let log = log(of: disk, project)
        // A background fetch a moment ago does not hold it back.
        try await project.services.fetcher.fetch(repo)
        try await pushTheirs(from: theirs, in: disk)
        await log.reload()
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "origin/main")]
        log.filters = filters
        #expect(await eventually { !log.isLoading && !log.commits.isEmpty })
        #expect(!log.commits.contains { $0.subject == "theirs" })

        await log.fetchAndRefresh()

        #expect(!log.isFetching)
        #expect(log.commits.first?.subject == "theirs")
        #expect(log.filters.branches == [LogBranch(ref: "origin/main")])
        // A success tells nothing: the log shows it.
        #expect(project.notice == nil)
        withExtendedLifetime(disk) {}
    }

    @Test("A push of a branch not checked out moves its remote label: the log reads again with no count changed")
    func pushOfAnotherBranchRereads() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        _ = try await addRemote(to: repo, named: "origin", in: disk)
        try await disk.git("checkout", "--quiet", "-b", "feature", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "feature", in: repo)
        // A commit on main made from the feature checkout, as `git commit` in another worktree would.
        try await disk.git("checkout", "--quiet", "main", in: repo)
        try disk.write("pushed.txt", "pushed\n", in: repo)
        try await disk.commitAll("pushed", in: repo)
        try await disk.git("checkout", "--quiet", "feature", in: repo)
        let head = try await disk.git("rev-parse", "main", in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let project = await disk.open(repo)
        let log = log(of: disk, project)
        await log.reload()
        let before = log.gitSignature
        let counts = (project.gitState.ahead, project.gitState.behind)

        try await disk.git("push", "--quiet", "origin", "main", in: repo)
        let ref = repo.appending(path: ".git/refs/remotes/origin/main").path(percentEncoded: false)
        await project.refreshGit(.paths([ref]))

        #expect(project.gitState.ahead == counts.0 && project.gitState.behind == counts.1)
        #expect(log.gitSignature != before)
        await log.reload()
        #expect(log.refs.first { $0.name == "origin/main" }?.target == head)
        withExtendedLifetime(disk) {}
    }

    @Test("A fetch that moved refs reads the labels again, whatever branch is checked out")
    func fetchMovesLabels() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        _ = try await addRemote(to: repo, named: "origin", in: disk)
        let project = await disk.open(repo)
        let log = log(of: disk, project)
        let before = log.gitSignature

        await project.gitState.refresh(after: .updated)

        #expect(log.gitSignature != before)
        withExtendedLifetime(disk) {}
    }

    @Test("A remote that cannot be reached tells Fetch failed, a line naming it, git's openings cut")
    func failureTells() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let missing = disk.base.appending(path: "gone.git").path(percentEncoded: false)
        try await disk.git("remote", "add", "origin", missing, in: repo)
        let project = await disk.open(repo)
        let log = log(of: disk, project)
        await log.reload()

        await log.fetchAndRefresh()

        #expect(!log.isFetching)
        let reason = "'\(missing)' does not appear to be a git repository"
        #expect(project.notice == .fetchFailed(lines: ["Couldn’t fetch origin: \(reason)"]))
        withExtendedLifetime(disk) {}
    }

    @Test("In a folder of several, each repository is fetched; a failed one's line starts with its name")
    func severalRepositories() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let api = disk.repo("ivroshe/api")
        let theirs = try await addRemote(to: api, named: "api", in: disk)
        let missing = disk.base.appending(path: "gone.git").path(percentEncoded: false)
        try await disk.git("remote", "add", "origin", missing, in: disk.repo("ivroshe/web"))
        let project = await disk.open(disk.repo("ivroshe"))
        let log = log(of: disk, project)
        await log.reload()
        try await pushTheirs(from: theirs, in: disk)

        await log.fetchAndRefresh()

        guard case .fetchFailed(let lines) = project.notice else {
            Issue.record("expected Fetch failed, got \(String(describing: project.notice))")
            return
        }
        #expect(lines.count == 1)
        #expect(lines.first?.hasPrefix("web · Couldn’t fetch origin: ") == true)
        #expect(log.commits.contains { $0.subject == "theirs" && $0.project == "api" })
        withExtendedLifetime(disk) {}
    }

    @Test("A repository without remotes only reads the log again")
    func noRemotes() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let log = log(of: disk, project)
        await log.reload()
        await log.fetchAndRefresh()
        #expect(project.notice == nil)
        #expect(!log.commits.isEmpty)
        withExtendedLifetime(disk) {}
    }

    @Test("An error with no remote named tells its sentence")
    func otherError() {
        let lines = GitLogStore.fetchFailureLines(GitError.timedOut(command: "fetch"), remotes: ["origin"])
        #expect(lines == ["Couldn’t fetch: git fetch took too long and was stopped."])
    }
}
