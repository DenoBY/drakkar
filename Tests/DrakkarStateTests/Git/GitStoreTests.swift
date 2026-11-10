import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Git details that answer from memory.
struct FakeDetails: GitDetails {
    func commitMessage(of commit: String, in repository: URL) async throws -> String { "subject\n\nbody" }
    func branches(containing commit: String, in repository: URL) async throws -> [String] { ["HEAD", "main"] }
    func userName(in repository: URL) async throws -> String? { "me" }
    func userEmail(in repository: URL) async throws -> String? { "me@example.com" }
    func trackedFiles(in repository: URL) async throws -> [String] { [] }
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] { [] }
    func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? { [] }
    func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] { [] }
    func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        [:]
    }
    func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    { [:] }
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? { nil }
    func remotes(in repository: URL) async throws -> [String] { ["origin"] }
    func pushRemote(of branch: String, in repository: URL) async throws -> String? { nil }
    func pushDefault(in repository: URL) async throws -> String? { nil }
    func createdFrom(_ branch: String, in repository: URL) async throws -> String? { nil }
}

/// Files that are never there.
struct NoFiles: FileReader {
    func read(_ file: URL, limit: Int) async -> Data? { nil }
}

extension GitScreenServices {
    static let fake = GitScreenServices(details: FakeDetails(), files: NoFiles())
}

@Suite("Commit window")
struct CommitEntriesTests {
    @Test("A file staged and changed again comes once; untracked files go to their own group")
    func splitsAndMerges() {
        let changes = [
            FileChange(path: "a.py", kind: .added, isStaged: true),
            FileChange(path: "a.py", kind: .modified, isStaged: false),
            FileChange(path: "b.py", kind: .modified, isStaged: false),
            FileChange(path: "new.py", oldPath: "old.py", kind: .renamed, isStaged: true),
            FileChange(path: "notes/todo.txt", kind: .untracked),
        ]
        let stats = [
            DiffStat(path: "a.py", additions: 10, deletions: 0),
            DiffStat(path: "b.py", additions: 2, deletions: 3),
        ]
        let split = CommitStore.entries(from: changes, stats: stats)
        #expect(split.tracked.map(\.path) == ["a.py", "b.py", "new.py"])
        #expect(split.tracked[0].kind == .added)
        #expect(split.tracked[0].additions == 10)
        #expect(split.tracked[1].deletions == 3)
        #expect(split.tracked[2].oldPath == "old.py")
        #expect(split.untracked.map(\.path) == ["notes/todo.txt"])
        #expect(split.untracked[0].kind == .untracked)
    }

    @Test("Group and file checkboxes decide what goes into the commit")
    @MainActor
    func defaultsAndCommit() async {
        let harness = Harness(repository: FakeRepository(changes: 2))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        #expect(store.changes.map(\.path) == ["f0", "f1"])
        #expect(store.included.count == 2)
        #expect(store.canCommit == false)
        store.message = "fix"
        #expect(store.canCommit)
        let all = store.changes.map(\.path)
        store.toggle(all)
        #expect(FileChecks.state(of: all, checked: store.checked) == .none)
        #expect(store.canCommit == false)
        store.toggle(["f0"])
        #expect(FileChecks.state(of: all, checked: store.checked) == .some)
        #expect(await store.commit())
    }

    @Test("A first commit checks every file, untracked ones too")
    @MainActor
    func firstCommit() async {
        let harness = Harness(repository: FakeRepository(hasCommits: false, changes: 1))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: true, message: "Initial commit")
        await store.load()
        #expect(store.included.count == store.changes.count + store.unversioned.count)
        #expect(store.canCommit)
        #expect(store.lastCommit == nil)
        store.setAmending(true)
        #expect(store.isAmending == false)
    }

    @Test("A folder's box checks everything inside, or clears it when all of it is checked")
    func folderToggle() {
        let folder = ["app/a.php", "app/b.php"]
        #expect(FileChecks.state(of: folder, checked: ["app/a.php"]) == .some)
        let all = FileChecks.toggled(folder, in: ["app/a.php", "x"])
        #expect(all == ["app/a.php", "app/b.php", "x"])
        #expect(FileChecks.state(of: folder, checked: all) == .all)
        #expect(FileChecks.toggled(folder, in: all) == ["x"])
        #expect(FileChecks.state(of: [], checked: all) == .none)
    }

    @Test("After another copy is read, known paths keep their boxes and new ones take the default")
    func carriedChecks() {
        let checks = FileChecks.carried(
            ["kept", "gone"],
            known: ["kept", "cleared", "gone"],
            into: ["kept", "cleared", "new", "new-untracked"],
            defaults: ["kept", "cleared", "new"]
        )
        #expect(checks == ["kept", "new"])
    }

    @Test("An untracked file's diff adds every line")
    func untrackedDiff() {
        let diff = FileDiff.untracked(path: "x", lines: ["one", "two"])
        #expect(diff.hunks.first?.lines.map(\.newNumber) == [1, 2])
        #expect(GitFileEntry(diff: diff).additions == 2)
        #expect(FileDiff.untracked(path: "bin", lines: nil).isBinary)
    }

    @Test("File text splits like git and gives up on binary data")
    func fileText() {
        #expect(GitFileText(data: Data("a\r\nb\n".utf8)).lines == ["a", "b"])
        #expect(GitFileText(data: Data([0x61, 0x00])).lines == nil)
        #expect(GitFileText(data: nil).lines == nil)
    }
}

