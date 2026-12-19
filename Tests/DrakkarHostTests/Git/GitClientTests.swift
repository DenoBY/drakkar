import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitClientTests {
    let git = TempRepository.client

    // MARK: - Repository

    @Test("Finds the repository root from a subfolder and nothing outside a repository")
    func repositoryRoot() async throws {
        let repo = try await TempRepository()
        try repo.write("src/a.txt", "a")
        #expect(try await git.repositoryRoot(containing: repo.url.appending(path: "src")) == repo.url)
        let plain = try await TempRepository(initialise: false)
        #expect(try await git.repositoryRoot(containing: plain.url) == nil)
    }

    @Test("Initialises a repository without a commit")
    func initRepository() async throws {
        let plain = try await TempRepository(initialise: false)
        try await git.initRepository(at: plain.url)
        #expect(plain.exists(".git"))
        #expect(try await git.hasCommits(in: plain.url) == false)
    }

    @Test("Resolves files of the git directory")
    func gitPath() async throws {
        let repo = try await TempRepository()
        let exclude = try await git.gitPath("info/exclude", in: repo.url)
        #expect(exclude.path() == repo.url.appending(path: ".git/info/exclude").path())
    }

    // MARK: - Status, diff, files

    @Test("Status shows the branch, staged, unstaged and untracked files, unicode paths as they are")
    func status() async throws {
        let repo = try await TempRepository()
        try repo.write("tracked.txt", "one\n")
        try repo.write("staged.txt", "one\n")
        try await repo.commitAll("init")
        try repo.write("tracked.txt", "two\n")
        try repo.write("staged.txt", "two\n")
        try await repo.git("add", "staged.txt")
        try repo.write("новый файл.txt", "new\n")

        let status = try await git.status(in: repo.url)
        #expect(status.branch == "main")
        #expect(status.head != nil)
        let byPath = Dictionary(uniqueKeysWithValues: status.changes.map { ($0.path, $0) })
        #expect(byPath["tracked.txt"]?.kind == .modified)
        #expect(byPath["tracked.txt"]?.isStaged == false)
        #expect(byPath["staged.txt"]?.isStaged == true)
        #expect(byPath["новый файл.txt"]?.kind == .untracked)
    }

    @Test("Diff and numstat of the working tree, a commit and the branch since its base")
    func diffs() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\ntwo\nthree\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("a.txt", "one\n2\nthree\n")
        let commit = try await repo.commitAll("change two")
        try repo.write("a.txt", "one\n2\nthree\nfour\n")

        let working = try await git.diff(.workingTree, paths: [], contextLines: 3, in: repo.url)
        #expect(working.count == 1)
        #expect(working.first?.hunks.first?.lines.filter { $0.kind == .added }.map(\.text) == ["four"])

        let ofCommit = try await git.diff(.commit(commit), paths: [], contextLines: 0, in: repo.url)
        #expect(ofCommit.first?.hunks.first?.lines.map(\.text) == ["two", "2"])

        let branch = try await git.numstat(.sinceMergeBase(base: "main"), paths: ["a.txt"], in: repo.url)
        #expect(branch == [DiffStat(path: "a.txt", additions: 2, deletions: 1)])

        let committed = try await git.numstat(.committedSinceMergeBase(base: "main"), paths: [], in: repo.url)
        #expect(committed == [DiffStat(path: "a.txt", additions: 1, deletions: 1)])
    }

    @Test("A binary renamed unchanged or with only its mode changed is binary, though git prints no patch for it")
    func binaryWithoutPatch() async throws {
        let repo = try await TempRepository()
        try repo.write("game-finished.png", "png\u{0}finished")
        try repo.write("logo.png", "png\u{0}logo")
        try repo.write("notes.txt", "notes\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try await repo.git("mv", "game-finished.png", "mini-app-finished.png")
        try await repo.git("mv", "notes.txt", "readme.txt")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: repo.url.appending(path: "logo.png").path(percentEncoded: false)
        )

        for target in [DiffTarget.workingTree, .sinceMergeBase(base: "main")] {
            let diffs = try await git.diff(target, paths: [], contextLines: 3, in: repo.url)
            let byPath = Dictionary(uniqueKeysWithValues: diffs.map { ($0.change.path, $0) })
            #expect(byPath["mini-app-finished.png"]?.change.oldPath == "game-finished.png")
            #expect(byPath["mini-app-finished.png"]?.isBinary == true)
            #expect(byPath["logo.png"]?.isBinary == true)
            #expect(byPath["readme.txt"]?.change.kind == .renamed)
            #expect(byPath["readme.txt"]?.unreadable == nil)
        }
        let commit = try await repo.commitAll("rename")
        let ofCommit = try await git.diff(.commit(commit), paths: [], contextLines: 3, in: repo.url)
        #expect(ofCommit.first { $0.change.path == "mini-app-finished.png" }?.isBinary == true)
    }

    @Test("Changed files of a commit match its parsed diff: kinds, renames and counts")
    func changedFiles() async throws {
        let repo = try await TempRepository()
        try repo.write("moved.txt", "one\ntwo\nthree\nfour\n")
        try repo.write("gone.txt", "gone\n")
        try repo.write("kept.txt", "kept\n")
        try await repo.commitAll("init")
        try await repo.git("mv", "moved.txt", "renamed.txt")
        try repo.write("renamed.txt", "one\ntwo\nthree\nfour\nfive\n")
        try await repo.git("rm", "--quiet", "gone.txt")
        try repo.write("kept.txt", "changed\n")
        try repo.write("new.txt", "new\n")
        let commit = try await repo.commitAll("change")

        let changed = try await git.changedFiles(.commit(commit), in: repo.url)
        let parsed = try await git.diff(.commit(commit), paths: [], contextLines: 0, in: repo.url).map(\.change)
        #expect(changed == parsed)
        #expect(changed.map(\.kind) == [.deleted, .modified, .added, .renamed])
        #expect(changed.last?.oldPath == "moved.txt")
    }

    @Test("The branch since its base counts after criss-cross merges, where --merge-base refuses")
    func numstatAfterCrissCross() async throws {
        let repo = try await TempRepository()
        try repo.write("init.txt", "init\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("b.txt", "b\n")
        try await repo.commitAll("b")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "a\n")
        let onMain = try await repo.commitAll("a")
        try await repo.git("merge", "--quiet", "--no-edit", "feature")
        try await repo.git("switch", "--quiet", "feature")
        try await repo.git("merge", "--quiet", "--no-edit", onMain)
        try repo.write("c.txt", "c\nc\n")
        try await repo.commitAll("c")
        await #expect(throws: (any Error).self) { try await repo.git("diff", "--merge-base", "main") }

        let stats = try await git.numstat(.sinceMergeBase(base: "main"), paths: [], in: repo.url)
        #expect(stats.contains(DiffStat(path: "c.txt", additions: 2, deletions: 0)))

        try repo.write("d.txt", "d\n")
        try await repo.git("add", "d.txt")
        let committed = try await git.numstat(.committedSinceMergeBase(base: "main"), paths: [], in: repo.url)
        #expect(committed.contains(DiffStat(path: "c.txt", additions: 2, deletions: 0)))
        #expect(!committed.contains { $0.path == "d.txt" })
    }

    @Test("Diff of the working tree works before the first commit")
    func diffWithoutCommits() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\n")
        try await repo.git("add", "a.txt")
        let stats = try await git.numstat(.workingTree, paths: [], in: repo.url)
        #expect(stats == [DiffStat(path: "a.txt", additions: 1, deletions: 0)])
    }

    @Test("Diff of a touched file leaves the index unwritten, in the main checkout and in a worktree")
    func diffKeepsIndex() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\n")
        try await repo.commitAll("init")
        let worktree = repo.sibling("worktree")
        try await repo.git("worktree", "add", "--quiet", "-b", "topic", worktree.path(percentEncoded: false))
        for folder in [repo.url, worktree] {
            let index = try await repo.git("rev-parse", "--path-format=absolute", "--git-path", "index", in: folder)
            let touched = folder.appending(path: "a.txt").path(percentEncoded: false)
            let hourAgo = Date(timeIntervalSinceNow: -3600)
            try FileManager.default.setAttributes([.modificationDate: hourAgo], ofItemAtPath: touched)
            let before = try Self.identity(of: index)

            #expect(try await git.diff(.workingTree, paths: [], contextLines: 3, in: folder).isEmpty)
            #expect(try await git.numstat(.workingTree, paths: [], in: folder).isEmpty)
            #expect(try await git.changedFiles(.workingTree, in: folder).isEmpty)
            #expect(try Self.identity(of: index) == before)
            try await repo.git("diff", in: folder)
            #expect(try Self.identity(of: index) != before, "git diff of its own rewrites the stale index")
        }
    }

    @Test("Diff of the index tells the staged blob of a file edited in place as late as the index was written")
    func diffOfIndexTellsStagedBlobOfRacyEdit() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\ntwo\n")
        try await repo.commitAll("init")
        // Its stat data matches the entry's but for the change time, which git then ignores.
        try await repo.git("config", "core.trustctime", "false")
        let file = repo.url.appending(path: "a.txt")
        let filePath = file.path(percentEncoded: false)
        let index = try await repo.git("rev-parse", "--path-format=absolute", "--git-path", "index")
        let written = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded(.down))
        try repo.write("a.txt", "one\ntwo\nthree\n")
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: filePath)
        try await repo.git("add", "a.txt")
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("one\nTWO\nthree\n".utf8))
        try handle.close()
        for path in [filePath, index] {
            try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: path)
        }

        let staged = try await git.git(["diff", "--cached"], in: repo.url).stdoutText
        #expect(staged.contains("\n+three\n") && !staged.contains("TWO"), "\(staged)")
        let unstaged = try await git.git(["diff"], in: repo.url).stdoutText
        #expect(unstaged.contains("\n-two\n+TWO\n"), "\(unstaged)")
    }

    /// The file `path` is and when it was written: git replaces the index by a rename.
    private static func identity(of path: String) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return ["\(attributes[.systemFileNumber] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    @Test("Reads a file at a commit and from the index, nil when it is not there")
    func fileContents() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "committed")
        try await repo.commitAll("init")
        try repo.write("a.txt", "staged")
        try await repo.git("add", "a.txt")
        #expect(try await git.fileContents("a.txt", at: .ref("HEAD"), in: repo.url) == Data("committed".utf8))
        #expect(try await git.fileContents("a.txt", at: .index, in: repo.url) == Data("staged".utf8))
        #expect(try await git.fileContents("missing.txt", at: .ref("HEAD"), in: repo.url) == nil)
    }

    @Test("Merge base of two branches, nil for unrelated history")
    func mergeBase() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        let base = try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("b.txt", "b")
        try await repo.commitAll("feature")
        #expect(try await git.mergeBase("main", "feature", in: repo.url) == base)
        try await repo.git("switch", "--quiet", "--orphan", "lonely")
        try repo.write("c.txt", "c")
        try await repo.commitAll("lonely")
        #expect(try await git.mergeBase("main", "lonely", in: repo.url) == nil)
    }

    // MARK: - History

    @Test("Log filters by author, paths, revisions and walks all branches")
    func log() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("first")
        try repo.write("b.txt", "b")
        try await repo.git("add", "b.txt")
        try await repo.git("commit", "--quiet", "-m", "by someone else", "--author=Other <other@example.com>")
        try await repo.git("tag", "v1")
        try await repo.git("switch", "--quiet", "-c", "side")
        try repo.write("a.txt", "side")
        try await repo.commitAll("on side")
        try await repo.git("switch", "--quiet", "main")

        let head = try await git.log(LogQuery(), in: repo.url)
        #expect(head.map(\.subject) == ["by someone else", "first"])
        #expect(head.first?.refs.contains(Ref(name: "main", kind: .head)) == true)
        #expect(head.first?.refs.contains(Ref(name: "v1", kind: .tag)) == true)
        #expect(head.first?.author == "Other")

        #expect(
            try await git.log(LogQuery(author: "other@example"), in: repo.url).map(\.subject) == ["by someone else"]
        )
        #expect(try await git.log(LogQuery(paths: ["a.txt"]), in: repo.url).map(\.subject) == ["first"])
        #expect(try await git.log(LogQuery(scope: .all), in: repo.url).first?.subject == "on side")
        let ahead = try await git.log(LogQuery(scope: .revisions(["main..side"])), in: repo.url)
        #expect(ahead.map(\.subject) == ["on side"])
        #expect(try await git.log(LogQuery(limit: 1, skip: 1), in: repo.url).map(\.subject) == ["first"])
    }

    @Test("Refs lists branches, tags and the current branch")
    func refs() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        let head = try await repo.commitAll("init")
        try await repo.git("branch", "feature/x")
        try await repo.git("tag", "-a", "v1", "-m", "release")
        let refs = try await git.refs(in: repo.url)
        let main = try #require(refs.first { $0.name == "main" })
        #expect(main.kind == .local)
        #expect(main.isCurrent)
        #expect(refs.contains { $0.name == "feature/x" && $0.kind == .local && !$0.isCurrent })
        #expect(refs.first { $0.name == "v1" }?.target == head)
    }

    // MARK: - Changes

    @Test("Commit takes only the given paths, untracked and deleted ones included")
    func commitPaths() async throws {
        let repo = try await TempRepository()
        try repo.write("keep.txt", "keep")
        try repo.write("gone.txt", "gone")
        try await repo.commitAll("init")
        try FileManager.default.removeItem(at: repo.url.appending(path: "gone.txt"))
        try repo.write("new.txt", "new")
        try repo.write("keep.txt", "changed but not committed")

        let commit = try await git.commit(
            message: "Add new\n\nBody",
            paths: ["new.txt", "gone.txt"],
            amend: false,
            in: repo.url
        )
        #expect(try await repo.git("rev-parse", "HEAD") == commit)
        #expect(try await repo.git("log", "-1", "--format=%B") == "Add new\n\nBody")
        let files = try await repo.git("show", "--name-status", "--format=", "HEAD")
        #expect(files.split(separator: "\n").sorted() == ["A\tnew.txt", "D\tgone.txt"])
        let left = try await git.status(in: repo.url).changes.map(\.path)
        #expect(left == ["keep.txt"])
    }

    @Test("Amend with no paths changes only the message")
    func amendMessage() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("typo")
        try repo.write("b.txt", "b")
        try await repo.git("add", "b.txt")
        _ = try await git.commit(message: "fixed", paths: [], amend: true, in: repo.url)
        #expect(try await repo.git("log", "--format=%s") == "fixed")
        #expect(try await repo.git("show", "--name-only", "--format=", "HEAD") == "a.txt")
    }

    @Test("Rollback returns files to HEAD, takes added files out of git and leaves untracked ones")
    func rollbackToHead() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "original")
        try repo.write("b.txt", "untouched")
        try repo.write("gone.txt", "gone")
        try await repo.commitAll("init")
        try repo.write("a.txt", "changed")
        try await repo.git("add", "a.txt")
        try repo.write("a.txt", "changed again")
        try repo.write("b.txt", "changed too")
        try await repo.git("rm", "--quiet", "gone.txt")
        try repo.write("junk.txt", "junk")
        try repo.write("added.txt", "added")
        try await repo.git("add", "added.txt")

        try await git.rollback(
            paths: ["a.txt", "gone.txt", "added.txt", "junk.txt"],
            to: "HEAD",
            deletingAdded: false,
            in: repo.url
        )
        #expect(repo.read("a.txt") == "original")
        #expect(repo.read("gone.txt") == "gone")
        #expect(repo.read("added.txt") == "added")
        #expect(repo.read("junk.txt") == "junk")
        let changes = try await git.status(in: repo.url).changes
        #expect(changes.map(\.path) == ["b.txt", "added.txt", "junk.txt"])
        #expect(changes.first { $0.path == "added.txt" }?.kind == .untracked)
    }

    @Test("Rollback deletes added files from disk when asked")
    func rollbackDeletingAdded() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try repo.write("added.txt", "added")
        try await repo.git("add", "added.txt")
        try await repo.git("mv", "a.txt", "moved.txt")

        try await git.rollback(
            paths: ["added.txt", "moved.txt", "a.txt"],
            to: "HEAD",
            deletingAdded: true,
            in: repo.url
        )
        #expect(!repo.exists("added.txt"))
        #expect(!repo.exists("moved.txt"))
        #expect(repo.read("a.txt") == "a")
        #expect(try await git.status(in: repo.url).changes.isEmpty)
    }

    @Test("Rollback before the first commit takes files out of the index")
    func rollbackWithoutCommits() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.git("add", "a.txt")
        try await git.rollback(paths: ["a.txt"], to: "HEAD", deletingAdded: false, in: repo.url)
        #expect(repo.exists("a.txt"))
        #expect(try await git.status(in: repo.url).changes.map(\.kind) == [.untracked])
    }

    @Test("Rollback in a worktree returns files to a commit of main and leaves the change uncommitted")
    func rollbackToMain() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "main")
        try await repo.commitAll("init")
        let base = try await repo.git("rev-parse", "HEAD")
        let tree = repo.sibling("ws")
        try await repo.git("worktree", "add", "--quiet", "-b", "topic", tree.path(percentEncoded: false))
        try repo.write("a.txt", "agent", in: tree)
        try repo.write("new.txt", "new", in: tree)
        try await repo.commitAll("agent work", in: tree)

        try await git.rollback(paths: ["a.txt", "new.txt"], to: base, deletingAdded: false, in: tree)
        #expect(repo.read("a.txt", in: tree) == "main")
        #expect(repo.read("new.txt", in: tree) == "new")
        let changes = try await git.status(in: tree).changes
        #expect(changes.map(\.path).sorted() == ["a.txt", "new.txt", "new.txt"])
        #expect(try await git.diff(.sinceMergeBase(base: "main"), paths: [], contextLines: 0, in: tree).isEmpty)
    }

    @Test("Add starts tracking untracked files")
    func add() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try repo.write("dir/new.txt", "new")
        try repo.write("other.txt", "other")
        try await git.add(paths: ["dir/new.txt"], in: repo.url)
        let changes = try await git.status(in: repo.url).changes
        #expect(changes.first { $0.path == "dir/new.txt" }?.kind == .added)
        #expect(changes.first { $0.path == "other.txt" }?.kind == .untracked)
    }

    // MARK: - Branches

    @Test("Creates, switches to and deletes branches")
    func branches() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        #expect(try await git.status(in: repo.url).branch == "topic")
        try await git.createBranch("later", at: "main", checkout: false, in: repo.url)
        #expect(try await git.status(in: repo.url).branch == "topic")
        try await git.checkout("main", track: false, in: repo.url)
        try await git.deleteBranch("later", force: false, in: repo.url)
        #expect(try await git.refs(in: repo.url).map(\.name).sorted() == ["main", "topic"])
    }

    @Test("Checkout never restores a file of the name, and a tag in full beats a branch of its name")
    func checkoutNames() async throws {
        let repo = try await TempRepository()
        try repo.write("notes", "committed\n")
        try await repo.commitAll("init")
        try await repo.git("tag", "v1")
        try await repo.git("branch", "v1")
        try repo.write("notes", "edited\n")
        try await repo.commitAll("later")
        try repo.write("notes", "not committed\n")

        await #expect(throws: GitError.self) { try await git.checkout("notes", track: false, in: repo.url) }
        #expect(repo.read("notes") == "not committed\n")

        try repo.write("notes", "edited\n")
        try await git.checkout("refs/tags/v1", track: false, in: repo.url)
        #expect(try await git.status(in: repo.url).branch == nil)
        try await git.checkout("v1", track: false, in: repo.url)
        #expect(try await git.status(in: repo.url).branch == "v1")
    }

    @Test("Deleting an unmerged branch needs force")
    func deleteUnmerged() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("b.txt", "b")
        try await repo.commitAll("unmerged")
        try await repo.git("switch", "--quiet", "main")
        await #expect(throws: GitError.self) { try await git.deleteBranch("topic", force: false, in: repo.url) }
        try await git.deleteBranch("topic", force: true, in: repo.url)
    }

    // MARK: - Remotes

    @Test("Push sets upstream, a rejected push is typed, pull with rebase keeps local work")
    func remotes() async throws {
        let remote = try await TempRepository(bare: true)
        let mine = try await TempRepository()
        try mine.write("a.txt", "a")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.url.path())
        try await git.push(PushRequest(branch: "main", setUpstream: true), in: mine.url)
        #expect(try await git.status(in: mine.url).upstream == "origin/main")

        let theirs = mine.sibling("theirs")
        try await TempRepository.git(["clone", "--quiet", remote.url.path(), theirs.path()], in: mine.url)
        try mine.write("b.txt", "theirs", in: theirs)
        try await mine.commitAll("their change", in: theirs)
        try await mine.git("push", "--quiet", "origin", "main", in: theirs)

        try mine.write("c.txt", "mine")
        try await mine.commitAll("my change")
        await #expect(throws: GitError.pushRejected(.needsUpdate)) {
            try await git.push(PushRequest(branch: "main"), in: mine.url)
        }

        try mine.write("a.txt", "uncommitted")
        #expect(try await git.pull(.rebase, from: nil, in: mine.url) == .restored)
        #expect(try await mine.git("log", "--format=%s") == "my change\ntheir change\ninit")
        #expect(mine.read("a.txt") == "uncommitted")
        try await git.push(PushRequest(branch: "main"), in: mine.url)

        try await git.fetch(in: theirs)
        #expect(try await git.status(in: theirs).behind == 1)
    }

    @Test("A remote added by hand has no HEAD: the remote's main, then its master, then the local ones")
    func defaultBranchWithoutRemoteHead() async throws {
        let remote = try await TempRepository(bare: true)
        let mine = try await TempRepository()
        try mine.write("a.txt", "a")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.url.path())
        try await git.push(PushRequest(branch: "main", setUpstream: true), in: mine.url)
        try await mine.git("switch", "--quiet", "--create", "feature/x")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == "main")

        try await mine.git("branch", "--quiet", "--move", "main", "master")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == "main")
        try await mine.git("update-ref", "-d", "refs/remotes/origin/main")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == "master")
        try await mine.git("branch", "--quiet", "--move", "master", "trunk")
        try await mine.git("branch", "--quiet", "main/old")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == nil)
    }

    @Test("Without origin/HEAD, origin/master wins over a local main")
    func defaultBranchPrefersRemoteOverLocal() async throws {
        let remote = try await TempRepository(bare: true)
        let mine = try await TempRepository()
        try mine.write("a.txt", "a")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.url.path())
        try await git.push(PushRequest(branch: "main", remoteBranch: "master", setUpstream: true), in: mine.url)
        let remoteRefs = try await mine.git("for-each-ref", "--format=%(refname)", "refs/remotes")
        #expect(remoteRefs == "refs/remotes/origin/master")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == "master")
    }

    @Test("The default branch comes from origin/HEAD once it is set; commits ahead are counted")
    func defaultBranchAndCount() async throws {
        let remote = try await TempRepository(bare: true)
        let mine = try await TempRepository()
        try mine.write("a.txt", "a")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.url.path())
        try await git.push(PushRequest(branch: "main", setUpstream: true), in: mine.url)
        try await mine.git("switch", "--quiet", "--create", "release")
        try await git.push(PushRequest(branch: "release"), in: mine.url)
        try await mine.git("remote", "set-head", "origin", "release")
        #expect(try await git.defaultBranch(remote: "origin", in: mine.url) == "release")
        try await mine.git("switch", "--quiet", "main")
        try mine.write("b.txt", "b")
        try await mine.commitAll("second")
        try mine.write("c.txt", "c")
        try await mine.commitAll("third")
        #expect(try await git.commitCount("origin/main..HEAD", in: mine.url) == 2)
        #expect(try await git.commitCount("HEAD..origin/main", in: mine.url) == 0)
    }

    @Test("Push can give the remote branch another name")
    func pushUnderOtherName() async throws {
        let remote = try await TempRepository(bare: true)
        let mine = try await TempRepository()
        try mine.write("a.txt", "a")
        try await mine.commitAll("init")
        try await mine.git("remote", "add", "origin", remote.url.path())
        try await git.push(PushRequest(branch: "main", remoteBranch: "readable-name", setUpstream: true), in: mine.url)
        #expect(try await remote.git("branch", "--format=%(refname:short)") == "readable-name")
        #expect(try await git.status(in: mine.url).upstream == "origin/readable-name")
    }

    @Test("Push arguments: upstream, force with lease, explicit refspec")
    func pushArguments() {
        let request = PushRequest(
            branch: "worktree-ws-1",
            remoteBranch: "fix-login",
            setUpstream: true,
            forceWithLease: true
        )
        #expect(
            CLIGitClient.pushArguments(request) == [
                "push", "--porcelain", "--set-upstream", "--force-with-lease=refs/heads/fix-login",
                "--force-if-includes", "origin",
                "refs/heads/worktree-ws-1:refs/heads/fix-login",
            ]
        )
    }

    // MARK: - Worktrees

    @Test("Adds, lists and removes worktrees")
    func worktrees() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        let path = repo.url.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        try await git.addWorktree(at: path, newBranch: "worktree-ws-1", base: "HEAD", in: repo.url)
        let list = try await git.worktrees(in: repo.url)
        #expect(list.map(\.branch) == ["main", "worktree-ws-1"])
        #expect(list.last?.path.path() == path.path())
        try await git.removeWorktree(at: path, force: .none, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }
}
