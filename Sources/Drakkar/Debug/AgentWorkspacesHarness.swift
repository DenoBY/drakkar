import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation
import os

/// Workspaces an agent created, on real throwaway repositories, as the "Агенты создают воркспейсы"
/// blocks of Main and Git draw them.
///
/// Run with `DRAKKAR_HARNESS=agents`, `DRAKKAR_DEMO_ROOT=<empty folder>` and `DRAKKAR_HARNESS_STATE`:
/// nested (three children under `login-redirect` in `backend`), linked (a parent linked with `frontend`:
/// a pair, a child only in backend and one only in frontend; backend shown), merge (the Merge dialog of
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
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-agents-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "nested"
        let git = CLIGitClient(runner: runner)
        var settings = Settings()
        settings.worktreesFolder = root.appending(path: "wt").path(percentEncoded: false)
        let homes = SandboxHomes(root: root)
        let services = StoreServices(
            git: git,
            worktrees: homes.worktrees(git: git, runner: runner, shell: "/bin/zsh"),
            claudeLocator: HarnessLocator(claude: root.appending(path: "fake-claude.sh")),
            hookServer: HarnessHookServer(),
            sessions: HarnessSessions(),
            settings: HarnessSettings(settings),
            appState: HarnessAppState(),
            notifier: HarnessNotifier(),
            fileWatcher: SystemFileWatcher(),
            files: SystemFileProbe(),
            writeHookSettings: { _ in HookFiles(settings: URL(filePath: "/dev/null")) },
            inventory: homes.inventory(git: git),
            ownStatusLine: homes.ownStatusLine
        )
        store = AppStore(services: services)
        let pool = TerminalPool(app: terminalApp, store: store)
        hooks = WindowHooks()
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
        let files = SystemProjectFiles(runner: runner)
        let blocks = BlockRollbacker(git: git, files: files)
        center = ReviewCenter(
            services: ReviewServices(
                github: HarnessGitHub(mode: "ready"),
                trash: { try await files.trash($0) },
                readFile: AppDelegate.readFile,
                fileSize: { try await files.size(of: $0) },
                rollBackBlocks: { try await blocks.rollBack($0) }
            )
        )
        store.reviews = center
        review = ReviewCoordinator(center: center, pool: pool)
        review.install(in: hooks)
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
            Self.log.error("Agents harness repositories failed: \(String(describing: error), privacy: .public)")
            return
        }
        await store.start(launchDirectory: nil)
        let backend = await store.open(root.appending(path: "backend", directoryHint: .isDirectory))
        if state == "linked" {
            let frontend = await store.open(
                root.appending(path: "frontend", directoryHint: .isDirectory),
                in: store.window(of: backend)
            )
            store.select(backend)
            await settle()
            await buildLinked(backend: backend, frontend: frontend)
        } else {
            store.select(backend)
            await settle()
            await buildNested(backend)
        }
    }

    /// `login-redirect` with three children: login-form, token-refresh, api-auth.
    private func buildNested(_ backend: ProjectStore) async {
        await backend.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "login-redirect", agent: .claude)
        )
        await backend.refreshGit()
        guard let parent = backend.workspaces.first else { return }
        try? await run(Self.parentWork, extra: ["DIR": parent.path])
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [
                ChildWorkspaceRequest(
                    task: "Build the login form: email and password fields, validation, error states.",
                    name: "login-form",
                    type: "feature"
                ),
                ChildWorkspaceRequest(
                    task: "Fix the token refresh race: retry once on 401, then sign out.",
                    name: "token-refresh",
                    type: "fix"
                ),
                ChildWorkspaceRequest(task: "Document the auth API.", name: "api-auth", type: "docs"),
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
            backend.show(.review)
            await settle()
            hooks.merge?(backend, child)
        } else if state == "targets", let child = children.first {
            center.store(for: backend).review(child)
            backend.show(.review)
            await settle()
            let chips = NSApp.windows.flatMap { Self.views(of: ReviewTargetChip.self, in: $0.contentView) }
            chips.first { !$0.isHiddenOrHasHiddenAncestor }?.onPress?()
        } else if state == "delete" {
            center.store(for: backend).review(parent)
            backend.show(.review)
            await settle()
            hooks.deleteWorkspace?(backend, parent)
        } else {
            backend.open(parent)
        }
    }

    /// A parent linked with frontend: a pair, a child only in backend and one only in frontend.
    private func buildLinked(backend: ProjectStore, frontend: ProjectStore) async {
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .claude,
                alsoIn: [AlsoIn(projectRoot: frontend.project.root)]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        guard let parent = backend.workspaces.first, let half = frontend.workspaces.first else { return }
        try? await run(Self.parentWork, extra: ["DIR": parent.path])
        try? await run(Self.childWork, extra: ["DIR": half.path], values: ["N": "4"])
        _ = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Build the login form.", name: "login-form", type: "feature")]
        )
        await backend.newWorkspace(child("token-refresh", task: "Fix the token refresh race.", of: parent))
        await frontend.newWorkspace(child("signup-page", task: "Add the signup page.", of: half))
        await backend.refreshGit()
        await frontend.refreshGit()
        for workspace in backend.workspaces + frontend.workspaces where workspace !== parent && workspace !== half {
            try? await run(Self.childWork, extra: ["DIR": workspace.path], values: ["N": "2"])
        }
        injectStatus(backend)
        injectStatus(frontend)
        await backend.refreshGit()
        await frontend.refreshGit()
        await settle()
        backend.open(parent)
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

    /// Puts the agents at work, as the board draws them.
    private func injectStatus(_ project: ProjectStore) {
        for tab in project.tabs {
            guard let pane = tab.agentPane else { continue }
            let session = pane.sessionID ?? UUID().uuidString
            for name in [HookEvent.Name.sessionStart, .userPromptSubmit] {
                store.handle(HookEvent(name: name, sessionID: session, agentID: pane.agentID))
            }
        }
    }

    private static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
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
            Self.log.error("Demo script: \(String(bytes: result.stderr, encoding: .utf8) ?? "", privacy: .public)")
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
