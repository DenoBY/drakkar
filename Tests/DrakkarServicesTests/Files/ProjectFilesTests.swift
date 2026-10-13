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
        let written = try await files.write(
            Data("echo hi\n".utf8),
            to: script,
            ifUnchangedFrom: .bytes(Data("echo\n".utf8))
        )
        #expect(written == .written)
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
        #expect(SystemProjectFiles.pathspecs(folder: "a[1]*", mask: "*.md") == [#":(top,glob)a\[1\]\*/**/*.md"#])
    }

    @Test("A write refuses when the disk changed or the file is gone, and says what is there")
    func conditionalWrite() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "agent\n")
        let file = folder.url.appending(path: "a.txt")
        let refused = try await files.write(Data("mine\n".utf8), to: file, ifUnchangedFrom: .bytes(Data("base\n".utf8)))
        #expect(refused == .changed(.bytes(Data("agent\n".utf8))))
        #expect(folder.read("a.txt") == "agent\n")
        try FileManager.default.removeItem(at: file)
        #expect(try await files.snapshot(file) == .missing)
        let gone = try await files.write(Data("mine\n".utf8), to: file, ifUnchangedFrom: .bytes(Data("agent\n".utf8)))
        #expect(gone == .changed(.missing))
        #expect(!folder.exists("a.txt"))
    }

    @Test("Writing through a symlink replaces the target and keeps the link and the target's mode")
    func symlink() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("real/tool.sh", "echo\n")
        let target = folder.url.appending(path: "real/tool.sh")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: target.path(percentEncoded: false)
        )
        let link = folder.url.appending(path: "tool.sh")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let outcome = try await files.write(
            Data("echo hi\n".utf8),
            to: link,
            ifUnchangedFrom: .bytes(Data("echo\n".utf8))
        )
        #expect(outcome == .written)
        let linkType = try FileManager.default.attributesOfItem(atPath: link.path(percentEncoded: false))[.type]
        #expect(linkType as? FileAttributeType == .typeSymbolicLink)
        #expect(folder.read("real/tool.sh") == "echo hi\n")
        let mode = try FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))[
            .posixPermissions
        ]
        #expect(mode as? Int == 0o755)
    }

    @Test("A broken symlink is written through to its target, never replaced by a file")
    func brokenSymlink() async throws {
        let folder = try await TempRepository(initialise: false)
        try FileManager.default.createDirectory(
            at: folder.url.appending(path: "real"),
            withIntermediateDirectories: true
        )
        let link = folder.url.appending(path: "config.txt")
        try FileManager.default.createSymbolicLink(
            atPath: link.path(percentEncoded: false),
            withDestinationPath: "real/config.txt"
        )
        #expect(try await files.snapshot(link) == .missing)
        let outcome = try await files.write(Data("mine\n".utf8), to: link, ifUnchangedFrom: .missing)
        #expect(outcome == .written)
        let type = try FileManager.default.attributesOfItem(atPath: link.path(percentEncoded: false))[.type]
        #expect(type as? FileAttributeType == .typeSymbolicLink)
        #expect(folder.read("real/config.txt") == "mine\n")

        // A link into a folder that does not exist fails instead of turning into a file.
        let dangling = folder.url.appending(path: "gone.txt")
        try FileManager.default.createSymbolicLink(
            atPath: dangling.path(percentEncoded: false),
            withDestinationPath: "nowhere/gone.txt"
        )
        await #expect(throws: ProjectFilesError.self) {
            _ = try await files.write(Data("x".utf8), to: dangling, ifUnchangedFrom: .missing)
        }
        let danglingType = try FileManager.default.attributesOfItem(atPath: dangling.path(percentEncoded: false))[.type]
        #expect(danglingType as? FileAttributeType == .typeSymbolicLink)
    }

    @Test("A write into a read-only folder fails with a short reason for the banner")
    func failedWriteReason() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("locked/a.txt", "base\n")
        let locked = folder.url.appending(path: "locked").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let file = folder.url.appending(path: "locked/a.txt")
        await #expect(throws: ProjectFilesError.failed("permission denied")) {
            _ = try await files.write(Data("mine\n".utf8), to: file, ifUnchangedFrom: .bytes(Data("base\n".utf8)))
        }
        #expect(SystemProjectFiles.writeFailure(CocoaError(.fileWriteOutOfSpace)) == "the disk is full")
        #expect(SystemProjectFiles.writeFailure(POSIXError(.EROFS)) == "the disk is read-only")
    }

    @Test("Find in files stops reading at the line limit")
    func searchLimit() async throws {
        let repository = try await TempRepository()
        try repository.write("many.txt", String(repeating: "hit\n", count: 500))
        let lines = try await files.search(
            TextSearchRequest(pattern: "hit"),
            in: repository.url,
            isRepository: true,
            limit: 20
        )
        #expect(lines.count == 20)
        #expect(lines.allSatisfy { $0.text == "hit" })
    }
}
