import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// Merging the target into a workspace's branch, or rebasing it there, and resolving the files one side at a time.
extension GitOperationTests {
    /// `workspace` changes `a.txt`, `b.txt` and the binary `bin.dat` and deletes `gone.txt`; `main` changes all
    /// four and adds `main.txt`. `workspace` is checked out.
    private func workspaceAndTarget() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("b.txt", "base\n")
        try repo.write("bin.dat", "base\u{0}")
        try repo.write("gone.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "workspace")
        try repo.write("a.txt", "workspace\n")
        try repo.write("b.txt", "workspace\n")
        try repo.write("bin.dat", "workspace\u{0}")
        try FileManager.default.removeItem(at: repo.url.appending(path: "gone.txt"))
        try await repo.commitAll("workspace")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try repo.write("b.txt", "main\n")
        try repo.write("bin.dat", "main\u{0}")
        try repo.write("gone.txt", "main\n")
        try repo.write("main.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "workspace")
        return repo
    }

    /// Five commits on `feature` over a `main` that changes `a.txt`, `b.txt` and `gone.txt`: the second
    /// changes `a.txt` and deletes `gone.txt`, the fourth changes `b.txt`. `feature` is checked out.
    private func featureOverMain() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("b.txt", "base\n")
        try repo.write("gone.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("one.txt", "1\n")
        try await repo.commitAll("one")
        try repo.write("a.txt", "feature\n")
        try FileManager.default.removeItem(at: repo.url.appending(path: "gone.txt"))
        try await repo.commitAll("two")
        try repo.write("three.txt", "3\n")
        try await repo.commitAll("three")
        try repo.write("b.txt", "feature\n")
        try repo.write("four.txt", "4\n")
        try await repo.commitAll("four")
        try repo.write("five.txt", "5\n")
        try await repo.commitAll("five")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try repo.write("b.txt", "main\n")
        try repo.write("gone.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "feature")
        return repo
    }

    /// The stop a merge or rebase started on, recording an issue when it went through.
    private func stop(_ start: OperationStart) throws -> GitOperation {
        guard case .stopped(let operation) = start else {
            Issue.record("Expected a stop, got \(start)")
            throw GitError.operationChanged(isMerge: true)
        }
        return operation
    }

    @Test("git's ours and theirs swap at a rebase: the branch's side is theirs there, ours in a merge")
    func sidesTranslated() {
        let merge = GitOperation(
            kind: .merge,
            branch: "ws",
            incoming: "main",
            incomingCommit: "1",
            unmergedPaths: [],
            conflictedPaths: []
        )
        var rebase = merge
        rebase.kind = .rebase(step: 2, total: 5)
        #expect(CLIGitClient.gitSide(.branch, at: merge) == .ours)
        #expect(CLIGitClient.gitSide(.incoming, at: merge) == .theirs)
        #expect(CLIGitClient.gitSide(.branch, at: rebase) == .theirs)
        #expect(CLIGitClient.gitSide(.incoming, at: rebase) == .ours)

        let codes: [String: (ConflictChange, ConflictChange)] = [
            "UU": (.modified, .modified), "AA": (.added, .added), "DU": (.deleted, .modified),
            "UD": (.modified, .deleted), "AU": (.added, .deleted), "UA": (.deleted, .added),
            "DD": (.deleted, .deleted),
        ]
        for (code, (ours, theirs)) in codes {
            let entry = UnmergedEntry(path: "f", code: code)
            #expect(
                CLIGitClient.unmergedFile(entry, at: merge) == UnmergedFile(path: "f", branch: ours, incoming: theirs)
            )
            #expect(
                CLIGitClient.unmergedFile(entry, at: rebase) == UnmergedFile(path: "f", branch: theirs, incoming: ours)
            )
        }
    }

