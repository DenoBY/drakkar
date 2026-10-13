import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("ProjectFiles", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct ProjectFilesTests {
    let files = SystemProjectFiles(runner: TempRepository.runner)

    @Test("A repository lists tracked and new files; ignored folders come as one entry")
    func listing() async throws {
        let repository = try await TempRepository()
        try repository.write(".gitignore", ".venv/\n*.log\n")
        try repository.write("daemon/conn.py", "x = 1\n")
        try await repository.commitAll("Initial")
        try repository.write("scratch.py", "print()\n")
        try repository.write(".venv/pyvenv.cfg", "home\n")
        try repository.write("build.log", "log\n")
        let listing = try await files.list(in: repository.url, isRepository: true)
        #expect(listing.files == [".gitignore", "daemon/conn.py", "scratch.py"])
        #expect(Set(listing.ignored) == [".venv/", "build.log"])
    }

    @Test("A plain folder is walked; noise folders are not entered")
    func plainFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "a\n")
        try folder.write("node_modules/x/index.js", "x\n")
        let listing = try await files.list(in: folder.url, isRepository: false)
        #expect(listing.files == ["a.txt"])
        #expect(listing.ignored == ["node_modules/"])
    }

    @Test("git grep finds lines in tracked and new files, within a folder and a mask")
    func search() async throws {
        let repository = try await TempRepository()
        try repository.write("daemon/conn.py", "def reconnect():\n    pass\n")
        try repository.write("docs/plan.md", "Reconnect after drops\n")
        try await repository.commitAll("Initial")
        try repository.write("daemon/new.py", "reconnect()\n")
        let all = try await files.search(
            TextSearchRequest(pattern: "reconnect"),
            in: repository.url,
            isRepository: true,
            limit: 100
        )
        #expect(all.map(\.path) == ["daemon/conn.py", "daemon/new.py", "docs/plan.md"])
        let narrowed = try await files.search(
            TextSearchRequest(pattern: "reconnect", matchCase: true, folder: "daemon", mask: "*.py"),
            in: repository.url,
            isRepository: true,
            limit: 100
        )
        #expect(narrowed.map(\.line) == [1, 1])
        let none = try await files.search(
            TextSearchRequest(pattern: "nothing"),
            in: repository.url,
            isRepository: true,
            limit: 10
        )
        #expect(none.isEmpty)
    }

    @Test("Writing keeps the file's permissions; create refuses an existing file; trash removes it")
    func writing() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("run.sh", "echo\n")
        let script = folder.url.appending(path: "run.sh")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        try await files.write(Data("echo hi\n".utf8), to: script)
        let mode = try FileManager.default.attributesOfItem(atPath: script.path(percentEncoded: false))[
            .posixPermissions
        ]
        #expect(mode as? Int == 0o755)
        #expect(folder.read("run.sh") == "echo hi\n")
        await #expect(throws: ProjectFilesError.alreadyExists("run.sh")) { try await files.createFile(script) }
        try await files.createFile(folder.url.appending(path: "new/empty.txt"))
        #expect(folder.exists("new/empty.txt"))
        try await files.move(script, to: folder.url.appending(path: "start.sh"))
        #expect(folder.exists("start.sh") && !folder.exists("run.sh"))
    }

    @Test("Pathspecs for a folder and a mask")
    func pathspecs() {
        #expect(SystemProjectFiles.pathspecs(folder: nil, mask: nil).isEmpty)
        #expect(SystemProjectFiles.pathspecs(folder: "daemon/", mask: nil) == [":(top,literal)daemon"])
        #expect(SystemProjectFiles.pathspecs(folder: nil, mask: "*.py") == [":(top,glob)**/*.py"])
        #expect(SystemProjectFiles.pathspecs(folder: "a b", mask: "*.md") == [":(top,glob)a b/**/*.md"])
    }
}
