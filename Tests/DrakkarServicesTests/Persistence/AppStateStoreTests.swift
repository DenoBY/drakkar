import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("App state store")
struct AppStateStoreTests {
    private static let root = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    private static let worktree = root.appending(path: ".worktrees/ws-1/", directoryHint: .isDirectory)

    private static let state = AppState(
        projects: [Project(root: root, group: "Work"), Project(root: URL(filePath: "/Users/dev/notes/"))],
        groups: [ProjectGroup(name: "Work"), ProjectGroup(name: "Empty", isCollapsed: true)],
        windows: [
            WindowLayout(
                frame: WindowFrame(x: 10, y: 20, width: 1400, height: 900),
                projects: [
                    ProjectLayout(
                        root: root,
                        workspaces: [
                            WorkspaceLayout(
                                path: worktree,
                                tabs: [
                                    TabLayout(
                                        title: "fix noon",
                                        content: .split(
                                            SplitLayout(
                                                axis: .sideBySide,
                                                ratio: 0.6,
                                                first: .pane(
                                                    PaneState(kind: .claude, directory: worktree, sessionID: "s-1")
                                                ),
                                                second: .split(
                                                    SplitLayout(
                                                        axis: .stacked,
                                                        first: .pane(PaneState(kind: .shell, directory: worktree)),
                                                        second: .pane(
                                                            PaneState(
                                                                kind: .claude,
                                                                directory: worktree,
                                                                sessionID: "s-2"
                                                            )
                                                        )
                                                    )
                                                )
                                            )
                                        )
                                    )
                                ],
                                selectedTab: 0
                            )
                        ],
                        selectedWorkspace: worktree
                    )
                ],
                selectedProject: root
            )
        ]
    )

    @Test("Nothing saved yet reads as nil")
    func empty() async throws {
        let folder = try TempFolder()
        #expect(try await FileAppStateStore(folder: AppSupportFolder(url: folder.url)).load() == nil)
    }

    @Test("Windows, tabs, splits and session ids survive a save and load")
    func roundTrip() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        try await FileAppStateStore(folder: app).save(Self.state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded == Self.state)
        let panes = loaded.windows[0].projects[0].workspaces[0].tabs[0].content.panes
        #expect(panes.map(\.sessionID) == ["s-1", nil, "s-2"])

