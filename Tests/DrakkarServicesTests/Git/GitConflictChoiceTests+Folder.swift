import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// A file against a folder or a link of the same name, and what keeps a choice from acting on a conflict that
/// changed since it was read.
extension GitConflictChoiceTests {
    /// `main` has the file `config` (`main\n`), `branch` the folder `config/` with `y.txt`.
    private func fileOnMain(branch: String = "topic") async throws -> TempRepository {
        try await stopped(
            branch: branch,
            topic: { try $0.write("config/y.txt", "topic\n") },
            main: { try $0.write("config", "main\n") }
        )
    }

    @Test("A file against a folder moves the file aside; Keep file puts it back in the folder's place")
    func keepFileAgainstFolder() async throws {
        let repo = try await fileOnMain()
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("config~HEAD", git, repo)
        #expect(operation.unmergedPaths == ["config~HEAD"])
        #expect(operation.conflictKinds == ["config~HEAD": .fileAgainstFolder(name: "config", fileSide: .branch)])
        #expect(details.kind.choices == [.keepFile, .keepFolder])
        #expect(details.branch == .file(lines: 1, bytes: 5))
        #expect(details.incoming == .folder(files: 1))
        #expect(details.losses(choosing: .keepFile).isEmpty)
        #expect(details.losses(choosing: .keepFolder).isEmpty)

        try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        #expect(repo.read("config") == "main\n")
        #expect(!repo.exists("config~HEAD"))
        #expect(trashed(repo) == ["config"])
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:config") == "main")
        #expect(try await repo.git("ls-tree", "-r", "--name-only", "HEAD") == "config\nkeep.txt")
    }

