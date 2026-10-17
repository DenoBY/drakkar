import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation
import os

/// Linked workspaces on two real throwaway repositories, `backend` (main) and `frontend` (develop), as
/// the worktree blocks of Main, NewWorkspace, Git, ReviewHunkRollback and Errors draw them.
///
/// Run with `DRAKKAR_HARNESS=linked`, `DRAKKAR_DEMO_ROOT=<empty folder>` and `DRAKKAR_HARNESS_STATE`:
/// nw (New workspace in backend, Also in frontend, name login-redirect), nwtaken (the branch exists in
/// frontend), linked (ws-4 made in both, backend shown), secondary (the same, frontend shown), review
/// (Review of backend's half), delete (its Delete dialog: Delete both / Unlink), rolledback (frontend
/// refuses a base it does not have), unlinked (frontend's copy deleted behind Drakkar's back).
/// Workspaces go to `$DRAKKAR_DEMO_ROOT/wt`; claude is a stand-in script.
@MainActor
final class LinkedHarness {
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
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-linked-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "linked"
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
        review = ReviewCoordinator(center: center, pool: pool)
        review.install(in: hooks)
    }

    /// Creates the harness and shows its window.
    static func open(terminalApp: TerminalApp) -> LinkedHarness {
        let harness = LinkedHarness(terminalApp: terminalApp)
        harness.coordinator.start()
        Task { await harness.build() }
        return harness
    }

    private func build() async {
        do {
            try await run(Self.script)
        } catch {
            Self.log.error("Linked harness repositories failed: \(String(describing: error), privacy: .public)")
            return
        }
        await store.start(launchDirectory: nil)
        let backend = await store.open(root.appending(path: "backend", directoryHint: .isDirectory))
        let frontend = await store.open(
            root.appending(path: "frontend", directoryHint: .isDirectory),
            in: store.window(of: backend)
        )
        store.select(backend)
        await settle()
        let alsoIn = AlsoIn(projectRoot: frontend.project.root)
        switch state {
        case "nw", "nwtaken":
            let request = NewWorkspaceRequest(branchType: "feature", branchName: "login-redirect", alsoIn: [alsoIn])
            frontController()?.newWorkspace(filledWith: request)
        case "rolledback":
            await backend.newWorkspace(
                NewWorkspaceRequest(
                    branchType: "feature",
                    branchName: "login-redirect",
                    alsoIn: [AlsoIn(projectRoot: frontend.project.root, base: "release")]
                )
            )
        default:
            await backend.newWorkspace(NewWorkspaceRequest(alsoIn: [alsoIn]))
            await settle(2)
            await showLinked(backend: backend, frontend: frontend)
        }
    }

    /// The states after the linked workspace was made: its halves get some work first.
    private func showLinked(backend: ProjectStore, frontend: ProjectStore) async {
        guard let made = backend.workspaces.last, let link = store.link(of: made),
            let other = link.others(than: made.path).first
        else {
            Self.log.error("No linked workspace was made")
            return
        }
        try? await run(Self.workScript, extra: ["BACKEND": made.path, "FRONTEND": other.worktree])
        injectStatus(backend)
        await backend.refreshGit()
        await frontend.refreshGit()
        await settle()
        switch state {
        case "secondary":
            store.select(frontend)
        case "review":
            center.store(for: backend).review(made)
        case "delete":
            // As the row menu does: the coordinator shows the dialog of the store it hands out.
            hooks.deleteWorkspace?(backend, made)
        case "unlinked":
            try? FileManager.default.removeItem(at: other.worktree)
            await frontend.refreshGit()
            await backend.refreshGit()
        default:
            break
        }
    }

    /// Puts the agent of the linked workspace at work, as the board draws it.
    private func injectStatus(_ project: ProjectStore) {
        for tab in project.tabs {
            guard let pane = tab.agentPane else { continue }
            let session = pane.sessionID ?? UUID().uuidString
            for name in [HookEvent.Name.sessionStart, .userPromptSubmit] {
                store.handle(HookEvent(name: name, sessionID: session, agentID: pane.agentID))
            }
        }
    }

    private func frontController() -> ProjectWindowController? {
        coordinator.frontController
            ?? NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
    }

    private func settle(_ seconds: Double = 1.2) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    // MARK: - Repositories

    private func run(_ script: String, extra: [String: URL] = [:]) async throws {
        var environment = ["DEMO": root.path(percentEncoded: false), "STATE": state]
        for (key, url) in extra { environment[key] = url.path(percentEncoded: false) }
        let result = try await runner.run(
            ProcessRequest(executable: "/bin/zsh", arguments: ["-c", script], environment: environment)
        )
        if result.status != 0 {
            Self.log.error("Demo script: \(String(bytes: result.stderr, encoding: .utf8) ?? "", privacy: .public)")
        }
    }

    /// `$DEMO/backend` on main and `$DEMO/frontend` on develop, one commit each; for nwtaken frontend
    /// already has `feature/login-redirect`.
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
        if [ "$STATE" = nwtaken ]; then git branch feature/login-redirect; fi
        """#

    /// A commit of work in both halves, 7 files in backend and 5 in frontend, and one file not committed.
    private static let workScript = #"""
        set -e
        for i in 1 2 3 4 5 6 7; do printf 'def redirect_%s():\n    return "/next"\n' $i > "$BACKEND/app/redirect_$i.py"; done
        for i in 1 2 3 4 5; do printf 'export const page%s = "/next"\n' $i > "$FRONTEND/src/page_$i.ts"; done
        for dir in "$BACKEND" "$FRONTEND"; do
          git -C "$dir" -c user.email=demo@drakkar.dev -c user.name=Demo add -A
          git -C "$dir" -c user.email=demo@drakkar.dev -c user.name=Demo commit -q -m 'Redirect after login'
        done
        printf 'def login():\n    return "/next"\n' > "$BACKEND/app/auth.py"
        """#
}
