import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite(
    "Workspaces of a folder of several repositories",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct GroupWorktreesTests {
    let manager = GitWorktreeManager(
        git: TempRepository.client,
        workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
        runner: TempRepository.appRunner,
        shell: "/bin/sh"
    )

    /// A folder holding `api`, `web` and `docs`, each a repository with one commit, and files of its own;
    /// workspaces go to a location beside it.
    private struct Root {
        let folder: TempRepository
        let settings: Settings
        var url: URL { folder.url }
        var location: URL { folder.sibling("location") }

        func project(_ name: String) -> URL {
            url.appending(path: name, directoryHint: .isDirectory)
        }
    }

    private func root(isRepository: Bool = false, projects: [String] = ["api", "web", "docs"]) async throws -> Root {
        let folder = try await TempRepository(initialise: isRepository)
        for name in projects {
            let project = folder.url.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try await TempRepository.git(["init", "--quiet", "--initial-branch=main"], in: project)
            try folder.write("README.md", "\(name)\n", in: project)
            try await folder.commitAll("init", in: project)
        }
        try folder.write("compose.yml", "services: {}\n")
        try folder.write("CLAUDE.md", "root rules\n")
        try folder.write(".claude/settings.json", "{}\n")
        if isRepository {
            try folder.write(".gitignore", "api/\nweb/\ndocs/\n")
            try await folder.git("add", ".gitignore", "CLAUDE.md", "compose.yml", ".claude")
            try await folder.git("commit", "--quiet", "-m", "root")
        }
        var settings = Settings()
        settings.worktreesFolder = folder.sibling("location").path(percentEncoded: false)
        return Root(folder: folder, settings: settings)
    }

    private func options(
        _ root: Root,
        projects names: [String],
        bases: [String: String] = [:],
        rootSetup: String? = nil,
        rootCopy: [String]? = nil,
        rootSync: [String]? = nil,
        setup: String? = nil
    ) async throws -> GroupWorkspaceOptions {
        var rootPreferences = ProjectPreferences(root: root.url, setupCommand: rootSetup)
        rootPreferences.copyPaths = rootCopy
        rootPreferences.syncPaths = rootSync
        var projects: [GroupProjectOptions] = []
        for name in names {
            let project = name.isEmpty ? root.url : root.project(name)
            projects.append(
                GroupProjectOptions(
                    project: project,
                    layout: try await manager.layout(for: project, settings: root.settings),
                    base: bases[name] ?? "main",
                    preferences: name.isEmpty ? rootPreferences : ProjectPreferences(root: project, setupCommand: setup)
                )
            )
        }
        let isRepository = names.contains("")
        return GroupWorkspaceOptions(
            branch: "feature/login",
            root: root.url,
            layout: try await manager.groupLayout(for: root.url, isRepository: isRepository, settings: root.settings),
            rootPreferences: rootPreferences,
            projects: projects,
            allProjects: (isRepository ? [root.url] : [])
                + HostFileProbe.byName(NestedRepositories.firstLevel(in: root.url))
        )
    }

    /// Prints what setup and teardown learn of the workspace: its projects, `PORT`, where the block starts and
    /// how many ports the project has.
    private static let printsEnvironment =
        #"printf '%s|%s|%s|%s' "$DRAKKAR_PROJECTS" "$PORT" "$DRAKKAR_GROUP_PORT_BASE" "$DRAKKAR_PORT_COUNT" > env.txt"#

    /// Makes a repository with one commit on the root's first level, as one cloned there later.
    private func addRepository(_ name: String, to root: Root) async throws -> URL {
        let project = root.project(name)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await TempRepository.git(["init", "--quiet", "--initial-branch=main"], in: project)
        try root.folder.write("README.md", "\(name)\n", in: project)
        try await root.folder.commitAll("init", in: project)
        return project
    }

    private func groupRecord(_ created: CreatedGroup, _ options: GroupWorkspaceOptions) -> WorkspaceGroup {
        WorkspaceGroup(
            id: options.id,
            name: created.name,
            branch: created.branch,
            root: options.root,
            folder: created.folder,
            members: options.orderedProjects.map { project in
                WorkspaceGroup.Member(
                    project: project.project,
                    worktree: WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: created.folder),
                    base: project.base
                )
            }
        )
    }

    private func add(
        _ name: String,
        to group: WorkspaceGroup,
        _ root: Root,
        place: Int,
        projects: [String],
        setup: String? = nil
    ) async throws -> CreatedWorkspace {
        let project = root.project(name)
        return try await manager.addGroupProject(
            GroupProjectOptions(
                project: project,
                layout: try await manager.layout(for: project, settings: root.settings),
                base: "main",
                preferences: ProjectPreferences(root: project, setupCommand: setup)
            ),
            to: group,
            place: place,
            projects: projects
        )
    }

    private func worktreeCount(_ project: URL) async throws -> Int {
        try await TempRepository.client.worktrees(in: project).count
    }

    private func branchExists(_ branch: String, in project: URL) async throws -> Bool {
        try await TempRepository.client.branchExists(branch, in: project)
    }

    @Test(
        "Two of three projects get worktrees in one folder on one branch, with one block of ports and links to the root's files"
    )
    func createsTwoOfThree() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api", "web"], rootSetup: "pwd > root-setup.txt")
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        #expect(created.name == "ws-1")
        #expect(created.branch == "feature/login")
        #expect(created.folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "location")
        let names = try FileManager.default.contentsOfDirectory(atPath: created.folder.path(percentEncoded: false))
        // docs is read from the root; the agent files take copies of their own, not links, noted beside them.
        #expect(Set(names) == ["api", "web", "compose.yml", "CLAUDE.md", ".claude", ".drakkar-notes"])
        let claude = created.folder.appending(path: "CLAUDE.md").path(percentEncoded: false)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: claude)) == nil)
        let link = try FileManager.default.destinationOfSymbolicLink(
            atPath: created.folder.appending(path: "compose.yml").path(percentEncoded: false)
        )
        #expect(URL(filePath: link).standardizedFileURL == root.url.appending(path: "compose.yml").standardizedFileURL)
        for name in ["api", "web"] {
            let worktree = created.folder.appending(path: name, directoryHint: .isDirectory)
            #expect(try await root.folder.git("rev-parse", "--abbrev-ref", "HEAD", in: worktree) == "feature/login")
            let marker = try await manager.markers.read(in: worktree)
            #expect(marker?.groupID == options.id)
            #expect(marker?.name == "ws-1")
            #expect(marker?.groupPorts == created.ports)
        }
        #expect(created.ports?.count == 30)
        #expect(created.members.map(\.workspace.path.lastPathComponent) == ["api", "web"])
        #expect(try await worktreeCount(root.project("docs")) == 1)
        // The root's setup is its window's: it does not run in the folder.
        #expect(created.root.setup == nil)
    }

    @Test("When the second project refuses, the first one's worktree, branch and the folder are removed again")
    func secondRefuses() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api", "web"], bases: ["web": "no-such-branch"])
        do {
            _ = try await manager.createGroup(options, progress: nil, added: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == root.project("web"))
            #expect(error.leftBehind.isEmpty)
        }
        #expect(try await worktreeCount(root.project("api")) == 1)
        #expect(try await !branchExists("feature/login", in: root.project("api")))
        let folders = try FileManager.default.contentsOfDirectory(
            atPath: options.layout.workspacesFolder(project: root.url).path(percentEncoded: false)
        )
        #expect(folders == [WorkspaceNumbers.fileName])
    }

    @Test("A worktree git will not remove at the rollback stays an ordinary workspace of its project")
    func keptAtRollback() async throws {
        let root = try await root()
        // Writes into every new worktree of api, so `worktree remove` without force refuses it.
        let hook = root.project("api").appending(path: ".git/hooks/post-checkout")
        try Data("#!/bin/sh\necho draft > draft.txt\n".utf8).write(to: hook)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        let options = try await options(root, projects: ["api", "web"], bases: ["web": "no-such-branch"])
        do {
            _ = try await manager.createGroup(options, progress: nil, added: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == root.project("web"))
            let kept = try #require(error.leftBehind.first?.worktree)
            #expect(kept.lastPathComponent == "api")
            let marker = try await manager.markers.read(in: kept)
            #expect(marker?.groupID == nil)
            #expect(marker?.name == "ws-1")
            #expect(marker?.branch == "feature/login")
        }
        #expect(try await worktreeCount(root.project("api")) == 2)
        #expect(try await branchExists("feature/login", in: root.project("api")))
    }

    @Test("A project whose post-checkout hook fails has its own worktree and branch taken back with the others")
    func hookRefuses() async throws {
        let root = try await root()
        // git makes web's worktree, then fails with the hook.
        let hook = root.project("web").appending(path: ".git/hooks/post-checkout")
        try Data("#!/bin/sh\necho refused >&2\nexit 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        let options = try await options(root, projects: ["api", "web"])
        do {
            _ = try await manager.createGroup(options, progress: nil, added: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == root.project("web"))
            #expect(error.leftBehind.isEmpty)
        }
        for name in ["api", "web"] {
            #expect(try await worktreeCount(root.project(name)) == 1)
            #expect(try await !branchExists("feature/login", in: root.project(name)))
        }
        let folders = try FileManager.default.contentsOfDirectory(
            atPath: options.layout.workspacesFolder(project: root.url).path(percentEncoded: false)
        )
        #expect(folders == [WorkspaceNumbers.fileName])
    }

    @Test("A branch taken in one project stops the creation before anything is made")
    func branchTaken() async throws {
        let root = try await root()
        try await root.folder.git("branch", "feature/login", in: root.project("web"))
        let options = try await options(root, projects: ["api", "web"])
        do {
            _ = try await manager.createGroup(options, progress: nil, added: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == root.project("web"))
            #expect(error.error == .branchTaken("feature/login"))
        }
        #expect(try await worktreeCount(root.project("api")) == 1)
        #expect(try await !branchExists("feature/login", in: root.project("api")))
    }

    @Test("The name is free in every project, chosen or not, and beside the other workspaces of the folder")
    func freeName() async throws {
        let root = try await root()
        try await root.folder.git("branch", "ws-1", in: root.project("docs"))
        var options = try await options(root, projects: ["api"])
        options.branch = nil
        try FileManager.default.createDirectory(
            at: options.layout.workspacesFolder(project: root.url).appending(path: "ws-2"),
            withIntermediateDirectories: true
        )
        #expect(try await manager.nextFreeGroupName(in: options, excluding: []) == "ws-3")
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        #expect(created.branch == "ws-3")
    }

    @Test(
        "A root that is a repository has its worktree as the folder, the others inside, kept out of its status, and no setup or copy"
    )
    func rootRepository() async throws {
        let root = try await root(isRepository: true)
        try root.folder.write("notes.txt", "todo\n")
        try root.folder.write(".env", "TOKEN=1\n")
        try root.folder.write(".git/info/exclude", "/.env\n")
        // Its window's copy list and setup do not run for a workspace.
        let options = try await options(
            root,
            projects: ["", "web"],
            rootSetup: "touch root-setup.txt",
            rootCopy: ["notes.txt"]
        )
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        #expect(created.root.setup == nil)
        #expect(!root.folder.exists("root-setup.txt", in: created.folder))
        #expect(try await root.folder.git("rev-parse", "--abbrev-ref", "HEAD", in: created.folder) == "feature/login")
        #expect(try await manager.markers.read(in: created.folder)?.groupID == options.id)
        #expect(created.members.map(\.workspace.path.lastPathComponent) == ["web"])
        // The root's untracked file is its own work: only what git ignores there is linked.
        #expect(!root.folder.exists("notes.txt", in: created.folder))
        #expect(RootLink.isLink(".env", in: created.folder, root: root.url))
        let exclude = try String(contentsOf: root.url.appending(path: ".git/info/exclude"), encoding: .utf8)
        for name in ["api", "web", "docs"] {
            #expect(exclude.contains("/\(name)/"))
        }
        // Nothing is untracked: the project inside and the link git ignores are left out.
        let status = try await root.folder.git("status", "--porcelain", in: created.folder)
        #expect(status == "")
    }

    @Test("The folder's links go and come back by themselves; the folder goes only once nothing else is in it")
    func folderLinksAndRemoval() async throws {
        let root = try await root()
        let folder = root.location.appending(path: "ivroshe/ws-9", directoryHint: .isDirectory)
        let leaving = ["api", "web", "docs"].map(root.project) + [root.location]

        let failed = try await manager.linkRootFiles(
            root.url,
            into: folder,
            leaving: leaving,
            preferences: ProjectPreferences(root: root.url)
        )

        #expect(failed.isEmpty)
        #expect(RootLink.isLink("compose.yml", in: folder, root: root.url))
        #expect(!root.folder.exists("CLAUDE.md", in: folder))
        try root.folder.write("draft.txt", "mine\n", in: folder)
        #expect(try await manager.groupFolderEntries(folder, root: root.url) == ["draft.txt"])
        #expect(
            await manager.rootLinks(among: ["compose.yml", "draft.txt"], in: folder, root: root.url) == ["compose.yml"]
        )

        try await manager.unlinkRootFiles(root.url, in: folder)
        #expect(!root.folder.exists("compose.yml", in: folder))
        #expect(try await !manager.removeGroupFolderIfEmpty(folder))
        try FileManager.default.removeItem(at: folder.appending(path: "draft.txt"))
        try root.folder.write(".DS_Store", "", in: folder)
        #expect(try await manager.removeGroupFolderIfEmpty(folder))
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        #expect(root.folder.exists("compose.yml"))
    }

    @Test(
        "A project added later gets a worktree in the folder on the workspace's branch, with the ten of its place in the block"
    )
    func addsProject() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api"])
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        let added = try await add(
            "docs",
            to: groupRecord(created, options),
            root,
            place: 1,
            projects: ["api", "docs"],
            setup: Self.printsEnvironment
        )
        #expect(added.workspace.path.lastPathComponent == "docs")
        #expect(
            try await root.folder.git("rev-parse", "--abbrev-ref", "HEAD", in: added.workspace.path) == "feature/login"
        )
        let marker = try await manager.markers.read(in: added.workspace.path)
        #expect(marker?.groupID == options.id)
        #expect(marker?.ports == block.part(1, size: 10))
        #expect(marker?.groupPorts == block)
        #expect(
            root.folder.read("env.txt", in: added.workspace.path) == "api\ndocs|\(block.base + 10)|\(block.base)|10"
        )
    }

    @Test("A project the folder got after the workspace was made takes a ten of its own outside the full block")
    func addsNewRepository() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api", "docs", "web"])
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        _ = try await addRepository("zeta", to: root)

        let added = try await add("zeta", to: groupRecord(created, options), root, place: 3, projects: [])

        let marker = try #require(try await manager.markers.read(in: added.workspace.path))
        let own = try #require(marker.ports)
        #expect(own.count == 10)
        #expect(!own.overlaps(block))
        #expect(marker.groupPorts == block)
    }

    /// Runs the setup that prints the environment in the worktree of `project` in `created`, as the folder's
    /// store does once the user answered for it.
    private func runSetup(of project: String, in created: CreatedGroup, _ root: Root, projects: [String]) async {
        let outcome = await manager.setup(
            created.folder.appending(path: project, directoryHint: .isDirectory),
            in: root.project(project),
            preferences: ProjectPreferences(root: root.project(project), setupCommand: Self.printsEnvironment),
            projects: projects
        )
        #expect(outcome?.succeeded == true)
    }

    @Test(
        "Each project's setup gets the chosen projects in the folder's order, its own ten ports and where the block starts"
    )
    func setupEnvironment() async throws {
        let root = try await root()
        // Asked in another order than the folder's: api, docs, web.
        let options = try await options(root, projects: ["web", "api"], setup: Self.printsEnvironment)
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        #expect(block.count == 30)
        #expect(created.root.ports == block)
        let (api, web) = (created.folder.appending(path: "api"), created.folder.appending(path: "web"))
        // The creation runs no setup: the folder's store runs them once the user answered "Run this setup?".
        #expect(created.members.allSatisfy { $0.setup == nil })
        #expect(root.folder.read("env.txt", in: api) == nil)
        for project in ["api", "web"] {
            await runSetup(of: project, in: created, root, projects: ["api", "web"])
        }
        #expect(root.folder.read("env.txt", in: api) == "api\nweb|\(block.base)|\(block.base)|10")
        // docs, not chosen, keeps its place: a later Add finds its ten free.
        #expect(root.folder.read("env.txt", in: web) == "api\nweb|\(block.base + 20)|\(block.base)|10")
        #expect(try await manager.markers.read(in: web)?.ports == block.part(2, size: 10))
        #expect(
            created.members.first { $0.workspace.path.lastPathComponent == "web" }?.ports == block.part(2, size: 10)
        )
    }

    @Test("A project whose name has a space is one line of DRAKKAR_PROJECTS")
    func nameWithSpace() async throws {
        let root = try await root(projects: ["my app", "web"])
        let options = try await options(root, projects: ["my app", "web"], setup: Self.printsEnvironment)
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        await runSetup(of: "my app", in: created, root, projects: ["my app", "web"])
        let app = created.folder.appending(path: "my app", directoryHint: .isDirectory)
        #expect(root.folder.read("env.txt", in: app) == "my app\nweb|\(block.base)|\(block.base)|10")
    }

    @Test("Run again takes the project's ten from its marker, even once a new repository comes first in the folder")
    func rerunKeepsTen() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["web"], setup: Self.printsEnvironment)
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        _ = try await addRepository("aaa", to: root)
        let web = created.folder.appending(path: "web", directoryHint: .isDirectory)

        let outcome = await manager.setup(
            web,
            in: root.project("web"),
            preferences: ProjectPreferences(root: root.project("web"), setupCommand: Self.printsEnvironment),
            projects: ["web"]
        )

        #expect(outcome?.succeeded == true)
        #expect(root.folder.read("env.txt", in: web) == "web|\(block.base + 20)|\(block.base)|10")
    }

    @Test("A workspace made before blocks of the folder gives every project, and one added, its one shared block")
    func oldSharedBlock() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api", "web"], setup: Self.printsEnvironment)
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let shared = PortBlock(base: try #require(created.ports).base, count: 10)
        for name in ["api", "web"] {
            let worktree = created.folder.appending(path: name, directoryHint: .isDirectory)
            var marker = try #require(try await manager.markers.read(in: worktree))
            marker.ports = shared
            marker.groupPorts = nil
            try await manager.markers.write(marker, in: worktree)
        }
        let web = created.folder.appending(path: "web", directoryHint: .isDirectory)

        let outcome = await manager.setup(
            web,
            in: root.project("web"),
            preferences: ProjectPreferences(root: root.project("web"), setupCommand: Self.printsEnvironment),
            projects: ["api", "web"]
        )
        let added = try await add("docs", to: groupRecord(created, options), root, place: 1, projects: [])

        #expect(outcome?.succeeded == true)
        #expect(root.folder.read("env.txt", in: web) == "api\nweb|\(shared.base)|\(shared.base)|10")
        let marker = try #require(try await manager.markers.read(in: added.workspace.path))
        #expect(marker.ports == shared)
        #expect(marker.groupPortBase == nil)
    }

    @Test("Delete freezes the teardown's projects and the project's ten with the trashed worktree")
    func teardownEnvironment() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api", "web"])
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let block = try #require(created.ports)
        let web = created.folder.appending(path: "web", directoryHint: .isDirectory)

        let result = await manager.remove(
            plan: [.teardown(web), .remove(web, force: .none)],
            in: root.project("web"),
            preferences: ProjectPreferences(root: root.project("web"), teardownCommand: "true"),
            trash: TrashRequest(root: root.location, batch: UUID()),
            projects: ["api", "web"]
        )

        let environment = try #require(result.trashed.first?.teardown?.environment)
        #expect(environment[WorkspaceEnvironment.projects] == "api\nweb")
        #expect(environment[WorkspaceEnvironment.port] == String(block.base + 20))
        #expect(environment[WorkspaceEnvironment.groupPortBase] == String(block.base))
        #expect(environment[WorkspaceEnvironment.portCount] == "10")
    }

    /// Returns true when `name` in `folder` is a folder or file of its own, not a link.
    private func isOwnEntry(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
            && (info.st_mode & S_IFMT) != S_IFLNK
    }

    @Test(
        "A root without git gives the folder its own copy of what its copy list matches and of its synced lines, not links; a line below the first level is refused"
    )
    func copiesAndSyncsRootFiles() async throws {
        let root = try await root()
        try root.folder.write(".idea/workspace.xml", "<project/>\n")
        try root.folder.write(".env", "TOKEN=1\n")
        try root.folder.write("notes/todo.md", "todo\n")
        try root.folder.write("config/app.yml", "app: 1\n")
        try root.folder.write("config/local.yml", "local: 1\n")
        let options = try await options(
            root,
            projects: ["api"],
            rootCopy: [".idea/", ".env*", "config/local.yml", ".claude/settings.local.json"],
            rootSync: ["notes"]
        )
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let folder = created.folder
        for name in [".idea", ".env", "notes"] {
            #expect(isOwnEntry(name, in: folder), "\(name) is a link")
        }
        #expect(
            try String(contentsOf: folder.appending(path: ".idea/workspace.xml"), encoding: .utf8) == "<project/>\n"
        )
        #expect(try String(contentsOf: folder.appending(path: "notes/todo.md"), encoding: .utf8) == "todo\n")
        #expect(RootLink.isLink("compose.yml", in: folder, root: root.url))
        // The rest of config/ would be missing beside a copy of one of its files: the folder stays a link.
        #expect(RootLink.isLink("config", in: folder, root: root.url))
        #expect(
            created.root.failedCopies == [FailedCopy(path: "config/local.yml", reason: PlainRootCopies.nestedReason)]
        )
        #expect(await AgentFilesSync(git: TempRepository.client).record(of: folder)?.roots.contains("notes") == true)
        #expect(
            try await manager.disk.rootFileNames(
                root.url,
                leaving: options.allProjects + [root.location],
                preferences: options.rootPreferences
            ) == ["compose.yml", "config"]
        )
    }

    @Test(
        "Copies of the root's files go with the folder while they are as copied; an edited one stays and is not taken again"
    )
    func removesUnchangedRootCopies() async throws {
        let root = try await root()
        try root.folder.write(".idea/workspace.xml", "<project/>\n")
        try root.folder.write(".env", "TOKEN=1\n")
        let options = try await options(root, projects: ["api"], rootCopy: [".idea/", ".env"])
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let folder = created.folder
        #expect(await manager.unchangedRootCopies(in: folder) == [".env", ".idea"])
        try root.folder.write(".idea/workspace.xml", "<project edited/>\n", in: folder)
        #expect(await manager.unchangedRootCopies(in: folder) == [".env"])

        try await manager.disk.removeOwnRootCopies(in: folder, roots: [])
        #expect(!root.folder.exists(".env", in: folder))
        #expect(!root.folder.exists(PlainRootCopies.notesName, in: folder))
        #expect(
            try String(contentsOf: folder.appending(path: ".idea/workspace.xml"), encoding: .utf8)
                == "<project edited/>\n"
        )
        #expect(
            try String(contentsOf: root.url.appending(path: ".idea/workspace.xml"), encoding: .utf8) == "<project/>\n"
        )

        // As after Undo: the edited copy is left as it is and never counts as Drakkar's.
        let failed = await manager.provideRootFiles(
            root.url,
            into: folder,
            leaving: options.allProjects + [root.location],
            preferences: options.rootPreferences
        )
        #expect(failed.isEmpty)
        #expect(isOwnEntry(".env", in: folder))
        #expect(
            try String(contentsOf: folder.appending(path: ".idea/workspace.xml"), encoding: .utf8)
                == "<project edited/>\n"
        )
        #expect(await manager.unchangedRootCopies(in: folder) == [".env"])
    }

    @Test("A root without git gives the folder its own CLAUDE.md and .claude; Carry takes their edits back to the root")
    func carriesRootAgentFiles() async throws {
        let root = try await root()
        try root.folder.write(".drakkar/workspace/setup.sh", "echo set up\n")
        let options = try await options(
            root,
            projects: ["api"],
            rootSetup: "sh .drakkar/workspace/setup.sh > root-setup.txt"
        )
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let folder = created.folder
        #expect(created.root.failedCopies.isEmpty)
        // The root's `.drakkar/workspace/` comes along without git to note it; the root's setup does not run.
        #expect(created.root.setup == nil)
        #expect(!root.folder.exists("root-setup.txt", in: folder))
        #expect(try String(contentsOf: folder.appending(path: "CLAUDE.md"), encoding: .utf8) == "root rules\n")
        #expect(
            FileManager.default.fileExists(
                atPath: folder.appending(path: ".claude/settings.json").path(percentEncoded: false)
            )
        )
        #expect(
            FileManager.default.fileExists(
                atPath: folder.appending(path: ".drakkar/workspace/setup.sh").path(percentEncoded: false)
            )
        )
        try Data("root rules\nand the workspace's\n".utf8).write(to: folder.appending(path: "CLAUDE.md"))
        try root.folder.write(".claude/skills/new/SKILL.md", "skill\n", in: folder)
        let sync = AgentFilesSync(git: TempRepository.client)
        let base = AgentFilesBase(folder: root.url, ref: "HEAD")
        // Without git no merge carries them by itself.
        guard case .unchanged = await sync.check(folder, base: base, mergedTip: nil) else {
            Issue.record("A folder without git was carried without Carry")
            return
        }
        #expect(try String(contentsOf: root.url.appending(path: "CLAUDE.md"), encoding: .utf8) == "root rules\n")
        let carry = try await sync.carry(.toBase, copy: folder, base: base)
        #expect(carry.conflicts.isEmpty)
        #expect(Set(carry.carried.map(\.path)) == ["CLAUDE.md", ".claude/skills/new/SKILL.md"])
        #expect(
            try String(contentsOf: root.url.appending(path: "CLAUDE.md"), encoding: .utf8)
                == "root rules\nand the workspace's\n"
        )
        #expect(
            try String(contentsOf: root.url.appending(path: ".claude/skills/new/SKILL.md"), encoding: .utf8)
                == "skill\n"
        )
    }
}