    @Test("Merging the target into the workspace stops before the commit, its files on the sides they came from")
    func startMergeStops() async throws {
        let repo = try await workspaceAndTarget()
        let head = try await repo.git("rev-parse", "HEAD")
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        #expect(operation.isMerge)
        #expect(operation.branch == "workspace")
        #expect(operation.incoming == "main")
        #expect(operation.unmergedPaths == ["a.txt", "b.txt", "bin.dat", "gone.txt"])
        #expect(try await git.operationInProgress(in: repo.url) == operation)
        #expect(try await repo.git("rev-parse", "HEAD") == head)
        // What merged cleanly is staged, not committed.
        #expect(try await repo.git("diff", "--cached", "--name-only", "--diff-filter=A") == "main.txt")

        #expect(
            try await git.unmergedFiles(of: operation, in: repo.url) == [
                UnmergedFile(path: "a.txt", branch: .modified, incoming: .modified),
                UnmergedFile(path: "b.txt", branch: .modified, incoming: .modified),
                UnmergedFile(path: "bin.dat", branch: .modified, incoming: .modified),
                UnmergedFile(path: "gone.txt", branch: .deleted, incoming: .modified),
            ]
        )
        await #expect(throws: GitError.mergeInProgress) { try await git.startMerge("main", in: repo.url) }
        await #expect(throws: GitError.mergeInProgress) { try await git.startRebase(onto: "main", in: repo.url) }
    }

    @Test("An untracked file where the target adds one: git refuses the merge, nothing stops, the file stays")
    func startMergeRefusedByUntracked() async throws {
        let repo = try await workspaceAndTarget()
        try repo.write("main.txt", "my own\n")
        do {
            _ = try await git.startMerge("main", in: repo.url)
            Issue.record("Expected git to refuse")
        } catch GitError.commandFailed(let command, _, let message, let output) {
            #expect(command == "merge")
            #expect(message.contains("untracked"))
            #expect(output.contains("main.txt"))
        }
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(repo.read("main.txt") == "my own\n")
    }

    @Test(
        "A rebase over uncommitted changes is refused with git's text, nothing set aside, rebase.autoStash or not",
        arguments: [false, true]
    )
    func startRebaseRefusedByUncommitted(autoStash: Bool) async throws {
        let repo = try await featureOverMain()
        try await repo.git("config", "rebase.autoStash", String(autoStash))
        try repo.write("one.txt", "draft\n")
        await #expect(throws: GitError.self) { try await git.startRebase(onto: "main", in: repo.url) }
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(repo.read("one.txt") == "draft\n")
        #expect(try await repo.git("stash", "list").isEmpty)
    }

    @Test("A rebase without conflicts and a merge with nothing to bring go through")
    func startWithoutStop() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("feature.txt", "feature\n")
        try await repo.commitAll("feature")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("main.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "feature")

        #expect(try await git.startRebase(onto: "main", in: repo.url) == .finished)
        #expect(try await repo.git("log", "--format=%s") == "feature\nmain\ninit")
        #expect(try await git.startMerge("main", in: repo.url) == .finished)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
    }

    @Test("Accepting the workspace's side takes its text, binary and deletion; Continue commits the merge")
    func acceptBranchSide() async throws {
        let repo = try await workspaceAndTarget()
        let git = repo.trashingClient
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        try await git.accepting(.branch, paths: ["a.txt", "bin.dat", "gone.txt"], of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "workspace\n")
        #expect(repo.read("bin.dat") == "workspace\u{0}")
        #expect(!repo.exists("gone.txt"))
        let left = try #require(try await git.operationInProgress(in: repo.url))
        #expect(left.unmergedPaths == ["b.txt"])
        #expect(try await git.unmergedFiles(of: left, in: repo.url).map(\.path) == ["b.txt"])

        try await git.accepting(.branch, paths: ["b.txt", "a.txt"], of: left, in: repo.url)
        #expect(try await git.continueOperation(left, in: repo.url) == nil)
        #expect(try await repo.git("rev-list", "--parents", "-1", "HEAD").split(separator: " ").count == 3)
        #expect(try await repo.git("show", "HEAD:a.txt") == "workspace")
        #expect(try await repo.git("show", "HEAD:b.txt") == "workspace")
        #expect(try await repo.git("show", "HEAD:main.txt") == "main")
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD", "gone.txt").isEmpty)
        #expect(try await repo.git("status", "--porcelain").isEmpty)
    }

    @Test("Accepting the target's side takes its text, binary and the file the workspace deleted")
    func acceptIncomingSide() async throws {
        let repo = try await workspaceAndTarget()
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        try await git.accepting(.incoming, paths: operation.unmergedPaths, of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "main\n")
        #expect(repo.read("bin.dat") == "main\u{0}")
        #expect(repo.read("gone.txt") == "main\n")
        #expect(try await git.unmergedFiles(of: operation, in: repo.url).isEmpty)
        #expect(try await git.continueOperation(operation, in: repo.url) == nil)
        #expect(try await repo.git("show", "HEAD:gone.txt") == "main")
    }

    @Test("Accept takes text files alone: a conflict no edit resolves among them refuses them all, nothing changed")
    func acceptRefusesConflictKinds() async throws {
        let repo = try await workspaceAndTarget()
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        for path in ["bin.dat", "gone.txt"] {
            await #expect(throws: GitError.self) {
                try await git.accept(.incoming, paths: ["a.txt", path], of: operation, in: repo.url)
            }
        }
        #expect(try await git.unmergedFiles(of: operation, in: repo.url).count == 4)
        #expect(repo.read("a.txt")?.hasPrefix("<<<<<<<") == true)
        #expect(repo.read("gone.txt") == "main\n")
    }

    @Test("A result written for a file is staged as it is, the file's mode kept")
    func resolveWithContents() async throws {
        let repo = try await workspaceAndTarget()
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        let file = repo.url.appending(path: "a.txt").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        let onDisk = await git.workTreeContents("a.txt", in: repo.url)
        try await git.resolve("a.txt", with: Data("joined\r\n".utf8), replacing: onDisk, of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "joined\r\n")
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        #expect(try await repo.git("ls-files", "--stage", "a.txt").hasPrefix("100755"))
        #expect(
            try #require(try await git.operationInProgress(in: repo.url)).unmergedPaths == [
                "b.txt", "bin.dat", "gone.txt",
            ]
        )

        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: "b.txt")
        await #expect(throws: GitError.changedOnDisk(path: "a.txt")) {
            try await git.resolve(
                "a.txt",
                with: Data("through a link\n".utf8),
                replacing: Data("joined\r\n".utf8),
                of: operation,
                in: repo.url
            )
        }
        #expect(repo.read("b.txt")?.contains("through a link") == false)
    }

    @Test("A result is not written over a file changed since it was read, as by an agent; nothing is staged")
    func resolveRefusesChangedFile() async throws {
        let repo = try await workspaceAndTarget()
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        let onDisk = try #require(await git.workTreeContents("a.txt", in: repo.url))
        #expect(String(bytes: onDisk, encoding: .utf8)?.contains("<<<<<<<") == true)
        try repo.write("a.txt", "the agent's edit\n")
        await #expect(throws: GitError.changedOnDisk(path: "a.txt")) {
            try await git.resolve("a.txt", with: Data("result\n".utf8), replacing: onDisk, of: operation, in: repo.url)
        }
        #expect(repo.read("a.txt") == "the agent's edit\n")
        #expect(try #require(try await git.operationInProgress(in: repo.url)).unmergedPaths.contains("a.txt"))

        try FileManager.default.removeItem(at: repo.url.appending(path: "a.txt"))
        await #expect(throws: GitError.changedOnDisk(path: "a.txt")) {
            try await git.resolve("a.txt", with: Data("result\n".utf8), replacing: onDisk, of: operation, in: repo.url)
        }
        #expect(!repo.exists("a.txt"))
        try await git.resolve("a.txt", with: Data("result\n".utf8), replacing: nil, of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "result\n")
    }

    @Test("Accept and resolve refuse a stop other than the one shown, and a stop that is gone")
    func acceptRefusesOtherStop() async throws {
        let repo = try await workspaceAndTarget()
        let operation = try stop(try await git.startMerge("main", in: repo.url))
        var other = operation
        other.incomingCommit = "0000000000000000000000000000000000000000"
        await #expect(throws: GitError.operationChanged(isMerge: true)) {
            try await git.accept(.branch, paths: ["a.txt"], of: other, in: repo.url)
        }
        try await git.abort(operation, in: repo.url)
        await #expect(throws: GitError.operationChanged(isMerge: true)) {
            try await git.resolve("a.txt", with: Data(), replacing: nil, of: operation, in: repo.url)
        }
        #expect(repo.read("a.txt") == "workspace\n")
    }

    @Test("A rebase onto the target stops at commit 2 of 5, where the workspace's side is the replayed commit")
    func rebaseStopsAndAccepts() async throws {
        let repo = try await featureOverMain()
        let operation = try stop(try await git.startRebase(onto: "main", in: repo.url))
        #expect(operation.kind == .rebase(step: 2, total: 5))
        #expect(operation.branch == "feature")
        #expect(operation.incoming == "main")
        #expect(operation.replayed?.subject == "two")
        #expect(
            try await git.unmergedFiles(of: operation, in: repo.url) == [
                UnmergedFile(path: "a.txt", branch: .modified, incoming: .modified),
                UnmergedFile(path: "gone.txt", branch: .deleted, incoming: .modified),
            ]
        )

        let trashing = repo.trashingClient
        try await trashing.accepting(.branch, paths: ["a.txt", "gone.txt"], of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "feature\n")
        #expect(!repo.exists("gone.txt"))
        let next = try #require(try await git.continueOperation(operation, in: repo.url))
        #expect(next.kind == .rebase(step: 4, total: 5))
        #expect(next.unmergedPaths == ["b.txt"])

        try await git.accept(.incoming, paths: ["b.txt"], of: next, in: repo.url)
        #expect(repo.read("b.txt") == "main\n")
        #expect(try await git.continueOperation(next, in: repo.url) == nil)
        #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD") == "feature")
        #expect(try await repo.git("rev-list", "--count", "main..feature") == "5")
        #expect(try await repo.git("show", "feature:a.txt") == "feature")
        #expect(try await repo.git("show", "feature:b.txt") == "main")
        #expect(try await repo.git("ls-tree", "--name-only", "feature", "gone.txt").isEmpty)
    }

    @Test("Abort after a started merge or rebase puts the branch back")
    func abortAfterStart() async throws {
        let merging = try await workspaceAndTarget()
        let head = try await merging.git("rev-parse", "HEAD")
        let merge = try stop(try await git.startMerge("main", in: merging.url))
        try await git.accept(.incoming, paths: ["a.txt"], of: merge, in: merging.url)
        try await git.abort(merge, in: merging.url)
        #expect(try await git.operationInProgress(in: merging.url) == nil)
        #expect(try await merging.git("rev-parse", "HEAD") == head)
        #expect(merging.read("a.txt") == "workspace\n")
        #expect(try await merging.git("status", "--porcelain").isEmpty)

        let rebasing = try await featureOverMain()
        let tip = try await rebasing.git("rev-parse", "feature")
        let rebase = try stop(try await git.startRebase(onto: "main", in: rebasing.url))
        try await git.accept(.branch, paths: ["a.txt"], of: rebase, in: rebasing.url)
        try await git.abort(rebase, in: rebasing.url)
        #expect(try await git.operationInProgress(in: rebasing.url) == nil)
        #expect(try await rebasing.git("rev-parse", "--abbrev-ref", "HEAD") == "feature")
        #expect(try await rebasing.git("rev-parse", "HEAD") == tip)
        #expect(try await rebasing.git("status", "--porcelain").isEmpty)
    }

    @Test("Rebase whose commits conflict one by one, though the branch as a whole merges cleanly, is a conflict")
    func rebaseMergeStopsOnCommit() async throws {
        let repo = try await TempRepository()
        try repo.write("shared.txt", "line\n")
        try await repo.commitAll("init")
        let worktree = repo.url.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        try await repo.git("worktree", "add", "--quiet", "-b", "worktree-ws-1", worktree.path(), "HEAD")
        try repo.write(".git/info/exclude", "/.worktrees/\n")
        try repo.write("shared.txt", "feature\n", in: worktree)
        try await repo.commitAll("feature", in: worktree)
        try repo.write("shared.txt", "main\n", in: worktree)
        try repo.write("more.txt", "more\n", in: worktree)
        let tip = try await repo.commitAll("as main has it", in: worktree)
        try repo.write("shared.txt", "main\n")
        let main = try await repo.commitAll("main")
        #expect(try await git.checkMerge("worktree-ws-1", into: "main", in: repo.url).isClean)

        let outcome = try await git.merge("worktree-ws-1", strategy: .rebase(branchWorktree: worktree), in: repo.url)
        #expect(outcome == .conflicted(paths: ["shared.txt"], withUncommittedChanges: false))
        #expect(try await git.operationInProgress(in: worktree) == nil)
        #expect(try await repo.git("rev-parse", "worktree-ws-1") == tip)
        #expect(try await repo.git("rev-parse", "main") == main)
        #expect(try await repo.git("status", "--porcelain", in: worktree).isEmpty)
    }
}