        let text = try String(contentsOf: folder.url.appending(path: "state.json"), encoding: .utf8)
        #expect(text.contains(#""version" : 4"#))
    }

    @Test("When a project was last opened survives a save and load; a project saved without it reads as never")
    func projectLastOpened() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let opened = Date(timeIntervalSince1970: 1_000)
        let state = AppState(projects: [Project(root: Self.root, group: "Work", lastOpened: opened)])
        try await FileAppStateStore(folder: app).save(state)
        #expect(try await FileAppStateStore(folder: app).load()?.projects.first?.lastOpened == opened)

        let without = #"""
            {"id": "6F9619FF-8B86-4011-B42D-00C04FC964FF", "root": "file:///Users/dev/Projects/sundial/",
             "name": "sundial", "group": "Work"}
            """#
        let project = try JSONDecoder().decode(Project.self, from: Data(without.utf8))
        #expect(project.name == "sundial")
        #expect(project.group == "Work")
        #expect(project.lastOpened == nil)
    }

    @Test("Project preferences the host saves survive a load; the app's save keeps them and does not save its own")
    func preferences() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let entries = [
            ProjectPreferences(
                root: Self.root,
                setupCommand: "uv sync",
                workspaceNames: ["/Users/dev/Projects/sundial/.worktrees/ws-1": "fix noon"]
            )
        ]
        let store = FileAppStateStore(folder: app)
        try await store.save(Self.state)
        try await store.savePreferences(entries)
        var state = Self.state
        state.projectPreferences = [ProjectPreferences(root: Self.root, setupCommand: "not the host's")]
        try await store.save(state)
        let next = FileAppStateStore(folder: app)
        state.projectPreferences = entries
        #expect(try await next.load() == state)
        #expect(await next.loadPreferences() == entries)
    }

    @Test("Approved and skipped commands survive as exact text; hash-only approvals of older builds are dropped")
    func commandApprovals() throws {
        let approved = WorkspaceCommands(setup: "make up", teardown: "make down")
        let skipped = WorkspaceCommands(setup: "npm ci", teardown: nil)
        let entry = ProjectPreferences(root: Self.root, approvedCommands: [approved], skippedCommands: [skipped])
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.approvedCommands == [approved])
        #expect(decoded.skippedCommands == [skipped])

        let old = #"""
            {"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync",
             "approvedCommandHashes": ["\#(approved.hash)"], "skippedCommandHashes": ["\#(skipped.hash)"]}
            """#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.approvedCommands.isEmpty)
        #expect(migrated.skippedCommands.isEmpty)
        #expect(migrated.setupCommand == "uv sync")
    }

    @Test("The full setup command survives a save and load; old entries and unreadable values have none")
    func fullSetupCommand() throws {
        let entry = ProjectPreferences(root: Self.root, fullSetupCommand: "make full")
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded == entry)

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync"}"#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.fullSetupCommand == nil && migrated.setupCommand == "uv sync")
        let wrongType =
            #"{"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync", "fullSetupCommand": 1}"#
        let unreadable = try JSONDecoder().decode(ProjectPreferences.self, from: Data(wrongType.utf8))
        #expect(unreadable.fullSetupCommand == nil && unreadable.setupCommand == "uv sync")
    }

    @Test("Approvals and skips saved before the full setup still hold for commands without one")
    func approvalsBeforeFullSetup() throws {
        let old = #"""
            {"root": "file:///Users/dev/Projects/sundial/",
             "approvedCommands": [{"setup": "make up", "teardown": "make down", "files": {}}],
             "skippedCommands": [{"setup": "npm ci"}]}
            """#
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(entry.approvedCommands == [WorkspaceConfig(setup: "make up", teardown: "make down").commands])
        #expect(entry.skippedCommands.contains(WorkspaceCommands(setup: "npm ci", teardown: nil)))
        #expect(
            !entry.approvedCommands.contains(WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "x"))
        )
    }

    @Test("A project's flow survives a save and load; entries without one use the default flow")
    func projectFlow() throws {
        let entry = ProjectPreferences(root: Self.root, flow: "work")
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.flow == "work")

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync"}"#
        #expect(try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8)).flow == nil)
        let wrongType = #"{"root": "file:///Users/dev/Projects/sundial/", "flow": 7}"#
        #expect(try JSONDecoder().decode(ProjectPreferences.self, from: Data(wrongType.utf8)).flow == nil)
    }

    @Test("Start for a project's language servers survives a save and load; entries without it are asked")
    func languageServersAllowed() throws {
        let entry = ProjectPreferences(root: Self.root, languageServersAllowed: true)
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.languageServersAllowed)

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync"}"#
        #expect(try !JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8)).languageServersAllowed)
        let wrongType = #"{"root": "file:///Users/dev/Projects/sundial/", "languageServersAllowed": "yes"}"#
        let unreadable = try JSONDecoder().decode(ProjectPreferences.self, from: Data(wrongType.utf8))
        #expect(!unreadable.languageServersAllowed)
    }

    @Test("Commands waiting for Allow and the workspace setup flags survive a save and load; old entries have none")
    func workspaceSetupState() throws {
        let entry = ProjectPreferences(
            root: Self.root,
            pendingCommands: PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "npm ci",
                teardown: nil,
                waiting: [.setup]
            ),
            commandsCheckScripts: true,
            workspaceSetupAnswered: true
        )
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded == entry)

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync"}"#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.pendingCommands == nil)
        #expect(!migrated.commandsCheckScripts)
        #expect(!migrated.workspaceSetupAnswered)
        #expect(migrated.setupCommand == "uv sync")
    }

    @Test("Lines waiting for Allow survive a save and load under the stored key; old or unreadable entries have none")
    func pendingLines() throws {
        let entry = ProjectPreferences(root: Self.root, pendingLines: [".env", "notes", ".env*"])
        #expect(!entry.isEmpty)
        let encoded = try JSONEncoder().encode(entry)
        #expect(String(bytes: encoded, encoding: .utf8)?.contains(#""pendingSyncPaths":"#) == true)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: encoded)
        #expect(decoded.pendingLines == [".env", "notes", ".env*"])
        let stored = #"{"root": "file:///Users/dev/Projects/sundial/", "pendingSyncPaths": [".env"]}"#
        #expect(try JSONDecoder().decode(ProjectPreferences.self, from: Data(stored.utf8)).pendingLines == [".env"])

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "syncPaths": [".env"]}"#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.pendingLines.isEmpty && migrated.syncPaths == [".env"])
        let wrongType = #"{"root": "file:///Users/dev/Projects/sundial/", "pendingSyncPaths": ".env", "flow": "x"}"#
        let unreadable = try JSONDecoder().decode(ProjectPreferences.self, from: Data(wrongType.utf8))
        #expect(unreadable.pendingLines.isEmpty && unreadable.flow == "x")
    }

    @Test("Each command waiting for Allow keeps its author through a save and load; old entries give each the pair's")
    func pendingCommandAuthors() throws {
        let pending = try #require(
            PendingWorkspaceCommands(
                authors: [.setup: .projectFile, .teardown: .agent(.claude)],
                setup: "make up",
                teardown: "make down"
            )
        )
        let decoded = try JSONDecoder().decode(PendingWorkspaceCommands.self, from: try JSONEncoder().encode(pending))
        #expect(decoded == pending && decoded.by == .agent(.claude))

        let old = #"""
            {"root": "file:///Users/dev/Projects/sundial/", "teardownCommand": "make mine",
             "pendingCommands": {"by": {"projectFile": {}}, "waiting": ["setup"], "setup": "make up"}}
            """#
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        let read = try #require(entry.pendingCommands)
        #expect(read.authors == [.setup: .projectFile] && read.setup == "make up" && read.teardown == nil)
        #expect(read == PendingWorkspaceCommands(by: .projectFile, setup: "make up", teardown: nil, waiting: [.setup]))
        let pair = #"{"by": {"agent": {"_0": "claude"}}, "waiting": ["setup", "teardown"], "teardown": "make down"}"#
        let both = try JSONDecoder().decode(PendingWorkspaceCommands.self, from: Data(pair.utf8))
        #expect(both.authors == [.setup: .agent(.claude), .teardown: .agent(.claude)] && both.setup == nil)
    }

    @Test("Unreadable commands waiting for Allow are dropped and the user's own run; an unreadable check stays on")
    func unreadablePendingCommands() throws {
        let folder = try TempFolder()
        let text = #"""
            {"root": "\#(folder.url.absoluteString)", "setupCommand": "uv sync",
             "pendingCommands": {"by": "someone", "setup": "npm ci"}}
            """#
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(text.utf8))
        #expect(entry.pendingCommands == nil)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.setup == "uv sync")
        #expect(settings.commandSource == .preferences)

        // An entry that does not say which commands wait, or says none, is unreadable too.
        let pending = try #require(PendingWorkspaceCommands(by: .agent(.claude), setup: "npm ci", teardown: nil))
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(pending)) as? [String: Any]
        )
        object.removeValue(forKey: "authors")
        let pair = try JSONSerialization.data(withJSONObject: object)
        #expect((try? JSONDecoder().decode(PendingWorkspaceCommands.self, from: pair)) == nil)
        object["authors"] = [String: Any]()
        let none = try JSONSerialization.data(withJSONObject: object)
        #expect((try? JSONDecoder().decode(PendingWorkspaceCommands.self, from: none)) == nil)
        for authors in [#"{"setup": "someone"}"#, #"{"build": {"projectFile": {}}}"#, #"["setup"]"#] {
            let text = #"{"authors": \#(authors), "setup": "npm ci"}"#
            #expect((try? JSONDecoder().decode(PendingWorkspaceCommands.self, from: Data(text.utf8))) == nil)
        }
        let old = #"{"by": {"projectFile": {}}, "waiting": [], "setup": "npm ci"}"#
        #expect((try? JSONDecoder().decode(PendingWorkspaceCommands.self, from: Data(old.utf8))) == nil)

        let root = folder.url.absoluteString
        let checked = #"{"root": "\#(root)", "setupCommand": "uv sync", "commandsCheckScripts": "yes"}"#
        let strict = try JSONDecoder().decode(ProjectPreferences.self, from: Data(checked.utf8))
        #expect(strict.commandsCheckScripts)
        let asked = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: strict)
        #expect(asked.approvalNeeded(for: "uv sync", preferences: strict) != nil)
    }

    @Test("Tabs of closed projects survive a save and load")
    func closedProjects() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.closedProjects = state.windows[0].projects
        state.windows = []
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.closedProjects == state.closedProjects)
        #expect(loaded.windows.isEmpty)
    }

    @Test("Dragged panel sizes survive a save and load")
    func panels() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(sidebarWidth: 340, gitLogHeight: 220)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(sidebarWidth: 340, gitLogHeight: 220))
    }

    @Test("The share of the commit's files in the Git log details survives a save and load; a file without it has none")
    func commitFilesShare() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(gitDetailsWidth: 300, gitCommitFilesShare: 0.55)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(gitDetailsWidth: 300, gitCommitFilesShare: 0.55))

        let older = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"gitDetailsWidth": 300}}"#,
            to: "older.json"
        )
        #expect(try await FileAppStateStore(file: older).load()?.panels == PanelSizes(gitDetailsWidth: 300))
    }

    @Test("Hidden branches of the Git log survive a save and load with their width; a file without it shows them")
    func gitTreeHidden() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(gitTreeWidth: 240, gitTreeHidden: true)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(gitTreeWidth: 240, gitTreeHidden: true))

        let older = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"gitTreeWidth": 240}}"#,
            to: "older.json"
        )
        #expect(try await FileAppStateStore(file: older).load()?.panels.gitTreeHidden == false)
    }

    @Test("The width of Push's commits column survives a save and load; a file without it has none")
    func pushCommitsWidth() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(pushCommitsWidth: 280)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(pushCommitsWidth: 280))

        let older = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"sidebarWidth": 300}}"#,
            to: "older.json"
        )
        let panels = try await FileAppStateStore(file: older).load()?.panels
        #expect(panels == PanelSizes(sidebarWidth: 300))
        #expect(panels?.pushCommitsWidth == nil)
    }

    @Test("The width of the Session screen's PROMPTS column survives a save and load; a file without it has none")
    func sessionPromptsWidth() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(sidebarWidth: 300, sessionPromptsWidth: 420)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(sidebarWidth: 300, sessionPromptsWidth: 420))

        let older = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"sidebarWidth": 300}}"#,
            to: "older.json"
        )
        let panels = try await FileAppStateStore(file: older).load()?.panels
        #expect(panels == PanelSizes(sidebarWidth: 300))
        #expect(panels?.sessionPromptsWidth == nil)

        let unreadable = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [],
             "panels": {"sidebarWidth": 300, "sessionPromptsWidth": "wide"}}
            """#,
            to: "unreadable.json"
        )
        #expect(try await FileAppStateStore(file: unreadable).load()?.panels == PanelSizes(sidebarWidth: 300))
    }

    @Test("The width of the Ask panel survives a save and load; a file without it has none")
    func askPanelWidth() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.panels = PanelSizes(filesPanelWidth: 260, askPanelWidth: 440)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(filesPanelWidth: 260, askPanelWidth: 440))

        let older = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"filesPanelWidth": 260}}"#,
            to: "older.json"
        )
        let panels = try await FileAppStateStore(file: older).load()?.panels
        #expect(panels == PanelSizes(filesPanelWidth: 260))
        #expect(panels?.askPanelWidth == nil)
    }

    @Test("Dragged dialog sizes survive a save and load")
    func dialogSizes() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        let sizes = ["commit": DialogSize(width: 1240, height: 760), "push": DialogSize(width: 900, height: 500)]
        state.panels = PanelSizes(sidebarWidth: 340, dialogs: sizes)
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.panels == PanelSizes(sidebarWidth: 340, dialogs: sizes))
    }

    @Test("A file saved before dialogs could be resized loads with every dialog at its default size")
    func noDialogSizes() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"sidebarWidth": 340}}"#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.panels.dialogs.isEmpty)
        #expect(loaded.panels.sidebarWidth == 340)
    }

    @Test("A dialog size that cannot be read costs only that dialog")
    func unreadableDialogSize() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [],
             "panels": {"gitLogHeight": 200,
                        "dialogs": {"commit": {"width": 1240, "height": 760}, "push": {"width": "wide"}}}}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.panels.dialogs == ["commit": DialogSize(width: 1240, height: 760)])
        #expect(loaded.panels.gitLogHeight == 200)

        let broken = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": {"dialogs": [1, 2]}}"#,
            to: "broken.json"
        )
        #expect(try await FileAppStateStore(file: broken).load()?.panels == PanelSizes())
    }

    @Test("The width of the old Review tab's CHANGED FILES column is ignored when read")
    func panelsWithReviewFiles() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [],
             "panels": {"sidebarWidth": 340, "gitLogHeight": 220, "reviewFilesWidth": 320}}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.panels == PanelSizes(sidebarWidth: 340, gitLogHeight: 220))
    }

    @Test("The linked workspaces of an older file are dropped: its windows load, and a save writes no links")
    func dropsLinks() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [{"projects": []}],
             "links": [{"id": "1F2E3D4C-5B6A-4978-8695-A4B3C2D1E0F9", "name": "ws-3", "branch": "feature/auth",
                        "primary": "/Users/dev/Projects/back/", "sessions": [],
                        "members": [{"projectRoot": "/Users/dev/Projects/back/",
                                     "worktree": "/Users/dev/.drakkar/worktrees/links/ws-3/back/", "base": "main"}]}]}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.windows.count == 1)
        let app = AppSupportFolder(url: folder.url)
        try await FileAppStateStore(folder: app).save(loaded)
        let saved = try String(contentsOf: app.url.appending(path: "state.json"), encoding: .utf8)
        #expect(!saved.contains("1F2E3D4C"))
    }

    @Test("Workspaces of several repositories the host wrote survive the app's save and a load; an old file has none")
    func workspaceGroups() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let root = URL(filePath: "/Users/dev/Projects/ivroshe/", directoryHint: .isDirectory)
        let workspace = URL(
            filePath: "/Users/dev/.drakkar/worktrees/ivroshe-1a2b3c4d/ws-2/",
            directoryHint: .isDirectory
        )
        let group = WorkspaceGroup(
            name: "ws-2",
            branch: "feature/payments",
            root: root,
            folder: workspace,
            members: [
                WorkspaceGroup.Member(
                    project: root.appending(path: "api", directoryHint: .isDirectory),
                    worktree: workspace.appending(path: "api", directoryHint: .isDirectory),
                    base: "main"
                )
            ],
            task: "Payments",
            createdBy: .agent
        )
        // The host's to write: the app's save keeps what the host wrote.
        let store = FileAppStateStore(folder: app)
        try await store.saveGroups([group])
        var state = Self.state
        state.workspaceGroups = []
        try await store.save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        #expect(loaded.workspaceGroups == [group])
        #expect(await FileAppStateStore(folder: app).loadGroups() == [group])
        let old = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [{"projects": []}]}
            """#,
            to: "old.json"
        )
        #expect(try #require(try await FileAppStateStore(file: old).load()).workspaceGroups.isEmpty)
    }

    @Test("The mode and the Review position of a project survive a save and load")
    func reviewMode() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        var state = Self.state
        state.windows[0].projects[0].mode = "review"
        state.windows[0].projects[0].review = ReviewPosition(target: Self.worktree, file: "Sources/Clock.swift")
        try await FileAppStateStore(folder: app).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: app).load())
        let project = try #require(loaded.windows.first?.projects.first)
        #expect(project.mode == "review")
        #expect(project.review == ReviewPosition(target: Self.worktree, file: "Sources/Clock.swift"))
    }

    @Test("A project saved before Review was a mode loads with its tabs, no mode and no Review position")
    func projectWithoutMode() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [{"projects": [
             {"root": "file:///Users/dev/Projects/sundial/", "workspaces": [
              {"path": "file:///Users/dev/Projects/sundial/", "tabs": [
               {"content": {"pane": {"kind": "shell", "directory": "file:///Users/dev/Projects/sundial/"}}}]}],
              "selectedWorkspace": "file:///Users/dev/Projects/sundial/"}]}]}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        let project = try #require(loaded.windows.first?.projects.first)
        #expect(project.workspaces.first?.tabs.count == 1)
        #expect(project.mode == nil)
        #expect(project.review == nil)
    }

    @Test("A Review position that cannot be read is dropped, keeping the project's tabs")
    func unreadableReviewPosition() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [], "groups": [], "windows": [{"projects": [
             {"root": "file:///Users/dev/Projects/sundial/", "mode": 4, "review": {"file": 7}, "workspaces": [
              {"path": "file:///Users/dev/Projects/sundial/", "tabs": [
               {"content": {"pane": {"kind": "shell", "directory": "file:///Users/dev/Projects/sundial/"}}}]}]}]}]}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        let project = try #require(loaded.windows.first?.projects.first)
        #expect(project.workspaces.first?.tabs.count == 1)
        #expect(project.mode == nil)
        #expect(project.review == nil)
    }

    @Test("A version 3 file without panel sizes loads with the default sizes")
    func noPanels() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "closedProjects": []}"#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.panels == PanelSizes())
    }

    @Test("A panel size that cannot be read falls back to the default, keeping the rest of the file")
    func unreadablePanels() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 4, "projects": [{"id": "6F9619FF-8B86-4011-B42D-00C04FC964FF", "root": "file:///Users/dev/notes/", "name": "notes"}], "groups": [],
             "windows": [], "panels": {"sidebarWidth": "wide", "gitLogHeight": 200, "reviewFilesWidth": null}}
            """#,
            to: "state.json"
        )
        let loaded = try #require(try await FileAppStateStore(file: file).load())
        #expect(loaded.projects.map(\.name) == ["notes"])
        #expect(loaded.panels == PanelSizes(gitLogHeight: 200))

        let broken = try folder.write(
            #"{"version": 4, "projects": [], "groups": [], "windows": [], "panels": [1, 2]}"#,
            to: "broken.json"
        )
        #expect(try await FileAppStateStore(file: broken).load()?.panels == PanelSizes())
    }

    @Test("A file from a newer Drakkar is refused, and saves of this run leave it as it was")
    func newerVersion() async throws {
        let folder = try TempFolder()
        let text = #"{"version": 99, "somethingNew": []}"#
        let file = try folder.write(text, to: "state.json")
        let store = FileAppStateStore(file: file)
        await #expect(throws: PersistenceError.unsupportedVersion(path: file.path(percentEncoded: false), version: 99))
        {
            try await store.load()
        }
        try await store.save(Self.state)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test("A file of an older version is refused and stays byte for byte: no save of this run, no preference")
    func olderVersion() async throws {
        let folder = try TempFolder()
        let text = #"{"version": 3, "projects": [{"root": "file:///Users/dev/notes/", "name": "notes"}]}"#
        let file = try folder.write(text, to: "state.json")
        let store = FileAppStateStore(file: file)
        #expect(await store.loadPreferences().isEmpty)
        await #expect(throws: PersistenceError.unsupportedVersion(path: file.path(percentEncoded: false), version: 3)) {
            try await store.load()
        }
        try await store.save(Self.state)
        try await store.savePreferences([ProjectPreferences(root: Self.root, setupCommand: "npm ci")])
        try await store.saveGroups([])
        #expect(try Data(contentsOf: file) == Data(text.utf8))
        let siblings = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(siblings == ["state.json"])
    }

    @Test("A broken file is reported as invalid and moved aside before the next save replaces it")
    func broken() async throws {
        let folder = try TempFolder()
        let text = #"{"version": 4, "projects": 5}"#
        let file = try folder.write(text, to: "state.json")
        let store = FileAppStateStore(file: file)
        await #expect(throws: PersistenceError.self) { try await store.load() }
        let aside = folder.url.appending(path: "state.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == text)
        try await store.save(Self.state)
        #expect(try await FileAppStateStore(file: file).load() == Self.state)
        #expect(try String(contentsOf: aside, encoding: .utf8) == text)

        let notJSON = try folder.write("garbage", to: "other.json")
        await #expect(throws: PersistenceError.self) { try await FileAppStateStore(file: notJSON).load() }
    }

    @Test("A tab of an agent this Drakkar does not know is dropped, keeping the other tabs and the selection")
    func unknownAgent() async throws {
        let folder = try TempFolder()
        let pane = { (kind: String) in
            #"{"title": "\#(kind)", "content": {"pane": {"kind": "\#(kind)", "directory": "file:///Users/dev/Projects/sundial/"}}}"#
        }
        let text = #"""
            {"version": 4, "groups": [], "projects": [{"id": "6F9619FF-8B86-4011-B42D-00C04FC964FF", "root": "file:///Users/dev/Projects/sundial/", "name": "sundial"}, {"root": 7, "name": "x"}],
             "windows": [{"projects": [{"root": "file:///Users/dev/Projects/sundial/", "workspaces": [
               {"path": "file:///Users/dev/Projects/sundial/", "selectedTab": 2,
                "tabs": [\#(pane("codex")), \#(pane("claude")), \#(pane("shell"))]}]}]}]}
            """#
        let file = try folder.write(text, to: "state.json")
        let state = try #require(try await FileAppStateStore(file: file).load())
        #expect(state.projects.map(\.root) == [Self.root])
        let workspace = try #require(state.windows.first?.projects.first?.workspaces.first)
        #expect(workspace.tabs.map(\.title) == ["claude", "shell"])
        #expect(workspace.selectedTab == 1)
    }

    @Test("A project's layout without tabs of commits' files reads as before; an unreadable one is dropped")
    func commitDiffTabs() throws {
        let before = #"{"root": "file:///Users/dev/Projects/sundial/", "workspaces": [], "mode": "workspaces"}"#
        let old = try JSONDecoder().decode(ProjectLayout.self, from: Data(before.utf8))
        #expect(old.commitDiffs == nil)
        #expect(old.selectedCommitDiff == nil)
        let text = #"""
            {"root": "file:///Users/dev/Projects/sundial/", "workspaces": [], "selectedCommitDiff": 2,
             "commitDiffs": [{"hash": "a41c9e2f00", "path": "a.py", "subject": "Add a"}, {"hash": 7},
                             {"hash": "9b4f310e00", "path": "b.py", "parent": "77aa", "subject": "Merge"}]}
            """#
        let layout = try JSONDecoder().decode(ProjectLayout.self, from: Data(text.utf8))
        #expect(layout.commitDiffs?.map(\.path) == ["a.py", "b.py"])
        #expect(layout.commitDiffs?.last?.parent == "77aa")
        #expect(layout.selectedCommitDiff == 1)
        let again = try JSONDecoder().decode(ProjectLayout.self, from: try JSONEncoder().encode(layout))
        #expect(again == layout)
    }

    @Test("A place's layout without tabs of commits' files reads as before; an unreadable one is dropped")
    func placeCommitDiffTabs() throws {
        let before = #"{"hostId": "h-1", "root": "file:///home/dev/sundial/", "workspaces": []}"#
        let old = try JSONDecoder().decode(PlaceLayout.self, from: Data(before.utf8))
        #expect(old == PlaceLayout(hostId: "h-1", root: URL(filePath: "/home/dev/sundial/"), workspaces: []))
        let text = #"""
            {"hostId": "h-1", "root": "file:///home/dev/sundial/", "workspaces": [], "selectedCommitDiff": 2,
             "commitDiffs": [{"hash": "a41c9e2f00", "path": "a.py", "subject": "Add a"}, {"path": 7},
                             {"hash": "9b4f310e00", "path": "b.py", "parent": "77aa", "subject": "Merge"}]}
            """#
        let layout = try JSONDecoder().decode(PlaceLayout.self, from: Data(text.utf8))
        #expect(layout.commitDiffs?.map(\.path) == ["a.py", "b.py"])
        #expect(layout.selectedCommitDiff == 1)
        let again = try JSONDecoder().decode(PlaceLayout.self, from: try JSONEncoder().encode(layout))
        #expect(again == layout)
    }

    @Test("A setup command or workspace names that cannot be read are dropped, keeping the project's other preferences")
    func unreadablePreferences() throws {
        let text = #"""
            {"root": "file:///Users/dev/Projects/sundial/", "setupCommand": 5, "workspaceNames": [1], "flow": "work"}
            """#
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(text.utf8))
        #expect(entry.setupCommand == nil)
        #expect(entry.workspaceNames.isEmpty)
        #expect(entry.flow == "work")
    }
}
