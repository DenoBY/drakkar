import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient worktrees and branches", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitClientWorktreeTests {
    let git = TempRepository.client

    private func repositoryWithWorktree() async throws -> (TempRepository, URL) {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        let path = repo.sibling("ws-1")
        try await git.addWorktree(at: path, newBranch: "ws-1", base: "HEAD", in: repo.url)
        return (repo, path)
    }

    @Test("Removing a dirty worktree needs dirty force")
    func removeDirty() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        try repo.write("new.txt", "x", in: path)
        await #expect(throws: GitError.self) {
            try await git.removeWorktree(at: path, force: .none, in: repo.url)
        }
        try await git.removeWorktree(at: path, force: .dirty, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }

    @Test("Removing a locked worktree needs locked force or an unlock")
    func removeLocked() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        try await repo.git("worktree", "lock", path.path(percentEncoded: false))
        await #expect(throws: GitError.self) {
            try await git.removeWorktree(at: path, force: .dirty, in: repo.url)
        }
        try await git.removeWorktree(at: path, force: .locked, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)

        try await git.addWorktree(at: path, newBranch: "ws-2", base: "HEAD", in: repo.url)
        try await repo.git("worktree", "lock", path.path(percentEncoded: false))
        try await git.unlockWorktree(at: path, in: repo.url)
        try await git.removeWorktree(at: path, force: .none, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }

    @Test("A worktree is removed at the HEAD it was seen at, and stays once its HEAD moved")
    func removeAtHead() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        let seen = try #require(try await git.revision("HEAD", in: path))
        try repo.write("late.txt", "late", in: path)
        try await repo.commitAll("late work", in: path)
        do {
            try await git.removeWorktree(at: path, ifHeadIs: seen, in: repo.url)
            Issue.record("a worktree whose HEAD moved was removed")
        } catch GitError.headMoved {}
        #expect(try await git.worktrees(in: repo.url).count == 2)
        let moved = try #require(try await git.revision("HEAD", in: path))
        try await git.removeWorktree(at: path, ifHeadIs: moved, in: repo.url)
        #expect(try await git.worktrees(in: repo.url).count == 1)
    }

    @Test("The common directory is the main one from a linked worktree")
    func commonDir() async throws {
        let (repo, path) = try await repositoryWithWorktree()
        let expected = repo.url.appending(path: ".git").path(percentEncoded: false)
        func plain(_ url: URL) -> String { url.path(percentEncoded: false).trimmingCharacters(in: ["/"]) }
        #expect("/" + plain(try await git.commonDir(in: path)) == expected)
        #expect("/" + plain(try await git.commonDir(in: repo.url)) == expected)
    }

    @Test("Counts only commits that no other branch and no remote has, of one branch or several together")
    func uniqueCommits() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        try repo.write("b.txt", "b")
        try await repo.commitAll("one")
        try repo.write("c.txt", "c")
        try await repo.commitAll("two")
        #expect(try await git.uniqueCommits(branches: ["topic"], in: repo.url) == 2)

        // Another local branch holds the first commit only.
        try await git.createBranch("other", at: "topic~1", checkout: false, in: repo.url)
        #expect(try await git.uniqueCommits(branches: ["topic"], in: repo.url) == 1)
        // Counted together, the commit they share is theirs alone.
        #expect(try await git.uniqueCommits(branches: ["topic", "other"], in: repo.url) == 2)

        // Merged into main: nothing is unique any more.
        try await git.checkout("main", track: false, in: repo.url)
        try await repo.git("merge", "--ff-only", "--quiet", "topic")
        #expect(try await git.uniqueCommits(branches: ["topic"], in: repo.url) == 0)
    }

    @Test("A branch named with й keeps it composed in a repository that does not compose git's arguments")
    func branchComposedLetters() async throws {
        let repo = try await TempRepository()
        try await repo.git("config", "core.precomposeunicode", "false")
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("фича-й", at: nil, checkout: false, in: repo.url)
        let names = try await repo.git("for-each-ref", "--format=%(refname:short)", "refs/heads/")
        #expect(Array(names.utf8) == Array("main\nфича-й".utf8))
    }

    @Test("Commits that were pushed to a remote are not unique")
    func uniqueCommitsPushed() async throws {
        let remote = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await repo.git("remote", "add", "origin", remote.url.path(percentEncoded: false))
        try await git.createBranch("topic", at: nil, checkout: true, in: repo.url)
        try repo.write("b.txt", "b")
        try await repo.commitAll("one")
        #expect(try await git.uniqueCommits(branches: ["topic"], in: repo.url) == 1)
        #expect(try await git.remoteBranchExists("topic", remote: "origin", in: repo.url) == false)
        try await repo.git("push", "--quiet", "origin", "topic")
        #expect(try await git.remoteBranchExists("topic", remote: "origin", in: repo.url))
        #expect(try await git.uniqueCommits(branches: ["topic"], in: repo.url) == 0)
    }

    @Test("The working-copy tree holds a file edited in place as late as the index was written")
    func worktreeTreeOfRacyEdit() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\ntwo\n")
        try await repo.commitAll("init")
        try await repo.git("config", "core.trustctime", "false")
        let file = repo.url.appending(path: "a.txt")
        let filePath = file.path(percentEncoded: false)
        let index = try await git.gitPath("index", in: repo.url).path(percentEncoded: false)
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

        let staged = try await repo.git("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try await git.worktreeTree(in: repo.url) != staged)
    }

    @Test("The working-copy tree changes with any edit or new file, not with ignored ones; the index stays")
    func worktreeTree() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "build/\n")
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        let index = try await git.gitPath("index", in: repo.url)
        let indexBefore = FileManager.default.contents(atPath: index.path(percentEncoded: false))
        let objectsBefore = objectFiles(in: repo)

        let clean = try await git.worktreeTree(in: repo.url)
        #expect(clean.count == 40)
        #expect(try await git.worktreeTree(in: repo.url) == clean)
        try repo.write("build/out.o", "x")
        #expect(try await git.worktreeTree(in: repo.url) == clean)

        try repo.write("new.txt", "n")
        let added = try await git.worktreeTree(in: repo.url)
        #expect(added != clean)
        try repo.write("a.txt", "changed")
        #expect(try await git.worktreeTree(in: repo.url) != added)
        // The user's index, staging and object store are untouched.
        #expect(FileManager.default.contents(atPath: index.path(percentEncoded: false)) == indexBefore)
        #expect(objectFiles(in: repo) == objectsBefore)
        #expect(try await repo.git("status", "--porcelain").contains("?? new.txt"))

        // A linked worktree has an index of its own.
        let path = repo.sibling("ws-1")
        try await git.addWorktree(at: path, newBranch: "ws-1", base: "HEAD", in: repo.url)
        let linked = try await git.worktreeTree(in: path)
        try repo.write("b.txt", "b", in: path)
        #expect(try await git.worktreeTree(in: path) != linked)
        #expect(objectFiles(in: repo) == objectsBefore)
    }

    /// Every file under `.git/objects`, by relative path.
    private func objectFiles(in repo: TempRepository) -> Set<String> {
        let objects = repo.url.appending(path: ".git/objects").path(percentEncoded: false)
        var files: Set<String> = []
        let enumerator = FileManager.default.enumerator(atPath: objects)
        while let path = enumerator?.nextObject() as? String {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: objects + "/" + path, isDirectory: &isFolder), !isFolder.boolValue
            {
                files.insert(path)
            }
        }
        return files
    }

    @Test("Renames a branch and reports which branches exist")
    func rename() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        try await git.createBranch("old", at: nil, checkout: false, in: repo.url)
        #expect(try await git.branchExists("old", in: repo.url))
        try await git.renameBranch("old", to: "new", in: repo.url)
        #expect(try await git.branchExists("old", in: repo.url) == false)
        #expect(try await git.branchExists("new", in: repo.url))
    }
}
