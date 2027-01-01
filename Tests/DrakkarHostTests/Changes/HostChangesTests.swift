import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct HostChangesTests {
    /// A host whose window tells the project of `root`, with a paired device.
    private struct Machine {
        let host = InProcessHost()
        let window: HostClient
        let device: HostClient
        let project = ProjectID()

        var changes: HostChanges { HostChanges(client: device) }
        var main: WorkspaceAddress { .main(project: project) }

        init(root: URL) async throws {
            window = try await Self.client(of: host, as: .window)
            device = try await Self.client(of: host, as: .device(HostEngine.DeviceID(rawValue: "one")))
            let entry = WindowProjects.Entry(id: project, name: "Shop", path: root, lastOpened: nil, isOpen: true)
            try await HostProjects(client: window).tell(WindowProjects(projects: [entry], agents: [.claude]))
        }

        private static func client(of host: InProcessHost, as peer: HostEngine.Peer) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                    requiresExactBuild: false
                )
            )
            _ = try await client.connect(over: await host.engine.connectInMemory(as: peer))
            return client
        }

        func expectTheWindowsCounts(
            of address: WorkspaceAddress,
            files: Int,
            in repositories: [(folder: URL, target: DiffTarget)]
        ) async throws {
            var stats: [DiffStat] = []
            for repository in repositories {
                stats += try await HostGitClient(client: window).numstat(
                    repository.target,
                    paths: [],
                    in: repository.folder
                )
            }
            let counted = ChangeSummary(
                files: stats.count,
                added: stats.reduce(0) { $0 + ($1.additions ?? 0) },
                removed: stats.reduce(0) { $0 + ($1.deletions ?? 0) }
            )
            #expect(counted.files == files)
            #expect(try await changes.summary(of: address) == counted)
            #expect(try await changes.list(of: address).summary == counted)
        }

        func workspace(_ branch: String, base: String, in root: URL) async throws -> (URL, WorkspaceAddress) {
            let maker = HostWorkspaceMaker(client: window)
            let layout = try await maker.layout(
                for: root,
                root: nil,
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let made = try await maker.create(
                WorkspaceOptions(name: branch, base: base, branch: branch),
                in: root,
                layout: layout,
                preferences: ProjectPreferences(root: root)
            ) { _ in }
            let path = made.workspace.path
            let listed = try await HostProjects(client: device).workspaces(of: project)
            let id = try #require(
                listed.first { PathKey.normalized($0.folder) == PathKey.normalized(path) }?.id
            )
            return (path, .workspace(project: project, id: id))
        }
    }

    private static func repository() async throws -> TempRepository {
        let repository = try await TempRepository()
        try repository.write("a.txt", "one\ntwo\nthree\n")
        try repository.write("old.txt", "kept\nas\nit\nwas\n")
        _ = try await repository.commitAll("initial")
        return repository
    }

    // MARK: - List and summary

    @Test func mainCheckoutListsWhatIsNotCommitted() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        #expect(try await machine.changes.summary(of: machine.main) == ChangeSummary(files: 0, added: 0, removed: 0))

        try repository.write("a.txt", "one\n2\nthree\nfour\n")
        _ = try await repository.git("mv", "old.txt", "new.txt")
        try repository.write("notes.md", "x\ny\n")
        try repository.write("node_modules/dep.js", "noise\n")
        let list = try await machine.changes.list(of: machine.main)
        #expect(list.repositories.map(\.comparedWith) == [nil])
        #expect(list.repositories.map(\.branch) == ["main"])
        #expect(!list.isCut)
        let files = Dictionary(list.files.map { ($0.path, $0) }) { first, _ in first }
        #expect(Set(files.keys) == ["a.txt", "new.txt", "notes.md"])
        #expect(files["a.txt"]?.additions == 2 && files["a.txt"]?.deletions == 1)
        #expect(files["new.txt"]?.kind == .renamed && files["new.txt"]?.oldPath == "old.txt")
        #expect(files["notes.md"]?.kind == .untracked && files["notes.md"]?.additions == 2)
        #expect(list.summary == ChangeSummary(files: 2, added: 2, removed: 1))
        #expect(try await machine.changes.summary(of: machine.main) == list.summary)
    }

    @Test func workspaceListsItsWorkSinceItLeftItsBase() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let (folder, address) = try await machine.workspace("login", base: "main", in: repository.url)
        try repository.write("b.txt", "committed\n", in: folder)
        _ = try await repository.commitAll("work", in: folder)
        try repository.write("a.txt", "one\ntwo\n", in: folder)
        try repository.write("elsewhere.txt", "main moved on\n")
        _ = try await repository.commitAll("on main")

        let list = try await machine.changes.list(of: address)
        #expect(list.repositories.map(\.comparedWith) == ["main"])
        #expect(list.repositories.map(\.branch) == ["login"])
        #expect(Set(list.files.map(\.path)) == ["a.txt", "b.txt"])
        #expect(try await machine.changes.list(of: machine.main).files.isEmpty)

        let place = AgentWorkspace(project: PathKey.plain(repository.url), folder: PathKey.plain(folder))
        machine.host.engine.places.place(AgentPlacement(agentID: "pane", workspace: place))
        #expect(try await machine.changes.list(of: .agent("pane")) == list)
    }

    @Test func aNewFileIsListedButNotCountedAsInTheWindow() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let (folder, address) = try await machine.workspace("login", base: "main", in: repository.url)
        try repository.write("b.txt", "committed\n", in: folder)
        _ = try await repository.commitAll("work", in: folder)
        try repository.write("a.txt", "one\ntwo\n", in: folder)
        try repository.write("notes.md", "x\ny\n", in: folder)
        #expect(Set(try await machine.changes.list(of: address).files.map(\.path)) == ["a.txt", "b.txt", "notes.md"])
        try await machine.expectTheWindowsCounts(of: address, files: 2, in: [(folder, .sinceMergeBase(base: "main"))])
    }

    @Test func folderOfSeveralRepositoriesListsEachUnderItsFolder() async throws {
        let temp = try TempFolder()
        let root = try temp.folder("shop")
        for name in ["api", "web"] {
            let folder = try temp.folder("shop/\(name)")
            _ = try await TempRepository.git(["init", "-q", "-b", "main"], in: folder)
            try temp.write("one\n", to: "shop/\(name)/a.txt")
            _ = try await TempRepository.git(["add", "a.txt"], in: folder)
            _ = try await TempRepository.git(["commit", "-q", "-m", "initial"], in: folder)
        }
        let machine = try await Machine(root: root)
        try temp.write("one\ntwo\n", to: "shop/api/a.txt")
        try temp.write("new\n", to: "shop/web/b.txt")
        let list = try await machine.changes.list(of: machine.main)
        #expect(Set(list.repositories.map(\.prefix)) == ["api/", "web/"])
        #expect(Set(list.files.map(\.path)) == ["api/a.txt", "web/b.txt"])
        let read = try await machine.changes.diff(of: "api/a.txt", in: machine.main)
        #expect(read.diff.change.path == "api/a.txt")
        #expect(read.diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text) == ["two"])

        let made = try temp.folder("made/ws-1")
        let member = made.appending(path: "api", directoryHint: .isDirectory)
        _ = try await TempRepository.git(
            ["worktree", "add", "-q", "-b", "checkout", member.path(percentEncoded: false)],
            in: root.appending(path: "api")
        )
        try temp.write("in the workspace\n", to: "made/ws-1/api/c.txt")
        let group = WorkspaceGroup(
            name: "ws-1",
            branch: "checkout",
            root: root,
            folder: made,
            members: [
                WorkspaceGroup.Member(
                    project: root.appending(path: "api", directoryHint: .isDirectory),
                    worktree: member,
                    base: "main"
                )
            ]
        )
        let groups = HostWorkspaceGroups(client: machine.window)
        groups.keep(group)
        await groups.flush()
        let workspace = try await machine.changes.list(of: .workspace(project: machine.project, id: group.id))
        #expect(workspace.files.map(\.path) == ["api/c.txt"])
        #expect(workspace.repositories.map(\.comparedWith) == ["main"])

        try temp.write("one\ntwo\nthree\n", to: "made/ws-1/api/a.txt")
        try await machine.expectTheWindowsCounts(
            of: .workspace(project: machine.project, id: group.id),
            files: 1,
            in: [(member, .sinceMergeBase(base: "main"))]
        )
        try await machine.expectTheWindowsCounts(
            of: machine.main,
            files: 1,
            in: ["api", "web"].map { (root.appending(path: $0), .workingTree) }
        )
    }

    @Test func folderWithoutGitHasNoChanges() async throws {
        let folder = try TempFolder()
        let machine = try await Machine(root: folder.url)
        let list = try await machine.changes.list(of: machine.main)
        #expect(list.repositories.isEmpty && list.files.isEmpty)
    }

    @Test func strangeAddressIsNotFound() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let strange: [WorkspaceAddress] = [
            .main(project: ProjectID()), .workspace(project: machine.project, id: UUID()), .agent("nobody"),
        ]
        for address in strange {
            await #expect(throws: HostError.notFound) { try await machine.changes.summary(of: address) }
            await #expect(throws: HostError.notFound) { try await machine.changes.list(of: address) }
            await #expect(throws: HostError.notFound) { try await machine.changes.diff(of: "a.txt", in: address) }
            await #expect(throws: HostError.notFound) { try await machine.changes.content(of: "a.txt", in: address) }
        }
    }

    // MARK: - Files

    @Test func onlyAListedPathIsReadAndByteForByte() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let composed = "caf\u{E9}.txt"
        try repository.write(composed, "coffee\n")
        try repository.write("a.txt", "one\n")
        let listed = try #require(
            try await machine.changes.list(of: machine.main).files.map(\.path).first { $0.hasPrefix("caf") }
        )
        let respelled = [composed, "cafe\u{301}.txt"].first { !$0.utf8.elementsEqual(listed.utf8) }
        #expect(try await machine.changes.content(of: listed, in: machine.main).data == Data("coffee\n".utf8))
        for path in [
            "old.txt", "../a.txt", "./a.txt", "/etc/hosts", PathKey.plain(repository.url) + "/a.txt", "a.txt/", "", "*",
            try #require(respelled),
        ] {
            await #expect(throws: HostError.notFound, "\(path)") {
                try await machine.changes.diff(of: path, in: machine.main)
            }
            await #expect(throws: HostError.notFound, "\(path)") {
                try await machine.changes.content(of: path, in: machine.main)
            }
        }
    }

    @Test func diffHasTheWholeNewFileBesideItsExcerpts() async throws {
        let repository = try await Self.repository()
        let before = (1...40).map { "line \($0)\n" }
        try repository.write("long.txt", before.joined())
        _ = try await repository.commitAll("long")
        let machine = try await Machine(root: repository.url)
        var after = before
        after[29] = "changed\n"
        try repository.write("long.txt", after.joined())
        let read = try await machine.changes.diff(of: "long.txt", in: machine.main)
        #expect(read.diff.hunks.map(\.lines.count) == [8])
        #expect(read.newFileLines?.count == 40 && read.newFileLines?[29] == "changed")
        #expect(!read.isCut)

        try repository.write("fresh.txt", "a\nb\n")
        let fresh = try await machine.changes.diff(of: "fresh.txt", in: machine.main)
        #expect(fresh.diff.change.kind == .untracked)
        #expect(fresh.diff.hunks.flatMap(\.lines).map(\.text) == ["a", "b"])
        #expect(fresh.newFileLines == nil)
    }

    @Test func namesGitCouldTakeForOptionsOrPatternsAreFiles() async throws {
        let repository = try await Self.repository()
        for name in ["--output=x", "[ab].txt", "b.txt"] { try repository.write(name, "one\n") }
        _ = try await repository.git("add", "--all")
        _ = try await repository.git("commit", "-q", "-m", "names")
        let machine = try await Machine(root: repository.url)
        for name in ["--output=x", "[ab].txt", "b.txt"] { try repository.write(name, "one\n\(name)\n") }
        for name in ["--output=x", "[ab].txt"] {
            let read = try await machine.changes.diff(of: name, in: machine.main)
            #expect(read.diff.change.path == name)
            #expect(read.diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text) == [name])
        }
        #expect(!repository.exists("x"))
    }

    @Test func branchNamedAsAnOptionRunsNothingAndWritesNoFile() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let (_, address) = try await machine.workspace("login", base: "main", in: repository.url)
        let victim = repository.sibling("victim.txt")
        try Data("kept".utf8).write(to: victim)
        let named = "refs/heads/--output=" + PathKey.plain(victim)
        _ = try await repository.git("update-ref", named, "HEAD")
        _ = try await repository.git("symbolic-ref", "HEAD", named)
        for read in [machine.main, address] { _ = try? await machine.changes.list(of: read) }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "kept")
        let git = CLIGitClient(runner: TestProcesses())
        for target in [DiffTarget.sinceMergeBase(base: "--output=\(PathKey.plain(victim))")] {
            await #expect(throws: GitError.self) { try await git.changedFiles(target, in: repository.url) }
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "kept")
    }

    @Test func settingsOfTheRepositoryNeitherRunAProgramNorLeadElsewhere() async throws {
        let repository = try await Self.repository()
        let machine = try await Machine(root: repository.url)
        let elsewhere = try TempFolder()
        try elsewhere.write("secret\n", to: "a.txt")
        let ran = elsewhere.url.appending(path: "ran")
        let hook = try elsewhere.write("#!/bin/sh\ntouch '\(PathKey.plain(ran))'\n", to: "hook.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: PathKey.plain(hook))
        _ = try await repository.git("config", "core.fsmonitor", PathKey.plain(hook))
        _ = try await repository.git("config", "core.worktree", PathKey.plain(elsewhere.url))
        try? FileManager.default.removeItem(at: ran)
        #expect(try await machine.changes.list(of: machine.main).files.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: PathKey.plain(ran)))
    }

    @Test func workspacesOfAProjectNobodyLaidOutAreFound() async throws {
        let repository = try await Self.repository()
        let before = try await Machine(root: repository.url)
        let (folder, _) = try await before.workspace("login", base: "main", in: repository.url)
        try repository.write("b.txt", "new\n", in: folder)

        let after = try await Machine(root: repository.url)
        let listed = try await HostProjects(client: after.device).workspaces(of: after.project)
        let id = try #require(listed.last?.id)
        #expect(listed.count == 2)
        let list = try await after.changes.list(of: .workspace(project: after.project, id: id))
        #expect(list.files.map(\.path) == ["b.txt"])
    }

    @Test func answersNobodyTakesHoldTheirPlaces() async throws {
        let repository = try await Self.repository()
        try Data(repeating: 65, count: 1 << 20).write(to: repository.url.appending(path: "large.txt"))
        let machine = try await Machine(root: repository.url)
        let call = ChangesCall.content(address: machine.main, path: "large.txt")
        let method = RPCMethod<ChangesCall, StreamedAnswer>(call.method, changesState: false)
        var opened: [InboundStream] = []
        for _ in 0..<DeviceRights.mostChangeReads { opened.append(try await machine.device.open(method, call).stream) }
        await #expect(throws: HostError.refused(.tooMuchAtOnce)) { _ = try await machine.device.open(method, call) }
        try await withThrowingTaskGroup(of: Int?.self) { group in
            for stream in opened {
                group.addTask { try await StreamedAnswer.read(ChangedFileContent.self, from: stream).data?.count }
            }
            for try await size in group { #expect(size == 1 << 20) }
        }
        #expect(await eventually { (try? await machine.changes.summary(of: machine.main)) != nil })
    }

    @Test func linkShowsWhereItLeadsAndIsNotFollowed() async throws {
        let repository = try await Self.repository()
        let outside = try TempFolder()
        try outside.write("secret\n", to: "secret.txt")
        let secret = outside.url.appending(path: "secret.txt").path(percentEncoded: false)
        try repository.write("folder/secret.txt", "own\n")
        _ = try await repository.commitAll("folder")
        let machine = try await Machine(root: repository.url)
        let manager = FileManager.default
        let link = repository.url.appending(path: "link.txt").path(percentEncoded: false)
        try manager.createSymbolicLink(atPath: link, withDestinationPath: secret)

        let content = try await machine.changes.content(of: "link.txt", in: machine.main)
        #expect(content == ChangedFileContent(kind: .link, data: Data(secret.utf8)))
        let diff = try await machine.changes.diff(of: "link.txt", in: machine.main).diff
        #expect(diff.hunks.flatMap(\.lines).map(\.text) == [secret])
        _ = try await repository.git("add", "link.txt")
        let tracked = try await machine.changes.diff(of: "link.txt", in: machine.main)
        #expect(tracked.diff.hunks.flatMap(\.lines).map(\.text) == [secret])

        let folder = repository.url.appending(path: "folder").path(percentEncoded: false)
        try manager.removeItem(atPath: folder)
        try manager.createSymbolicLink(atPath: folder, withDestinationPath: PathKey.plain(outside.url))
        let gone = try await machine.changes.content(of: "folder/secret.txt", in: machine.main)
        #expect(gone == ChangedFileContent(kind: .missing))
        #expect(try await machine.changes.diff(of: "folder/secret.txt", in: machine.main).newFileLines == nil)
    }

    @Test func submoduleHasNoContent() async throws {
        let library = try await Self.repository()
        let repository = try await Self.repository()
        _ = try await repository.git(
            "-c",
            "protocol.file.allow=always",
            "submodule",
            "add",
            "-q",
            library.url.path(percentEncoded: false),
            "lib"
        )
        let machine = try await Machine(root: repository.url)
        #expect(
            try await machine.changes.content(of: "lib", in: machine.main) == ChangedFileContent(kind: .notAFile)
        )
    }

    // MARK: - Limits

    @Test func longDiffIsCutAndALargeFileRefused() async throws {
        let repository = try await Self.repository()
        try repository.write("big.txt", "one\n")
        _ = try await repository.commitAll("big")
        let machine = try await Machine(root: repository.url)
        try repository.write("a.txt", String(repeating: "a line of text\n", count: 20_000))
        let cut = try await machine.changes.diff(of: "a.txt", in: machine.main)
        #expect(cut.isCut)
        let kept = cut.diff.hunks.flatMap(\.lines)
        #expect(!kept.isEmpty && kept.reduce(0) { $0 + $1.text.utf8.count } < ChangeLimits.mostDiffBytes)
        #expect(cut.diff.change.additions == 20_000)

        try repository.write("big.txt", String(repeating: "a line of text\n", count: 600_000))
        try repository.write("new.txt", String(repeating: "x", count: NewFileDiff.largestFile + 1))
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await machine.changes.diff(of: "big.txt", in: machine.main)
        }
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await machine.changes.content(of: "big.txt", in: machine.main)
        }
        let new = try await machine.changes.diff(of: "new.txt", in: machine.main).diff
        #expect(new.hunks.isEmpty && new.unreadable == .tooLarge(bytes: NewFileDiff.largestFile + 1))
        let files = try await machine.changes.list(of: machine.main).files
        #expect(files.first { $0.path == "new.txt" }?.additions == nil)
    }

    @Test func listOfVeryManyFilesIsCutButCountedWhole() async throws {
        let repository = try await Self.repository()
        let count = ChangeLimits.mostFiles + 5
        for number in 0..<count { try repository.write("many/\(number).txt", "") }
        _ = try await repository.git("add", "many")
        let machine = try await Machine(root: repository.url)
        let list = try await machine.changes.list(of: machine.main)
        #expect(list.isCut && list.files.count == ChangeLimits.mostFiles)
        #expect(list.summary.files == count)
    }
}
