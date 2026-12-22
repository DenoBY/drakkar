import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Language server indexes")
struct LanguageServerIndexesTests {
    let folder: TempFolder
    let indexes: LanguageServerIndexes

    init() throws {
        folder = try TempFolder()
        indexes = LanguageServerIndexes(
            cacheFolder: folder.url.appending(path: "cache").path(percentEncoded: false),
            servers: nil,
            stopGrace: .seconds(5),
            log: .silent
        )
    }

    /// Makes the index a server of `language` rooted in `root` keeps, with its root noted unless `noted` is false.
    @discardableResult
    func index(_ language: String, root: String, noted: Bool = true) throws -> String {
        let path = LanguageServerIndex.directory(language: language, root: root, cacheFolder: indexes.cacheFolder)
        try FileManager.default.createDirectory(atPath: path + "/shards", withIntermediateDirectories: true)
        if noted { indexes.noteStart(language: language, root: root) }
        return path
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    @Test("A server's start notes its root beside its index")
    func notesRoot() throws {
        let root = "/x/app/.worktrees/ws-1"
        indexes.noteStart(language: "php", root: root)
        let index = LanguageServerIndex.directory(language: "php", root: root, cacheFolder: indexes.cacheFolder)
        let noted = index + LanguageServerIndex.rootFileSuffix
        #expect(try String(contentsOfFile: noted, encoding: .utf8) == root)
    }

    @Test("A language that is no plain folder name notes nothing", arguments: ["", ".", "..", "../php", "a/b", "a\0b"])
    func badLanguage(_ language: String) {
        indexes.noteStart(language: language, root: "/x/app")
        #expect(!exists(indexes.cacheFolder))
    }

    @Test("A start without a language notes nothing")
    func noLanguage() {
        indexes.noteStart(language: nil, root: "/x/app")
        #expect(!exists(indexes.cacheFolder))
    }

    @Test("The indexes of a folder and of a project inside it go with their root files")
    func removesInside() async throws {
        let workspace = "/x/app/.worktrees/ws-1"
        let own = try index("php", root: workspace)
        let package = try index("typescript", root: workspace + "/packages/web")
        await indexes.removeIndexes(inside: workspace + "/")
        for path in [own, package] {
            #expect(!exists(path))
            #expect(!exists(path + LanguageServerIndex.rootFileSuffix))
        }
    }

    @Test("The main checkout around the folder and a sibling of a longer name keep their indexes")
    func keepsOthers() async throws {
        let main = try index("php", root: "/x/app")
        let sibling = try index("php", root: "/x/app-2")
        let unnoted = try index("php", root: "/x/app-3", noted: false)
        await indexes.removeIndexes(inside: "/x/app/.worktrees/ws-1")
        await indexes.removeIndexes(inside: "/x/ap")
        for path in [main, sibling, unnoted] { #expect(exists(path)) }
        #expect(exists(main + LanguageServerIndex.rootFileSuffix))
    }

    @Test("An index from before roots were noted goes only when it is the folder's own")
    func legacyIndex() async throws {
        let own = try index("php", root: "/x/app/.worktrees/ws-1", noted: false)
        let inside = try index("php", root: "/x/app/.worktrees/ws-1/sub", noted: false)
        await indexes.removeIndexes(inside: "/x/app/.worktrees/ws-1")
        #expect(!exists(own))
        #expect(exists(inside))
    }

    @Test("A relative path or / removes nothing")
    func refusesBroadFolders() async throws {
        let main = try index("php", root: "/x/app")
        await indexes.removeIndexes(inside: "/")
        await indexes.removeIndexes(inside: "x/app")
        #expect(exists(main))
    }

    @Test("A link in place of an index goes itself; what it points to stays")
    func linkStaysOutside() async throws {
        let outside = try folder.folder("outside")
        try Data("keep".utf8).write(to: outside.appending(path: "file"))
        let root = "/x/app/.worktrees/ws-1"
        let path = try index("php", root: root)
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createSymbolicLink(
            atPath: path,
            withDestinationPath: outside.path(percentEncoded: false)
        )
        await indexes.removeIndexes(inside: root)
        #expect(!exists(path))
        #expect(exists(outside.appending(path: "file").path(percentEncoded: false)))
    }
}

/// The indexes of a workspace's servers through Delete, Undo and the purge of the trash.
@Suite(
    "Language server indexes of deleted workspaces",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct WorkspaceIndexTests {
    let cache: TempFolder
    let maker: DiskWorkspaceMaker

    init() throws {
        let cache = try TempFolder()
        self.cache = cache
        maker = DiskWorkspaceMaker(
            platform: InProcessHost.systemPlatform,
            agents: AgentRegistry([]),
            ports: PortLedger(probe: FreePorts()),
            languageServerIndexes: LanguageServerIndexes(
                cacheFolder: cache.url.path(percentEncoded: false),
                servers: nil,
                stopGrace: .seconds(5),
                log: .silent
            )
        )
    }

    var serverIndexes: LanguageServerIndexes {
        get throws { try #require(maker.languageServerIndexes) }
    }

    /// A workspace made in a repository of its own.
    struct Made {
        let repo: TempRepository
        let layout: WorktreeLayout
        let workspace: Workspace
    }

    func workspace() async throws -> Made {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let workspace = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            events: { _ in }
        ).workspace
        return Made(repo: repo, layout: layout, workspace: workspace)
    }

    func delete(_ workspace: Workspace, in project: URL, trashIn location: URL?) async -> [TrashedWorktree] {
        await maker.remove(
            plan: [.remove(workspace.path, force: .none)],
            in: project,
            preferences: ProjectPreferences(root: project),
            trash: location.map { TrashRequest(root: $0, batch: UUID()) },
            projects: nil
        ).trashed
    }

    /// Makes the indexes of servers rooted in `roots`, as their starts do.
    func indexes(of roots: [String]) throws -> [String] {
        let indexes = try serverIndexes
        return try roots.map { root in
            let path = LanguageServerIndex.directory(language: "php", root: root, cacheFolder: indexes.cacheFolder)
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            indexes.noteStart(language: "php", root: root)
            return path
        }
    }

    func exist(_ paths: [String]) -> [Bool] {
        paths.map { FileManager.default.fileExists(atPath: $0) }
    }

    @Test("Delete and Undo keep a workspace's indexes; the purge removes them, the main checkout's stays")
    func purgeRemoves() async throws {
        let made = try await workspace()
        let (repo, layout, workspace) = (made.repo, made.layout, made.workspace)
        let root = workspace.path.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        let main = try indexes(of: [repo.url.path(percentEncoded: false).trimmingSuffix("/")])
        let own = try indexes(of: [root, root + "/packages/web"])

        let trashed = await delete(workspace, in: repo.url, trashIn: layout.root)
        #expect(trashed.count == 1)
        #expect(exist(own) == [true, true])
        #expect(await maker.restore(trashed).isEmpty)
        #expect(exist(own) == [true, true])

        let again = await delete(workspace, in: repo.url, trashIn: layout.root)
        #expect(await maker.purge(again, teardown: .skip).failures.isEmpty)
        #expect(exist(own) == [false, false])
        #expect(exist(main) == [true])
    }

    @Test("A workspace erased without the trash takes its indexes along")
    func eraseRemoves() async throws {
        let made = try await workspace()
        let (repo, workspace) = (made.repo, made.workspace)
        let own = try indexes(of: [workspace.path.path(percentEncoded: false).trimmingSuffix("/")])
        #expect(await delete(workspace, in: repo.url, trashIn: nil).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: workspace.path.path(percentEncoded: false)))
        #expect(exist(own) == [false])
    }
}

/// The indexes of an agent's copy the client removes with `git.removeWorktree`, and the host's servers running
/// there.
@Suite(
    "Language server indexes of removed worktrees",
    .enabled(if: TempRepository.gitAvailable, "git is not installed"),
    .hangGuard
)
struct RemovedWorktreeIndexTests {
    let cache: TempFolder
    let host: InProcessHost
    let client: HostClient
    let repo: TempRepository
    /// An agent's copy of ``repo``.
    let copy: URL

    init() async throws {
        let cache = try TempFolder()
        self.cache = cache
        var setup = LanguageServerSetup.ofTheTest
        setup.cacheFolder = cache.url.path(percentEncoded: false)
        host = InProcessHost(languageServers: setup)
        client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "indexes", name: "Indexes"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        copy = repo.sibling("agent-a")
        try await repo.git("worktree", "add", "-b", "agent-a", copy.path(percentEncoded: false))
    }

    var cacheFolder: String { cache.url.path(percentEncoded: false) }

    func root(of folder: URL) -> String {
        folder.path(percentEncoded: false).trimmingSuffix("/")
    }

    func index(of folder: URL) -> String {
        LanguageServerIndex.directory(language: "php", root: root(of: folder), cacheFolder: cacheFolder)
    }

    /// Starts a server in `folder` that reads its stdin to the end, then writes into its index, as a server that
    /// saves its index as it stops.
    func startServer(in folder: URL) async throws -> any LanguageServerChannel {
        try await HostLanguageServers(client: client).start(
            LanguageServerLaunch(
                executable: "/bin/sh",
                arguments: ["-c", "cat >/dev/null; mkdir -p \"$INDEX/saved\""],
                directory: root(of: folder),
                project: root(of: folder),
                environment: ["INDEX": index(of: folder)],
                language: "php"
            )
        )
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    @Test("A worktree removed through the host's git takes its indexes along; the checkout's stay")
    func gitRemoval() async throws {
        let indexes = LanguageServerIndexes(cacheFolder: cacheFolder, servers: nil, stopGrace: .zero, log: .silent)
        let made = [copy, repo.url].map { folder in
            indexes.noteStart(language: "php", root: root(of: folder))
            return index(of: folder)
        }
        for path in made { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }

        try await HostGitClient(client: client).removeWorktree(at: copy, force: .none, in: repo.url)
        #expect(made.map(exists) == [false, true])
    }

    @Test("The host stops its server in a removed worktree before removing the index; the checkout's runs on")
    func stopsServerFirst() async throws {
        let inCopy = try await startServer(in: copy)
        let inCheckout = try await startServer(in: repo.url)
        #expect(await eventually { exists(index(of: copy) + LanguageServerIndex.rootFileSuffix) })
        try FileManager.default.createDirectory(atPath: index(of: copy), withIntermediateDirectories: true)

        try await HostGitClient(client: client).removeWorktree(at: copy, force: .none, in: repo.url)
        #expect(!exists(index(of: copy)))
        #expect(!exists(index(of: copy) + LanguageServerIndex.rootFileSuffix))
        for await _ in inCopy.output {}
        #expect(await !inCopy.isRunning())
        #expect(await inCheckout.isRunning())
        #expect(exists(index(of: repo.url) + LanguageServerIndex.rootFileSuffix))
        await inCheckout.stop()
    }

    @Test("A server asked for in a folder that is gone does not start and notes no root")
    func goneFolder() async throws {
        let gone = repo.sibling("gone")
        await #expect(throws: LanguageServerStartFailure.noFolder) { try await startServer(in: gone) }
        #expect(!exists(index(of: gone) + LanguageServerIndex.rootFileSuffix))
        #expect(!exists(LanguageServerIndex.languageFolder("php", cacheFolder: cacheFolder)))
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
