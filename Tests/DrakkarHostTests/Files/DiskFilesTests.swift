import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite("ProjectFiles", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct ProjectFilesTests {
    let files = DiskFiles(runner: TempRepository.runner)

    @Test("A repository lists tracked and new files; ignored folders come as one entry")
    func listing() async throws {
        let repository = try await TempRepository()
        try repository.write(".gitignore", ".venv/\n*.log\n")
        try repository.write("daemon/conn.py", "x = 1\n")
        try await repository.commitAll("Initial")
        try repository.write("scratch.py", "print()\n")
        try repository.write(".venv/pyvenv.cfg", "home\n")
        try repository.write("build.log", "log\n")
        let listing = try await files.list(in: repository.url, isRepository: true, excluded: .standard)
        #expect(listing.files == [".gitignore", "daemon/conn.py", "scratch.py"])
        #expect(Set(listing.ignored) == [".venv/", "build.log"])
    }

    @Test("The size of a file is its bytes, its target's through a link; a missing file has none")
    func size() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "four")
        #expect(try await files.size(of: folder.url.appending(path: "a.txt")) == 4)
        #expect(try await files.size(of: folder.url.appending(path: "b.txt")) == nil)
        try folder.write("real/data.txt", "twelve bytes")
        let link = folder.url.appending(path: "data.txt")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: folder.url.appending(path: "real/data.txt")
        )
        #expect(try await files.size(of: link) == 12)
    }

    @Test("A folder's size counts what is under it, not what its links lead to; a missing folder has none")
    func folderSize() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("inner/big.txt", String(repeating: "x", count: 64 * 1024))
        let before = try #require(files.folderSize(of: folder.url))
        #expect(before >= 64 * 1024)
        try folder.write("outside/huge.txt", String(repeating: "y", count: 256 * 1024))
        let measured = folder.url.appending(path: "inner")
        try FileManager.default.createSymbolicLink(
            at: measured.appending(path: "link"),
            withDestinationURL: folder.url.appending(path: "outside")
        )
        let inner = try #require(files.folderSize(of: measured))
        #expect(inner >= 64 * 1024 && inner < 256 * 1024)
        #expect(files.folderSize(of: folder.url.appending(path: "none")) == nil)
    }

    @Test("The date of a file is its own, its target's through a link; a missing file has none")
    func modificationDate() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("real/data.txt", "x")
        let file = folder.url.appending(path: "real/data.txt")
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
        #expect(try await files.modificationDate(of: file) == date)
        #expect(try await files.modificationDate(of: folder.url.appending(path: "none.txt")) == nil)
        let link = folder.url.appending(path: "data.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try await files.modificationDate(of: link) == date)
    }

    @Test("A date moves on when the file is written")
    func modificationDateAfterWrite() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "one")
        let file = folder.url.appending(path: "a.txt")
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path(percentEncoded: false))
        let outcome = try await files.write(Data("two".utf8), to: file, ifUnchangedFrom: .bytes(Data("one".utf8)))
        #expect(outcome == .written)
        #expect(try #require(try await files.modificationDate(of: file)) > old)
    }

    @Test("A change of case only renames a file on disk, and keeps what it holds")
    func moveChangingCaseOfFile() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("conn.py", "x = 1\n")
        try await files.move(folder.url.appending(path: "conn.py"), to: folder.url.appending(path: "Conn.py"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(names.contains("Conn.py"))
        #expect(!names.contains("conn.py"))
        #expect(try String(contentsOf: folder.url.appending(path: "Conn.py"), encoding: .utf8) == "x = 1\n")
    }

    @Test("A change of case only renames a folder on disk, with what is inside")
    func moveChangingCaseOfFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("daemon/conn.py", "x = 1\n")
        try await files.move(folder.url.appending(path: "daemon"), to: folder.url.appending(path: "Daemon"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(names.contains("Daemon"))
        #expect(!names.contains("daemon"))
        #expect(
            try String(contentsOf: folder.url.appending(path: "Daemon/conn.py"), encoding: .utf8) == "x = 1\n"
        )
    }

    @Test("A destination taken by another file is refused and both stay")
    func moveOntoAnotherFile() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "a")
        try folder.write("b.txt", "b")
        await #expect(throws: ProjectFilesError.alreadyExists("b.txt")) {
            try await files.move(folder.url.appending(path: "a.txt"), to: folder.url.appending(path: "b.txt"))
        }
        #expect(try String(contentsOf: folder.url.appending(path: "a.txt"), encoding: .utf8) == "a")
        #expect(try String(contentsOf: folder.url.appending(path: "b.txt"), encoding: .utf8) == "b")
    }

    @Test("A plain folder is walked; excluded folders are not entered, whatever their case")
    func plainFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "a\n")
        try folder.write("node_modules/x/index.js", "x\n")
        try folder.write("Vendor/autoload.php", "x\n")
        try folder.write("ios/Pods/Lib/x.swift", "x\n")
        let listing = try await files.list(in: folder.url, isRepository: false, excluded: .standard)
        #expect(listing.files == ["a.txt"])
        #expect(listing.ignored == ["Vendor/", "ios/Pods/", "node_modules/"])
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

    @Test("A search for й finds it in a repository that does not compose git's arguments and outside git")
    func searchComposedLetters() async throws {
        let repository = try await TempRepository()
        try await repository.git("config", "core.precomposeunicode", "false")
        try repository.write("notes.md", "Это действие\n")
        let folder = try await TempRepository(initialise: false)
        try folder.write("notes.md", "Это действие\n")
        for (root, isRepository) in [(repository.url, true), (folder.url, false)] {
            for regex in [false, true] {
                let found = try await files.search(
                    TextSearchRequest(pattern: "действие", isRegex: regex),
                    in: root,
                    isRepository: isRepository,
                    limit: 10
                )
                #expect(found.map(\.path) == ["notes.md"], "repository: \(isRepository), regex: \(regex)")
            }
        }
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
        // A dangling link is invisible to a look at the path, so only an exclusive create refuses it.
        let link = folder.url.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(
            atPath: link.path(percentEncoded: false),
            withDestinationPath: "gone.txt"
        )
        await #expect(throws: ProjectFilesError.alreadyExists("link.txt")) { try await files.createFile(link) }
        #expect(!folder.exists("gone.txt"))
        try await files.move(script, to: folder.url.appending(path: "start.sh"))
        #expect(folder.exists("start.sh") && !folder.exists("run.sh"))
    }

    @Test("Pathspecs for a folder and a mask")
    func pathspecs() {
        #expect(DiskFiles.pathspecs(folder: nil, mask: nil).isEmpty)
        #expect(DiskFiles.pathspecs(folder: "daemon/", mask: nil) == [":(top,literal)daemon"])
        #expect(DiskFiles.pathspecs(folder: nil, mask: "*.py") == [":(top,glob)**/*.py"])
        #expect(DiskFiles.pathspecs(folder: "a b", mask: "*.md") == [":(top,glob)a b/**/*.md"])
        #expect(DiskFiles.pathspecs(folder: "a[1]*", mask: "*.md") == [#":(top,glob)a\[1\]\*/**/*.md"#])
    }

    @Test("A file past the limit is measured, not read, and a write never replaces it")
    func tooLarge() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("a.txt", "twelve bytes")
        let file = folder.url.appending(path: "a.txt")
        #expect(try await files.snapshot(file, readingAtMost: 4) == .tooLarge(bytes: 12))
        #expect(try await files.snapshot(file, readingAtMost: 12) == .bytes(Data("twelve bytes".utf8)))
        try folder.write("a.txt", String(repeating: "x", count: DiskSnapshot.largestRead + 1))
        let outcome = try await files.write(Data("mine\n".utf8), to: file, ifUnchangedFrom: .bytes(Data("x".utf8)))
        #expect(outcome == .changed(.tooLarge(bytes: DiskSnapshot.largestRead + 1)))
        let again = try await files.write(
            Data("mine\n".utf8),
            to: file,
            ifUnchangedFrom: .tooLarge(bytes: DiskSnapshot.largestRead + 1)
        )
        #expect(again == .changed(.tooLarge(bytes: DiskSnapshot.largestRead + 1)))
        #expect(folder.read("a.txt")?.count == DiskSnapshot.largestRead + 1)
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
        #expect(try await files.snapshot(file, readingAtMost: DiskSnapshot.largestRead) == .missing)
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
        #expect(try await files.snapshot(link, readingAtMost: DiskSnapshot.largestRead) == .missing)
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
        #expect(DiskFiles.writeFailure(CocoaError(.fileWriteOutOfSpace)) == "the disk is full")
        #expect(DiskFiles.writeFailure(POSIXError(.EROFS)) == "the disk is read-only")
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

    @Test("Lock files, minified files, maps and logs are searched only with Include excluded; no framework's folders")
    func searchLeavesGeneratedOut() async throws {
        let repository = try await TempRepository()
        let generated = [
            "composer.lock", "web/yarn.lock", "public/js/app.min.js", "public/js/app.js.map",
            "storage/logs/laravel.log", "debug.log",
        ]
        let kept = [
            "app/Export.php", "storage/app/notes.txt", "web/lockfile.md", "storage/framework/views/a.php",
            "bootstrap/cache/services.php", "public/build/assets/app.js",
        ]
        for path in generated + kept {
            try repository.write(path, "reconnect\n")
        }
        try await repository.commitAll("Initial")
        let plain = TextSearchRequest(pattern: "reconnect")
        var everything = plain
        everything.includesExcluded = true
        let found = try await files.search(plain, in: repository.url, isRepository: true, limit: 100)
        #expect(Set(found.map(\.path)) == Set(kept))
        let all = try await files.search(everything, in: repository.url, isRepository: true, limit: 100)
        #expect(Set(all.map(\.path)) == Set(generated + kept))
    }

    @Test("The project's own excluded folders are left out of both passes, a cancelled built-in is searched")
    func searchLeavesProjectsFoldersOut() async throws {
        let repository = try await TempRepository()
        try repository.write(".gitignore", "docker/data/\nstorage/app/\nvendor/\n")
        for path in ["app/a.php", "docker/data/ibdata", "storage/app/b.txt", "docs/notes/c.md", "vendor/x/d.php"] {
            try repository.write(path, "reconnect\n")
        }
        try await repository.commitAll("Initial")
        let excluded = ExcludedFolders(
            settings: ExcludedFolderSettings(),
            marked: ["docker/data", "docs/notes"],
            cancelled: ["/vendor"]
        )
        var visible = TextSearchRequest(pattern: "reconnect", excluded: excluded, pass: .visible)
        let first = try await files.search(visible, in: repository.url, isRepository: true, limit: 100)
        #expect(Set(first.map(\.path)) == ["app/a.php"])
        visible.pass = .ignored
        let second = try await files.search(visible, in: repository.url, isRepository: true, limit: 100)
        #expect(Set(second.map(\.path)) == ["storage/app/b.txt", "vendor/x/d.php"])
        let listing = try await files.list(in: repository.url, isRepository: false, excluded: excluded)
        #expect(listing.ignored.contains("docker/data/"))
        #expect(!listing.ignored.contains("vendor/"))
    }

    @Test("Cancelling a search ends its git at once: a keystroke does not wait for the search of the text before")
    func cancelledSearchEndsGit() async throws {
        let git = HangingGrep()
        let files = DiskFiles(runner: git)
        let search = Task {
            try await files.search(
                TextSearchRequest(pattern: "hit"),
                in: URL(filePath: "/tmp"),
                isRepository: true,
                limit: 20
            )
        }
        #expect(await eventually { git.state.withLock { $0.started } })
        search.cancel()
        await #expect(throws: CancellationError.self) { try await search.value }
        #expect(git.state.withLock { $0.ended })
    }

    @Test("A folder reads without .git and .DS_Store, in any order; links show their target and loops are found")
    func folderEntries() async throws {
        let folder = try await TempRepository()
        try folder.write("b.txt", "b\n")
        try folder.write(".DS_Store", "x")
        try folder.write("src/a.swift", "a\n")
        let manager = FileManager.default
        try manager.createSymbolicLink(
            atPath: folder.url.appending(path: "src/up").path(percentEncoded: false),
            withDestinationPath: ".."
        )
        try manager.createSymbolicLink(
            atPath: folder.url.appending(path: "shared").path(percentEncoded: false),
            withDestinationPath: "src"
        )
        let root = try await files.entries(of: folder.url)
        #expect(Set(root.map(\.name)) == ["b.txt", "shared", "src"])
        #expect(root.first { $0.name == "shared" } == FolderEntry(name: "shared", isFolder: true, link: "src"))
        let src = try await files.entries(of: folder.url.appending(path: "src"))
        #expect(src.first { $0.name == "up" } == FolderEntry(name: "up", isFolder: true, link: "..", isLoop: true))
        #expect(src.first { $0.name == "a.swift" }?.isFolder == false)
    }

    @Test("A folder says whether it holds anything to show; .DS_Store alone does not count, an unreadable one does")
    func folderHasEntries() async throws {
        let folder = try await TempRepository(initialise: false)
        let manager = FileManager.default
        try manager.createDirectory(at: folder.url.appending(path: "empty"), withIntermediateDirectories: true)
        try folder.write("store/.DS_Store", "x")
        try folder.write("full/a.txt", "a\n")
        try folder.write("private/a.txt", "a\n")
        try manager.createSymbolicLink(
            atPath: folder.url.appending(path: "nothing").path(percentEncoded: false),
            withDestinationPath: "empty"
        )
        let path = folder.url.appending(path: "private").path(percentEncoded: false)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        let root = try await files.entries(of: folder.url)
        let holding = Dictionary(uniqueKeysWithValues: root.map { ($0.name, $0.hasEntries) })
        #expect(holding == ["empty": false, "full": true, "nothing": false, "private": true, "store": false])
    }

    @Test("A folder without permission fails to read")
    func unreadableFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("private/a.txt", "a\n")
        let path = folder.url.appending(path: "private").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        await #expect(throws: ProjectFilesError.permissionDenied(path)) {
            try await files.entries(of: folder.url.appending(path: "private"))
        }
    }

    @Test("A folder that does not exist reads as not found")
    func missingFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        let missing = folder.url.appending(path: "projects/drakkar")
        await #expect(throws: ProjectFilesError.notFound(missing.path(percentEncoded: false))) {
            try await files.entries(of: missing)
        }
    }

    @Test("Ignored files are listed from disk up to the limit, without .git or .DS_Store")
    func ignoredFiles() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".venv/lib/a.py", "a\n")
        try folder.write(".venv/lib/b.py", "b\n")
        try folder.write(".venv/.DS_Store", "x")
        try folder.write(".env", "KEY=1\n")
        let entries = [".venv/", ".env"]
        let all = try await files.ignoredFiles(entries, in: folder.url, limit: 10, excluded: nil)
        #expect(Set(all) == [".venv/lib/a.py", ".venv/lib/b.py", ".env"])
        let capped = try await files.ignoredFiles(entries, in: folder.url, limit: 1, excluded: nil)
        #expect(capped.count == 1)
    }

    @Test("Ignored files near the root are listed before the limit runs out in a deep folder")
    func ignoredShallowFirst() async throws {
        let folder = try await TempRepository(initialise: false)
        for index in 1...3 { try folder.write(".build/a/b/\(index).o", "o") }
        try folder.write(".claude/notes.md", "n\n")
        let entries = [".build/", ".claude/"]
        let capped = try await files.ignoredFiles(entries, in: folder.url, limit: 2, excluded: nil)
        #expect(capped == [".claude/notes.md", ".build/a/b/1.o"])
    }

    @Test("Ignored files skip excluded folders, inside ignored ones too, unless asked for them")
    func ignoredSkipsExcluded() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write("tmp/node_modules/x.js", "x\n")
        try folder.write("tmp/a.txt", "a\n")
        try folder.write("Vendor/b.php", "b\n")
        try folder.write(".env", "KEY=1\n")
        let entries = ["tmp/", "Vendor/", ".env"]
        let shown = try await files.ignoredFiles(entries, in: folder.url, limit: 10, excluded: .standard)
        #expect(Set(shown) == ["tmp/a.txt", ".env"])
        let all = try await files.ignoredFiles(entries, in: folder.url, limit: 10, excluded: nil)
        #expect(Set(all) == ["tmp/a.txt", ".env", "tmp/node_modules/x.js", "Vendor/b.php"])
    }

    @Test("Ignored files are not listed from inside folders with their own .git, file or directory")
    func ignoredSkipsRepositories() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".claude/worktrees/a/.git", "gitdir: /elsewhere\n")
        try folder.write(".claude/worktrees/a/src/x.swift", "x\n")
        try folder.write(".claude/worktrees/b/.git/HEAD", "ref\n")
        try folder.write(".claude/worktrees/b/y.swift", "y\n")
        try folder.write(".claude/settings.local.json", "{}\n")
        let all = try await files.ignoredFiles([".claude/"], in: folder.url, limit: 10, excluded: .standard)
        #expect(all == [".claude/settings.local.json"])
        // The ignored entry may itself be a nested worktree.
        let own = try await files.ignoredFiles(
            [".claude/worktrees/a/"],
            in: folder.url,
            limit: 10,
            excluded: .standard
        )
        #expect(own.isEmpty)
    }

    @Test("Find in files reads what git ignores and skips excluded folders, whatever their case, unless asked")
    func searchExcluded() async throws {
        let repository = try await TempRepository()
        try repository.write(".gitignore", ".env\n.venv/\nnode_modules/\nVendor/\n")
        try repository.write("conn.py", "reconnect\n")
        try await repository.commitAll("Initial")
        try repository.write(".env", "reconnect\n")
        try repository.write(".claude/skills/a.md", "reconnect\n")
        try repository.write(".venv/lib/connection.py", "reconnect\n")
        try repository.write("web/node_modules/ws/index.js", "reconnect\n")
        try repository.write("Vendor/ws/index.php", "reconnect\n")
        // Untracked and not ignored: the folder's name alone leaves it out.
        try repository.write(".idea/workspace.xml", "reconnect\n")
        let plain = TextSearchRequest(pattern: "reconnect")
        var everything = plain
        everything.includesExcluded = true
        let found = try await files.search(plain, in: repository.url, isRepository: true, limit: 10)
        #expect(Set(found.map(\.path)) == ["conn.py", ".env", ".claude/skills/a.md"])
        let all = try await files.search(everything, in: repository.url, isRepository: true, limit: 10)
        #expect(
            Set(all.map(\.path)) == [
                "conn.py", ".env", ".claude/skills/a.md", ".venv/lib/connection.py", "web/node_modules/ws/index.js",
                "Vendor/ws/index.php", ".idea/workspace.xml",
            ]
        )

        let folder = try await TempRepository(initialise: false)
        try folder.write("index.js", "reconnect\n")
        try folder.write("node_modules/ws/index.js", "reconnect\n")
        try folder.write("Vendor/ws/index.php", "reconnect\n")
        let skipped = try await files.search(plain, in: folder.url, isRepository: false, limit: 10)
        #expect(skipped.map(\.path) == ["index.js"])
        let searched = try await files.search(everything, in: folder.url, isRepository: false, limit: 10)
        #expect(Set(searched.map(\.path)) == ["index.js", "node_modules/ws/index.js", "Vendor/ws/index.php"])
    }

    @Test("The first pass reads the files git knows, the second only the ignored ones outside excluded folders")
    func searchPasses() async throws {
        let repository = try await TempRepository()
        try repository.write(".gitignore", ".env\ndocs/private/\nnode_modules/\nstorage/logs/\n")
        try repository.write("conn.py", "reconnect\n")
        try await repository.commitAll("Initial")
        try repository.write("new.py", "reconnect\n")
        try repository.write(".env", "reconnect\n")
        try repository.write("docs/private/notes.md", "reconnect\n")
        try repository.write("docs/private/deep/plan.py", "reconnect\n")
        try repository.write("node_modules/ws/index.js", "reconnect\n")
        try repository.write("storage/logs/laravel.log", "reconnect\n")
        func found(_ pass: SearchPass, folder: String? = nil, mask: String? = nil, excluded: Bool = false) async throws
            -> Set<String>
        {
            let request = TextSearchRequest(
                pattern: "reconnect",
                folder: folder,
                mask: mask,
                includesExcluded: excluded,
                pass: pass
            )
            return Set(try await files.search(request, in: repository.url, isRepository: true, limit: 50).map(\.path))
        }
        #expect(try await found(.visible) == ["conn.py", "new.py"])
        #expect(try await found(.ignored) == [".env", "docs/private/notes.md", "docs/private/deep/plan.py"])
        #expect(
            try await found(.ignored, excluded: true) == [
                ".env", "docs/private/notes.md", "docs/private/deep/plan.py", "node_modules/ws/index.js",
                "storage/logs/laravel.log",
            ]
        )
        #expect(try await found(.ignored, mask: "*.py") == ["docs/private/deep/plan.py"])
        // A folder inside one git ignores whole, and a folder holding one.
        #expect(try await found(.ignored, folder: "docs/private/deep") == ["docs/private/deep/plan.py"])
        #expect(try await found(.ignored, folder: "docs") == ["docs/private/notes.md", "docs/private/deep/plan.py"])
        #expect(try await found(.visible, folder: "docs").isEmpty)

        let folder = try await TempRepository(initialise: false)
        try folder.write("index.js", "reconnect\n")
        let plain = TextSearchRequest(pattern: "reconnect", pass: .visible)
        let outside = try await files.search(plain, in: folder.url, isRepository: false, limit: 10)
        #expect(outside.map(\.path) == ["index.js"])
        var ignored = plain
        ignored.pass = .ignored
        #expect(try await files.search(ignored, in: folder.url, isRepository: false, limit: 10).isEmpty)
    }

    @Test("The ignored entries a search reads: no hidden or excluded ones, narrowed to its folder and mask")
    func ignoredPathspecs() {
        let entries = [".DS_Store", ".env", "vendor/", "storage/logs/", "docs/private/", "web/node_modules/", "a.log"]
        let plain = TextSearchRequest(pattern: "x", pass: .ignored)
        #expect(
            DiskFiles.ignoredPathspecs(entries, for: plain) == [
                ":(top,literal).env", ":(top,literal)storage/logs", ":(top,literal)docs/private",
            ]
        )
        var masked = plain
        masked.mask = "*.md"
        masked.excluded = ExcludedFolders(settings: ExcludedFolderSettings(), marked: ["storage/logs"])
        #expect(DiskFiles.ignoredPathspecs(entries, for: masked) == [":(top,glob)docs/private/**/*.md"])
        var inside = plain
        inside.folder = "docs/private/deep"
        #expect(DiskFiles.ignoredPathspecs(entries, for: inside) == [":(top,literal)docs/private/deep"])
        let many = (0...DiskFiles.ignoredPathspecLimit).map { "f\($0).txt" }
        #expect(DiskFiles.ignoredPathspecs(many, for: plain) == nil)
        #expect(DiskFiles.matches("a/b/c.py", mask: "*.py"))
        #expect(DiskFiles.matches("a/b/c.py", mask: "b/*.py"))
        #expect(!DiskFiles.matches("a/b/c.py", mask: "a/*.py"))
    }
}

/// A `git grep` that prints nothing and never ends, until its reader leaves.
private final class HangingGrep: ProcessRunner {
    let state = Mutex<(started: Bool, ended: Bool)>((false, false))

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            state.withLock { $0.started = true }
            continuation.onTermination = { _ in self.state.withLock { $0.ended = true } }
        }
    }

}
