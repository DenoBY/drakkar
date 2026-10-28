import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite(
    "Workspaces of a folder of several repositories",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct GroupWorktreesTests {
    let manager = GitWorktreeManager(git: TempRepository.client, runner: TempRepository.runner, shell: "/bin/sh")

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

    private func root(isRepository: Bool = false) async throws -> Root {
        let folder = try await TempRepository(initialise: isRepository)
        for name in ["api", "web", "docs"] {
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
        rootCopy: [String]? = nil
    ) async throws -> GroupWorkspaceOptions {
        var rootPreferences = ProjectPreferences(root: root.url, setupCommand: rootSetup)
        rootPreferences.copyPaths = rootCopy
        var projects: [GroupProjectOptions] = []
        for name in names {
            let project = name.isEmpty ? root.url : root.project(name)
            projects.append(
                GroupProjectOptions(
                    project: project,
                    layout: try await manager.layout(for: project, settings: root.settings),
                    base: bases[name] ?? "main",
                    preferences: name.isEmpty ? rootPreferences : ProjectPreferences(root: project)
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
            allProjects: (isRepository ? [root.url] : []) + ["api", "web", "docs"].map(root.project)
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
            #expect(marker?.ports == created.ports)
        }
        #expect(created.ports != nil)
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
        #expect(folders.isEmpty)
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
        #expect(folders.isEmpty)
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
        #expect(RootFileLinks.isLink(".env", in: created.folder, root: root.url))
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

        let failed = try await manager.linkRootFiles(root.url, into: folder, leaving: leaving)

        #expect(failed.isEmpty)
        #expect(RootFileLinks.isLink("compose.yml", in: folder, root: root.url))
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

    @Test("A project added later gets a worktree in the folder on the workspace's branch, with its ports")
    func addsProject() async throws {
        let root = try await root()
        let options = try await options(root, projects: ["api"])
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let group = WorkspaceGroup(
            id: options.id,
            name: created.name,
            branch: created.branch,
            root: root.url,
            folder: created.folder,
            members: []
        )
        let docs = root.project("docs")
        let added = try await manager.addGroupProject(
            GroupProjectOptions(
                project: docs,
                layout: try await manager.layout(for: docs, settings: root.settings),
                base: "main",
                preferences: ProjectPreferences(root: docs)
            ),
            to: group,
            ports: created.ports
        )
        #expect(added.workspace.path.lastPathComponent == "docs")
        #expect(
            try await root.folder.git("rev-parse", "--abbrev-ref", "HEAD", in: added.workspace.path) == "feature/login"
        )
        let marker = try await manager.markers.read(in: added.workspace.path)
        #expect(marker?.groupID == options.id)
        #expect(marker?.ports == created.ports)
    }

    @Test("A root without git gives the folder its own CLAUDE.md and .claude; Carry takes their edits back to the root")
    func carriesRootAgentFiles() async throws {
        let root = try await root()
        try root.folder.write(".drakkar/setup.sh", "echo set up\n")
        let options = try await options(root, projects: ["api"], rootSetup: "sh .drakkar/setup.sh > root-setup.txt")
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let folder = created.folder
        #expect(created.root.failedCopies.isEmpty)
        // The root's `.drakkar/` comes along without git to note it; the root's setup does not run.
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
                atPath: folder.appending(path: ".drakkar/setup.sh").path(percentEncoded: false)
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
