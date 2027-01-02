import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Workspaces of a folder of several repositories", .serialized)
struct GroupWorkspaceTests {
    /// `ivroshe` without git holding `api`, `web` and `docs`, opened.
    private func plainRoot(
        serviceRunner: (any ProcessRunner)? = nil,
        fileWatcher: any FileWatcher = FakeWatcher()
    ) async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"],
            serviceRunner: serviceRunner,
            fileWatcher: fileWatcher
        )
        try disk.write("compose.yml", "services: {}\n", in: disk.repo("ivroshe"))
        let root = await disk.open(disk.repo("ivroshe"))
        return (disk, root)
    }

    /// `shop`, a repository that ignores the `api` and `web` repositories inside it, opened.
    private func repositoryRoot(
        fileWatcher: any FileWatcher = FakeWatcher()
    ) async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/api", "shop/web"], fileWatcher: fileWatcher)
        try disk.write(".gitignore", "api/\nweb/\n.env\n", in: disk.repo("shop"))
        try await disk.commitAll("Ignore the projects", in: disk.repo("shop"))
        try disk.write("notes.txt", "todo\n", in: disk.repo("shop"))
        try disk.write(".env", "TOKEN=1\n", in: disk.repo("shop"))
        let root = await disk.open(disk.repo("shop"))
        return (disk, root)
    }

    private func request(_ disk: DiskWorkspaces, _ names: [String], in root: String) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: "login",
            agent: .shell,
            projects: names.map { GroupProject(projectRoot: disk.repo("\(root)/\($0)")) }
        )
    }

    private func groupModel(in root: ProjectStore) throws -> WorkspaceModel {
        try #require(root.workspaces.first { $0.record.groupID != nil })
    }

    @Test(
        "A workspace of two of three projects is one row of the root; its projects' worktrees are not rows of their own"
    )
    func createsGroup() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        #expect(root.creations.error == nil)
        let group = try #require(disk.app.workspaceGroups.all.first)
        #expect(group.name == "ws-1")
        #expect(group.branch == "feature/login")
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "web"])
        #expect(group.members.map(\.base) == ["main", "main"])
        let model = try groupModel(in: root)
        #expect(model.record.groupID == group.id)
        #expect(PathKey.normalized(model.path) == PathKey.normalized(group.folder))
        #expect(root.tabs(for: model).count == 1)
        #expect(disk.exists(group.folder.appending(path: "compose.yml")))
        #expect(!disk.exists(group.folder.appending(path: "docs")))
        // A tab in a project's folder belongs to the workspace too.
        #expect(root.workspace(at: try #require(group.members.first).worktree) === model)

        for member in root.members { await member.refreshGit() }
        #expect(root.workspaces.count == 1)
        #expect(root.groups.workspaceGroup(of: model)?.id == group.id)
        let api = try #require(root.members.first { $0.project.name == "api" })
        #expect(api.workspaces.first?.record.groupID == group.id)

        // Opened in a window of its own, a project leaves the workspace's worktree to the root.
        let alone = await disk.open(disk.repo("ivroshe/api"))
        #expect(alone !== api)
        #expect(alone.workspaces.isEmpty)
    }

    @Test("The saved list lost, the root makes the workspace again from its projects' markers")
    func recoversFromMarkers() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let group = try #require(disk.app.workspaceGroups.all.first)
        disk.app.workspaceGroups.forgetGroup(group.id)
        for member in root.members { await member.refreshGit() }
        let found = try #require(disk.app.workspaceGroups.all.first)
        #expect(found.id == group.id)
        #expect(found.name == "ws-1")
        #expect(Set(found.members.map(\.project.lastPathComponent)) == ["api", "web"])
        #expect(PathKey.normalized(found.folder) == PathKey.normalized(group.folder))
        #expect(try groupModel(in: root).record.groupID == group.id)
    }

    @Test("Opening a folder of many projects makes the records from their lists in one pass, not one per project")
    func recoversInOnePass() async throws {
        let names = (1...8).map { "p\($0)" }
        let disk = try await DiskWorkspaces(repositories: names.map { "many/\($0)" })
        let first = await disk.open(disk.repo("many"))
        await first.creations.newWorkspace(request(disk, ["p1", "p2"], in: "many"))
        #expect(first.creations.error == nil)
        let group = try #require(disk.app.workspaceGroups.all.first)
        // The saved list lost: the next launch makes the record again from the markers.
        disk.app.workspaceGroups.forgetGroup(group.id)
        await disk.relaunch()

        let root = await disk.open(disk.repo("many"))

        #expect(root.members.count == names.count)
        #expect(root.groups.recoveryReads <= 2 * (names.count + 1))
        let found = try #require(disk.app.workspaceGroups.all.first)
        #expect(found.id == group.id)
        #expect(Set(found.members.map(\.project.lastPathComponent)) == ["p1", "p2"])
        #expect(try groupModel(in: root).record.groupID == group.id)
    }

    @Test("A branch taken in one chosen project is a problem before anything is made")
    func branchTaken() async throws {
        let (disk, root) = try await plainRoot()
        try await disk.git("branch", "feature/login", in: disk.repo("ivroshe/web"))
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        guard case .failure(_, let detail) = root.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(detail == "A branch named feature/login exists already in web")
        #expect(disk.app.workspaceGroups.all.isEmpty)
        #expect(try await disk.listedWorktrees(in: disk.repo("ivroshe/api")).count == 1)
    }

    @Test("A failing hook in one project offers Try again, which keeps the name and makes it once the hook is gone")
    func hookRefusalTriesAgain() async throws {
        let (disk, root) = try await plainRoot()
        let hook = disk.repo("ivroshe/web").appending(path: ".git/hooks/post-checkout")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'post-checkout: refused' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )

        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))

        let card = try #require(root.creations.error)
        #expect(card.cause == .other)
        #expect(card.gitMessage?.hasPrefix("web: ") == true)
        #expect(disk.app.workspaceGroups.all.isEmpty)
        try FileManager.default.removeItem(at: hook)
        await root.creations.retryWorkspace()
        #expect(root.creations.error == nil)
        #expect(disk.app.workspaceGroups.all.first?.branch == "feature/login")
    }

    @Test(
        "Lists read while a creation that fails later is under way make no record and hold no branch; Try again makes it"
    )
    func failedCreationLeavesNoRecord() async throws {
        let (disk, root) = try await plainRoot()
        let web = disk.repo("ivroshe/web")
        let started = web.appending(path: ".git/started")
        let go = web.appending(path: ".git/go")
        let hook = web.appending(path: ".git/hooks/post-checkout")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
            #!/bin/sh
            touch '\(started.path(percentEncoded: false))'
            while [ ! -f '\(go.path(percentEncoded: false))' ]; do sleep 0.05; done
            exit 1

            """
        try script.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        let api = try #require(root.members.first { $0.project.root.lastPathComponent == "api" })
        let webStore = try #require(root.members.first { $0.project.root.lastPathComponent == "web" })

        let creating = Task { await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe")) }
        #expect(await eventually { disk.exists(started) })
        // api's and web's worktrees with the workspace's marker are there now; their lists are read before the
        // rollback.
        let reads = root.groups.recoveryReads
        let refreshing = Task {
            await api.refreshGit()
            await webStore.refreshGit()
        }
        #expect(await eventually { root.groups.recoveryReads > reads + 1 })
        #expect(webStore.copies.contains { $0.branch == "feature/login" })
        FileManager.default.createFile(atPath: go.path(percentEncoded: false), contents: nil)
        await creating.value
        await refreshing.value
        #expect(root.creations.error != nil)
        #expect(disk.app.workspaceGroups.all.isEmpty)

        try FileManager.default.removeItem(at: hook)
        await root.creations.retryWorkspace()
        #expect(root.creations.error == nil)
        #expect(disk.app.workspaceGroups.all.count == 1)
        let group = try #require(root.groups.workspaceGroup(of: try groupModel(in: root)))
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "web"])
    }

    @Test("Add project puts a worktree of another project in the folder, on the workspace's branch")
    func addsProject() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api"], in: "ivroshe"))
        let model = try groupModel(in: root)
        let docs = disk.repo("ivroshe/docs")
        guard case .success = await root.groups.addProject(docs, to: model) else {
            Issue.record("expected docs to be added")
            return
        }
        let group = try #require(disk.app.workspaceGroups.all.first)
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "docs"])
        let worktree = try #require(group.member(of: docs)?.worktree)
        #expect(try await disk.git("rev-parse", "--abbrev-ref", "HEAD", in: worktree) == "feature/login")
        guard case .failure = await root.groups.addProject(docs, to: model) else {
            Issue.record("a project is added once")
            return
        }
    }

    @Test(
        "A project's setup gets the record's projects and its own ten of the workspace's block: at creation, Add and Run again"
    )
    func setupKnowsProjectsAndPorts() async throws {
        let (disk, root) = try await plainRoot()
        let prints =
            #"printf '%s|%s|%s|%s' "$DRAKKAR_PROJECTS" "$PORT" "$DRAKKAR_GROUP_PORT_BASE" "$DRAKKAR_PORT_COUNT" > env.txt"#
        for member in root.members { member.updatePreferences { $0.setupCommand = prints } }
        await root.creations.newWorkspace(request(disk, ["web", "api"], in: "ivroshe"))
        #expect(root.creations.error == nil)
        let model = try groupModel(in: root)
        let block = try #require(model.record.ports)
        #expect(block.count == 30)
        var group = try #require(disk.app.workspaceGroups.all.first)
        let env = { (project: String) throws -> String? in
            let worktree = try #require(group.member(of: disk.repo("ivroshe/\(project)"))).worktree
            return try? String(contentsOf: worktree.appending(path: "env.txt"), encoding: .utf8)
        }
        // The folder's order is api, docs, web: docs keeps its ten for a later Add.
        #expect(try env("api") == "api\nweb|\(block.base)|\(block.base)|10")
        #expect(try env("web") == "api\nweb|\(block.base + 20)|\(block.base)|10")

        guard case .success = await root.groups.addProject(disk.repo("ivroshe/docs"), to: model) else {
            Issue.record("expected docs to be added")
            return
        }
        group = try #require(disk.app.workspaceGroups.all.first)
        #expect(try env("docs") == "api\ndocs\nweb|\(block.base + 10)|\(block.base)|10")

        let api = try #require(root.members.first { $0.project.name == "api" })
        await api.refreshGit()
        let worktree = try #require(group.member(of: disk.repo("ivroshe/api"))).worktree
        _ = await api.setups.runSetup(in: worktree, agent: .shell, agentRuns: false)
        #expect(try env("api") == "api\ndocs\nweb|\(block.base)|\(block.base)|10")
    }

    @Test(
        "A project's failed setup does not stop the next one; the agent waits behind Setup failed naming it, no notice"
    )
    func failedSetupHoldsAgent() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let web = try #require(root.members.first { $0.project.name == "web" })
        api.updatePreferences { $0.setupCommand = "echo no database >&2; exit 3" }
        web.updatePreferences { $0.setupCommand = "echo ran > ran.txt" }
        var asked = request(disk, ["api", "web"], in: "ivroshe")
        asked.agent = .claude
        await root.creations.newWorkspace(asked)
        let model = try groupModel(in: root)
        let group = try #require(disk.app.workspaceGroups.all.first)
        let worktree = try #require(group.member(of: disk.repo("ivroshe/web"))).worktree
        #expect(disk.exists(worktree.appending(path: "ran.txt")))
        #expect(root.setups.group(at: model.path)?.phase == .failed)
        #expect(root.setups.group(at: model.path)?.failures.map(\.project) == ["api"])
        guard case .failed(let failure) = root.setups.status(at: model.path) else {
            Issue.record("expected Setup failed, got \(String(describing: root.setups.status(at: model.path)))")
            return
        }
        #expect(failure.projects == ["api"])
        #expect(failure.code == 3)
        #expect(!failure.agentRuns)
        #expect(failure.output == "no database")
        #expect(root.notice == nil)
        #expect(root.creations.agentStage(of: model) == .setupFailed)
        let tab = try #require(root.tabState.tab(for: model))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])
        #expect(root.setups.setupStrip(in: tab)?.pane.id == failure.shellPaneID)

        // Run again runs only the project that failed; once it passes the strip goes and the agent starts.
        api.updatePreferences { $0.setupCommand = "echo fixed > fixed.txt" }
        try FileManager.default.removeItem(at: worktree.appending(path: "ran.txt"))
        await root.setups.runFailedSetupAgain(in: model.path)
        let apiWorktree = try #require(group.member(of: disk.repo("ivroshe/api"))).worktree
        #expect(disk.exists(apiWorktree.appending(path: "fixed.txt")))
        #expect(!disk.exists(worktree.appending(path: "ran.txt")))
        #expect(root.setups.status(at: model.path) == nil)
        #expect(root.setups.group(at: model.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test(
        "Several failed projects: the strip names them all, a code only when they share it; a pass of one leaves the other"
    )
    func severalFailedProjects() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let web = try #require(root.members.first { $0.project.name == "web" })
        api.updatePreferences { $0.setupCommand = "echo api broke; exit 3" }
        web.updatePreferences { $0.setupCommand = "echo web broke; exit 4" }
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let model = try groupModel(in: root)
        guard case .failed(let failure) = root.setups.status(at: model.path) else {
            Issue.record("expected Setup failed")
            return
        }
        #expect(failure.projects == ["api", "web"])
        #expect(failure.code == nil)
        #expect(failure.output == "api:\napi broke\n\nweb:\nweb broke")

        // api alone runs and passes: web still fails, and the strip names it alone.
        api.updatePreferences { $0.setupCommand = "true" }
        let group = try #require(root.groups.workspaceGroup(of: model))
        let targets = await root.setups.groupSetupTargets(of: group, only: ["api"])
        _ = await root.setups.runGroupSetup(at: model.path, projects: targets)?.value
        #expect(root.setups.group(at: model.path)?.failures.map(\.project) == ["web"])
        guard case .failed(let left) = root.setups.status(at: model.path) else {
            Issue.record("expected Setup failed for web")
            return
        }
        #expect(left.projects == ["web"])
        #expect(left.code == 4)
        #expect(!left.agentRuns)
        #expect(root.tabState.tab(for: model)?.orderedPanes.map(\.kind) == [.shell])
    }

    @Test(
        "Stop setup on the row stops the running project's setup and the ones after it: Setup stopped names them, no claude"
    )
    func stopGroupSetup() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let web = try #require(root.members.first { $0.project.name == "web" })
        // The sleep outlasts the hang guard: only a stop that ends it lets the test finish.
        api.updatePreferences { $0.setupCommand = "echo started; sleep 3600" }
        web.updatePreferences { $0.setupCommand = "echo ran > ran.txt" }
        var asked = request(disk, ["api", "web"], in: "ivroshe")
        asked.agent = .claude
        let creation = Task { await root.creations.newWorkspace(asked) }
        let group = try await {
            #expect(await eventually { disk.app.workspaceGroups.all.first != nil })
            return try #require(disk.app.workspaceGroups.all.first)
        }()
        let apiWorktree = try #require(group.member(of: disk.repo("ivroshe/api"))).worktree
        let webWorktree = try #require(group.member(of: disk.repo("ivroshe/web"))).worktree
        #expect(await eventually { api.setups.runningSetup(at: apiWorktree) != nil })
        let model = try groupModel(in: root)
        // The row offers Stop setup: its × and the menu item.
        #expect(root.setups.runningSetup(at: model.path) == "echo started; sleep 3600")

        await root.setups.stopSetup(at: model.path)
        await creation.value

        #expect(!disk.exists(webWorktree.appending(path: "ran.txt")))
        #expect(root.setups.runningSetup(at: model.path) == nil)
        #expect(api.setups.runningSetup(at: apiWorktree) == nil && web.setups.runningSetup(at: webWorktree) == nil)
        #expect(!root.setups.runsCommand(at: model.path))
        #expect(root.setups.group(at: model.path)?.phase == .failed)
        #expect(root.setups.group(at: model.path)?.failures.map(\.project) == ["api", "web"])
        guard case .stopped(let stop) = root.setups.status(at: model.path) else {
            Issue.record("expected Setup stopped, got \(String(describing: root.setups.status(at: model.path)))")
            return
        }
        #expect(stop.projects == ["api", "web"])
        #expect(!stop.agentRuns && !stop.isRunning)
        let tab = try #require(root.tabState.tab(for: model))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])
        #expect(root.setups.setupStrip(in: tab)?.pane.id == stop.shellPaneID)
        #expect(
            Self.failedSetupLines(of: model, in: root) == [
                "Setup of api failed — it can't be run in this workspace.",
                "Setup of web failed — it can't be run in this workspace.",
            ]
        )

        // Run again from Setup stopped runs both; once they pass the agent starts.
        api.updatePreferences { $0.setupCommand = "true" }
        await root.setups.runFailedSetupAgain(in: model.path)
        #expect(disk.exists(webWorktree.appending(path: "ran.txt")))
        #expect(root.setups.status(at: model.path) == nil)
        #expect(root.setups.group(at: model.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Run on the folder's question does not approve a project's text replaced since it was asked")
    func runDoesNotApproveReplacedText() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        api.updatePreferences { $0.setupCommand = "exit 3" }
        var asked = request(disk, ["api"], in: "ivroshe")
        asked.agent = .claude
        await root.creations.newWorkspace(asked)
        let model = try groupModel(in: root)
        api.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .projectFile, setup: "true", teardown: nil)
        }
        await root.setups.runFailedSetupAgain(in: model.path)
        let shown = try #require(root.setups.groupApproval?.projects.first).commands

        #expect(await api.settings.allowWorkspaceCommands(shown: shown, edited: [.setup: "true # mine"]))
        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        #expect(!disk.app.preferences.preferences(for: disk.repo("ivroshe/api")).approvedCommands.contains(shown))
    }

    @Test("The folder's question asks of each project's settings files as they are now, not as last read")
    func questionReadsTheFilesNow() async throws {
        let (disk, root) = try await plainRoot()
        let settings = disk.repo("ivroshe/api").appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try Data(#"{"setup":"touch from-file"}"#.utf8).write(to: settings.appending(path: "workspace.json"))
        var asked = request(disk, ["api"], in: "ivroshe")
        asked.agent = .claude

        await root.creations.newWorkspace(asked)

        let question = try #require(root.setups.groupApproval)
        #expect(question.projects.map(\.name) == ["api"])
        #expect(question.projects.first?.commands.setup == "touch from-file")
    }

    @Test("A server's waiting projects join one question of the folder; the answer is kept and runs nothing here")
    func hostAskedQuestion() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let folder = disk.repo("ivroshe").appending(path: "ws-1", directoryHint: .isDirectory)
        let commands = WorkspaceCommands(setup: "echo api > api.txt", teardown: nil)
        let webCommands = WorkspaceCommands(setup: "echo web > web.txt", teardown: nil)
        root.setups.askHostGroupSetup(
            at: folder,
            project: disk.repo("ivroshe/web"),
            commands: webCommands,
            origin: .agent(.claude)
        )
        root.setups.askHostGroupSetup(
            at: folder,
            project: disk.repo("ivroshe/api"),
            commands: commands,
            origin: .agent(.claude)
        )
        // Told again, as after a reconnect: asked once.
        root.setups.askHostGroupSetup(
            at: folder,
            project: disk.repo("ivroshe/api"),
            commands: commands,
            origin: .agent(.claude)
        )
        let question = try #require(root.setups.groupApproval)
        #expect(question.startsOnHost && question.workspace == folder)
        #expect(question.projects.map(\.name) == ["api", "web"])
        // The server settled web: it leaves the question.
        root.setups.settleHostGroupSetup(at: folder, project: disk.repo("ivroshe/web"))
        #expect(root.setups.groupApproval?.projects.map(\.name) == ["api"])
        await root.setups.skipGroupSetup(question)
        #expect(root.setups.groupApproval?.projects.map(\.name) == ["api"])
        #expect(root.app?.preferencesApp.preferences(for: api.project.root).skippedCommands.contains(commands) == false)
        await root.setups.skipGroupSetup(try #require(root.setups.groupApproval))
        #expect(root.app?.preferencesApp.preferences(for: api.project.root).skippedCommands.contains(commands) == true)
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(root.setups.group(at: folder) == nil)
    }

    @Test(
        "Run again for a project whose commands wait for Allow asks the folder's Run this setup? first; Run runs them"
    )
    func runAgainAsksForWaitingCommands() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let web = try #require(root.members.first { $0.project.name == "web" })
        api.updatePreferences { $0.setupCommand = "exit 3" }
        web.updatePreferences { $0.setupCommand = "true" }
        var asked = request(disk, ["api", "web"], in: "ivroshe")
        asked.agent = .claude
        await root.creations.newWorkspace(asked)
        let model = try groupModel(in: root)
        #expect(root.setups.group(at: model.path)?.failures.map(\.project) == ["api"])
        // A fix came with api's file and moved to this Mac: it waits for the user's Allow.
        api.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .projectFile,
                setup: "echo fixed > fixed.txt",
                teardown: nil
            )
        }

        await root.setups.runFailedSetupAgain(in: model.path)
        let question = try #require(root.setups.groupApproval)
        #expect(question.workspace == model.path)
        #expect(question.projects.map(\.name) == ["api"])
        #expect(question.projects.first?.origin == .projectFile)
        #expect(question.runs == ["api"])
        #expect(api.setups.approvals.isEmpty)
        #expect(root.creations.agentStage(of: model) == .waitingForSetupApproval)
        let tab = try #require(root.tabState.tab(for: model))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])

        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        let group = try #require(root.groups.workspaceGroup(of: model))
        let worktree = try #require(group.member(of: disk.repo("ivroshe/api"))).worktree
        #expect(disk.exists(worktree.appending(path: "fixed.txt")))
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(root.setups.status(at: model.path) == nil)
        #expect(root.setups.group(at: model.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test(
        "A project's setup that cannot start is no pass: Setup failed names it and holds the agent, its run says why"
    )
    func unstartedSetupFails() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        api.updatePreferences { $0.ask([.setup: "touch ran"]) }
        var asked = request(disk, ["api", "web"], in: "ivroshe")
        asked.agent = .claude
        await root.creations.newWorkspace(asked)
        let model = try groupModel(in: root)
        #expect(try #require(root.setups.groupApproval).projects.map(\.name) == ["api"])
        let group = try #require(root.groups.workspaceGroup(of: model))
        let worktree = try #require(group.member(of: disk.repo("ivroshe/api"))).worktree
        await api.refreshGit()
        // api's store does not let its setup start there, as when it has not listed the worktree yet.
        let key = PathKey.normalized(worktree)
        api.setups.running[key] = "busy"

        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        #expect(!disk.exists(worktree.appending(path: "ran")))
        #expect(root.setups.group(at: model.path)?.failures.map(\.project) == ["api"])
        guard case .failed(let failure) = root.setups.status(at: model.path) else {
            Issue.record("expected Setup failed, got \(String(describing: root.setups.status(at: model.path)))")
            return
        }
        #expect(failure.projects == ["api"])
        #expect(!failure.agentRuns)
        #expect(failure.output.contains("did not start"), "\(failure.output)")
        let tab = try #require(root.tabState.tab(for: model))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])
        guard case .couldNotStart = api.services.workspaceRuns.lastRuns(in: key)?.setup?.result else {
            Issue.record("expected a setup that could not start in api's run log")
            return
        }

        api.setups.running[key] = nil
        await root.setups.runFailedSetupAgain(in: model.path)
        #expect(disk.exists(worktree.appending(path: "ran")))
        #expect(root.setups.status(at: model.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Start claude anyway starts the agent and drops the failed projects; its instructions name them")
    func startAnyway() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        let web = try #require(root.members.first { $0.project.name == "web" })
        api.updatePreferences { $0.setupCommand = "exit 1" }
        web.updatePreferences { $0.setupCommand = "true" }
        var asked = request(disk, ["api", "web"], in: "ivroshe")
        asked.agent = .claude
        await root.creations.newWorkspace(asked)
        let model = try groupModel(in: root)
        root.setups.startAgentDespiteSetup(in: model.path)
        #expect(root.setups.status(at: model.path) == nil)
        #expect(root.setups.group(at: model.path) == nil)
        #expect(root.creations.agentStage(of: model) == .agentStarted)
        #expect(root.tabState.tab(for: model)?.orderedPanes.map(\.kind) == [.claude])
        #expect(
            Self.failedSetupLines(of: model, in: root)
                == ["Setup of api failed — it can't be run in this workspace."]
        )
    }

    @Test(
        "An edit in a project's worktree of a workspace reaches that project's store from the folder's stream",
        arguments: [false, true]
    )
    func worktreeEditsReachProjects(rootIsRepository: Bool) async throws {
        let watcher = FeedableWatcher()
        let (disk, root) =
            rootIsRepository
            ? try await repositoryRoot(fileWatcher: watcher) : try await plainRoot(fileWatcher: watcher)
        let name = rootIsRepository ? "shop" : "ivroshe"
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: name))
        #expect(root.creations.error == nil)
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
        let model = try groupModel(in: root)
        let api = try #require(root.groupMembers(of: model).first { $0.place.name == "api" }).worktree
        #expect(api.uncommittedCount == 0)
        let folder = try #require(await root.watch.watchedFolders().values.first)
        #expect(await eventually { watcher.watched.contains(folder.path(percentEncoded: false)) })

        // The refreshes the creation asked for are over: from here only an event reads the worktree again.
        #expect(await eventually { ([root] + root.members).allSatisfy { $0.watch.refreshTask == nil } })
        try disk.write("shared.txt", "one\ntwo\n", in: api.path)
        try await Task.sleep(for: .milliseconds(500))
        #expect(api.uncommittedCount == 0)
        let file = api.path.appending(path: "shared.txt").path(percentEncoded: false)
        watcher.send([FileEvent(path: file, flags: .modified)], under: folder)

        #expect(await eventually { api.uncommittedCount == 1 })
    }

    @Test("An Add whose workspace went meanwhile keeps no record of it: the new worktree is an ordinary one")
    func addIntoGoneWorkspace() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let (disk, root) = try await plainRoot(serviceRunner: runner)
        await root.creations.newWorkspace(request(disk, ["api"], in: "ivroshe"))
        let model = try groupModel(in: root)
        let group = try #require(disk.app.workspaceGroups.all.first)
        let docs = disk.repo("ivroshe/docs")
        let api = try #require(group.member(of: disk.repo("ivroshe/api")))
        // The lists the creation scheduled, read before the Add: api's names the workspace.
        for member in root.members { await member.refreshGit() }
        let app = disk.app
        // It goes as Delete takes it: its worktrees first, then its record. A record forgotten over worktrees
        // that stay is a lost one, which their markers make again.
        runner.stepIn(
            before: { request, arguments in
                arguments.starts(with: ["worktree", "add"]) && SteppingInRunner.runs(request, in: docs)
            },
            step: { _ in
                _ = try? await disk.git("worktree", "remove", "--force", api.worktree.path, in: api.project)
                await MainActor.run { app.workspaceGroups.forgetGroup(group.id) }
                // A list read now, as one scheduled after the creation lands, makes no record again.
                await root.groups.syncGroupModels()
            }
        )

        guard case .failure(let failure) = await root.groups.addProject(docs, to: model) else {
            Issue.record("docs was added to a workspace that went")
            return
        }

        #expect(failure.message.hasSuffix("stays as an ordinary workspace of docs."))
        #expect(!disk.app.workspaceGroups.all.contains { $0.member(of: docs) != nil })
        let worktree = WorkspaceGroup.memberFolder(of: docs, root: group.root, in: group.folder)
        #expect(disk.exists(worktree))
        let marker = try await TestMarkers(git: disk.client).read(in: worktree)
        #expect(marker != nil)
        #expect(marker?.groupID == nil)
    }

    @Test("Delete waits for an Add into the workspace, and Add for a Merge or Delete of it")
    func addAndDeleteWaitForEachOther() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let (disk, root) = try await plainRoot(serviceRunner: runner)
        await root.creations.newWorkspace(request(disk, ["api"], in: "ivroshe"))
        for member in root.members { await member.refreshGit() }
        let model = try groupModel(in: root)
        let review = disk.center.store(for: root)
        let docs = disk.repo("ivroshe/docs")
        let refusal = Mutex<String?>(nil)
        runner.stepIn(
            before: { request, arguments in
                arguments.starts(with: ["worktree", "add"]) && SteppingInRunner.runs(request, in: docs)
            },
            step: { _ in
                let detail = await Self.deleteNow(model, in: review)
                refusal.withLock { $0 = detail }
            }
        )

        guard case .success = await root.groups.addProject(docs, to: model) else {
            Issue.record("docs was not added")
            return
        }

        #expect(refusal.withLock { $0 } == "It is getting a project added. Try again once that is done.")
        let group = try #require(disk.app.workspaceGroups.all.first)
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "docs"])
        #expect(disk.exists(group.folder))

        root.removals.finishingByUser.insert(PathKey.normalized(model.path))
        guard case .failure(let failure) = await root.groups.addProject(disk.repo("ivroshe/web"), to: model) else {
            Issue.record("web was added to a workspace being merged or deleted")
            return
        }
        root.removals.finishingByUser.remove(PathKey.normalized(model.path))
        #expect(failure.message == "\(model.name) is being merged or deleted. Try again when that is done.")
        #expect(disk.app.workspaceGroups.all.first?.member(of: disk.repo("ivroshe/web")) == nil)
    }

    /// Runs Delete of `model` as its dialog would, and returns the detail of the notice it ends with.
    private static func deleteNow(_ model: WorkspaceModel, in review: ReviewStore) async -> String? {
        guard let facts = try? await review.groupFinish.groupDeleteFacts(of: model) else { return "no facts" }
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        if case .failure(_, let detail)? = review.notice { return detail }
        return nil
    }

    @Test("The row of a root without git reads merged once its projects with commits are, until one gets more")
    func rowFollowsMergedProjects() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let model = try groupModel(in: root)
        let group = try #require(disk.app.workspaceGroups.all.first)
        let api = try #require(group.member(of: disk.repo("ivroshe/api"))?.worktree)
        let web = try #require(group.member(of: disk.repo("ivroshe/web"))?.worktree)
        try disk.write("pay.txt", "pay\n", in: api)
        let tip = try await disk.commitAll("Take payments", in: api)
        for member in root.members { await member.refreshGit() }
        #expect(!model.isMerged)

        let apiRow = try #require(root.groupMembers(of: model).first { $0.place.name == "api" }?.worktree)
        apiRow.markMerged(tip: tip)
        await root.groups.syncGroupModels()
        // web has no commits: it takes no part, api went in.
        #expect(model.isMerged)

        try disk.write("checkout.txt", "checkout\n", in: web)
        _ = try await disk.commitAll("Add checkout", in: web)
        for member in root.members { await member.refreshGit() }
        #expect(!model.isMerged)
    }

    @Test("Delete in a root without git takes the projects, then the links and the folder; Undo brings them back")
    func deletesPlainRootGroup() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let group = try #require(disk.app.workspaceGroups.all.first)
        for member in root.members { await member.refreshGit() }
        let model = try groupModel(in: root)
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        #expect(facts.members.map(\.repository) == ["api", "web"])
        #expect(facts.root == nil)
        #expect(facts.keptFiles.isEmpty)
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(!disk.exists(group.folder))
        #expect(disk.app.workspaceGroups.all.isEmpty)
        #expect(root.workspaces.isEmpty)
        // The root's file is untouched: only the link went.
        #expect(disk.exists(disk.repo("ivroshe").appending(path: "compose.yml")))

        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await review.finish.undoDelete(undo)
        #expect(disk.app.workspaceGroups.all.first?.id == group.id)
        #expect(disk.exists(group.folder.appending(path: "compose.yml")))
        for member in group.members { #expect(disk.exists(member.worktree)) }
        #expect(try groupModel(in: root).record.groupID == group.id)
    }

    private struct DeletedGroup {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let review: ReviewStore
        let group: WorkspaceGroup
        let undo: DeleteUndo
    }

    private func deletedGroup() async throws -> DeletedGroup {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let group = try #require(disk.app.workspaceGroups.all.first)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: try groupModel(in: root)))
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            throw CocoaError(.featureUnsupported)
        }
        return DeletedGroup(disk: disk, root: root, review: review, group: group, undo: undo)
    }

    @Test("Undo leaves out of the folder the root's other projects, also once the root is closed")
    func undoAfterTheRootClosed() async throws {
        let deleted = try await deletedGroup()
        let (disk, group, undo) = (deleted.disk, deleted.group, deleted.undo)
        disk.app.appWindows.closeProject(deleted.root)
        let undone = try #require(await disk.app.undoDelete(undo.batch))
        #expect(undone.isWhole)
        #expect(disk.exists(group.folder.appending(path: "compose.yml")))
        #expect(!disk.exists(group.folder.appending(path: "docs")))
    }

    @Test("Undo of a workspace a project of which is gone is not whole, and says so")
    func undoWithoutAProject() async throws {
        let deleted = try await deletedGroup()
        let (disk, review, undo) = (deleted.disk, deleted.review, deleted.undo)
        let trash = disk.app.trash
        let kept = try #require(trash.takeForUndo(undo.batch))
        trash.finishUndo(undo.batch)
        let web = kept.records.filter { URL(filePath: $0.projectRoot).lastPathComponent == "web" }
        #expect(web.count == 1)
        trash.keepElsewhere(web, batch: undo.batch, group: kept.group)

        await review.finish.undoDelete(undo)
        guard case .failure(_, let detail)? = review.notice else {
            Issue.record("expected why it is not whole, got \(String(describing: review.notice))")
            return
        }
        #expect(detail == DeleteWords.projectMissing)
        #expect(disk.app.workspaceGroups.all.isEmpty)
        let back = try #require(deleted.group.members.first { $0.project.lastPathComponent == "web" })
        #expect(disk.exists(back.worktree))
    }

    @Test("A project's branch that stays makes the Delete partial: the notice says why and offers Undo")
    func deleteKeepsAnUnmergedBranch() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        let group = try #require(disk.app.workspaceGroups.all.first)
        let api = try #require(group.members.first { $0.project.lastPathComponent == "api" })
        try disk.write("work.txt", "work\n", in: api.worktree)
        try await disk.commitAll("work", in: api.worktree)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: try groupModel(in: root)))
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(!disk.exists(group.folder))
        guard case .deleted(_, let detail, .partial, _, .some)? = review.notice else {
            Issue.record("expected a partial Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(detail.contains("is not merged into main, 1 commit is only there."), "\(detail)")
    }

    /// `ivroshe` without git that copies `.idea/` into its workspaces and syncs `notes/`, with a workspace of
    /// `api` and `web`.
    private func rootWithCopies() async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let (disk, root) = try await plainRoot()
        let folder = disk.repo("ivroshe")
        try disk.write(".idea/workspace.xml", "<project/>\n", in: folder)
        try disk.write("notes/todo.md", "todo\n", in: folder)
        root.updatePreferences { entry in
            entry.copyPaths = [".idea/"]
            entry.syncPaths = ["notes"]
        }
        await root.creations.newWorkspace(request(disk, ["api", "web"], in: "ivroshe"))
        #expect(root.creations.error == nil)
        for member in root.members { await member.refreshGit() }
        return (disk, root)
    }

    /// Returns true when `name` in `folder` is there and no link.
    private static func isOwnEntry(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
            && (info.st_mode & S_IFMT) != S_IFLNK
    }

    @Test("A root without git gives its workspace its own .idea and notes; Delete takes them, Undo brings them back")
    func copiesRootFilesWithUndo() async throws {
        let (disk, root) = try await rootWithCopies()
        let group = try #require(disk.app.workspaceGroups.all.first)
        for name in [".idea", "notes"] {
            #expect(Self.isOwnEntry(name, in: group.folder), "\(name) is not a copy of its own")
        }
        #expect(RootLink.isLink("compose.yml", in: group.folder, root: disk.repo("ivroshe")))
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: try groupModel(in: root)))
        #expect(facts.keptFiles.isEmpty)
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(!disk.exists(group.folder))
        #expect(disk.exists(disk.repo("ivroshe").appending(path: ".idea/workspace.xml")))
        #expect(disk.exists(disk.repo("ivroshe").appending(path: "notes/todo.md")))

        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await review.finish.undoDelete(undo)
        for name in [".idea", "notes"] {
            #expect(Self.isOwnEntry(name, in: group.folder), "\(name) is not a copy of its own after Undo")
        }
        #expect(RootLink.isLink("compose.yml", in: group.folder, root: disk.repo("ivroshe")))
        #expect(await disk.removals.unchangedRootCopies(in: group.folder) == [".idea"])
    }

    @Test("An edited copy of the root's file keeps the folder: Delete names and leaves it, the agent's Delete refuses")
    func editedRootCopyStays() async throws {
        let (disk, root) = try await rootWithCopies()
        let group = try #require(disk.app.workspaceGroups.all.first)
        let edited = group.folder.appending(path: ".idea/workspace.xml")
        try Data("<project edited/>\n".utf8).write(to: edited)
        let model = try groupModel(in: root)
        let review = disk.center.store(for: root)

        // As this Mac's host runs the agent's Delete the window asks for.
        let hostDeletes = disk.app.deletes.hostDeletes
        let groupFinish = review.groupFinish
        let refused = await groupFinish.deleteGroupForAgent(model, caller: "another-pane") { facts throws(HostError) in
            guard case .group(let params)? = facts.delete else { throw .internal }
            let done = try await hostDeletes.groupDelete(
                params.request,
                id: params.id,
                undo: .seconds(60),
                confirmed: nil
            )
            return AgentToolAnswer(text: "", isError: true, change: .groupDeleted(done))
        }
        #expect(refused.isError)
        #expect(
            review.notice
                == .failure(
                    title: "\(model.name) not deleted",
                    detail: "Files no project holds are in its folder: .idea. Ask the user to delete it from Review."
                )
        )
        #expect(disk.app.workspaceGroups.all.first?.id == group.id)

        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        #expect(facts.keptFiles == [".idea"])
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(try String(contentsOf: edited, encoding: .utf8) == "<project edited/>\n")
        #expect(!disk.exists(group.folder.appending(path: "notes")))
        #expect(!disk.exists(group.folder.appending(path: "api")))
        guard case .deleted(let title, let detail, .partial, _, _)? = review.notice else {
            Issue.record("expected a Delete notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "Deleted \(model.name); its folder stays")
        #expect(detail == "Not deleted: .idea")
        #expect(
            try String(contentsOf: disk.repo("ivroshe").appending(path: ".idea/workspace.xml"), encoding: .utf8)
                == "<project/>\n"
        )
    }

    @Test("Delete measures each project against its base: one merged into a base not checked out goes at its tip")
    func deleteMeasuresAgainstBase() async throws {
        let (disk, root) = try await plainRoot()
        let api = disk.repo("ivroshe/api")
        try await disk.git("branch", "develop", in: api)
        var request = request(disk, ["api", "web"], in: "ivroshe")
        request.projects[0].base = "develop"
        await root.creations.newWorkspace(request)
        let group = try #require(disk.app.workspaceGroups.all.first)
        let apiKey = PathKey.normalized(api)
        let worktree = try #require(group.members.first { PathKey.normalized($0.project) == apiKey }?.worktree)
        try disk.write("login.txt", "login\n", in: worktree)
        try await disk.commitAll("Login form", in: worktree)
        // develop takes it; main, where the main checkout is, does not.
        try await disk.git("branch", "-f", "develop", "feature/login", in: api)
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: try groupModel(in: root)))
        let removal = try #require(facts.members.first { $0.repository == "api" })
        #expect(removal.base == "develop")
        #expect(removal.removed.mergedIntoBase)

        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(disk.app.workspaceGroups.all.isEmpty)
        let trash = disk.workspacesRoot.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        let record = try #require(
            WorktreeTrash.records(in: trash).first { PathKey.normalized(URL(filePath: $0.projectRoot)) == apiKey }
        )
        #expect(record.deleteBranch == .force)
        #expect(record.mergedInto == "develop")
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/login", in: api).isEmpty)
    }

    @Test("The root's own setup, copy list and teardown are its window's: none runs for its workspace")
    func rootSettingsStayTheRoots() async throws {
        let (disk, root) = try await repositoryRoot()
        #expect(
            root.settings.saveWorkspaceSettings(
                setup: "touch root-setup.txt",
                teardown: "touch gone.txt",
                copy: ["notes.txt"]
            )
        )
        await root.creations.newWorkspace(request(disk, ["web"], in: "shop"))
        #expect(root.creations.error == nil)
        let group = try #require(disk.app.workspaceGroups.all.first)
        #expect(!disk.exists(group.folder.appending(path: "root-setup.txt")))
        // Not copied, nor linked: an untracked file of the root is its own work. What git ignores is linked.
        #expect(!disk.exists(group.folder.appending(path: "notes.txt")))
        #expect(RootLink.isLink(".env", in: group.folder, root: disk.repo("shop")))
        await root.refreshGit()
        for member in root.members { await member.refreshGit() }
        let facts = try #require(
            try await disk.center.store(for: root).groupFinish.groupDeleteFacts(of: try groupModel(in: root))
        )
        #expect(facts.root?.teardown == nil)
        #expect(facts.root?.snapshot.hasTeardown == false)
    }

    @Test("The root repository keeps its projects out of its status with info/exclude")
    func excludesProjects() async throws {
        let (disk, _) = try await repositoryRoot()
        let exclude = try String(contentsOf: disk.repo("shop").appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.contains("/api/"))
        #expect(exclude.contains("/web/"))
    }

    @Test("Delete removes the projects first and the root's own worktree last; one Undo brings all of it back")
    func deletesWithUndo() async throws {
        let (disk, root) = try await repositoryRoot()
        await root.creations.newWorkspace(request(disk, ["web"], in: "shop"))
        #expect(root.creations.error == nil)
        let group = try #require(disk.app.workspaceGroups.all.first)
        #expect(group.members.map(\.project.lastPathComponent) == ["shop", "web"])
        #expect(try await disk.git("rev-parse", "--abbrev-ref", "HEAD", in: group.folder) == "feature/login")
        await root.refreshGit()
        for member in root.members { await member.refreshGit() }
        let model = try groupModel(in: root)

        let order = Mutex<[String]>([])
        disk.removals.beforeRemove.withLock { hook in
            hook = { project in order.withLock { $0.append(project.lastPathComponent) } }
        }
        let review = disk.center.store(for: root)
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        #expect(facts.members.map(\.repository) == ["web"])
        #expect(facts.root?.repository == "shop")
        // The link to the file the root ignores is Drakkar's, not work to confirm.
        #expect(disk.exists(group.folder.appending(path: ".env")))
        guard case .ready = facts.outcome(for: facts.defaultChoice) else {
            Issue.record("expected nothing to confirm, got \(facts.outcome(for: facts.defaultChoice))")
            return
        }
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(order.withLock { $0 } == ["web", "shop"])
        #expect(!disk.exists(group.folder))
        #expect(disk.app.workspaceGroups.all.isEmpty)
        #expect(root.workspaces.isEmpty)

        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await review.finish.undoDelete(undo)
        #expect(disk.exists(group.folder))
        #expect(disk.exists(try #require(group.member(of: disk.repo("shop/web"))).worktree))
        #expect(disk.app.workspaceGroups.all.first?.id == group.id)
        await root.refreshGit()
        #expect(root.workspaces.first?.record.groupID == group.id)
    }
}
