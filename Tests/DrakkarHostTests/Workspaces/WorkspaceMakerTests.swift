import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The host's maker of workspaces: the one gate, ledger and writer of markers every creation goes through.
@Suite("Workspace maker", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorkspaceMakerTests {
    let maker = DiskWorkspaceMaker(
        platform: InProcessHost.systemPlatform,
        agents: AgentRegistry([]),
        ports: PortLedger(probe: FreePorts())
    )

    /// A repository with one commit.
    func repository() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        return repo
    }

    /// A folder without git holding the repositories `api` and `web`, each with one commit.
    func folder(_ repo: TempRepository) async throws -> (root: URL, projects: [URL]) {
        let root = repo.sibling("folder")
        var projects: [URL] = []
        for name in ["api", "web"] {
            let project = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try await TempRepository.git(["init", "--quiet", "--initial-branch=main"], in: project)
            try Data("\(name)\n".utf8).write(to: project.appending(path: "README.md"))
            try await TempRepository.git(["add", "-A"], in: project)
            try await TempRepository.git(["commit", "--quiet", "-m", "init"], in: project)
            projects.append(project)
        }
        return (root, projects)
    }

    func options(root: URL, projects: [URL], location: URL) async throws -> GroupWorkspaceOptions {
        var chosen: [GroupProjectOptions] = []
        for project in projects {
            chosen.append(
                GroupProjectOptions(
                    project: project,
                    layout: try await maker.layout(
                        for: project,
                        root: location,
                        inRepositoryFolder: ".worktrees",
                        isRepository: true
                    ),
                    base: "main",
                    preferences: ProjectPreferences(root: project)
                )
            )
        }
        return GroupWorkspaceOptions(
            root: root,
            layout: try await maker.layout(
                for: root,
                root: location,
                inRepositoryFolder: ".worktrees",
                isRepository: false
            ),
            rootPreferences: ProjectPreferences(root: root),
            projects: chosen,
            allProjects: projects
        )
    }

    @Test("Creations at once, of one project, of another and of folders of several, take no name or port twice")
    func creationsAtOnce() async throws {
        let one = try await repository()
        let two = try await repository()
        let location = one.sibling("location")
        let (root, projects) = try await folder(one)
        let first = try await maker.layout(
            for: one.url,
            root: location,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let second = try await maker.layout(
            for: two.url,
            root: location,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let group = try await options(root: root, projects: projects, location: location)
        let maker = maker

        let made = try await withThrowingTaskGroup(of: [(String, PortBlock?)].self) { tasks in
            for (project, layout) in [
                (one.url, first), (one.url, first), (one.url, first), (two.url, second), (two.url, second),
            ] {
                tasks.addTask {
                    let made = try await maker.create(
                        WorkspaceOptions(base: "main"),
                        in: project,
                        layout: layout,
                        preferences: ProjectPreferences(root: project),
                        events: { _ in }
                    )
                    return [("one|\(project.path(percentEncoded: false))|\(made.workspace.name)", made.ports)]
                }
            }
            for _ in 0..<2 {
                tasks.addTask {
                    let made = try await maker.createGroup(group, events: { _ in })
                    return [("folder|\(made.name)", made.ports)]
                        + made.members.map { ("member|\(made.name)|\($0.workspace.path.lastPathComponent)", $0.ports) }
                }
            }
            return try await tasks.reduce(into: []) { $0 += $1 }
        }

        let workspaces = made.filter { !$0.0.hasPrefix("member|") }
        #expect(Set(workspaces.map(\.0)).count == 7)
        // The folder's blocks hold their projects' tens: those are counted inside their block.
        let blocks = workspaces.compactMap(\.1)
        #expect(blocks.count == 7)
        for (index, block) in blocks.enumerated() {
            for other in blocks[(index + 1)...] {
                #expect(!block.overlaps(other), "\(block.label) and \(other.label)")
            }
        }
        let members = made.filter { $0.0.hasPrefix("member|") }
        #expect(Set(members.map(\.0)).count == 4)
        for (key, ports) in workspaces where key.hasPrefix("folder|") {
            let block = try #require(ports)
            let tens = members.filter { $0.0.hasPrefix("member|\(key.dropFirst("folder|".count))|") }.compactMap(\.1)
            #expect(tens.count == 2)
            #expect(tens.allSatisfy { block.base <= $0.base && $0.last <= block.last })
        }
    }

    @Test("Two creations at once that name the same workspace make it once; the other is told the name is taken")
    func sameNameAtOnce() async throws {
        let repo = try await repository()
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let (maker, url) = (maker, repo.url)
        let outcomes = await withTaskGroup(of: Result<String, WorktreeError>.self) { tasks in
            for _ in 0..<2 {
                tasks.addTask {
                    do {
                        let made = try await maker.create(
                            WorkspaceOptions(name: "login", base: "main"),
                            in: url,
                            layout: layout,
                            preferences: ProjectPreferences(root: url),
                            events: { _ in }
                        )
                        return .success(made.workspace.name)
                    } catch let error as WorktreeError {
                        return .failure(error)
                    } catch {
                        return .failure(.fileOperationFailed(path: "", reason: "\(error)"))
                    }
                }
            }
            return await tasks.reduce(into: []) { $0.append($1) }
        }
        #expect(outcomes.filter { (try? $0.get()) == "login" }.count == 1)
        #expect(outcomes.contains { $0 == .failure(.nameTaken("login")) })
    }

    @Test("A creation tells the worktree added before the copy, and its marker names the workspace and its block")
    func addedThenCopied() async throws {
        let repo = try await repository()
        try repo.write(".gitignore", ".env\n")
        try await repo.commitAll("ignore")
        try repo.write(".env", "SECRET=1\n")
        var preferences = ProjectPreferences(root: repo.url)
        preferences.copyPaths = [".env"]
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let events = Mutex<[WorkspaceCreationEvent]>([])
        let made = try await maker.create(
            WorkspaceOptions(base: "main", task: "Fix it", createdBy: .agent),
            in: repo.url,
            layout: layout,
            preferences: preferences,
            events: { event in events.withLock { $0.append(event) } }
        )
        let told = events.withLock { $0 }
        #expect(told.first == .added(made.workspace))
        #expect(told.last == .copied(made.copied))
        #expect(made.copied.files == 1)
        #expect(repo.read(".env", in: made.workspace.path) == "SECRET=1\n")
        let file = try await TempRepository.client.gitPath(DrakkarWorktreeMarker.fileName, in: made.workspace.path)
        let marker = try #require(WorktreeMarkers.read(at: file, log: DrakkarLog.silent))
        #expect(marker.name == made.workspace.name)
        #expect(marker.ports == made.ports)
        #expect(marker.task == "Fix it")
        #expect(marker.createdBy == .agent)
        // The root is kept from Spotlight.
        #expect(
            FileManager.default.fileExists(
                atPath: repo.sibling("location").appending(path: ".metadata_never_index").path
            )
        )
    }

    @Test("A creation keeps a Location inside the repository and the agents' copies out of the main checkout's status")
    func creationExcludesItsFolders() async throws {
        let repo = try await repository()
        let maker = DiskWorkspaceMaker(
            platform: InProcessHost.systemPlatform,
            agents: AgentRegistry([ClaudeAgent.profile]),
            ports: PortLedger(probe: FreePorts())
        )
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.url.appending(path: "wt/inner", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        for _ in 0..<2 {
            _ = try await maker.create(
                WorkspaceOptions(base: "main"),
                in: repo.url,
                layout: layout,
                preferences: ProjectPreferences(root: repo.url),
                events: { _ in }
            )
        }
        let lines = (repo.read(".git/info/exclude") ?? "").split(separator: "\n")
        #expect(lines.filter { $0 == "/wt/inner/" }.count == 1)
        #expect(lines.contains("/.claude/worktrees/"))
        #expect(try await repo.git("status", "--porcelain").isEmpty)
    }

    @Test("A marker change through the maker writes only what it changes, as the app did")
    func markerChange() async throws {
        let repo = try await repository()
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            events: { _ in }
        )
        let file = try await TempRepository.client.gitPath(DrakkarWorktreeMarker.fileName, in: made.workspace.path)
        try Data(try #require(MarkerSamples.originals["hook"]).utf8).write(to: file)
        try await maker.changeMarker(
            of: made.workspace.path,
            .standIn(AgentSeat(pane: "pane-new", session: "sess-new"))
        )
        #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == MarkerSamples.changed["hook.standIn"])
    }

    @Test("Removing Drakkar's own copies from a folder without git takes nothing outside it")
    func ownCopiesStayInside() async throws {
        let repo = try await repository()
        let folder = repo.sibling("ws-1")
        let neighbour = repo.sibling("ws-2")
        for (place, text) in [(folder, "mine\n"), (neighbour, "theirs\n")] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: place.appending(path: "CLAUDE.md"))
        }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "out"), withDestinationURL: neighbour)

        try await maker.removeOwnRootCopies(
            in: folder,
            roots: ["CLAUDE.md", "../ws-2", neighbour.path(percentEncoded: false), "out/CLAUDE.md"]
        )

        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "CLAUDE.md").path))
        #expect(try Data(contentsOf: neighbour.appending(path: "CLAUDE.md")) == Data("theirs\n".utf8))
        withExtendedLifetime(repo) {}
    }
}
