#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// Workspaces an agent created, on real throwaway repositories: children nested under their parent,
/// merged and deleted.
///
/// Run with `DRAKKAR_HARNESS=agents`, `DRAKKAR_DEMO_ROOT=<empty folder>` and `DRAKKAR_HARNESS_STATE`:
/// nested (three children under `login-redirect` in `backend`), merge (the Merge dialog of
/// a child into its parent), targets (Review's target list with the children nested), delete (the Delete
/// dialog of the parent, its children kept). claude is a stand-in script.
@MainActor
final class AgentWorkspacesHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let center: ReviewCenter
    private let review: ReviewCoordinator
    private let hooks: WindowHooks
    private let state: String
    private let root: URL
    private let runner = SystemProcessRunner()
    private static let log = DrakkarLog(.app)

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-agents-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "nested"
        let homes = SandboxHomes(root: root)
        let trash = FileFlowStore.trash(into: root.appending(path: "Trash", directoryHint: .isDirectory))
        let thisMac = HarnessMac.make(
            folder: AppSupportFolder(url: root.appending(path: "host", directoryHint: .isDirectory)),
            trash: trash,
            storage: .inMemory,
            claude: homes.claude,
            home: homes.home
        ).host
        let git = HostGitClient(client: thisMac.client)
        var settings = Settings()
        settings.worktreesFolder = root.appending(path: "wt").path(percentEncoded: false)
        let services = StoreServices(
            git: MachineGit(git: git, workspaceSettings: HostWorkspaceSettings(client: thisMac.client)),
            worktrees: homes.worktrees(
                git: git,
                workspaceSettings: HostWorkspaceSettings(client: thisMac.client),
                maker: HostWorkspaceMaker(client: thisMac.client),
                scripts: HostWorkspaceMaker(client: thisMac.client),
                remover: HostWorkspaceMaker(client: thisMac.client)
            ),
            adapters: AgentAdapterSet([
                ClaudeAdapter(
                    locator: HarnessLocator(claude: root.appending(path: "fake-claude.sh")),
                    writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/dev/null")) }
                )
            ]),
            hookServer: HarnessHookServer(),
            sessions: HarnessSessions(),
            settings: HarnessSettings(settings),
            appState: HarnessAppState(),
            notifier: SilentNotifier(),
            fileWatcher: SystemFileWatcher(folders: FSEventsWatcher()),
            folderWatcher: HostFolderWatcher(client: thisMac.client),
            files: ThisMacHost.fileProbe(of: thisMac.client),
            agentFiles: HostAgentFiles(client: thisMac.client),
            inventory: HostWorktrees(client: thisMac.client),
            occupancy: HostWorktrees(client: thisMac.client),
            commandLines: DarwinProcessTable(),
            leftBehind: HostWorktrees(client: thisMac.client),
            createFolder: { try FolderMaker().make(at: $0) }
        )
        store = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        let pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        hooks = WindowHooks()
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
        let files = HostProjectFiles(client: thisMac.client)
        let blocks = HostBlockRollbacker(client: thisMac.client)
        center = ReviewCenter(
            services: ReviewServices(
                trash: { try await files.serving($1).trash($0) },
                readFile: { try await files.serving($1).contents(of: $0) },
                fileSize: { try await files.serving($1).size(of: $0) },
                rollBackBlocks: { try await blocks.rollBack($0) },
                details: HostGitClient(client: thisMac.client)
            ),
            app: store
        )
        store.reviews = center
        review = ReviewCoordinator(center: center, pool: pool, hooks: hooks)
        var parts = WindowParts.none
        parts.review = review
        parts.reviewMode = review.mode
        parts.windows = coordinator
        hooks.install(parts)
    }

    /// Creates the harness and shows its window.
    static func open(terminalApp: TerminalApp) -> AgentWorkspacesHarness {
        let harness = AgentWorkspacesHarness(terminalApp: terminalApp)
        harness.coordinator.start()
        Task { await harness.build() }
        return harness
    }

    private func build() async {
        do {
            try await run(Self.script)
        } catch {
            Self.log.error("Agents harness repositories failed", error: error)
            return
        }
        await store.start(launchDirectory: nil)
        guard let backend = await store.open(root.appending(path: "backend", directoryHint: .isDirectory)) else {
            return
        }
        store.appWindows.select(backend)
        await settle()
        await buildNested(backend)
    }

    /// `login-redirect` with three children: login-form, token-refresh, api-auth.
    private func buildNested(_ backend: ProjectStore) async {
        await backend.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "login-redirect", agent: .claude)
        )
        await backend.refreshGit()
        guard let parent = backend.workspaces.first else { return }
        try? await run(Self.parentWork, extra: ["DIR": parent.path])
        let results = await backend.creations.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(
                    task: "Build the login form: email and password fields, validation, error states.",
                    name: "login-form",
                    type: "feature",
                    agent: .claude
                ),
                ChildWorkspaceRequest(
                    task: "Fix the token refresh race: retry once on 401, then sign out.",
                    name: "token-refresh",
                    type: "fix",
                    agent: .claude
                ),
                ChildWorkspaceRequest(task: "Document the auth API.", name: "api-auth", type: "docs", agent: .claude),
            ]
        )
        let children = results.compactMap { try? $0.get().workspace }
        for (index, child) in children.enumerated() {
            try? await run(Self.childWork, extra: ["DIR": child.path], values: ["N": "\(index + 3)"])
        }
        injectStatus(backend)
        await backend.refreshGit()
        await settle()
        if state == "merge", let child = children.first {
            center.store(for: backend).review(child)
            backend.viewState.show(.review)
            await settle()
            hooks.perform(.merge(backend, child))
        } else if state == "targets", let child = children.first {
            center.store(for: backend).review(child)
            backend.viewState.show(.review)
            await settle()
            let chips = NSApp.windows.flatMap { views(of: ReviewTargetChip.self, in: $0.contentView) }
            chips.first { !$0.isHiddenOrHasHiddenAncestor }?.onPress?()
        } else if state == "delete" {
            center.store(for: backend).review(parent)
            backend.viewState.show(.review)
            await settle()
            hooks.perform(.deleteWorkspace(backend, parent))
        } else {
            backend.tabState.open(parent)
        }
    }

    private func child(_ name: String, task: String, of parent: WorkspaceModel) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: name,
            base: parent.branch,
            agent: .claude,
            task: task,
            parent: parent.path,
            parentBranch: parent.branch,
            createdBy: .agent
        )
    }

    /// Puts the agents at work.
    private func injectStatus(_ project: ProjectStore) {
        for tab in project.tabs {
            guard let pane = tab.agentPane else { continue }
            let session = pane.sessionID ?? UUID().uuidString
            for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit] {
                store.handle(ClaudeHookEvent(name: name, sessionID: session, agentID: pane.agentID))
            }
        }
    }

    private func settle(_ seconds: Double = 1.2) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    // MARK: - Repositories

    private func run(_ script: String, extra: [String: URL] = [:], values: [String: String] = [:]) async throws {
        var environment = ["DEMO": root.path(percentEncoded: false), "STATE": state]
        for (key, url) in extra { environment[key] = url.path(percentEncoded: false) }
        environment.merge(values) { _, new in new }
        let result = try await runner.run(
            ProcessRequest(executable: "/bin/zsh", arguments: ["-c", script], environment: environment)
        )
        if result.status != 0 {
            Self.log.error("Demo script: \(String(bytes: result.stderr, encoding: .utf8) ?? "")")
        }
    }

    /// `$DEMO/backend` on main and `$DEMO/frontend` on develop, one commit each.
    private static let script = #"""
        set -e
        # Only a folder this script made, or an empty one: DRAKKAR_DEMO_ROOT may name a real repository.
        if [ -n "$(ls -A "$DEMO" 2>/dev/null)" ] && [ ! -e "$DEMO/.drakkar-harness" ]; then
          echo "Not a harness folder, left as is: $DEMO" >&2; exit 1
        fi
        rm -rf "$DEMO"; mkdir -p "$DEMO/wt"; touch "$DEMO/.drakkar-harness"; cd "$DEMO"
        printf '#!/bin/sh\nprintf "\\033[38;5;173m✻\\033[0m claude (stand-in)\\n> "\nexec cat\n' > fake-claude.sh
        chmod +x fake-claude.sh
        git init -q -b main backend; cd backend
        git config user.email demo@drakkar.dev; git config user.name Demo
        mkdir -p app; printf 'def login():\n    return None\n' > app/auth.py
        git add -A; git commit -q -m 'Backend'
        cd ..
        git init -q -b develop frontend; cd frontend
        git config user.email demo@drakkar.dev; git config user.name Demo
        mkdir -p src; printf 'export const login = () => null\n' > src/login.ts
        git add -A; git commit -q -m 'Frontend'
        """#

    /// The parent's own commit.
    private static let parentWork = #"""
        set -e
        mkdir -p "$DIR/app"
        for i in 1 2 3 4 5 6 7 8; do printf 'def redirect_%s():\n    return "/next"\n' $i >> "$DIR/app/redirect.py"; done
        git -C "$DIR" -c user.email=demo@drakkar.dev -c user.name=Demo add -A
        git -C "$DIR" -c user.email=demo@drakkar.dev -c user.name=Demo commit -q -m 'Redirect after login'
        """#

    /// A child's commit of `$N` files.
    private static let childWork = #"""
        set -e
        mkdir -p "$DIR/work"
        for i in $(seq 1 $N); do printf 'line one\nline two\nline three\n' > "$DIR/work/part_$i.txt"; done
        git -C "$DIR" -c user.email=demo@drakkar.dev -c user.name=Demo add -A
        git -C "$DIR" -c user.email=demo@drakkar.dev -c user.name=Demo commit -q -m 'Work on the task'
        """#
}
#endif
