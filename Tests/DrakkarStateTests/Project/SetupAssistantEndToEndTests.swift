import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Ask claude to set up on real repositories: the new tab, where it runs, what it starts with, and
/// that the request reaches `claude` as one word whatever it or the project folder holds.
@Suite("Ask claude to set up end to end", .serialized)
@MainActor
struct SetupAssistantEndToEndTests {
    /// A request with everything a shell would act on: quotes, expansions, separators, a newline.
    static let hostilePrompt =
        "Set up Drakkar workspaces. Name databases <app>_$DRAKKAR_WORKSPACE_KEY, ports from "
        + "${DRAKKAR_PORT_BASE}; it's \"quoted\" `touch pwned-backtick` $(touch pwned-dollar) "
        + "; touch pwned-semicolon && touch pwned-and | cat\nsecond line \\ end '\\'' done"

    // MARK: From Workspace settings

    @Test("A new named tab in the main checkout, focused, next to the open tabs it leaves running")
    func fromWorkspaceSettings() async throws {
        let disk = try await Self.started()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let mainClaude = project.tabState.newTab(.claude)
        let mainPane = try #require(mainClaude.orderedPanes.first)
        #expect(await eventually { mainPane.command != nil })
        let workspaceTab = try #require(project.tabState.tab(for: workspace))
        project.tabState.activate(workspaceTab)
        project.viewState.mode = .sessions
        let before = project.tabs.map(\.id)
        let mainCommand = mainPane.command
        let mainGeneration = mainPane.generation
        let mainSession = mainPane.sessionID

        let pane = project.tabState.startSetupAssistant(prompt: Self.hostilePrompt)

        let tab = try #require(project.tab(of: pane))
        #expect(project.tabs.map(\.id) == before + [tab.id])
        #expect(project.activeTab === tab)
        #expect(project.viewState.mode == .workspaces)
        #expect(tab.workspacePath == project.main.path)
        #expect(tab.customTitle == "workspace setup")
        #expect(project.tabState.title(of: tab) == "workspace setup")
        #expect(pane.kind == .claude)
        #expect(pane.directory == project.main.path)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.directory == project.main.path)
        // The tabs that were open keep their own agents; nothing is typed into them.
        #expect(mainPane.command == mainCommand)
        #expect(mainPane.generation == mainGeneration)
        #expect(mainPane.sessionID == mainSession)
        #expect(project.tabState.tab(for: workspace) === workspaceTab)
        #expect(workspaceTab.isOpen)

        let words = try await Self.shellWords(of: try #require(pane.command?.command))
        #expect(words.first == "/bin/claude")
        #expect(words.last == Self.hostilePrompt)
        #expect(words.dropLast().last == "--")
        let session = try #require(words.firstIndex(of: "--session-id"))
        #expect(words[session + 1] == pane.sessionID)
        #expect(!words.contains("--resume"))
        #expect(Self.injected(in: disk.base).isEmpty)
    }

    @Test("A second ask opens a second setup tab with its own session; the first one keeps running")
    func askTwice() async throws {
        let disk = try await Self.started()
        let project = await disk.open(disk.repo())
        let first = project.tabState.startSetupAssistant(prompt: "first")
        #expect(await eventually { first.command != nil })
        let firstCommand = first.command
        let second = project.tabState.startSetupAssistant(prompt: "second")
        #expect(await eventually { second.command != nil })
        #expect(first.command == firstCommand)
        #expect(first.sessionID != second.sessionID)
        #expect(project.activeTab === project.tab(of: second))
        #expect(project.tabs.filter { $0.customTitle == "workspace setup" }.count == 2)
        #expect(try await Self.shellWords(of: try #require(second.command?.command)).last == "second")
    }

    // MARK: From Welcome

    @Test("From Welcome a closed project opens with its tabs back and the setup tab in front")
    func fromWelcome() async throws {
        let disk = try await Self.started()
        let repo = disk.repo()
        let earlier = await disk.open(repo)
        earlier.tabState.newTab(.shell)
        disk.app.appWindows.closeProject(earlier)
        #expect(disk.app.appWindows.project(at: repo) == nil)
        #expect(disk.app.knownProjects.knownProject(at: repo) != nil)

        // Welcome's Workspace settings opens the project first, then the card asks.
        let project = await disk.app.opened(repo)
        let pane = project.tabState.startSetupAssistant(prompt: Self.hostilePrompt)

        let tab = try #require(project.tab(of: pane))
        #expect(project.tabs.count == 2)
        #expect(project.tabs.first?.orderedPanes.map(\.kind) == [.shell])
        #expect(project.activeTab === tab)
        #expect(tab.workspacePath == project.main.path)
        #expect(tab.customTitle == "workspace setup")
        #expect(await eventually { pane.command != nil })
        #expect(try await Self.shellWords(of: try #require(pane.command?.command)).last == Self.hostilePrompt)
    }

    @Test("A project in a folder whose name is shell code starts the request without running it")
    func hostileFolder() async throws {
        let name = "it's $(touch pwned-folder) `touch pwned-tick`; touch pwned-semi & x"
        let disk = try await Self.started([name])
        let repo = disk.repo(name)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        project.tabState.activate(try #require(project.tabState.tab(for: workspace)))

        let pane = project.tabState.startSetupAssistant(prompt: Self.hostilePrompt)

        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.directory == project.main.path)
        #expect(project.tab(of: pane)?.workspacePath == project.main.path)
        let words = try await Self.shellWords(of: try #require(pane.command?.command))
        #expect(words.last == Self.hostilePrompt)
        #expect(words.dropLast().last == "--")
        #expect(Self.injected(in: disk.base).isEmpty)
        #expect(Self.injected(in: repo).isEmpty)
    }

    // MARK: A folder of several repositories

    @Test("A project of a folder of several asks in the folder's main checkout; its request reaches claude whole")
    func fromFolderProject() async throws {
        let disk = try await Self.started(["xyz/auth", "xyz/xyz-backend"])
        let root = disk.repo("xyz")
        let folder = await disk.open(root)
        let backend = try #require(folder.members.first { $0.project.name == "xyz-backend" })
        let window = try #require(backend.owner)
        #expect(window === folder)
        let request =
            WorkspaceSetupGuide.request(project: "xyz-backend", folder: "xyz", agents: AgentDefinitions.known.registry)
            + "\n\nProjects of xyz by place:\n0 auth\n1 xyz-backend\n\nCurrent settings: {\"setup\":null}"

        let pane = window.tabState.startSetupAssistant(prompt: request)

        let tab = try #require(folder.tab(of: pane))
        #expect(folder.activeTab === tab)
        #expect(tab.customTitle == "workspace setup")
        #expect(PathKey.normalized(tab.workspacePath) == PathKey.normalized(root))
        #expect(backend.tabs.isEmpty)
        #expect(disk.app.appWindows.projects.count == 1)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.directory == folder.main.path)
        let words = try await Self.shellWords(of: try #require(pane.command?.command))
        #expect(words.last == request)
        #expect(words.dropLast().last == "--")

        let all =
            WorkspaceSetupGuide.request(allProjectsOf: "xyz", agents: AgentDefinitions.known.registry)
            + "\n\nProjects of xyz by place, with their "
            + "current settings:\n0 auth: not read yet\n1 xyz-backend: not read yet"
        let second = folder.tabState.startSetupAssistant(prompt: all)
        #expect(await eventually { second.command != nil })
        #expect(try await Self.shellWords(of: try #require(second.command?.command)).last == all)
        #expect(folder.tabs.filter { $0.customTitle == "workspace setup" }.count == 2)
        #expect(Self.injected(in: disk.base).isEmpty)
        #expect(Self.injected(in: root).isEmpty)
    }

    @Test(
        "Ask claude to fix in a workspace of several opens in the folder's main checkout; the workspace keeps its strip"
    )
    func fixInFolder() async throws {
        let disk = try await Self.started(["xyz/auth", "xyz/xyz-backend"])
        let root = disk.repo("xyz")
        let folder = await disk.open(root)
        let backend = try #require(folder.members.first { $0.project.name == "xyz-backend" })
        backend.updatePreferences { $0.setupCommand = "echo \"Unknown database 'app_auth'\" >&2; exit 1" }
        await folder.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .claude,
                projects: [
                    GroupProject(projectRoot: disk.repo("xyz/auth")),
                    GroupProject(projectRoot: disk.repo("xyz/xyz-backend")),
                ]
            )
        )
        let model = try #require(folder.workspaces.first { $0.record.groupID != nil })
        let workspaceTab = try #require(folder.tabState.tab(for: model))
        let fix = try #require(folder.setups.setupFix(at: model.path))
        #expect(fix.workspace == folder.toolName(of: model))
        #expect(fix.folderOfSeveral)
        #expect(fix.projects.map(\.name) == ["xyz-backend"])
        #expect(fix.projects.first?.code == 1)
        #expect(fix.projects.first?.output == "Unknown database 'app_auth'")
        #expect(fix.projects.first?.settings?.setup == backend.settings.snapshot().setup)

        let pane = folder.tabState.startSetupAssistant(prompt: Self.hostilePrompt)
        let tab = try #require(folder.tab(of: pane))
        #expect(tab !== workspaceTab)
        #expect(tab.customTitle == "workspace setup")
        #expect(PathKey.normalized(tab.workspacePath) == PathKey.normalized(root))
        #expect(backend.tabs.isEmpty)
        // The workspace's own pane stays its agent's, behind the strip.
        #expect(workspaceTab.orderedPanes.map(\.kind) == [.shell])
        guard case .failed = folder.setups.status(at: model.path) else {
            Issue.record("expected the Setup failed strip to stay")
            return
        }
    }

    // MARK: Failure paths

    @Test("When claude is missing, choosing it starts the setup tab with the request, not a blank session")
    func claudeMissingThenChosen() async throws {
        let disk = try await Self.started()
        let project = await disk.open(disk.repo())
        disk.locator.missing.withLock { $0 = true }

        let pane = project.tabState.startSetupAssistant(prompt: Self.hostilePrompt)
        #expect(await eventually { pane.launch.agentMissing != nil })
        #expect(pane.command == nil)

        disk.locator.missing.withLock { $0 = false }
        await disk.app.useAgent(.claude, at: "/bin/claude")

        #expect(await eventually { pane.command != nil })
        let words = try await Self.shellWords(of: try #require(pane.command?.command))
        #expect(words.last == Self.hostilePrompt)
        #expect(words.dropLast().last == "--")
        #expect(words[try #require(words.firstIndex(of: "--session-id")) + 1] == pane.sessionID)
        #expect(project.tab(of: pane)?.customTitle == "workspace setup")
    }

    @Test("A setup tab whose claude was missing still starts with the request after Restart")
    func claudeMissingThenRestart() async throws {
        let disk = try await Self.started()
        let project = await disk.open(disk.repo())
        disk.locator.missing.withLock { $0 = true }
        let pane = project.tabState.startSetupAssistant(prompt: "set up")
        #expect(await eventually { pane.launch.agentMissing != nil })

        disk.locator.missing.withLock { $0 = false }
        project.panePrograms.restart(pane)

        #expect(await eventually { pane.command != nil })
        #expect(try await Self.shellWords(of: try #require(pane.command?.command)).last == "set up")
    }

    @Test("Once the request started, Restart of an exited setup tab does not send it again")
    func restartAfterStart() async throws {
        let disk = try await Self.started()
        let project = await disk.open(disk.repo())
        let pane = project.tabState.startSetupAssistant(prompt: "set up")
        #expect(await eventually { pane.command != nil })
        let generation = pane.generation

        project.panePrograms.restart(pane)

        #expect(await eventually { pane.generation > generation })
        let words = try await Self.shellWords(of: try #require(pane.command?.command))
        #expect(!words.contains("set up"))
        #expect(!words.contains("--"))
    }

    @Test("The setup tab keeps its name over a relaunch")
    func relaunchKeepsName() async throws {
        let disk = try await Self.started()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let pane = project.tabState.startSetupAssistant(prompt: "set up")
        #expect(await eventually { pane.command != nil })

        await disk.relaunch()

        let reopened = try #require(disk.app.appWindows.project(at: repo))
        let tab = try #require(reopened.tabs.first)
        #expect(tab.customTitle == "workspace setup")
        #expect(tab.workspacePath == reopened.main.path)
    }

    // MARK: - Helpers

    /// Repositories in a started app store, so panes get their launcher.
    static func started(_ repositories: [String] = ["repo"]) async throws -> DiskWorkspaces {
        let disk = try await DiskWorkspaces(repositories: repositories)
        await disk.app.start(launchDirectory: nil)
        return disk
    }

    /// The words `/bin/sh` makes of a pane's command line, by running it with `printf` in place of
    /// `claude`.
    static func shellWords(of commandLine: String) async throws -> [String] {
        let words = try await split(commandLine, shell: "/bin/sh")
        // Ghostty may run the command through the login shell; bash must read it the same way.
        #expect(try await split(commandLine, shell: "/bin/bash") == words)
        return words
    }

    private static func split(_ commandLine: String, shell: String) async throws -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: shell)
        let script = "set -- " + commandLine + "\nprintf '%s\\0' \"$@\"\n"
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-words-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        process.currentDirectoryURL = folder
        process.arguments = ["-c", script]
        process.standardOutput = Pipe()
        let data = try await runToEnd(process)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
        var words = try #require(String(bytes: data, encoding: .utf8)).components(separatedBy: "\0")
        if words.last == "" { words.removeLast() }
        return words
    }

    /// Files a broken quoting would have created.
    private static func injected(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("pwned") }
    }
}
