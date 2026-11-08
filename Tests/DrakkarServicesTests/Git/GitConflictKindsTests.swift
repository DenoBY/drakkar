import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("CLIGitClient conflicts no edit resolves", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitConflictKindsTests {
    let git = TempRepository.client

    /// A repository where `main` and `topic` change it apart after `base`; the merge of `topic` stops.
    private func stopped(
        base: (TempRepository) async throws -> Void,
        topic: (TempRepository) async throws -> Void,
        main: (TempRepository) async throws -> Void
    ) async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("keep.txt", "keep\n")
        try await base(repo)
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try await topic(repo)
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try await main(repo)
        try await repo.commitAll("main")
        await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
        return repo
    }

    @Test("A file one side deleted stays conflicted until git rm, and Continue then keeps the deletion")
    func modifyDelete() async throws {
        let repo = try await stopped(
            base: { try $0.write("a.txt", "base\n") },
            topic: { try await $0.git("rm", "--quiet", "a.txt") },
            main: { try $0.write("a.txt", "main\n") }
        )
        // The file is on disk with main's text and no markers: still not resolved.
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.conflictedPaths == ["a.txt"])
        #expect(operation.terminalPaths == ["a.txt"])
        await #expect(throws: GitError.unresolvedConflicts(paths: ["a.txt"])) {
            try await git.continueOperation(operation, in: repo.url)
        }

        try await repo.git("rm", "--quiet", "a.txt")
        let resolved = try #require(try await git.operationInProgress(in: repo.url))
        #expect(resolved.unmergedPaths.isEmpty)
        #expect(try await git.continueOperation(resolved, in: repo.url) == nil)
        #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "keep.txt")
    }

    @Test("A binary file both sides changed stays conflicted: it has no markers to remove")
    func binary() async throws {
        let repo = try await stopped(
            base: { try $0.write("logo.bin", "base\u{0}\u{1}\n") },
            topic: { try $0.write("logo.bin", "topic\u{0}\u{2}\n") },
            main: { try $0.write("logo.bin", "main\u{0}\u{3}\n") }
        )
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.conflictedPaths == ["logo.bin"])
        #expect(operation.terminalPaths == ["logo.bin"])
        await #expect(throws: GitError.unresolvedConflicts(paths: ["logo.bin"])) {
            try await git.continueOperation(operation, in: repo.url)
        }
        #expect(try await git.status(in: repo.url).unmerged.map(\.path) == ["logo.bin"])
    }

    @Test("A file against a folder of the same name stays conflicted")
    func fileAgainstFolder() async throws {
        let repo = try await stopped(
            base: { _ in },
            topic: { try $0.write("x/y.txt", "topic\n") },
            main: { try $0.write("x", "main\n") }
        )
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(!operation.unmergedPaths.isEmpty)
        #expect(operation.conflictedPaths == operation.unmergedPaths)
        #expect(operation.terminalPaths == operation.unmergedPaths)
    }

    @Test("A text file .gitattributes merges as binary has no markers yet stays conflicted")
    func binaryByAttributes() async throws {
        let repo = try await stopped(
            base: { repo in
                try repo.write(".gitattributes", "*.txt binary\n")
                try repo.write("a.txt", "base\n")
            },
            topic: { try $0.write("a.txt", "topic\n") },
            main: { try $0.write("a.txt", "main\n") }
        )
        #expect(repo.read("a.txt") == "main\n")
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.conflictedPaths == ["a.txt"])
        #expect(operation.terminalPaths == ["a.txt"])
        await #expect(throws: GitError.unresolvedConflicts(paths: ["a.txt"])) {
            try await git.continueOperation(operation, in: repo.url)
        }
    }

    @Test("A file over the commit's scan limit is still read for markers to its end")
    func bigFileWithMarkers() async throws {
        let filler = String(repeating: "line of a big file\n", count: CLIGitClient.markerScanLimit / 19 + 1000)
        let repo = try await stopped(
            base: { try $0.write("big.txt", "base\n" + filler) },
            topic: { try $0.write("big.txt", filler + "topic\n") },
            main: { try $0.write("big.txt", filler + "main\n") }
        )
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.conflictedPaths == ["big.txt"])
        #expect(operation.terminalPaths.isEmpty)
        await #expect(throws: GitError.unresolvedConflicts(paths: ["big.txt"])) {
            try await git.continueOperation(operation, in: repo.url)
        }

        try repo.write("big.txt", filler + "both\n")
        #expect(try await git.operationInProgress(in: repo.url)?.conflictedPaths == [])
    }

    @Test("A submodule both sides moved stays conflicted")
    func submodule() async throws {
        let library = try await TempRepository()
        try library.write("lib.txt", "1\n")
        try await library.commitAll("one")
        try await library.git("switch", "--quiet", "-c", "two")
        try library.write("lib.txt", "2\n")
        let two = try await library.commitAll("two")
        try await library.git("switch", "--quiet", "-c", "three", "main")
        try library.write("lib.txt", "3\n")
        let three = try await library.commitAll("three")
        // The submodule starts where the library's HEAD is: at `one`.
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
        let operation = try #require(try await git.operationInProgress(in: repo.url))
        #expect(operation.conflictedPaths.contains("lib"))
        #expect(operation.terminalPaths.contains("lib"))
    }

    @Test("Commit's marker check does not follow a link, nor read a device")
    func linkNotFollowed() async throws {
        let repo = try await TempRepository()
        try FileManager.default.createSymbolicLink(
            atPath: repo.url.appending(path: "zero").path(percentEncoded: false),
            withDestinationPath: "/dev/zero"
        )
        try repo.write("marked.txt", "<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> topic\n")
        try FileManager.default.createSymbolicLink(
            atPath: repo.url.appending(path: "link.txt").path(percentEncoded: false),
            withDestinationPath: "marked.txt"
        )
        #expect(
            CLIGitClient.markedPaths(["zero", "link.txt", "marked.txt", "gone.txt"], in: repo.url) == ["marked.txt"]
        )
    }
}
