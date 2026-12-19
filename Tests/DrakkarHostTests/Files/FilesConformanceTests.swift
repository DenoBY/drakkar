import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The `files.*`, `search.text` and `review.rollbackHunk` calls: what every host's files do the same, run
/// through its client.
extension HostSuites.HostConformanceTests {
    /// The files of `host` and the client they go through, connected, of its build.
    func files(of host: any HostUnderTest) async throws -> (files: HostProjectFiles, client: HostClient) {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        return (HostProjectFiles(client: client), client)
    }

    @Test(arguments: HostKind.allCases)
    func whatIsAtAPathIsAFileAFolderOrNothingLinksFollowedAsFileManagerTells(kind: HostKind) async throws {
        let host = try kind.start()
        let (files, _) = try await files(of: host)
        let disk = host.disk
        let folder = try await disk.makeFolder(named: "kind")
        defer { if disk is LocalDisk { try? FileManager.default.removeItem(at: folder) } }
        let inner = folder.appending(path: "inner", directoryHint: .isDirectory)
        try await disk.makeFolders(inner)
        let file = folder.appending(path: "notes.txt")
        try await disk.write("notes\n", to: file)
        let linkToFolder = folder.appending(path: "to-inner")
        try await disk.makeLink(at: linkToFolder, to: inner)
        let brokenLink = folder.appending(path: "to-nothing")
        try await disk.makeLink(at: brokenLink, to: folder.appending(path: "gone"))
        let expected: [(URL, FileKind?)] = [
            (inner, .folder), (file, .file), (linkToFolder, .folder), (brokenLink, nil),
            (folder.appending(path: "missing"), nil), (file.appending(path: "below-a-file"), nil),
        ]
        for (url, kind) in expected {
            #expect(try await files.kind(of: url) == kind, "\(url.lastPathComponent)")
            // FileManager tells the same of this Mac's disk.
            guard disk is LocalDisk else { continue }
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder)
            #expect(kind == (exists ? (isFolder.boolValue ? .folder : .file) : nil), "\(url.lastPathComponent)")
        }
    }

    @Test(arguments: HostKind.allCases)
    func theRepositoriesOfAFolderAreItsOwnCheckoutsNotPlainFoldersOrWorktrees(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        let folder = fixture.repository.deletingLastPathComponent().appending(path: "group-\(UUID().uuidString)")
        try await fixture.disk.makeFolders(folder.appending(path: "notes"))
        try await fixture.disk.move(fixture.repository, to: folder.appending(path: "api"))
        let api = folder.appending(path: "api", directoryHint: .isDirectory)
        try await git.addWorktree(at: folder.appending(path: "api-copy"), newBranch: "copy", base: "HEAD", in: api)
        let found = try await files.nestedRepositories(in: folder)
        #expect(found.map(\.lastPathComponent) == ["api"])
        if host.disk is LocalDisk {
            #expect(
                found.map(\.lastPathComponent) == NestedRepositories.firstLevel(in: folder).map(\.lastPathComponent)
            )
        }
    }

    @Test(arguments: HostKind.allCases)
    func filesListReadAndMeasure(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        try await fixture.write("src/a.swift", "let a = 1\n")
        try await fixture.write("build/out.o", "x")
        try await fixture.write(".gitignore", "build/\n")
        let listing = try await files.list(in: fixture.repository, isRepository: true, excluded: .standard)
        #expect(listing.files == [".gitignore", "README.md", "src/a.swift"])
        #expect(listing.ignored == ["build/"])
        let entries = try await files.entries(of: fixture.repository)
        #expect(Set(entries.map(\.name)) == [".gitignore", "README.md", "build", "src"])
        #expect(entries.first { $0.name == "src" }?.isFolder == true)
        let file = fixture.repository.appending(path: "src/a.swift")
        #expect(try await files.read(file) == Data("let a = 1\n".utf8))
        #expect(await files.read(file, limit: 3) == Data("let".utf8))
        #expect(try await files.size(of: file) == 10)
        #expect(try await files.size(of: fixture.repository.appending(path: "none")) == nil)
        #expect(try await files.modificationDate(of: file) != nil)
        #expect(try await files.snapshot(file, readingAtMost: 4) == .tooLarge(bytes: 10))
        #expect(try await files.snapshot(fixture.repository.appending(path: "none"), readingAtMost: 4) == .missing)
    }

    @Test(arguments: HostKind.allCases)
    func readLargerThanAnRPCFrameComesWhole(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        let text = String(repeating: "a line far longer than it needs to be, to fill frames\n", count: 40_000)
        try await fixture.write("large.txt", text)
        let read = try await files.read(fixture.repository.appending(path: "large.txt"))
        #expect(read == Data(text.utf8))
    }

    @Test(arguments: HostKind.allCases)
    func writeKeepsAnEditMadeSinceTheRead(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        let file = fixture.repository.appending(path: "README.md")
        let read = try await files.snapshot(file, readingAtMost: DiskSnapshot.largestRead)
        #expect(try await files.write(Data("mine\n".utf8), to: file, ifUnchangedFrom: read) == .written)
        // An agent writes the file after the editor's last look: the editor's write is refused.
        try await fixture.write("README.md", "agent\n")
        let outcome = try await files.write(
            Data("again\n".utf8),
            to: file,
            ifUnchangedFrom: .bytes(Data("mine\n".utf8))
        )
        #expect(outcome == .changed(.bytes(Data("agent\n".utf8))))
        #expect(try await fixture.disk.read(file) == Data("agent\n".utf8))
        let created = fixture.repository.appending(path: "new.txt")
        #expect(try await files.write(Data("new\n".utf8), to: created, ifUnchangedFrom: .missing) == .written)
        let large = Data(repeating: 0x61, count: 600_000)
        #expect(try await files.write(large, to: created, ifUnchangedFrom: .bytes(Data("new\n".utf8))) == .written)
        #expect(try await fixture.disk.read(created) == large)
    }

    @Test(arguments: HostKind.allCases)
    func createMoveAndRefuseAsTheDiskDoes(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        let file = fixture.repository.appending(path: "deep/new.txt")
        try await files.createFile(file)
        #expect(try await files.size(of: file) == 0)
        await #expect(throws: ProjectFilesError.alreadyExists("new.txt")) { try await files.createFile(file) }
        let moved = fixture.repository.appending(path: "deep/moved.txt")
        try await files.move(file, to: moved)
        #expect(try await files.size(of: moved) == 0)
        await #expect(throws: ProjectFilesError.alreadyExists("README.md")) {
            try await files.move(moved, to: fixture.repository.appending(path: "README.md"))
        }
        let nowhere = fixture.repository.appending(path: "nowhere")
        await #expect(throws: ProjectFilesError.notFound(nowhere.path(percentEncoded: false))) {
            try await files.entries(of: nowhere)
        }
    }

    @Test(arguments: HostKind.allCases)
    func searchFindsLinesAndRefusesABrokenPattern(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        try await fixture.write("a.txt", "one needle\ntwo\nthree needle\n")
        let found = try await files.search(
            TextSearchRequest(pattern: "needle"),
            in: fixture.repository,
            isRepository: true,
            limit: 100
        )
        #expect(
            found == [
                GrepLine(path: "a.txt", line: 1, text: "one needle"),
                GrepLine(path: "a.txt", line: 3, text: "three needle"),
            ]
        )
        let limited = try await files.search(
            TextSearchRequest(pattern: "needle"),
            in: fixture.repository,
            isRepository: true,
            limit: 1
        )
        #expect(limited.count == 1)
        await #expect(throws: ProjectFilesError.self) {
            try await files.search(
                TextSearchRequest(pattern: "(", isRegex: true),
                in: fixture.repository,
                isRepository: true,
                limit: 100
            )
        }
    }

    @Test(arguments: HostKind.allCases)
    func watchReportsAChangeAndStopsWhenLetGo(kind: HostKind) async throws {
        let host = try kind.start()
        let client = try await files(of: host).client
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let watcher = HostFolderWatcher(client: client).serving(project: fixture.repository)
        let writer = Task {
            // The platform's watcher starts a moment after the stream: a fresh file until one is seen.
            for index in 0... {
                try await Task.sleep(for: .milliseconds(200))
                try await fixture.write("seen-\(index).txt", "x")
            }
        }
        var seen = false
        do {
            // The stream lets the watch go when it goes, at the end of this block.
            let changes = watcher.changes(under: fixture.repository, latency: .milliseconds(50))
            for await batch in changes where batch.contains(where: { $0.path.contains("/seen-") }) {
                seen = true
                break
            }
        }
        writer.cancel()
        #expect(seen)
        if let host = host as? InProcessHost {
            #expect(await eventually { await host.engine.liveStreamCount == 0 })
        }
    }

    @Test(arguments: HostKind.allCases)
    func watchStartsWithARescanAndOpensAgainWithOneAfterADrop(kind: HostKind) async throws {
        let host = try kind.start()
        let client = try await files(of: host).client
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let root = fixture.repository.path(percentEncoded: false)
        let changes = HostFolderWatcher(client: client).serving(project: fixture.repository)
            .changes(under: fixture.repository, latency: .milliseconds(50))
        var events = changes.makeAsyncIterator()
        #expect(await events.next() == [FileEvent(path: root, flags: .mustRescan)])
        await client.disconnect()
        try await client.connect(over: try await host.connect())
        var rescanned = false
        while let batch = await events.next() {
            if batch == [FileEvent(path: root, flags: .mustRescan)] {
                rescanned = true
                break
            }
        }
        #expect(rescanned)
    }

    @Test(arguments: HostKind.allCases)
    func writeWhoseCallerIsCancelledMidUploadStillLands(kind: HostKind) async throws {
        let host = try kind.start()
        let client = try await files(of: host).client
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let file = fixture.repository.appending(path: "large.bin")
        // Far over the largest window: the upload waits for credits when it is cancelled.
        let bytes = [UInt8](repeating: 7, count: 32 << 20)
        let writing = Task {
            try await client.open(uploading: bytes) { stream in
                let call = FilesCall.write(
                    file: file,
                    expected: DiskExpectation(.missing),
                    upload: stream,
                    project: fixture.repository.path(percentEncoded: false)
                )
                return (RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: true), call)
            }
        }
        writing.cancel()
        _ = try? await writing.value
        #expect(
            await eventually {
                (try? await fixture.disk.size(of: file)) == bytes.count
            }
        )
    }

    @Test(arguments: HostKind.allCases)
    func rollbackHunkWritesTheBlockBackAndRefusesAChangedFile(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        try await fixture.write("README.md", "hello\nadded\n")
        let head = try await fixture.git("rev-parse", "HEAD")
        let diff = try await git.diff(.workingTree, paths: ["README.md"], contextLines: 0, in: fixture.repository)
        let blocks = try #require(diff.first?.changeBlocks)
        let request = BlockRollbackRequest(
            repository: fixture.repository,
            path: "README.md",
            basePath: "README.md",
            revision: head,
            blocks: blocks,
            expectedLines: ["hello", "added"],
            expectedBaseLines: [0: "hello"]
        )
        let rollbacker = HostBlockRollbacker(client: client)
        var stale = request
        stale.expectedLines = ["hello", "other"]
        #expect(try await rollbacker.rollBack(stale) == .changedOnDisk)
        #expect(try await rollbacker.rollBack(request) == .rolledBack(index: .untouched))
        #expect(try await files.read(fixture.repository.appending(path: "README.md")) == Data("hello\n".utf8))
        var missing = request
        missing.basePath = "gone.md"
        missing.expectedLines = ["hello"]
        missing.blocks = []
        await #expect(throws: BlockRollbackError.missingBase(path: "gone.md", revision: head)) {
            try await rollbacker.rollBack(missing)
        }
    }

    @Test(arguments: HostKind.allCases)
    func rollbackHunkOfAFileLargerThanAFrameGoesUpOnAStream(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let files = machine.serving(project: fixture.repository)
        // Over 256 KiB of expected lines: the request does not fit a frame.
        let lines = (0..<30_000).map { String(format: "line number %06d", $0) }
        try await fixture.write("big.txt", lines.joined(separator: "\n") + "\n")
        _ = try await fixture.git("add", "big.txt")
        _ = try await fixture.git("commit", "--quiet", "-m", "Big")
        let edited = lines + ["added"]
        try await fixture.write("big.txt", edited.joined(separator: "\n") + "\n")
        let head = try await fixture.git("rev-parse", "HEAD")
        let diff = try await git.diff(.workingTree, paths: ["big.txt"], contextLines: 0, in: fixture.repository)
        let request = BlockRollbackRequest(
            repository: fixture.repository,
            path: "big.txt",
            basePath: "big.txt",
            revision: head,
            blocks: try #require(diff.first?.changeBlocks),
            expectedLines: edited,
            expectedBaseLines: [29_999: lines[29_999]]
        )
        #expect(try await HostBlockRollbacker(client: client).rollBack(request) == .rolledBack(index: .untouched))
        let read = try await files.read(fixture.repository.appending(path: "big.txt"))
        #expect(read == Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
