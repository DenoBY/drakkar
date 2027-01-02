import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("GitWorktreeManager", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeManagerTests {
    let manager = GitWorktreeManager(
        git: TempRepository.client,
        workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
        runner: TempRepository.appRunner,
        shell: "/bin/sh"
    )

    /// A repository with one commit, its workspace layout under a root next to it, and empty preferences.
    private struct Project {
        let repo: TempRepository
        let layout: WorktreeLayout
        var preferences: ProjectPreferences

        var url: URL { repo.url }
        var root: URL { repo.sibling("root") }
    }

    private func project(settings: ((URL) -> Settings)? = nil) async throws -> Project {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        var defaults = Settings()
        defaults.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
        let chosen = settings?(repo.sibling("root")) ?? defaults
        let layout = try await manager.layout(for: repo.url, settings: chosen)
        return Project(repo: repo, layout: layout, preferences: ProjectPreferences(root: repo.url))
    }

    private func create(
        _ options: WorkspaceOptions = WorkspaceOptions(),
        in project: Project,
        progress: (@Sendable (CopyProgress) -> Void)? = nil
    ) async throws -> CreatedWorkspace {
        try await manager.create(
            options,
            in: project.url,
            layout: project.layout,
            preferences: project.preferences,
            progress: progress
        )
    }

    @Test("A post-checkout hook that fails takes back the worktree and branch git made, and the name is free again")
    func hookRefusesSingle() async throws {
        let project = try await project()
        // git makes the worktree, then fails with the hook.
        let hook = project.url.appending(path: ".git/hooks/post-checkout")
        try Data("#!/bin/sh\necho refused >&2\nexit 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        var options = WorkspaceOptions()
        options.name = "refused"
        options.branch = "feature/refused"
        await #expect(throws: (any Error).self) { try await create(options, in: project) }
        #expect(try await TempRepository.client.worktrees(in: project.url).count == 1)
        #expect(try await !TempRepository.client.branchExists("feature/refused", in: project.url))
        let folder = project.layout.workspacesFolder(project: project.url).appending(path: "refused")
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))

        try FileManager.default.removeItem(at: hook)
        let created = try await create(options, in: project)
        #expect(created.workspace.name == "refused")
    }

    // MARK: - Names and layout

    @Test("Next free name waits for a worktree being added: git cannot list one it has not finished")
    func nextFreeNameWaitsForAdd() async throws {
        let project = try await project()
        // What `git worktree add` leaves for a moment: git's folder for the worktree, not yet its files.
        let halfAdded = project.url.appending(path: ".git/worktrees/ws-9", directoryHint: .isDirectory)
        let (manager, url, layout) = (manager, project.url, project.layout)
        let named = Mutex<Task<String, any Error>?>(nil)
        try await manager.disk.addGate.run {
            try FileManager.default.createDirectory(at: halfAdded, withIntermediateDirectories: true)
            let checkout = url.deletingLastPathComponent().appending(path: "ws-9/.git").path(percentEncoded: false)
            try Data("\(checkout)\n".utf8).write(to: halfAdded.appending(path: "gitdir"))
            try Data().write(to: halfAdded.appending(path: "commondir"))
            named.withLock { task in
                task = Task { try await manager.nextFreeName(in: url, layout: layout) }
            }
            // Time for a look that does not wait to reach git.
            try await Task.sleep(for: .milliseconds(500))
            try FileManager.default.removeItem(at: halfAdded)
        }
        #expect(try await named.withLock { $0 }?.value == "ws-1")
    }

    @Test("Next free name skips folders in the root and the in-repository folder, branches and worktrees")
    func nextFreeName() async throws {
        let project = try await project()
        #expect(try await manager.nextFreeName(in: project.url, layout: project.layout) == "ws-1")
        try await project.repo.git("branch", "ws-2")
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: project.url.appending(path: ".worktrees/ws-3"),
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(
            at: project.layout.workspacesFolder(project: project.url).appending(path: "ws-4"),
            withIntermediateDirectories: true
        )
        #expect(try await manager.nextFreeName(in: project.url, layout: project.layout) == "ws-5")
        #expect(
            try await manager.nextFreeName(in: project.url, layout: project.layout, excluding: ["ws-5", "ws-6"])
                == "ws-7"
        )
    }

    @Test("Next free name skips an agents' folder an earlier workspace left with copies in it, not an empty one")
    func nextFreeNameSkipsAgentsFolders() async throws {
        let project = try await project()
        let agents = project.layout.workspacesFolder(project: project.url)
            .appending(path: WorktreeLocation.agentsFolder)
        let files = FileManager.default
        try files.createDirectory(at: agents.appending(path: "ws-1/agent-a1"), withIntermediateDirectories: true)
        try files.createDirectory(at: agents.appending(path: "ws-2"), withIntermediateDirectories: true)
        #expect(try await manager.nextFreeName(in: project.url, layout: project.layout) == "ws-2")
    }

    @Test(
        "An agent's child keeps its parent, parent branch, task and agent in its marker, then the agent's new session"
    )
    func childMarker() async throws {
        let project = try await project()
        let parent = try await create(WorkspaceOptions(base: "main"), in: project)
        let options = WorkspaceOptions(
            base: "ws-1",
            parent: parent.workspace.path,
            parentBranch: "ws-1",
            task: "Split the parser",
            createdBy: .agent,
            paneID: "pane-1",
            sessionID: "session-1"
        )
        let child = try await create(options, in: project)
        let marker = try #require(try await manager.markers.read(in: child.workspace.path))
        #expect(marker.parent == parent.workspace.path.resolvingSymlinksInPath().path(percentEncoded: false))
        #expect(marker.parentBranch == "ws-1")
        #expect(marker.task == "Split the parser")
        #expect(marker.createdBy == .agent)
        #expect(marker.paneID == "pane-1" && marker.sessionID == "session-1")
        let own = try #require(try await manager.markers.read(in: parent.workspace.path))
        #expect(own.parent == nil && own.createdBy == .user)
        #expect(own.paneID == nil && own.sessionID == nil)

        try await manager.setStandIn(AgentSeat(pane: "pane-2", session: "session-2"), of: child.workspace.path)
        let moved = try #require(try await manager.markers.read(in: child.workspace.path))
        #expect(moved.standIn == AgentSeat(pane: "pane-2", session: "session-2"))
        #expect(moved.paneID == "pane-1" && moved.sessionID == "session-1")
        #expect(moved.task == "Split the parser" && moved.id == marker.id)
    }

    @Test("Changes of one marker made at once all land in it")
    func concurrentMarkerChanges() async throws {
        let project = try await project()
        let path = try await create(WorkspaceOptions(base: "main"), in: project).workspace.path
        let manager = manager
        var branch = "ws-1"
        for round in 1...8 {
            let (old, renamed) = (branch, "ws-1-\(round)")
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await manager.setStandIn(AgentSeat(pane: "pane-\(round)"), of: path)
                }
                group.addTask { try await manager.renameMarkerBranch(old, to: renamed, of: path) }
                try await group.waitForAll()
            }
            branch = renamed
            let marker = try #require(try await manager.markers.read(in: path))
            #expect(marker.standIn == AgentSeat(pane: "pane-\(round)"))
            #expect(marker.branch == renamed)
        }
    }

    @Test("Creations at once get their own names: adding the worktrees takes turns")
    func concurrentCreate() async throws {
        let project = try await project()
        let (url, layout, preferences) = (project.url, project.layout, project.preferences)
        let made = try await withThrowingTaskGroup(of: CreatedWorkspace.self) { group in
            for name in ["a", "b", "c"] {
                group.addTask {
                    try await manager.create(
                        WorkspaceOptions(name: name, base: "main"),
                        in: url,
                        layout: layout,
                        preferences: preferences,
                        progress: nil
                    )
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(made.map(\.workspace.branch)) == ["a", "b", "c"])
        #expect(try await TempRepository.client.worktrees(in: url).count == 4)
    }

    @Test("Create puts the workspace under the root with a marker, hidden from Spotlight and Time Machine")
    func createUnderRoot() async throws {
        let project = try await project()
        #expect(project.layout.repoKey.hasPrefix("repo-"))

        let created = try await create(WorkspaceOptions(base: "main"), in: project)
        let path = project.root.appending(path: project.layout.repoKey).appending(
            path: "ws-1",
            directoryHint: .isDirectory
        )
        let id = try #require(created.workspace.markerID)
        #expect(created.workspace == Workspace(name: "ws-1", path: path, branch: "ws-1", isMain: false, markerID: id))
        #expect(try await project.repo.git("rev-parse", "--abbrev-ref", "HEAD", in: path) == "ws-1")

        let marker = try #require(try await TestMarkers(git: TempRepository.client).read(in: path))
        #expect(marker.id == id)
        #expect(marker.name == "ws-1")
        #expect(marker.branch == "ws-1")
        #expect(marker.base == "main")
        #expect(marker.projectRoot == project.url.resolvingSymlinksInPath().path(percentEncoded: false))

        #expect(project.repo.exists(".metadata_never_index", in: project.root))
        let values = try project.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(!(project.repo.read(".git/info/exclude") ?? "").contains("/.worktrees/"))
    }

    @Test("A relative Location keeps workspaces in the repository and hides the folder from status")
    func legacyLayout() async throws {
        let project = try await project { _ in
            var settings = Settings()
            settings.worktreesFolder = ".wt"
            return settings
        }
        #expect(project.layout.root == nil)
        _ = try await create(in: project)
        let created = try await create(in: project)
        #expect(created.workspace.path == project.url.appending(path: ".wt/ws-2", directoryHint: .isDirectory))
        let exclude = try #require(project.repo.read(".git/info/exclude"))
        #expect(exclude.components(separatedBy: "\n").filter { $0 == "/.wt/" }.count == 1)
    }

    @Test("A chosen branch is used as given; an invalid or existing one is refused")
    func chosenBranch() async throws {
        let project = try await project()
        let branch = BranchName.compose(type: "feature", name: "Login form")
        let created = try await create(WorkspaceOptions(branch: branch), in: project)
        #expect(created.workspace.branch == "feature/login-form")
        #expect(created.workspace.name == "ws-1")
        await #expect(throws: WorktreeError.invalidBranch("bad..name")) {
            try await create(WorkspaceOptions(branch: "bad..name"), in: project)
        }
        await #expect(throws: WorktreeError.branchTaken("feature/login-form")) {
            try await create(WorkspaceOptions(branch: "feature/login-form"), in: project)
        }
    }

    @Test("Create refuses a project without commits and a taken name")
    func createErrors() async throws {
        let empty = try await TempRepository()
        await #expect(throws: WorktreeError.needsFirstCommit) {
            try await manager.create(
                WorkspaceOptions(),
                in: empty.url,
                layout: WorktreeLayout(root: nil, repoKey: "empty"),
                preferences: ProjectPreferences(root: empty.url),
                progress: nil
            )
        }
        let project = try await project()
        _ = try await create(WorkspaceOptions(name: "fix"), in: project)
        await #expect(throws: WorktreeError.nameTaken("fix")) {
            try await create(WorkspaceOptions(name: "fix"), in: project)
        }
    }

    // MARK: - Copy

    @Test("Without settings the default files are copied; tracked files and a CLAUDE.local.md git sees are left alone")
    func defaultCopy() async throws {
        let project = try await project()
        try project.repo.write(".env", "SECRET=1\n")
        try project.repo.write(".env.local", "LOCAL=1\n")
        try project.repo.write(".claude/settings.local.json", "{}\n")
        try project.repo.write("CLAUDE.local.md", "notes\n")
        try project.repo.write(".env.example", "TRACKED=1\n")
        try project.repo.write("other.txt", "not copied\n")
        try await project.repo.git("add", ".env.example")
        try await project.repo.git("commit", "--quiet", "-m", "example")
        try project.repo.write(".env.example", "CHANGED=1\n")

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(project.repo.read(".env", in: path) == "SECRET=1\n")
        #expect(project.repo.read(".env.local", in: path) == "LOCAL=1\n")
        #expect(project.repo.read(".claude/settings.local.json", in: path) == "{}\n")
        // A preset now: synced only when git ignores it.
        #expect(!project.repo.exists("CLAUDE.local.md", in: path))
        #expect(project.repo.read(".env.example", in: path) == "TRACKED=1\n")
        #expect(!project.repo.exists("other.txt", in: path))
        #expect(created.failedCopies.isEmpty)
        #expect(created.copied.files == 3)
    }

    @Test("A CLAUDE.local.md git ignores comes as the workspace's agent file, not as a copy")
    func ignoredLocalInstructionsAreAgentFiles() async throws {
        let project = try await project()
        try project.repo.write(".gitignore", "CLAUDE.local.md\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write(".env", "SECRET=1\n")
        try project.repo.write("CLAUDE.local.md", "notes\n")

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(project.repo.read("CLAUDE.local.md", in: path) == "notes\n")
        #expect(created.copied.files == 1)
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: path))
        #expect(record.roots == ["CLAUDE.local.md"])
    }

    @Test(
        """
        With .claude/ ignored, a copy list naming it leaves the folder to the agent files \
        but copies settings.local.json
        """
    )
    func ignoredClaudeFolderInCopyList() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", ".claude/\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write(".claude/settings.local.json", "{}\n")
        try project.repo.write(".claude/skills/build/SKILL.md", "skill\n")
        project.preferences.copyPaths = [".claude/"]

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(project.repo.read(".claude/settings.local.json", in: path) == "{}\n")
        #expect(project.repo.read(".claude/skills/build/SKILL.md", in: path) == "skill\n")
        #expect(created.copied.files == 1)
        #expect(created.failedCopies.isEmpty)
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: path))
        #expect(record.roots == [".claude"])
    }

    @Test("A folder is copied whole with progress; the project's list wins over the defaults")
    func copyFolderWithProgress() async throws {
        var project = try await project()
        for index in 0..<50 {
            try project.repo.write("node_modules/pkg\(index)/index.js", String(repeating: "x", count: 100))
        }
        try project.repo.write(".env", "SECRET=1\n")
        project.preferences.copyPaths = ["node_modules/"]
        let reports = Mutex<[CopyProgress]>([])

        let created = try await create(in: project) { progress in reports.withLock { $0.append(progress) } }
        #expect(project.repo.exists("node_modules/pkg49/index.js", in: created.workspace.path))
        #expect(!project.repo.exists(".env", in: created.workspace.path))
        #expect(created.copied == CopyProgress(files: 50, bytes: 5_000))
        #expect(reports.withLock { $0.last } == CopyProgress(files: 50, bytes: 5_000))
    }

    @Test("A folder with a .git entry is never copied, even inside a matched folder; it is reported")
    func nestedRepositoryNotCopied() async throws {
        var project = try await project()
        try project.repo.write(".claude/settings.local.json", "{}\n")
        try project.repo.write(".claude/worktrees/agent-a1/.git", "gitdir: /elsewhere\n")
        try project.repo.write(".claude/worktrees/agent-a1/draft.txt", "draft\n")
        try project.repo.write("vendor/lib/.git/HEAD", "ref: refs/heads/main\n")
        try project.repo.write("vendor/lib/code.txt", "code\n")
        project.preferences.copyPaths = [".claude/", "vendor/lib/"]
        project.preferences.syncPaths = []

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(project.repo.read(".claude/settings.local.json", in: path) == "{}\n")
        #expect(!project.repo.exists(".claude/worktrees/agent-a1", in: path))
        #expect(!project.repo.exists("vendor/lib", in: path))
        let skipped = created.failedCopies.filter { $0.reason == WorkspaceFileCopier.nestedRepositoryReason }.map(
            \.path
        )
        #expect(skipped.sorted() == [".claude/worktrees/agent-a1", "vendor/lib"])
    }

    @Test("Copied lines inside a synced folder git ignores are left to the sync, except what it never carries")
    func copiedInsideSynced() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", "docs/private/\n.claude/\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write("docs/private/plan.md", "plan\n")
        try project.repo.write("docs/private/drafts/one.md", "one\n")
        try project.repo.write(".claude/settings.local.json", "{}\n")
        try project.repo.write(".claude/skills/build/SKILL.md", "skill\n")
        project.preferences.copyPaths = ["docs/private/drafts/", ".claude/skills/", ".claude/settings.local.json"]
        project.preferences.syncPaths = ["docs/private"]

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(created.copied.files == 1)
        #expect(project.repo.read(".claude/settings.local.json", in: path) == "{}\n")
        #expect(project.repo.read("docs/private/drafts/one.md", in: path) == "one\n")
        #expect(project.repo.read(".claude/skills/build/SKILL.md", in: path) == "skill\n")
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: path))
        #expect(record.roots == ["docs/private", ".claude"])
    }

    @Test("A preset switched to copied is cloned and not synced; a removed one gets neither")
    func presetModes() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write("CLAUDE.md", "rules\n")
        try project.repo.write(".claude/skills/build/SKILL.md", "skill\n")
        project.preferences.copyPaths = [".claude/"]
        project.preferences.syncPaths = []
        project.preferences.removedPresets = ["CLAUDE.md"]

        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(project.repo.read(".claude/skills/build/SKILL.md", in: path) == "skill\n")
        #expect(!project.repo.exists("CLAUDE.md", in: path))
        #expect(await AgentFilesSync(git: TempRepository.client).record(of: path) == nil)
    }

    @Test("The repository's .worktreeinclude decides what is copied")
    func worktreeInclude() async throws {
        var project = try await project()
        try project.repo.write(".worktreeinclude", "# local\nconfig/*.local\n")
        try project.repo.write("config/app.local", "1\n")
        try project.repo.write(".env", "SECRET=1\n")
        project.preferences.copyPaths = [".env"]

        let created = try await create(in: project)
        #expect(project.repo.exists("config/app.local", in: created.workspace.path))
        #expect(!project.repo.exists(".env", in: created.workspace.path))
    }

    @Test(
        "A .drakkar/workspace/ pattern in the copy list is left out; the workspace gets .drakkar/workspace/ as Drakkar copies it"
    )
    func drakkarFolderPatternDropped() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/serve.sh", "serve\n")
        try project.repo.write(".env", "SECRET=1\n")
        project.preferences.copyPaths = [".env", ".drakkar/workspace/"]
        #expect(
            ProjectWorkspaceSettings.onDisk(project: project.url, preferences: project.preferences).copy == [".env"]
        )

        let created = try await create(in: project)
        #expect(project.repo.read(".drakkar/workspace/serve.sh", in: created.workspace.path) == "serve\n")
        #expect(project.repo.exists(".env", in: created.workspace.path))
    }

    @Test("A copied line waiting for Allow brings only what git ignores until its files are kept out of git")
    func markedCopyLine() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", ".env.local\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write(".env.testing", "TEST=1\n")
        try project.repo.write(".env.local", "LOCAL=1\n")
        try project.repo.write("vendor/lib.php", "lib\n")
        project.preferences.copyPaths = [".env*", "vendor/"]
        project.preferences.pendingLines = [".env*"]

        let held = try await create(WorkspaceOptions(name: "held"), in: project)
        #expect(!project.repo.exists(".env.testing", in: held.workspace.path))
        #expect(project.repo.read(".env.local", in: held.workspace.path) == "LOCAL=1\n")
        // A line of the user's own brings what git sees.
        #expect(project.repo.read("vendor/lib.php", in: held.workspace.path) == "lib\n")
        #expect(held.failedCopies.isEmpty)

        let exclude = project.url.appending(path: ".git/info/exclude")
        try await InfoExclude.apply(.path(".env.testing"), to: exclude)
        let allowed = try await create(WorkspaceOptions(name: "allowed"), in: project)
        #expect(project.repo.read(".env.testing", in: allowed.workspace.path) == "TEST=1\n")
    }

    @Test("A mark on a copied line whose file went into .gitignore holds nothing back")
    func markedCopyLineIgnored() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", ".env.testing\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write(".env.testing", "TEST=1\n")
        project.preferences.copyPaths = [".env.testing"]
        project.preferences.pendingLines = [".env.testing"]

        let created = try await create(in: project)
        #expect(project.repo.read(".env.testing", in: created.workspace.path) == "TEST=1\n")
    }

    // MARK: - Setup

    @Test("Setup typed in Drakkar runs with the workspace name and number in its environment")
    func preferencesSetup() async throws {
        var project = try await project()
        project.preferences.setupCommand = #"echo "$DRAKKAR_WORKSPACE $DRAKKAR_WORKSPACE_INDEX $HOME" > setup.txt"#
        let created = try await create(in: project)
        #expect(created.setup?.succeeded == true)
        let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
        #expect(project.repo.read("setup.txt", in: created.workspace.path) == "ws-1 1 \(home)\n")
    }

    @Test("Setup gets its command byte for byte: й in it stays one composed letter")
    func setupKeepsComposedLetters() async throws {
        var project = try await project()
        project.preferences.setupCommand = "printf '%s' 'й' > setup.txt"
        let created = try await create(in: project)
        #expect(created.setup?.succeeded == true)
        let written = try Data(contentsOf: created.workspace.path.appending(path: "setup.txt"))
        #expect(written == Data("й".utf8))
    }

    @Test("Setup from .drakkar/workspace/workspace.json runs only once its exact text is approved")
    func repositorySetupNeedsApproval() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "touch ran.txt"}"#)
        try await project.repo.commitAll("workspace settings")
        project.preferences.setupCommand = "touch preferences.txt"
        let commands = WorkspaceCommands(setup: "touch ran.txt", teardown: nil)

        let first = try await create(in: project)
        #expect(first.setup == .needsApproval(command: "touch ran.txt", commands: commands))
        #expect(!project.repo.exists("ran.txt", in: first.workspace.path))
        #expect(!project.repo.exists("preferences.txt", in: first.workspace.path))

        // Other text is not an approval, however close.
        project.preferences.approvedCommands = [WorkspaceCommands(setup: "touch ran.txt ", teardown: nil)]
        let refused = try await create(in: project)
        #expect(refused.setup == .needsApproval(command: "touch ran.txt", commands: commands))

        project.preferences.approvedCommands = [commands]
        let second = try await create(in: project)
        #expect(second.setup?.succeeded == true)
        #expect(project.repo.exists("ran.txt", in: second.workspace.path))

        let later = await manager.setup(
            first.workspace.path,
            in: project.url,
            preferences: project.preferences,
            projects: nil
        )
        #expect(later?.succeeded == true)
        #expect(project.repo.exists("ran.txt", in: first.workspace.path))
    }

    @Test("The full setup runs only when asked, in the workspace with its key and ports; none without one")
    func fullSetupEnvironment() async throws {
        var project = try await project()
        project.preferences.fullSetupCommand =
            #"printf '%s %s %s' "$DRAKKAR_WORKSPACE_KEY" "$PORT" "$DRAKKAR_PORT_BASE" > full.txt"#
        let created = try await create(in: project)
        let path = created.workspace.path
        #expect(created.setup == nil)
        #expect(!project.repo.exists("full.txt", in: path))
        let ports = try #require(created.ports)

        let outcome = await manager.fullSetup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome?.succeeded == true)
        let key = try #require(WorkspaceEnvironment.variables(for: path)[WorkspaceEnvironment.key])
        #expect(project.repo.read("full.txt", in: path) == "\(key) \(ports.base) \(ports.base)")

        project.preferences.fullSetupCommand = nil
        #expect(await manager.fullSetup(path, in: project.url, preferences: project.preferences, projects: nil) == nil)
    }

    @Test(
        "A full setup from .drakkar/workspace/workspace.json runs once approved with the setup; changed, it asks again"
    )
    func fullSetupNeedsApproval() async throws {
        var project = try await project()
        try project.repo.write(
            ".drakkar/workspace/workspace.json",
            #"{"setup": "touch setup.txt", "fullSetup": "touch full.txt"}"#
        )
        try await project.repo.commitAll("workspace settings")
        let path = try await create(in: project).workspace.path
        let unapproved = await manager.fullSetup(path, in: project.url, preferences: project.preferences, projects: nil)
        guard case .needsApproval("touch full.txt", let asked, _) = unapproved else {
            Issue.record("expected a question")
            return
        }
        #expect(asked == WorkspaceCommands(setup: "touch setup.txt", teardown: nil, fullSetup: "touch full.txt"))
        #expect(!project.repo.exists("full.txt", in: path))

        try approve(&project)
        let approved = await manager.fullSetup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(approved?.succeeded == true)
        #expect(project.repo.exists("full.txt", in: path))
        #expect(!project.repo.exists("setup.txt", in: path))

        try project.repo.write(
            ".drakkar/workspace/workspace.json",
            #"{"setup": "touch setup.txt", "fullSetup": "touch other.txt"}"#
        )
        let changed = await manager.fullSetup(path, in: project.url, preferences: project.preferences, projects: nil)
        guard case .needsApproval("touch other.txt", _, _) = changed else {
            Issue.record("expected a question")
            return
        }
        #expect(!project.repo.exists("other.txt", in: path))
        let setup = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        guard case .needsApproval = setup else {
            Issue.record("expected a question")
            return
        }
    }

    @Test("An approval covers the scripts in .drakkar/workspace/: a changed script asks again")
    func approvalCoversScripts() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "touch ran.txt\n")
        let fingerprints = ScriptsFolder.fingerprints(in: project.url)
        #expect(Set(fingerprints.keys) == [".drakkar/workspace/setup.sh"])

        // An approval from before fingerprints existed has none: it asks again.
        project.preferences.approvedCommands = [
            WorkspaceCommands(setup: "sh .drakkar/workspace/setup.sh", teardown: nil)
        ]
        let old = try await create(in: project)
        guard case .needsApproval(_, let asked, _) = old.setup else {
            Issue.record("expected a question")
            return
        }
        #expect(asked.files == fingerprints)
        #expect(asked.changedFiles(since: project.preferences.approvedCommands) == [".drakkar/workspace/setup.sh"])

        project.preferences.approvedCommands = [asked]
        let approved = try await create(in: project)
        #expect(approved.setup?.succeeded == true)
        #expect(project.repo.exists("ran.txt", in: approved.workspace.path))

        try project.repo.write(".drakkar/workspace/setup.sh", "touch changed.txt\n")
        let changed = try await create(in: project)
        guard case .needsApproval(_, let again, _) = changed.setup else {
            Issue.record("expected a question")
            return
        }
        #expect(again.changedFiles(since: project.preferences.approvedCommands) == [".drakkar/workspace/setup.sh"])
        #expect(!project.repo.exists("changed.txt", in: changed.workspace.path))
    }

    @Test("Commands waiting for Allow stand in for the user's and ask before they run; approved, they run")
    func pendingCommandsAsk() async throws {
        var project = try await project()
        project.preferences.setupCommand = "touch mine.txt"
        project.preferences.pendingCommands = PendingWorkspaceCommands(
            by: .agent(.claude),
            setup: "touch agent.txt\n",
            teardown: nil
        )
        let commands = WorkspaceCommands(setup: "touch agent.txt", teardown: nil)

        let first = try await create(in: project)
        #expect(first.setup == .needsApproval(command: "touch agent.txt", commands: commands, origin: .agent(.claude)))
        #expect(!project.repo.exists("agent.txt", in: first.workspace.path))
        #expect(!project.repo.exists("mine.txt", in: first.workspace.path))

        project.preferences.approvedCommands = [commands]
        let second = try await create(in: project)
        #expect(second.setup?.succeeded == true)
        #expect(project.repo.exists("agent.txt", in: second.workspace.path))
        #expect(!project.repo.exists("mine.txt", in: second.workspace.path))
    }

    @Test("A setup an agent asks to change runs as it was; one it adds asks first, whatever was approved before")
    func requestLeavesWorkingSetup() async throws {
        var project = try await project()
        project.preferences.setupCommand = "touch mine.txt"
        project.preferences.ask([.setup: "touch agent.txt"])
        let first = try await create(in: project)
        #expect(first.setup?.succeeded == true)
        #expect(project.repo.exists("mine.txt", in: first.workspace.path))
        #expect(!project.repo.exists("agent.txt", in: first.workspace.path))

        project.preferences.setupCommand = nil
        let commands = WorkspaceCommands(setup: "touch agent.txt", teardown: nil)
        project.preferences.approvedCommands = [commands]
        let second = try await create(in: project)
        #expect(second.setup == .needsApproval(command: "touch agent.txt", commands: commands, origin: .agent(.claude)))
        #expect(!project.repo.exists("agent.txt", in: second.workspace.path))
    }

    @Test("A teardown an agent asks to remove still runs at Delete; after Allow it is gone")
    func teardownWaitingToGoRuns() async throws {
        var project = try await project()
        let mark = project.root.appending(path: "teardown.txt")
        let command = "touch '\(mark.path(percentEncoded: false))'"
        project.preferences.teardownCommand = command
        project.preferences.ask([.teardown: nil])
        let first = try await create(in: project).workspace.path
        let ran = await manager.remove(
            plan: [.teardown(first), .remove(first, force: .none, confirmed: [])],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(ran.completed)
        #expect(FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)))

        try FileManager.default.removeItem(at: mark)
        project.preferences.teardownCommand = nil
        project.preferences.commandsRequest = nil
        let second = try await create(in: project).workspace.path
        let gone = await manager.remove(
            plan: [.teardown(second), .remove(second, force: .none, confirmed: [])],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(gone.completed)
        #expect(!FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)))
    }

    @Test("Allowed commands kept in Drakkar run only with the scripts in .drakkar/workspace/ they were approved with")
    func checkedCommandsCoverScripts() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "touch ran.txt\n")
        project.preferences.setupCommand = "sh .drakkar/workspace/setup.sh"
        project.preferences.commandsCheckScripts = true
        let commands = WorkspaceCommands(
            setup: "sh .drakkar/workspace/setup.sh",
            teardown: nil,
            files: ScriptsFolder.fingerprints(in: project.url)
        )
        project.preferences.approvedCommands = [commands]

        let approved = try await create(in: project)
        #expect(approved.setup?.succeeded == true)
        #expect(project.repo.exists("ran.txt", in: approved.workspace.path))

        try project.repo.write(".drakkar/workspace/setup.sh", "touch changed.txt\n")
        let changed = try await create(in: project)
        guard case .needsApproval(_, let again, .thisMac) = changed.setup else {
            Issue.record("expected a question")
            return
        }
        #expect(again.changedFiles(since: project.preferences.approvedCommands) == [".drakkar/workspace/setup.sh"])
        #expect(!project.repo.exists("changed.txt", in: changed.workspace.path))
    }

    /// A project whose committed `.drakkar/workspace/setup.sh` writes `old` into `which.txt` while the main
    /// checkout's writes `new`, with that setup approved.
    private func projectWithChangedScript() async throws -> Project {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "echo old > which.txt\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo new > which.txt\n")
        try project.repo.write(".drakkar/workspace/nested/extra.sh", "extra\n")
        try approve(&project)
        return project
    }

    private func approve(_ project: inout Project) throws {
        let settings = ProjectWorkspaceSettings.onDisk(project: project.url, preferences: project.preferences)
        guard case .repository(let commands) = settings.commandSource else {
            throw WorktreeError.notAWorkspace(project.url)
        }
        project.preferences.approvedCommands = [commands]
    }

    @Test("An approved setup runs the main checkout's .drakkar/workspace/ over what the workspace's branch has")
    func drakkarFolderIsCopied() async throws {
        let project = try await projectWithChangedScript()
        let created = try await create(in: project)
        #expect(created.setup?.succeeded == true)
        #expect(project.repo.read("which.txt", in: created.workspace.path) == "new\n")
        #expect(project.repo.read(".drakkar/workspace/nested/extra.sh", in: created.workspace.path) == "extra\n")
        #expect(created.failedCopies.isEmpty)
    }

    @Test("A file in .drakkar/ outside workspace/ changes no fingerprint")
    func otherFilesChangeNoFingerprint() async throws {
        let project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "setup\n")
        let fingerprints = ScriptsFolder.fingerprints(in: project.url)
        let contents = ScriptsFolder.contents(in: project.url)
        #expect(Array(fingerprints.keys) == [".drakkar/workspace/setup.sh"])

        try project.repo.write(".drakkar/automations/logs/PROMPT.md", "prompt\n")
        #expect(ScriptsFolder.fingerprints(in: project.url) == fingerprints)
        #expect(ScriptsFolder.contents(in: project.url) == contents)
        #expect(ScriptsFolder.files(in: project.url) == [".drakkar/workspace/setup.sh"])
    }

    @Test("A new workspace gets the main checkout's .drakkar/workspace/ and nothing else of .drakkar/")
    func otherFilesAreNotMirrored() async throws {
        let project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "setup\n")
        try project.repo.write(".drakkar/automations/PROMPT.md", "prompt\n")
        let path = try await create(in: project).workspace.path
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "setup\n")
        #expect(!project.repo.exists(".drakkar/automations", in: path))
    }

    @Test("Making .drakkar/workspace/ the main checkout's leaves the rest of the workspace's .drakkar/")
    func otherFilesAreNotErased() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "echo old > which.txt\n")
        try project.repo.write(".drakkar/automations/PROMPT.md", "branch\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo new > which.txt\n")
        try project.repo.write(".drakkar/automations/PROMPT.md", "main\n")
        try approve(&project)

        let path = try await create(in: project).workspace.path
        #expect(project.repo.read("which.txt", in: path) == "new\n")
        #expect(project.repo.read(".drakkar/automations/PROMPT.md", in: path) == "branch\n")

        try project.repo.write(".drakkar/own.md", "not in git\n", in: path)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo newer > which.txt\n")
        #expect(manager.disk.mirror(from: project.url, to: path).isEmpty)
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "echo newer > which.txt\n")
        #expect(project.repo.read(".drakkar/own.md", in: path) == "not in git\n")
    }

    @Test("A link at .drakkar is replaced by the folder: nothing is written through it")
    func mirrorReplacesLinkedHolder() async throws {
        let project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "setup\n")
        let elsewhere = project.repo.sibling("elsewhere")
        let workspace = project.repo.sibling("linked-workspace")
        try project.repo.write("workspace/old.sh", "old\n", in: elsewhere)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: workspace.appending(path: ".drakkar"),
            withDestinationURL: elsewhere
        )

        #expect(manager.disk.mirror(from: project.url, to: workspace).isEmpty)
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: workspace) == "setup\n")
        #expect(project.repo.read("workspace/old.sh", in: elsewhere) == "old\n")
        #expect(!project.repo.exists("workspace/setup.sh", in: elsewhere))
    }

    @Test("Without a setup the new workspace keeps its branch's .drakkar/workspace/ and starts with no change")
    func drakkarFolderStaysWithoutSetup() async throws {
        let project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "old\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(".drakkar/workspace/setup.sh", "new\n")
        let created = try await create(in: project)
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: created.workspace.path) == "old\n")
        #expect(try await TempRepository.client.status(in: created.workspace.path).changes.isEmpty)
    }

    @Test("Run setup now keeps an uncommitted edit to the workspace's .drakkar/workspace/ and does not run")
    func drakkarFolderKeepsEdits() async throws {
        let project = try await projectWithChangedScript()
        let path = try await create(in: project).workspace.path
        try project.repo.write(".drakkar/workspace/setup.sh", "echo agent > which.txt\n", in: path)

        let outcome = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome == .keptChanges(path: ".drakkar/workspace/setup.sh"))
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "echo agent > which.txt\n")
    }

    @Test("An edit to a .drakkar/workspace/ that .gitignore hides is kept: git's status alone does not see it")
    func ignoredFolderKeepsEdits() async throws {
        var project = try await project()
        try project.repo.write(".gitignore", ".drakkar/workspace/\n")
        try await project.repo.commitAll("ignore")
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo main > which.txt\n")
        try approve(&project)
        let path = try await create(in: project).workspace.path
        try project.repo.write(".drakkar/workspace/setup.sh", "echo agent > which.txt\n", in: path)

        let outcome = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome == .keptChanges(path: ".drakkar/workspace/setup.sh"))
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "echo agent > which.txt\n")
    }

    @Test("A copy Drakkar never noted is replaced only where the commit has the files; untracked ones stay")
    func unnotedCopyIsKept() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo one > which.txt\n")
        try approve(&project)
        let path = try await create(in: project).workspace.path
        let record = try await TempRepository.client.gitPath(WorktreeMarkers.copiedFolderFile, in: path)
        try FileManager.default.removeItem(at: record)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo two > which.txt\n")
        try approve(&project)

        let outcome = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome == .keptChanges(path: ".drakkar/workspace/setup.sh"))
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "echo one > which.txt\n")
    }

    @Test("A setup typed in Drakkar runs the main checkout's .drakkar/workspace/ too, not its branch's")
    func ownSetupGetsMainScripts() async throws {
        var project = try await project()
        try project.repo.write(".drakkar/workspace/setup.sh", "echo old > which.txt\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(".drakkar/workspace/setup.sh", "echo new > which.txt\n")
        project.preferences.setupCommand = "sh .drakkar/workspace/setup.sh"
        let created = try await create(in: project)
        #expect(created.setup?.succeeded == true)
        #expect(project.repo.read("which.txt", in: created.workspace.path) == "new\n")
    }

    /// Where the teardown of ``workspaceWithRewrittenTeardown()`` writes who ran it.
    private func teardownMark(of project: Project) -> URL {
        project.root.appending(path: "teardown.txt")
    }

    /// A project whose committed `.drakkar/workspace/teardown.sh` writes `old` into its mark while the main
    /// checkout's writes `new`, with that teardown approved, and a workspace whose agent rewrote it.
    private func workspaceWithRewrittenTeardown() async throws -> (Project, URL) {
        var project = try await project()
        let markPath = teardownMark(of: project).path(percentEncoded: false)
        try project.repo.write(".drakkar/workspace/teardown.sh", "echo old > '\(markPath)'\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(
            ".drakkar/workspace/workspace.json",
            #"{"teardown": "sh .drakkar/workspace/teardown.sh"}"#
        )
        try project.repo.write(".drakkar/workspace/teardown.sh", "echo new > '\(markPath)'\n")
        try approve(&project)
        let path = try await create(in: project).workspace.path
        try project.repo.write(".drakkar/workspace/teardown.sh", "echo agent > '\(markPath)'\n", in: path)
        return (project, path)
    }

    @Test("Teardown moves the agent's rewrite aside into .drakkar.kept/ at Delete; the purge runs the approved script")
    func teardownSetsEditsAside() async throws {
        let (project, path) = try await workspaceWithRewrittenTeardown()
        let mark = teardownMark(of: project)
        try project.repo.write(".drakkar/own.md", "own\n", in: path)
        let confirmed = Set(try await TempRepository.client.status(in: path).changes.map(\.path))

        let result = await manager.remove(
            plan: [.teardown(path), .remove(path, force: .dirty, confirmed: confirmed)],
            in: project.url,
            preferences: project.preferences,
            trash: TrashRequest(root: project.root, batch: UUID()),
            projects: nil
        )
        #expect(result.completed)
        #expect(result.steps.first?.outcome == .teardownAtPurge)
        #expect(!FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)))
        #expect(
            result.steps.first?.setAside
                == SetAsideScripts(file: ".drakkar/workspace/teardown.sh", folder: ".drakkar.kept")
        )
        let record = try #require(result.trashed.first)
        #expect(project.repo.read(".drakkar.kept/teardown.sh", in: record.trashedFolder)?.contains("agent") == true)
        // Only the folder Drakkar sends goes aside.
        #expect(project.repo.read(".drakkar/own.md", in: record.trashedFolder) == "own\n")
        #expect(!project.repo.exists(".drakkar.kept/own.md", in: record.trashedFolder))
        // An agent's `git add -A` leaves it out.
        #expect(project.repo.read(".git/info/exclude")?.contains("/.drakkar.kept*/") == true)

        let purged = await manager.purge(result.trashed, teardown: .run(limit: .seconds(600)))
        #expect(purged.failures.isEmpty)
        #expect((try? String(contentsOf: mark, encoding: .utf8)) == "new\n")
    }

    @Test("Only .drakkar.kept and .drakkar.kept-<number> are folders a teardown moved aside")
    func setAsideNames() {
        #expect(DrakkarFolder.isSetAside(".drakkar.kept/teardown.sh"))
        #expect(DrakkarFolder.isSetAside(".drakkar.kept-12/a"))
        #expect(DrakkarFolder.isSetAside(".drakkar.kept"))
        #expect(!DrakkarFolder.isSetAside(".drakkar.kept-/a"))
        #expect(!DrakkarFolder.isSetAside(".drakkar.kept-x/a"))
        #expect(!DrakkarFolder.isSetAside(".drakkar.keptsecret/a"))
        #expect(!DrakkarFolder.isSetAside("src/.drakkar.kept/a"))
    }

    @Test("Teardown that cannot move the rewrite aside does not run and says so")
    func teardownKeepsEditsWhenStuck() async throws {
        let (project, path) = try await workspaceWithRewrittenTeardown()
        let mark = teardownMark(of: project)
        let folder = path.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        let result = await manager.remove(
            plan: [.teardown(path)],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(result.steps.first?.outcome == .teardown(.keptChanges(path: ".drakkar/workspace/teardown.sh")))
        #expect(!FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)))
        #expect(project.repo.read(".drakkar/workspace/teardown.sh", in: path)?.contains("agent") == true)
    }

    @Test("A copy Drakkar made is replaced when the main checkout's scripts change and are approved again")
    func drakkarFolderCopyIsReplaced() async throws {
        var project = try await projectWithChangedScript()
        let path = try await create(in: project).workspace.path
        try project.repo.write(".drakkar/workspace/setup.sh", "echo newer > which.txt\n")
        try approve(&project)

        let outcome = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome?.succeeded == true)
        #expect(project.repo.read("which.txt", in: path) == "newer\n")
    }

    @Test("A .drakkar/workspace/ kept local comes along; an edit to the workspace's copy is kept, not run over")
    func keptLocalFolderKeepsEdits() async throws {
        var project = try await project()
        try project.repo.write(".git/info/exclude", "/.drakkar/workspace/\n")
        try project.repo.write(".drakkar/workspace/workspace.json", #"{"setup": "sh .drakkar/workspace/setup.sh"}"#)
        try project.repo.write(".drakkar/workspace/setup.sh", "echo main > which.txt\n")
        try approve(&project)
        let path = try await create(in: project).workspace.path
        #expect(project.repo.read("which.txt", in: path) == "main\n")

        try project.repo.write(".drakkar/workspace/setup.sh", "echo agent > which.txt\n", in: path)
        let outcome = await manager.setup(path, in: project.url, preferences: project.preferences, projects: nil)
        #expect(outcome?.succeeded != true)
        #expect(project.repo.read(".drakkar/workspace/setup.sh", in: path) == "echo agent > which.txt\n")
    }

    @Test("A setup shell that cannot start is reported with the created workspace")
    func setupCannotStart() async throws {
        var project = try await project()
        project.preferences.setupCommand = "true"
        let broken = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/nonexistent/drakkar-shell"
        )
        let created = try await broken.create(
            WorkspaceOptions(),
            in: project.url,
            layout: project.layout,
            preferences: project.preferences,
            progress: nil
        )
        #expect(created.setup == .couldNotStart(reason: "/nonexistent/drakkar-shell was not found."))
        #expect(FileManager.default.fileExists(atPath: created.workspace.path.path()))
    }

    @Test("New workspace on a machine that is not connected is no git refusal: it was not reached, nothing was made")
    func createNotConnected() async throws {
        let project = try await project()
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        let maker = HostWorkspaceMaker(client: client)
        let offline = GitWorktreeManager(
            git: HostGitClient(client: client),
            workspaceSettings: HostWorkspaceSettings(client: client),
            maker: maker,
            scripts: maker,
            remover: maker
        )
        await #expect(throws: WorktreeError.unanswered(mayHaveRun: false)) {
            try await offline.create(
                WorkspaceOptions(),
                in: project.url,
                layout: project.layout,
                preferences: project.preferences,
                progress: nil
            )
        }
    }

    @Test("A setup whose machine did not say how it went did not start: no copy failure, the agent waits for it")
    func setupUnanswered() async throws {
        var project = try await project()
        project.preferences.setupCommand = "true"
        let disk = manager.disk
        let unanswered = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            maker: disk,
            scripts: UnansweredScripts(inner: disk),
            remover: disk
        )
        let created = try await unanswered.create(
            WorkspaceOptions(),
            in: project.url,
            layout: project.layout,
            preferences: project.preferences,
            progress: nil
        )
        #expect(created.setup == .couldNotStart(reason: "Its machine did not say how it went."))
        #expect(created.failedCopies.isEmpty)
        #expect(FileManager.default.fileExists(atPath: created.workspace.path.path()))
    }

    @Test("Cancelling during setup stops the command with its process group and still returns the workspace")
    func setupCancelled() async throws {
        var project = try await project()
        // The child in the background stands for a dev server the shell started. It acts only once told to,
        // so however long a loaded machine takes to cancel, only a child still alive can write `late`. The
        // sleep outlasts the hang guard: only a cancel that stops the command lets the test finish.
        project.preferences.setupCommand =
            "(while [ ! -e go ]; do sleep 0.1; done; touch late) & touch started; sleep 3600"
        let (url, layout, preferences) = (project.url, project.layout, project.preferences)
        let reported = Mutex<String?>(nil)
        let report: @Sendable (String) -> Void = { command in reported.withLock { $0 = command } }
        let task = Task { [manager] in
            try await manager.create(
                WorkspaceOptions(),
                in: url,
                layout: layout,
                preferences: preferences,
                reports: CreationReports(setupStarted: report)
            )
        }
        let folder = project.layout.workspacesFolder(project: project.url).appending(path: "ws-1")
        let marker = folder.appending(path: "started")
        // Cancelled before the setup runs, the creation itself is cancelled: wait until the command started.
        try #require(await eventually { FileManager.default.fileExists(atPath: marker.path()) })
        task.cancel()
        let created = try await task.value
        guard case .cancelled = created.setup else {
            Issue.record("expected a cancelled setup, got \(String(describing: created.setup))")
            return
        }
        #expect(created.workspace.name == "ws-1")
        #expect(reported.withLock { $0 } == project.preferences.setupCommand)
        #expect(FileManager.default.createFile(atPath: folder.appending(path: "go").path(), contents: nil))
        try await Task.sleep(for: .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "late").path()))
    }

    @Test("A setup stopped while it runs keeps what it printed until then")
    func setupCancelledKeepsOutput() async throws {
        var project = try await project()
        project.preferences.setupCommand = "npm run dev"
        let runner = EndlessSetupRunner(printing: "ready on :3000\n")
        let running = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: runner,
            shell: "/bin/sh"
        )
        let (url, layout, preferences) = (project.url, project.layout, project.preferences)
        let task = Task {
            try await running.create(
                WorkspaceOptions(),
                in: url,
                layout: layout,
                preferences: preferences,
                progress: nil
            )
        }
        try #require(await eventually { runner.started.withLock { $0 } })
        task.cancel()
        #expect(try await task.value.setup == .cancelled(output: "ready on :3000\n"))
    }

    @Test("A setup stopped while it runs ends once its child that outlives the shell is gone")
    func stoppedSetupLeavesNoProcess() async throws {
        var project = try await project()
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-child-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let path = pidFile.path(percentEncoded: false)
        project.preferences.setupCommand =
            #"sh -c 'trap "" TERM; echo $$ > "$0"; exec sleep 600 >/dev/null 2>&1' '\#(path)' & wait"#
        let (manager, url, layout, preferences) = (manager, project.url, project.layout, project.preferences)
        let task = Task {
            try await manager.create(
                WorkspaceOptions(),
                in: url,
                layout: layout,
                preferences: preferences,
                progress: nil
            )
        }
        try #require(await eventually { (try? String(contentsOfFile: path, encoding: .utf8))?.hasSuffix("\n") == true })
        let child = try #require(
            Int32(String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        task.cancel()
        guard case .cancelled = try await task.value.setup else {
            Issue.record("The setup was not stopped")
            return
        }
        let isLeft = ProcessLiveness.runs(child)
        if isLeft { kill(child, SIGKILL) }
        #expect(!isLeft)
    }

    @Test("A setup keeps only the end of what it printed")
    func setupOutputTail() async throws {
        var project = try await project()
        project.preferences.setupCommand = "npm run build"
        let printed = (1...3_000).map { "line \($0)\n" }.joined()
        let running = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: EndlessSetupRunner(printing: printed, exit: 1),
            shell: "/bin/sh"
        )
        let created = try await running.create(
            WorkspaceOptions(),
            in: project.url,
            layout: project.layout,
            preferences: project.preferences,
            progress: nil
        )
        guard case .finished(let result) = created.setup else {
            Issue.record("expected a finished setup, got \(String(describing: created.setup))")
            return
        }
        let kept = result.stdoutText.split(separator: "\n")
        #expect(kept.count == CommandOutputTail.lines)
        #expect(kept.first == "line \(3_000 - CommandOutputTail.lines + 1)" && kept.last == "line 3000")
    }

    @Test("Workspaces lists the main checkout first, then the worktrees")
    func workspaces() async throws {
        let project = try await project()
        _ = try await create(in: project)
        let list = try await manager.workspaces(in: project.url)
        #expect(list.map(\.name) == ["main", "ws-1"])
        #expect(list.map(\.isMain) == [true, false])
    }

    // MARK: - Remove

    @Test("A new workspace's setup comes with its run: command, start, duration, outcome and output")
    func setupRun() async throws {
        var project = try await project()
        project.preferences.setupCommand = "echo preparing; echo broken >&2; exit 4"
        let before = Date()
        let created = try await create(in: project)
        let run = try #require(created.setupRun)
        #expect(run.command == "echo preparing; echo broken >&2; exit 4")
        #expect(run.result == .failed(status: 4))
        #expect(run.output == "preparing\nbroken")
        #expect(run.started >= before.addingTimeInterval(-1) && (run.duration ?? -1) >= 0)

        project.preferences.setupCommand = nil
        #expect(try await create(in: project).setupRun == nil)
    }

    @Test("A failed teardown is reported and the removal goes on; a kept branch is reported")
    func teardownFailureContinues() async throws {
        var project = try await project()
        let log = project.root.appending(path: "teardown.txt")
        project.preferences.teardownCommand =
            #"echo "$DRAKKAR_WORKSPACE" > "\#(log.path(percentEncoded: false))"; exit 3"#
        let created = try await create(in: project)
        let path = created.workspace.path

        let result = await manager.remove(
            plan: [.teardown(path), .remove(path, force: .none), .keepBranch("ws-1", uniqueCommits: 2)],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(result.steps.map(\.failed) == [true, false, false])
        #expect(result.steps.first?.run?.result == .failed(status: 3))
        #expect(result.steps.first?.run?.duration != nil)
        #expect(result.steps.dropFirst().allSatisfy { $0.run == nil })
        #expect(result.steps.last?.outcome == .keptBranch(uniqueCommits: 2))
        #expect(!result.completed)
        #expect(!result.stopped)
        #expect((try? String(contentsOf: log, encoding: .utf8)) == "ws-1\n")
        #expect(!FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
    }

    @Test("A failed removal stops the plan; the rest is skipped")
    func failedRemovalStops() async throws {
        let project = try await project()
        let created = try await create(in: project)
        let path = created.workspace.path
        try project.repo.write("dirty.txt", "x", in: path)

        let steps: [RemovalStep] = [.remove(path, force: .none), .deleteBranch("ws-1", force: true)]
        let result = await manager.remove(
            plan: steps,
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(result.steps.count == 1)
        #expect(result.steps.first?.failed == true)
        #expect(result.skipped == [.deleteBranch("ws-1", force: true)])
        #expect(FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
        #expect(try await TempRepository.client.branchExists("ws-1", in: project.url))
    }

    @Test("Moving to the trash refuses a change made after the plan, as git would; a confirmed one goes")
    func trashRefusesNewChanges() async throws {
        let project = try await project()
        let path = try await create(in: project).workspace.path
        try project.repo.write("late.txt", "x", in: path)
        let trash = TrashRequest(root: project.root, batch: UUID())

        let refused = await manager.remove(
            plan: [.remove(path, force: .none)],
            in: project.url,
            preferences: project.preferences,
            trash: trash,
            projects: nil
        )
        #expect(refused.steps.first?.failed == true)
        #expect(refused.trashed.isEmpty)
        #expect(project.repo.exists("late.txt", in: path))

        let forced = await manager.remove(
            plan: [.remove(path, force: .dirty, confirmed: ["late.txt"])],
            in: project.url,
            preferences: project.preferences,
            trash: trash,
            projects: nil
        )
        #expect(forced.completed)
        #expect(forced.trashed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
    }

    @Test("A forced removal stops on a file added after the confirmation")
    func forcedRemovalRefusesNewFiles() async throws {
        let project = try await project()
        let path = try await create(in: project).workspace.path
        try project.repo.write("seen.txt", "x", in: path)
        try project.repo.write("late.txt", "x", in: path)

        let result = await manager.remove(
            plan: [.remove(path, force: .dirty, confirmed: ["seen.txt"])],
            in: project.url,
            preferences: project.preferences,
            trash: TrashRequest(root: project.root, batch: UUID()),
            projects: nil
        )
        guard case .failed(let reason) = result.steps.first?.outcome else {
            Issue.record("expected the removal to stop, got \(String(describing: result.steps.first))")
            return
        }
        #expect(reason.hasPrefix("late.txt"))
        #expect(project.repo.exists("late.txt", in: path))
    }

    @Test("Erasing without the trash: a file the teardown leaves stops the removal, which says the teardown ran")
    func refusalAfterTeardownSaysSo() async throws {
        var project = try await project()
        project.preferences.teardownCommand = "touch left.txt"
        let path = try await create(in: project).workspace.path

        let result = await manager.remove(
            plan: [.teardown(path), .remove(path, force: .none)],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        guard case .failed(let reason) = result.steps.last?.outcome else {
            Issue.record("expected the removal to stop, got \(String(describing: result.steps.last))")
            return
        }
        #expect(reason.hasSuffix("teardown already ran"))
        #expect(project.repo.exists("left.txt", in: path))
    }

    @Test("The .drakkar/workspace/ copied for the teardown does not stop the removal of a clean workspace")
    func teardownCopyIsNotWork() async throws {
        var project = try await project()
        let mark = project.root.appending(path: "teardown.txt")
        try project.repo.write(".drakkar/workspace/teardown.sh", "echo old > '\(mark.path(percentEncoded: false))'\n")
        try await project.repo.commitAll("scripts")
        try project.repo.write(
            ".drakkar/workspace/workspace.json",
            #"{"teardown": "sh .drakkar/workspace/teardown.sh"}"#
        )
        try project.repo.write(".drakkar/workspace/teardown.sh", "echo new > '\(mark.path(percentEncoded: false))'\n")
        try approve(&project)
        let path = try await create(in: project).workspace.path

        let result = await manager.remove(
            plan: [.teardown(path), .remove(path, force: .none)],
            in: project.url,
            preferences: project.preferences,
            trash: TrashRequest(root: project.root, batch: UUID()),
            projects: nil
        )
        #expect(result.completed)
        #expect(!FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
        #expect(await manager.purge(result.trashed, teardown: .run(limit: .seconds(600))).failures.isEmpty)
        #expect((try? String(contentsOf: mark, encoding: .utf8)) == "new\n")
    }

    @Test("Unlock, forced removal, stale entry drop and branch deletion all run")
    func fullPlan() async throws {
        let project = try await project()
        let locked = try await create(in: project).workspace.path
        let gone = try await create(in: project).workspace.path
        try project.repo.write("dirty.txt", "x", in: locked)
        try await project.repo.git("worktree", "lock", locked.path(percentEncoded: false))
        try FileManager.default.removeItem(at: gone)

        let result = await manager.remove(
            plan: [
                .unlock(locked), .remove(locked, force: .dirty, confirmed: ["dirty.txt"]), .dropStaleEntry(gone),
                .deleteBranch("ws-1", force: false), .deleteBranch("ws-2", force: false),
            ],
            in: project.url,
            preferences: project.preferences,
            trash: nil,
            projects: nil
        )
        #expect(result.completed)
        let list = try await TempRepository.client.worktrees(in: project.url)
        #expect(list.count == 1)
        let branches = try await TempRepository.client.refs(in: project.url).map(\.name)
        #expect(branches == ["main"])
    }
}

/// Runs every command for real except the setup's script, which prints `output` and then exits with
/// `exit`, or runs until cancelled without one.
private final class EndlessSetupRunner: ProcessRunner {
    let output: String
    let exit: Int32?
    /// True once the setup's script started.
    let started = Mutex(false)

    init(printing output: String, exit: Int32? = nil) {
        self.output = output
        self.exit = exit
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        guard request.script != nil else { return TempRepository.appRunner.stream(request) }
        // Yielded before the setup reads the stream: it is buffered, so it reaches the setup even when
        // the cancel comes first.
        let (stream, continuation) = AsyncThrowingStream<ProcessEvent, any Error>.makeStream()
        // In chunks, as a pipe hands them over.
        let bytes = Data(output.utf8)
        for start in stride(from: 0, to: bytes.count, by: 4_096) {
            continuation.yield(.stdout(bytes.subdata(in: start..<min(bytes.count, start + 4_096))))
        }
        if let exit {
            continuation.yield(.exited(exit))
            continuation.finish()
        }
        request.stop?.whenStopped { continuation.finish() }
        started.withLock { $0 = true }
        return stream
    }
}

/// Scripts of a machine whose answer to a run was cut: the rest goes to `inner`.
private struct UnansweredScripts: WorkspaceScripts {
    let inner: any WorkspaceScripts

    func run(_ request: ScriptRequest, started: @escaping @Sendable (String) -> Void) async throws -> RanScript? {
        throw WorktreeError.unanswered(mayHaveRun: true)
    }

    func readyTeardown(_ request: ScriptRequest, workspaceName: String) async throws -> ReadiedTeardown {
        try await inner.readyTeardown(request, workspaceName: workspaceName)
    }

    func runReadied(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration?) async throws -> RanScript {
        try await inner.runReadied(teardown, in: folder, limit: limit)
    }

    func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool {
        try await inner.holdsCopiedDrakkarFolder(workspace)
    }

    func removeCopiedDrakkarFolder(in folder: URL) async throws {
        try await inner.removeCopiedDrakkarFolder(in: folder)
    }
}
