import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// Conflicts no edit resolves, resolved by a choice: what each kind reads as, what each choice leaves in the work
/// tree, the index and the commit, and what goes to the Trash.
@Suite(
    "CLIGitClient choices for conflicts no edit resolves",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct GitConflictChoiceTests {
    /// A repository where `main` and `branch` change it apart after `base`; the merge of `branch` into `main`
    /// stops.
    func stopped(
        branch: String = "topic",
        base: (TempRepository) async throws -> Void = { _ in },
        topic: (TempRepository) async throws -> Void,
        main: (TempRepository) async throws -> Void
    ) async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("keep.txt", "keep\n")
        try await base(repo)
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", branch)
        try await topic(repo)
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try await main(repo)
        try await repo.commitAll("main")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", branch) }
        return repo
    }

    /// A client whose Trash is the folder `Trash` next to `repo`, never the user's.
    func client(trashingNextTo repo: TempRepository) -> CLIGitClient {
        repo.trashingClient
    }

    /// The names of what went to the Trash of ``client(trashingNextTo:)``.
    func trashed(_ repo: TempRepository) -> [String] {
        let bin = repo.sibling("Trash").path(percentEncoded: false)
        return ((try? FileManager.default.contentsOfDirectory(atPath: bin)) ?? []).sorted()
    }

    /// The text of `name` in the Trash of ``client(trashingNextTo:)``.
    func trashedText(_ name: String, of repo: TempRepository) -> String? {
        repo.read(name, in: repo.sibling("Trash"))
    }

    func link(_ path: String, to target: String, in repo: TempRepository) throws {
        let file = repo.url.appending(path: path).path(percentEncoded: false)
        try? FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
    }

    func linkTarget(_ path: String, in repo: TempRepository) throws -> String {
        try FileManager.default.destinationOfSymbolicLink(
            atPath: repo.url.appending(path: path).path(percentEncoded: false)
        )
    }

    /// The stop in progress, its conflict at `path` read.
    func details(_ path: String, _ git: CLIGitClient, _ repo: TempRepository) async throws -> (
        GitOperation, ConflictDetails
    ) {
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        return (operation, try #require(try await git.conflictDetails(path, of: operation, in: repo.url)))
    }

    /// Commits the merge once nothing is left to resolve.
    func finish(_ git: CLIGitClient, _ repo: TempRepository) async throws {
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.unmergedPaths.isEmpty)
        #expect(try await git.continueOperation(operation, in: repo.url) == nil)
    }

    @Test("Keep takes a file the other side deleted as the disk holds it, an edit since the stop included")
    func keepDeleted() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try await $0.git("rm", "--quiet", "a.txt") },
            main: { try $0.write("a.txt", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        try repo.write("a.txt", "main\nedited\n")
        let (operation, details) = try await details("a.txt", git, repo)
        #expect(operation.conflictKinds == ["a.txt": .deletedOnOneSide(.incoming)])
        #expect(details.kind.choices == [.keep, .delete])
        #expect(details.branch == .changed(added: 1, removed: 1))
        #expect(details.incoming == .deleted)
        #expect(details.losses(choosing: .keep).isEmpty)
        #expect(details.losses(choosing: .delete) == ["a.txt"])

        #expect(try await git.resolve(details, choosing: .keep, of: operation, in: repo.url) == .resolved)
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:a.txt") == "main\nedited")
        #expect(trashed(repo).isEmpty)
    }

    @Test("Keep checks out the kept side when the file is gone from disk too")
    func keepDeletedFromDisk() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try $0.write("a.txt", "topic\n") },
            main: { try await $0.git("rm", "--quiet", "a.txt") }
        )
        let git = client(trashingNextTo: repo)
        try FileManager.default.removeItem(at: repo.url.appending(path: "a.txt"))
        let (operation, details) = try await details("a.txt", git, repo)
        #expect(details.kind == .deletedOnOneSide(.branch))
        try await git.resolve(details, choosing: .keep, of: operation, in: repo.url)
        #expect(repo.read("a.txt") == "topic\n")
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:a.txt") == "topic")
    }

    @Test("Delete moves the file to the Trash and leaves it out of the commit")
    func deleteDeleted() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try await $0.git("rm", "--quiet", "a.txt") },
            main: { try $0.write("a.txt", "main\n") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("a.txt", git, repo)
        #expect(details.losses(choosing: .delete).isEmpty)
        try await git.resolve(details, choosing: .delete, of: operation, in: repo.url)
        #expect(!repo.exists("a.txt"))
        #expect(trashedText("a.txt", of: repo) == "main\n")
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "keep.txt")
    }

    @Test("Delete runs git rm again when another git held index.lock for a moment")
    func deleteWhileIndexLocked() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try await $0.git("rm", "--quiet", "a.txt") },
            main: { try $0.write("a.txt", "main\n") }
        )
        let runner = IndexLockedAtFirstRemove()
        let bin = repo.sibling("Trash")
        let git = CLIGitClient(runner: runner) { item in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
        }
        let (operation, details) = try await details("a.txt", git, repo)
        try await git.resolve(details, choosing: .delete, of: operation, in: repo.url)
        #expect(runner.removes == 2)
        #expect(try await repo.git("ls-files", "--unmerged") == "")
        #expect(trashedText("a.txt", of: repo) == "main\n")
    }

    @Test("Renames apart leave the old name deleted on both and each new one deleted on the other side")
    func renamedApart() async throws {
        let repo = try await stopped(
            base: { try $0.write("r.txt", "base\n") },
            topic: { try await $0.git("mv", "r.txt", "t.txt") },
            main: { try await $0.git("mv", "r.txt", "m.txt") }
        )
        let git = client(trashingNextTo: repo)
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(
            operation.conflictKinds == [
                "r.txt": .deletedOnBoth, "m.txt": .deletedOnOneSide(.incoming), "t.txt": .deletedOnOneSide(.branch),
            ]
        )
        let both = try #require(try await git.conflictDetails("r.txt", of: operation, in: repo.url))
        #expect(both.kind.choices == [.delete])
        #expect(both.branch == .deleted && both.incoming == .deleted)
        try await git.resolve(both, choosing: .delete, of: operation, in: repo.url)
        // Accepting the branch's side keeps its new name and deletes the incoming one.
        #expect(try await git.accepting(.branch, paths: ["m.txt", "t.txt"], of: operation, in: repo.url).isEmpty)
        #expect(repo.exists("m.txt") && !repo.exists("t.txt"))
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "keep.txt\nm.txt")
    }

    @Test("A rename the other side deleted is deleted by that side at the new name; Keep keeps it")
    func renameAgainstDelete() async throws {
        let repo = try await stopped(
            base: { try $0.write("r.txt", "base\n") },
            topic: { try await $0.git("mv", "r.txt", "r2.txt") },
            main: { try await $0.git("rm", "--quiet", "r.txt") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("r2.txt", git, repo)
        #expect(operation.conflictKinds == ["r2.txt": .deletedOnOneSide(.branch)])
        #expect(details.incoming == .changed(added: 0, removed: 0))
        try await git.resolve(details, choosing: .keep, of: operation, in: repo.url)
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:r2.txt") == "base")
    }

    @Test("A binary file is kept whole, whatever .gitattributes says; Accept takes either side's bytes")
    func binaryAccepted() async throws {
        for side in ConflictSide.allCases {
            let repo = try await stopped(
                base: { repo in
                    try repo.write(".gitattributes", "*.png binary\n")
                    try repo.write("logo.png", "base\u{0}\u{1}\n")
                },
                topic: { try $0.write("logo.png", "topic\u{0}\u{2}\n") },
                main: { try $0.write("logo.png", "main\u{0}\u{3}\n") }
            )
            let git = client(trashingNextTo: repo)
            let (operation, details) = try await details("logo.png", git, repo)
            #expect(operation.conflictKinds == ["logo.png": .whole])
            #expect(details.branch == .whole(bytes: 7))
            #expect(details.incoming == .whole(bytes: 8))
            #expect(details.losses(choosing: .accept(side)).isEmpty)
            try await git.resolve(details, choosing: .accept(side), of: operation, in: repo.url)
            let expected = side == .branch ? "main\u{0}\u{3}\n" : "topic\u{0}\u{2}\n"
            #expect(repo.read("logo.png") == expected)
            try await finish(git, repo)
            #expect(try await repo.git("show", "HEAD:logo.png") + "\n" == expected)
            #expect(trashed(repo).isEmpty)
        }
    }

    @Test("Accept moves a file edited since the stop to the Trash before a side's version takes its place")
    func acceptOverEdit() async throws {
        let repo = try await stopped(
            base: { try $0.write("logo.bin", "base\u{0}\n") },
            topic: { try $0.write("logo.bin", "topic\u{0}\n") },
            main: { try $0.write("logo.bin", "main\u{0}\n") }
        )
        let git = client(trashingNextTo: repo)
        try repo.write("logo.bin", "edited\u{0}\n")
        let (operation, details) = try await details("logo.bin", git, repo)
        #expect(details.losses(choosing: .accept(.incoming)) == ["logo.bin"])
        try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url)
        #expect(repo.read("logo.bin") == "topic\u{0}\n")
        #expect(trashedText("logo.bin", of: repo) == "edited\u{0}\n")
    }

    @Test("A text file .gitattributes merges without markers is unmarked text, its sides changed lines")
    func unmarkedText() async throws {
        let repo = try await stopped(
            base: { repo in
                try repo.write(".gitattributes", "*.txt binary\n")
                try repo.write("a.txt", "base\n")
            },
            topic: { try $0.write("a.txt", "topic\n") },
            main: { try $0.write("a.txt", "main\nmore\n") }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("a.txt", git, repo)
        #expect(operation.conflictKinds == ["a.txt": .unmarkedText])
        #expect(details.branch == .changed(added: 2, removed: 1))
        #expect(details.incoming == .changed(added: 1, removed: 1))
        try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url)
        try await finish(git, repo)
        #expect(try await repo.git("show", "HEAD:a.txt") == "topic")
    }

    @Test("A link both sides changed: Accept takes a side's target, the link itself, never what it points to")
    func linkAccepted() async throws {
        let repo = try await stopped(
            base: { repo in
                try repo.write("a.txt", "a\n")
                try link("l", to: "a.txt", in: repo)
            },
            topic: { try link("l", to: "b.txt", in: $0) },
            main: { try link("l", to: "c.txt", in: $0) }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("l", git, repo)
        #expect(operation.conflictKinds == ["l": .link])
        #expect(details.branch == .link(target: "c.txt"))
        #expect(details.incoming == .link(target: "b.txt"))
        try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url)
        #expect(try linkTarget("l", in: repo) == "b.txt")
        try await finish(git, repo)
        #expect(try await repo.git("ls-tree", "HEAD", "l").hasPrefix("120000"))
    }

    @Test("A dangling link and a link to a device are read without following them; nothing is lost")
    func linkToNowhere() async throws {
        let repo = try await stopped(
            base: { repo in
                try repo.write("a.txt", "a\n")
                try link("l", to: "a.txt", in: repo)
            },
            topic: { try link("l", to: "/dev/zero", in: $0) },
            main: { try link("l", to: "missing.txt", in: $0) }
        )
        let git = client(trashingNextTo: repo)
        let (operation, details) = try await details("l", git, repo)
        #expect(details.kind == .link)
        #expect(details.incoming == .link(target: "/dev/zero"))
        #expect(details.onDisk.workTree["l"]?.mode == "120000")
        #expect(details.losses(choosing: .accept(.branch)).isEmpty)
        #expect(details.losses(choosing: .accept(.incoming)).isEmpty)
        try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url)
        #expect(try linkTarget("l", in: repo) == "/dev/zero")
        try await finish(git, repo)
        #expect(trashed(repo).isEmpty)
    }

    /// A merge stopped on a submodule, and the commits each side moved it to.
    struct SubmoduleStop {
        var repo: TempRepository
        /// The library the submodule clones; kept so that its folder outlives the test.
        var library: TempRepository
        var two: String
        var three: String
    }

    /// A library on `one` with branches `two` and `three`, and a repository whose merge stops on its submodule
    /// `lib`: `topic` moves it to `two`, `main` to `three`, where the folder stays.
    func submoduleStop() async throws -> SubmoduleStop {
        let library = try await TempRepository()
        try library.write("lib.txt", "1\n")
        try await library.commitAll("one")
        try await library.git("switch", "--quiet", "-c", "two")
        try library.write("lib.txt", "2\n")
        let two = try await library.commitAll("two")
        try await library.git("switch", "--quiet", "-c", "three", "main")
        try library.write("lib.txt", "3\n")
        let three = try await library.commitAll("three")
        try await library.git("switch", "--quiet", "main")
        let repo = try await stopped(
            base: { repo in
                try await TempRepository.git(
                    ["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library.url.path(), "lib"],
                    in: repo.url
                )
            },
            topic: { repo in try await repo.git("checkout", "--quiet", two, in: repo.url.appending(path: "lib")) },
            main: { repo in try await repo.git("checkout", "--quiet", three, in: repo.url.appending(path: "lib")) }
        )
        return SubmoduleStop(repo: repo, library: library, two: two, three: three)
    }

    @Test("A submodule takes the chosen commit in the index, and its clean folder moves there")
    func submoduleAccepted() async throws {
        let stop = try await submoduleStop()
        let (repo, two, three) = (stop.repo, stop.two, stop.three)
        let git = client(trashingNextTo: repo)
        let folder = repo.url.appending(path: "lib")
        let (operation, details) = try await details("lib", git, repo)
        #expect(operation.conflictKinds == ["lib": .submodule])
        #expect(details.branch == .commit(hash: three, subject: "three"))
        #expect(details.incoming == .commit(hash: two, subject: "two"))
        #expect(details.onDisk.submoduleHead == three)
        #expect(details.losses(choosing: .accept(.incoming)).isEmpty)

        #expect(try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url) == .resolved)
        #expect(try await repo.git("ls-files", "--stage", "lib").hasPrefix("160000 \(two) 0"))
        #expect(try await repo.git("rev-parse", "HEAD", in: folder) == two)
        try await finish(git, repo)
        #expect(try await repo.git("rev-parse", "HEAD:lib") == two)
    }

    @Test("A submodule with changes in its folder is resolved in the index alone, its folder left as it was")
    func submoduleWithChanges() async throws {
        let stop = try await submoduleStop()
        let (repo, two, three) = (stop.repo, stop.two, stop.three)
        let git = client(trashingNextTo: repo)
        let folder = repo.url.appending(path: "lib")
        try repo.write("lib.txt", "edited\n", in: folder)
        let (operation, details) = try await details("lib", git, repo)
        #expect(details.onDisk.submoduleChanged)
        let outcome = try await git.resolve(details, choosing: .accept(.incoming), of: operation, in: repo.url)
        #expect(outcome == .submoduleLeft(path: "lib", reason: .changed))
        #expect(try await repo.git("ls-files", "--stage", "lib").hasPrefix("160000 \(two) 0"))
        #expect(try await repo.git("rev-parse", "HEAD", in: folder) == three)
        #expect(repo.read("lib.txt", in: folder) == "edited\n")
    }

    @Test("A submodule whose folder has a commit of its own is resolved in the index alone, the commit kept")
    func submoduleWithOwnCommit() async throws {
        let stop = try await submoduleStop()
        let (repo, two) = (stop.repo, stop.two)
        let git = client(trashingNextTo: repo)
        let folder = repo.url.appending(path: "lib")
        try repo.write("lib.txt", "own\n", in: folder)
        let own = try await repo.commitAll("own", in: folder)
        let (operation, details) = try await details("lib", git, repo)
        let outcome = try await git.accepting(.incoming, paths: ["lib"], of: operation, in: repo.url)
        #expect(outcome == [.submoduleLeft(path: "lib", reason: .ownCommits)])
        #expect(details.onDisk.submoduleHead == own)
        #expect(try await repo.git("ls-files", "--stage", "lib").hasPrefix("160000 \(two) 0"))
        #expect(try await repo.git("rev-parse", "HEAD", in: folder) == own)
    }
}

/// Runs git as the tests do, but the first `git rm` finds `index.lock` held, as while Drakkar's own `git diff`
/// refreshes the index; the lock is gone once that run ends.
private final class IndexLockedAtFirstRemove: ProcessRunner {
    private let count = Mutex(0)

    /// The runs of `git rm` so far.
    var removes: Int { count.withLock { $0 } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        guard request.arguments.contains("rm") else { return try await TempRepository.runner.run(request) }
        let first = count.withLock { runs in
            runs += 1
            return runs == 1
        }
        guard first, let folder = request.currentDirectory else { return try await TempRepository.runner.run(request) }
        let lock = folder.appending(path: ".git/index.lock")
        FileManager.default.createFile(atPath: lock.path(percentEncoded: false), contents: nil)
        defer { try? FileManager.default.removeItem(at: lock) }
        return try await TempRepository.runner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        TempRepository.runner.stream(request)
    }
}
