import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The `files.*` and `search.text` calls stay in the places of the project they serve, on every host.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func callsOutOfTheProjectsPlacesAreRefusedAndChangeNothing(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let disk = host.disk
        let project = try await disk.makeFolder(named: "places-project")
        let elsewhere = try await disk.makeFolder(named: "places-elsewhere")
        defer {
            Task {
                try? await disk.remove(project)
                try? await disk.remove(elsewhere)
            }
        }
        let mine = project.appending(path: "mine.txt")
        let secret = elsewhere.appending(path: "secret.txt")
        try await disk.write([(mine, Data("mine\n".utf8)), (secret, Data("secret\n".utf8))])
        let files = machine.serving(project: project)
        let refused = ProjectFilesError.outsideProject(secret.path(percentEncoded: false))
        let folderRefused = ProjectFilesError.outsideProject(elsewhere.path(percentEncoded: false))

        await #expect(throws: refused) { try await files.read(secret) }
        #expect(await files.read(secret, limit: 100) == nil)
        await #expect(throws: refused) { try await files.snapshot(secret, readingAtMost: 100) }
        await #expect(throws: refused) { try await files.size(of: secret) }
        await #expect(throws: refused) { try await files.modificationDate(of: secret) }
        await #expect(throws: folderRefused) { try await files.folderSize(of: elsewhere) }
        await #expect(throws: folderRefused) {
            try await files.list(in: elsewhere, isRepository: false, excluded: .standard)
        }
        await #expect(throws: folderRefused) {
            try await files.list(in: elsewhere, leavingOut: [], excluded: .standard)
        }
        await #expect(throws: folderRefused) {
            try await files.search(TextSearchRequest(pattern: "secret"), in: elsewhere, isRepository: false, limit: 10)
        }
        let climbedEntry = "../\(elsewhere.lastPathComponent)/"
        await #expect(
            throws: ProjectFilesError.outsideProject(PathKey.joined(project.path(percentEncoded: false), climbedEntry))
        ) {
            try await files.ignoredFiles([climbedEntry], in: project, limit: 10, excluded: nil)
        }
        await #expect(throws: refused) {
            try await files.write(Data("x".utf8), to: secret, ifUnchangedFrom: .bytes(Data("secret\n".utf8)))
        }
        let created = elsewhere.appending(path: "new.txt")
        await #expect(throws: ProjectFilesError.outsideProject(created.path(percentEncoded: false))) {
            try await files.createFile(created)
        }
        await #expect(throws: refused) { try await files.move(mine, to: secret) }
        await #expect(throws: refused) { try await files.move(secret, to: project.appending(path: "taken.txt")) }
        await #expect(throws: refused) { try await files.trash(secret) }
        let watch = FilesCall.watch(
            root: elsewhere,
            latencyMilliseconds: 50,
            id: UUID(),
            project: project.path(percentEncoded: false)
        )
        await #expect(throws: HostError.files(folderRefused)) {
            _ = try await client.open(RPCMethod<FilesCall, StreamedAnswer>(watch.method, changesState: false), watch)
        }

        #expect(try await disk.read(secret) == Data("secret\n".utf8))
        #expect(try await disk.read(mine) == Data("mine\n".utf8))
        #expect(try await disk.size(of: created) == nil)
        #expect(try await disk.size(of: project.appending(path: "taken.txt")) == nil)
    }

    @Test(arguments: HostKind.allCases)
    func aLinkInTheProjectOpensAndSavesWhereverItLeads(kind: HostKind) async throws {
        let host = try kind.start()
        let machine = try await files(of: host).files
        let disk = host.disk
        let project = try await disk.makeFolder(named: "places-project")
        let dotfiles = try await disk.makeFolder(named: "places-dotfiles")
        defer {
            Task {
                try? await disk.remove(project)
                try? await disk.remove(dotfiles)
            }
        }
        let settings = dotfiles.appending(path: "settings.json")
        try await disk.write("{}\n", to: settings)
        try await disk.makeLink(at: project.appending(path: "CLAUDE.md"), to: settings)
        try await disk.makeLink(at: project.appending(path: "linked"), to: dotfiles)
        let files = machine.serving(project: project)

        for file in [project.appending(path: "CLAUDE.md"), project.appending(path: "linked/settings.json")] {
            let path = file.path(percentEncoded: false)
            let before = try await disk.read(settings)
            #expect(try await files.read(file) == before, "\(path)")
            #expect(try await files.snapshot(file, readingAtMost: 100) == .bytes(before), "\(path)")
            let saved = Data("{\"saved\": \"\(file.lastPathComponent)\"}\n".utf8)
            #expect(try await files.write(saved, to: file, ifUnchangedFrom: .bytes(before)) == .written, "\(path)")
            #expect(try await disk.read(settings) == saved, "\(path)")
        }
        let linkedNew = project.appending(path: "linked/new.txt")
        try await files.createFile(linkedNew)
        #expect(try await disk.size(of: dotfiles.appending(path: "new.txt")) == 0)
    }

    @Test(arguments: HostKind.allCases)
    func dotDotLeadsOutOfTheProjectInNoSpelling(kind: HostKind) async throws {
        let host = try kind.start()
        let machine = try await files(of: host).files
        let disk = host.disk
        let project = try await disk.makeFolder(named: "places-project")
        let elsewhere = try await disk.makeFolder(named: "places-elsewhere")
        defer {
            Task {
                try? await disk.remove(project)
                try? await disk.remove(elsewhere)
            }
        }
        let secret = elsewhere.appending(path: "secret.txt")
        try await disk.write([
            (secret, Data("secret\n".utf8)), (elsewhere.appending(path: "inner/kept.txt"), Data("kept\n".utf8)),
        ])
        // `deep/..` is the project by its text, and `elsewhere` where the system climbs from the link.
        try await disk.makeLink(at: project.appending(path: "deep"), to: elsewhere.appending(path: "inner"))
        let files = machine.serving(project: project)
        let root = project.path(percentEncoded: false)
        let out = elsewhere.lastPathComponent
        let ways = [
            "\(root)/../\(out)/secret.txt",
            "\(root)/a/../../\(out)/secret.txt",
            "\(root)//..//\(out)//secret.txt",
            "\(root)/a/b/../../../\(out)/secret.txt/",
            "\(root)/deep/../secret.txt",
        ].map { URL(filePath: $0) }

        for file in ways {
            let refused = ProjectFilesError.outsideProject(file.path(percentEncoded: false))
            await #expect(throws: refused, "\(file.path(percentEncoded: false))") { try await files.read(file) }
            await #expect(throws: refused, "\(file.path(percentEncoded: false))") {
                try await files.write(Data("x".utf8), to: file, ifUnchangedFrom: .bytes(Data("secret\n".utf8)))
            }
            await #expect(throws: refused, "\(file.path(percentEncoded: false))") { try await files.trash(file) }
        }
        #expect(try await disk.read(secret) == Data("secret\n".utf8))
    }

    @Test(arguments: HostKind.allCases)
    func aCallWithoutItsProjectReadsNoBytesButNamesOfAnyFolder(kind: HostKind) async throws {
        let host = try kind.start()
        let machine = try await files(of: host).files
        let disk = host.disk
        let folder = try await disk.makeFolder(named: "places-picked")
        defer { Task { try? await disk.remove(folder) } }
        let file = folder.appending(path: "notes.txt")
        try await disk.write("notes\n", to: file)
        let refused = ProjectFilesError.outsideProject(file.path(percentEncoded: false))

        await #expect(throws: refused) { try await machine.read(file) }
        await #expect(throws: refused) { try await machine.snapshot(file, readingAtMost: 100) }
        await #expect(throws: refused) { try await machine.trash(file) }
        // A folder picker and the probes of a folder before it is a project's read names and kinds only.
        #expect(try await machine.entries(of: folder).map(\.name) == ["notes.txt"])
        #expect(try await machine.kind(of: file) == .file)
        #expect(try await machine.nestedRepositories(in: folder).isEmpty)
        #expect(try await machine.serving(project: folder).read(file) == Data("notes\n".utf8))
    }

    @Test(arguments: HostKind.allCases)
    func aWorktreeOfTheProjectElsewhereIsItsPlaceForItsFiles(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, client) = try await files(of: host)
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let elsewhere = try await host.disk.makeFolder(named: "places-worktree")
        defer { Task { try? await host.disk.remove(elsewhere) } }
        let worktree = elsewhere.appending(path: "ws-1", directoryHint: .isDirectory)
        try await git.addWorktree(at: worktree, newBranch: "ws-1", base: "HEAD", in: fixture.repository)
        let files = machine.serving(project: fixture.repository)
        let file = worktree.appending(path: "notes.txt")

        #expect(try await files.read(worktree.appending(path: "README.md")) == Data("hello\n".utf8))
        #expect(try await files.write(Data("notes\n".utf8), to: file, ifUnchangedFrom: .missing) == .written)
        let moved = worktree.appending(path: "moved.txt")
        try await files.move(file, to: moved)
        #expect(try await host.disk.read(moved) == Data("notes\n".utf8))
        let beside = elsewhere.appending(path: "beside.txt")
        try await host.disk.write("beside\n", to: beside)
        await #expect(throws: ProjectFilesError.outsideProject(beside.path(percentEncoded: false))) {
            try await files.read(beside)
        }
    }

    @Test(arguments: HostKind.allCases)
    func onlyTheEditorConfigOfAFolderAboveTheProjectIsReadOutsideIt(kind: HostKind) async throws {
        let host = try kind.start()
        let machine = try await files(of: host).files
        let disk = host.disk
        let above = try await disk.makeFolder(named: "places-above")
        defer { Task { try? await disk.remove(above) } }
        let project = above.appending(path: "project", directoryHint: .isDirectory)
        let config = above.appending(path: EditorConfigRead.fileName)
        let notes = above.appending(path: "notes.txt")
        let besideConfig = above.appending(path: "beside/\(EditorConfigRead.fileName)")
        try await disk.makeFolders(project)
        try await disk.write([
            (config, Data("root = true\n".utf8)), (notes, Data("notes\n".utf8)),
            (besideConfig, Data("root = true\n".utf8)),
        ])
        let files = machine.serving(project: project)
        let refused = ProjectFilesError.outsideProject(config.path(percentEncoded: false))

        #expect(
            try await files.snapshot(config, readingAtMost: EditorConfigRead.largestRead)
                == .bytes(Data("root = true\n".utf8))
        )
        let largest = EditorConfigRead.largestRead
        await #expect(throws: refused) { try await files.snapshot(config, readingAtMost: largest + 1) }
        await #expect(throws: refused) { try await files.read(config) }
        await #expect(throws: refused) {
            try await files.write(Data(), to: config, ifUnchangedFrom: .bytes(Data("root = true\n".utf8)))
        }
        await #expect(throws: refused) { try await files.trash(config) }
        await #expect(throws: ProjectFilesError.outsideProject(notes.path(percentEncoded: false))) {
            try await files.snapshot(notes, readingAtMost: EditorConfigRead.largestRead)
        }
        await #expect(throws: ProjectFilesError.outsideProject(besideConfig.path(percentEncoded: false))) {
            try await files.snapshot(besideConfig, readingAtMost: EditorConfigRead.largestRead)
        }
        await #expect(throws: refused) { try await machine.snapshot(config, readingAtMost: largest) }
        #expect(try await disk.read(config) == Data("root = true\n".utf8))
    }
}