@Suite("New branch")
struct NewBranchTests {
    @Test(
        "Names are checked like git check-ref-format",
        arguments: ["fix reattach", "a..b", "-x", "x/", "x.lock", "a/.b", "a~1", "x@{1}", "@", "a//b", "end."]
    )
    func invalid(name: String) {
        #expect(BranchNameCheck.check(name, existing: []).tone == .error)
    }

    @Test("Existing names are refused; any other valid name, worktree-* too, is a plain branch")
    func tones() {
        let existing: Set<String> = ["ghostty-pin"]
        #expect(BranchNameCheck.check("ghostty-pin", existing: existing).tone == .error)
        for name in ["worktree-ssh-keys", "feature/daemon", ""] {
            let check = BranchNameCheck.check(name, existing: existing)
            #expect(check.tone == .fine, "\(name)")
            #expect(check.message == BranchNameCheck.plainBranch, "\(name)")
        }
    }

    @Test("Bases: current branch, its upstream, other locals, remotes, tags")
    func bases() {
        let refs = [
            BranchRef(
                name: "main",
                fullName: "refs/heads/main",
                kind: .local,
                target: "1",
                upstream: "origin/main",
                isCurrent: true
            ),
            BranchRef(name: "pin", fullName: "refs/heads/pin", kind: .local, target: "2"),
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "1"),
            BranchRef(name: "origin/x", fullName: "refs/remotes/origin/x", kind: .remote, target: "3"),
            BranchRef(name: "v1", fullName: "refs/tags/v1", kind: .tag, target: "1"),
        ]
        let bases = NewBranchStore.bases(from: refs, current: "main")
        #expect(bases.map(\.name) == ["main", "origin/main", "pin", "origin/x", "v1"])
        #expect(bases.map(\.kind) == [.current, .remote, .local, .remote, .tag])
    }
}

@Suite("Checkout")
struct CheckoutTargetsTests {
    @Test("The current branch and its upstream are left out; a workspace's branch cannot be picked")
    func targets() {
        let old = Date(timeIntervalSince1970: 0)
        let refs = [
            BranchRef(
                name: "main",
                fullName: "refs/heads/main",
                kind: .local,
                target: "1",
                upstream: "origin/main",
                isCurrent: true
            ),
            BranchRef(name: "worktree-ws-1", fullName: "refs/heads/worktree-ws-1", kind: .local, target: "2"),
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "1"),
            BranchRef(name: "v0.1", fullName: "refs/tags/v0.1", kind: .tag, target: "1", date: old),
            BranchRef(name: "v0.2", fullName: "refs/tags/v0.2", kind: .tag, target: "1", date: Date()),
        ]
        let targets = CheckoutStore.targets(from: refs, subjects: ["1": "init"], inWorkspace: ["worktree-ws-1": "ws-1"])
        #expect(targets.map(\.name) == ["v0.2", "v0.1", "worktree-ws-1"])
        #expect(targets[0].subject == "init")
        #expect(targets[0].revision == "refs/tags/v0.2")
        #expect(targets[2].isAvailable == false)
    }

    @Test("A branch row's Checkout: a local branch switches, a remote one tracks, a workspace's one cannot")
    func branchRowTarget() {
        let holders = ["feature/x": "ws-1"]
        let local = BranchRef(name: "fix", fullName: "refs/heads/fix", kind: .local, target: "1")
        let held = BranchRef(name: "feature/x", fullName: "refs/heads/feature/x", kind: .local, target: "2")
        let remote = BranchRef(
            name: "origin/feature/x",
            fullName: "refs/remotes/origin/feature/x",
            kind: .remote,
            target: "2"
        )
        #expect(CheckoutStore.target(for: local, inWorkspace: holders).kind == .local)
        #expect(CheckoutStore.target(for: local, inWorkspace: holders).revision == "fix")
        #expect(CheckoutStore.target(for: held, inWorkspace: holders).kind == .inWorkspace("ws-1"))
        #expect(CheckoutStore.target(for: held, inWorkspace: holders).isAvailable == false)
        #expect(CheckoutStore.target(for: remote, inWorkspace: holders).kind == .remote)
    }
}

