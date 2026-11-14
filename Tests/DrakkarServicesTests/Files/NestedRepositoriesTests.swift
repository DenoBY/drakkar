import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Nested repositories", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct NestedRepositoriesTests {
    @Test("A folder without git lists the repositories on its first level by name, not plain folders or deeper ones")
    func plainFolderOfRepositories() async throws {
        let folder = try await TempRepository(initialise: false)
        for name in ["web", "api", "infra"] {
            try await TempRepository.git(
                ["init", "--quiet", folder.url.appending(path: name).path(percentEncoded: false)],
                in: folder.url
            )
        }
        try folder.write("notes/todo.md", "x\n")
        try folder.write("README.md", "x\n")
        try await TempRepository.git(["init", "--quiet", "tools/deep"], in: folder.url)
        let found = HostFileProbe.byName(NestedRepositories.firstLevel(in: folder.url))
        #expect(found.map(\.lastPathComponent) == ["api", "infra", "web"])
        let probe = HostFileProbe {
            DiskFiles.kind(of: $0)
        } nestedRepositories: {
            NestedRepositories.firstLevel(in: $0)
        }
        #expect(await probe.nestedRepositories(in: folder.url) == found)
    }

    @Test("A repository lists a repository inside it that its .gitignore leaves out")
    func ignoredRepositoryInsideRepository() async throws {
        let root = try await TempRepository()
        try root.write(".gitignore", "vendor-lib/\n")
        try await root.commitAll("Initial")
        try await root.git("init", "--quiet", "vendor-lib")
        #expect(NestedRepositories.firstLevel(in: root.url).map(\.lastPathComponent) == ["vendor-lib"])
    }

    @Test("A submodule and a linked worktree are not repositories of the folder")
    func submoduleAndWorktree() async throws {
        let library = try await TempRepository()
        try library.write("lib.txt", "x\n")
        try await library.commitAll("Initial")
        let root = try await TempRepository()
        try root.write("a.txt", "x\n")
        try await root.commitAll("Initial")
        try await root.git(
            "-c",
            "protocol.file.allow=always",
            "submodule",
            "add",
            "--quiet",
            library.url.path(percentEncoded: false),
            "lib"
        )
        try await root.git("worktree", "add", "--quiet", "-b", "side", "side")
        #expect(root.exists("lib/.git"))
        #expect(root.exists("side/.git"))
        #expect(NestedRepositories.firstLevel(in: root.url).isEmpty)
    }

    @Test("A plain folder holds no repository; a link to a repository is not one")
    func plainFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("src/main.c", "x\n")
        let elsewhere = try await TempRepository()
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "linked"),
            withDestinationURL: elsewhere.url
        )
        #expect(NestedRepositories.firstLevel(in: folder.url).isEmpty)
        #expect(NestedRepositories.holdsRepository(folder.url.appending(path: "linked")))
        #expect(!NestedRepositories.holdsRepository(folder.url.appending(path: "src")))
    }
}