    @Test("Keep folder moves the file set aside to the Trash and commits the folder")
    func keepFolderAgainstFile() async throws {
        let repo = try await fileOnMain(branch: "feature/pty")
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("config~HEAD", git, repo)
        try await git.resolve(details, choosing: .keepFolder, of: operation, in: repo.url)
        #expect(trashedText("config~HEAD", of: repo) == "main\n")
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "-r", "--name-only", "HEAD") == "config/y.txt\nkeep.txt")
    }

    @Test("A folder on the branch against an incoming file of a branch with a slash: the label reads feature_pty")
    func fileFromSlashedBranch() async throws {
        let repo = try await stopped(
            branch: "feature/pty",
            topic: { try $0.write("config", "topic\n") },
            main: { try $0.write("config/y.txt", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("config~feature_pty", git, repo)
        #expect(details.kind == .fileAgainstFolder(name: "config", fileSide: .incoming))
        #expect(details.branch == .folder(files: 1))
        #expect(try await git.accepting(.incoming, paths: operation.unmergedPaths, of: operation, in: repo.url).isEmpty)
        #expect(repo.read("config") == "topic\n")
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "-r", "--name-only", "HEAD") == "config\nkeep.txt")
    }

    @Test("A file that was in the base, changed on one side and a folder on the other, is the same conflict")
    func fileFromBase() async throws {
        let repo = try await stopped(
            base: { try $0.write("config", "base\n") },
            topic: { repo in
                try FileManager.default.removeItem(at: repo.url.appending(path: "config"))
                try repo.write("config/y.txt", "topic\n")
            },
            main: { try $0.write("config", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("config~HEAD", git, repo)
        #expect(try await git.status(in: repo.url).unmerged.map(\.code) == ["UD"])
        #expect(details.kind == .fileAgainstFolder(name: "config", fileSide: .branch))
        try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:config") == "main")
        #expect(try await repo.git("ls-tree", "-r", "--name-only", "HEAD") == "config\nkeep.txt")
    }

    @Test("A rebase moves the file aside under its commit's name; Keep file resolves it and the rebase goes on")
    func fileAgainstFolderInRebase() async throws {
        let repo = try await TempRepository()
        try repo.write("keep.txt", "keep\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("config", "feature\n")
        try await repo.commitAll("add ~ file")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("config/y.txt", "main\n")
        try await repo.commitAll("main")
        try await repo.git("switch", "--quiet", "feature")
        await #expect(throws: GitError.self) { try await repo.git("rebase", "--quiet", "main") }

        let git = client(trashingNextTo: repo)
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        let path = try #require(operation.unmergedPaths.first)
        #expect(path.hasPrefix("config~") && path.hasSuffix("(add ~ file)"))
        #expect(operation.conflictKinds == [path: .fileAgainstFolder(name: "config", fileSide: .branch)])
        let details = try #require(try await git.conflictDetails(path, of: operation, in: repo.url))
        #expect(details.branch == .file(lines: 1, bytes: 8))
        try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        try await finish(git, repo)
        #expect(try await repo.git("show", "feature:config") == "feature")
        #expect(try await repo.git("ls-tree", "-r", "--name-only", "feature") == "config\nkeep.txt")
    }

    @Test(
        "Keep file names what the folder loses: edited tracked files, untracked and ignored ones; all go to the Trash"
    )
    func keepFileLosesFolderWork() async throws {
        let repo = try await stopped(
            base: { try $0.write(".gitignore", "*.log\n") },
            topic: { try $0.write("config/y.txt", "topic\n") },
            main: { try $0.write("config", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        try repo.write("config/y.txt", "edited\n")
        try repo.write("config/new.txt", "new\n")
        try repo.write("config/cache.log", "cache\n")
        let (operation, details) = try await details("config~HEAD", git, repo)
        #expect(details.losses(choosing: .keepFile) == ["config/cache.log", "config/new.txt", "config/y.txt"])
        #expect(details.losses(choosing: .keepFolder).isEmpty)
        try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        let folder = repo.sibling("Trash").appending(path: "config")
        #expect(repo.read("y.txt", in: folder) == "edited\n")
        #expect(repo.read("new.txt", in: folder) == "new\n")
        #expect(repo.read("cache.log", in: folder) == "cache\n")
        #expect(repo.read("config") == "main\n")
    }

    @Test("Keep file refuses a folder that holds a repository of its own and touches nothing; Keep folder still works")
    func keepFileRefusesRepository() async throws {
        let repo = try await fileOnMain()
        let git = client(trashingNextTo: repo)
        let nested = repo.url.appending(path: "config/nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try await repo.git("init", "--quiet", in: nested)
        try repo.write("n.txt", "n\n", in: nested)
        let (operation, details) = try await details("config~HEAD", git, repo)
        #expect(details.onDisk.folderRepositories == ["config/nested/"])
        await #expect(throws: GitError.holdsRepository(folder: "config")) {
            try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        }
        #expect(repo.read("n.txt", in: nested) == "n\n")
        #expect(repo.read("config~HEAD") == "main\n")
        #expect(trashed(repo).isEmpty)
        #expect(try #require(try await git.operationInProgress(in: repo.url)).unmergedPaths == ["config~HEAD"])

        try await git.resolve(details, choosing: .keepFolder, of: operation, in: repo.url)
        try await finish(git, repo)
        #expect(repo.read("n.txt", in: nested) == "n\n")
    }

    /// `main` replaces the file `l` with a link to `a.txt`, `topic` changes the file.
    private func linkOnMain() async throws -> TempRepository {
        try await stopped(
            base: { repo in
                try repo.write("a.txt", "a\n")
                try repo.write("l", "base\n")
            },
            topic: { try $0.write("l", "topic\n") },
            main: { try link("l", to: "a.txt", in: $0) }
        )
    }

    @Test("A file against a link is one conflict of two paths; Keep link takes both out")
    func keepLinkAgainstFile() async throws {
        let repo = try await linkOnMain()
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("l~topic", git, repo)
        let kind = ConflictKind.fileAgainstLink(name: "l", fileSide: .incoming)
        #expect(operation.conflictKinds == ["l": kind, "l~topic": kind])
        #expect(Set(details.paths) == ["l", "l~topic"])
        #expect(details.kind.choices == [.keepFile, .keepLink])
        #expect(details.branch == .link(target: "a.txt"))
        #expect(details.incoming == .file(lines: 1, bytes: 6))
        try await git.resolve(details, choosing: .keepLink, of: operation, in: repo.url)
        #expect(try linkTarget("l", in: repo) == "a.txt")
        #expect(trashedText("l~topic", of: repo) == "topic\n")
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "HEAD", "l").hasPrefix("120000"))
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "a.txt\nkeep.txt\nl")
    }

    @Test("Keep file against a link moves the link to the Trash and the file to its name")
    func keepFileAgainstLink() async throws {
        let repo = try await linkOnMain()
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("l", git, repo)
        #expect(Set(details.paths) == ["l", "l~topic"])
        try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        #expect(repo.read("l") == "topic\n")
        #expect(!repo.exists("l~topic"))
        #expect(trashed(repo) == ["l"])
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:l") == "topic")
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "a.txt\nkeep.txt\nl")
    }

    @Test("Accepting a side over both paths of a file against a link resolves the pair once")
    func acceptPair() async throws {
        let repo = try await linkOnMain()
        let git = client(trashingNextTo: repo)
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        try await git.accepting(.incoming, paths: ["l", "l~topic"], of: operation, in: repo.url)
        #expect(repo.read("l") == "topic\n")
        try await finish(git, repo)
    }

    @Test("A choice refuses a conflict whose file changed since it was read, and touches nothing")
    func refusesChangedDisk() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try await $0.git("rm", "--quiet", "a.txt") },
            main: { try $0.write("a.txt", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("a.txt", git, repo)
        try repo.write("a.txt", "the agent's edit\n")
        await #expect(throws: GitError.changedOnDisk(path: "a.txt")) {
            try await git.resolve(details, choosing: .delete, of: operation, in: repo.url)
        }
        #expect(repo.read("a.txt") == "the agent's edit\n")
        #expect(trashed(repo).isEmpty)
        #expect(try #require(try await git.operationInProgress(in: repo.url)).unmergedPaths == ["a.txt"])

        var other = operation
        other.incomingCommit = "0000000000000000000000000000000000000000"
        await #expect(throws: GitError.operationChanged(isMerge: true)) {
            try await git.resolve(details, choosing: .keep, of: other, in: repo.url)
        }
        await #expect(throws: GitError.operationChanged(isMerge: true)) {
            try await git.conflictDetails("a.txt", of: other, in: repo.url)
        }
    }

    @Test("A choice refuses a conflict resolved meanwhile, as by git add in a terminal")
    func refusesResolvedMeanwhile() async throws {
        let repo = try await fileOnMain()
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("config~HEAD", git, repo)
        try await repo.git("rm", "--quiet", "--cached", "config~HEAD")
        await #expect(throws: GitError.changedOnDisk(path: "config~HEAD")) {
            try await git.resolve(details, choosing: .keepFile, of: operation, in: repo.url)
        }
        #expect(repo.exists("config/y.txt"))
        #expect(try await git.conflictDetails("config~HEAD", of: operation, in: repo.url) == nil)
    }
}