@Suite("Git log")
struct GitLogQueryTests {
    @Test("Filters become the git log query; text stays out of it")
    func query() {
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "main")]
        filters.author = "anna"
        filters.paths = ["docs/"]
        filters.text = "fix"
        let query = GitLogStore.query(for: filters.gitSide, now: Date())
        #expect(query.scope == .revisions(["main"]))
        #expect(query.author == "anna")
        #expect(query.paths == ["docs/"])
        #expect(GitLogStore.query(for: LogFilters(), now: Date()).scope == .all)
        #expect(filters.cutsHistory)
    }

    @Test("A range of days runs from the start of the first day to the end of the last")
    func range() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let from = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 15)))
        let to = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 9)))
        let bounds = LogDateFilter.range(from: from, to: to).bounds(now: Date(), calendar: calendar)
        #expect(bounds.since == calendar.date(from: DateComponents(year: 2026, month: 10, day: 10)))
        #expect(
            bounds.until
                == calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 23, minute: 59, second: 59))
        )
    }

    @Test("Text matches the subject, the author or the start of the hash")
    func text() {
        let commits = [
            Commit(hash: "abc123", parents: [], author: "anna", email: "", date: Date(), subject: "Fix CI"),
            Commit(hash: "def456", parents: [], author: "mike", email: "", date: Date(), subject: "docs"),
        ]
        #expect(GitLogStore.matching(commits, text: "fix").map(\.hash) == ["abc123"])
        #expect(GitLogStore.matching(commits, text: "def").map(\.hash) == ["def456"])
        #expect(GitLogStore.matching(commits, text: "MIKE").map(\.hash) == ["def456"])
        #expect(GitLogStore.authors(of: commits + commits.prefix(1)).map(\.name) == ["anna", "mike"])
    }

    @Test("A remote branch splits by the known remotes; an unknown one stays whole")
    func upstream() {
        #expect(
            GitText.remoteBranch("origin/feature/x", remotes: ["origin"])
                == UpstreamRef(remote: "origin", branch: "feature/x")
        )
        #expect(GitText.remoteBranch("fork/main", remotes: ["origin"]) == UpstreamRef(remote: "", branch: "fork/main"))
        #expect(GitText.count(1, "commit") == "1 commit")
        #expect(GitText.count(3, "file") == "3 files")
    }
}

@Suite("Git error messages")
@MainActor
struct GitErrorMessageTests {
    @Test("A git error without stderr names its command and status; a timeout and a detached HEAD read as text")
    func messages() {
        #expect(
            ProjectStore.message(of: GitError.commandFailed(command: "pull", status: 1, message: ""))
                == "git pull failed with exit status 1."
        )
        #expect(ProjectStore.message(of: GitError.commandFailed(command: "pull", status: 1, message: "x")) == "x")
        #expect(
            ProjectStore.message(of: GitError.timedOut(command: "fetch")) == "git fetch took too long and was stopped."
        )
        #expect(ProjectStore.message(of: GitError.detachedHead).hasPrefix("HEAD is detached"))
        #expect(
            ProjectStore.message(of: GitError.pushRejected(.remote(reason: "protected branch", explanation: [])))
                == "The remote refused the push: protected branch"
        )
    }

    @Test("A refusal of the remote reads in its own words wherever a push is refused; git's summary only without")
    func remoteRefusal() {
        let gitHub = GitError.pushRejected(
            .remote(
                reason: "protected branch hook declined",
                explanation: [
                    "GH006: Protected branch update failed for refs/heads/main.",
                    "Changes must be made through a pull request.",
                ]
            )
        )
        let message =
            "The remote refused the push: GH006: Protected branch update failed for refs/heads/main. Changes must be"
            + " made through a pull request."
        #expect(ProjectStore.message(of: gitHub) == message)
        #expect(ReviewStore.pushMessage(gitHub) == message)
        #expect(
            ReviewStore.pushMessage(GitError.pushRejected(.needsUpdate))
                == "origin has commits this branch does not have. Bring them in first, then push again."
        )
    }
}
