#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// `DRAKKAR_HARNESS=review` on `shop`, a folder without git holding api and web: `multi` (Review of the workspace
/// `auth` of both, the project picker in its header) and `multi-delete` (its Delete, with work and a branch to lose).
@MainActor
enum ReviewGroupSample {
    static let states: Set<String> = ["multi", "multi-delete"]
    private static let log = DrakkarLog(.app)
    private static let projects = ["api", "web"]

    static func show(
        _ state: String,
        root: URL,
        store: AppStore,
        center: ReviewCenter,
        review: ReviewCoordinator
    ) async {
        guard await run(foldersScript, ["DEMO": root.path(percentEncoded: false)]) else { return }
        await store.start(launchDirectory: nil)
        let shop = root.appending(path: "shop", directoryHint: .isDirectory)
        guard let project = await store.open(shop) else { return }
        store.appWindows.select(project)
        await settle()
        let members = projects.map { GroupProject(projectRoot: shop.appending(path: $0, directoryHint: .isDirectory)) }
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "auth", agent: .claude, projects: members)
        )
        await settle()
        guard let auth = project.workspaces.last else {
            log.error("Review harness: the workspace of api and web was not made")
            return
        }
        guard await run(changesScript, ["WORKSPACE": auth.path.path(percentEncoded: false)]) else { return }
        center.store(for: project).review(auth)
        await settle(2)
        if state == "multi-delete" { review.perform(.deleteWorkspace(project, auth)) }
    }

    private static func settle(_ seconds: Double = 1.2) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func run(_ script: String, _ environment: [String: String]) async -> Bool {
        let request = ProcessRequest(executable: "/bin/zsh", arguments: ["-c", script], environment: environment)
        do {
            let result = try await SystemProcessRunner().run(request)
            guard result.status != 0 else { return true }
            log.error("Review harness script failed", detail: String(bytes: result.stderr, encoding: .utf8))
        } catch {
            log.error("Review harness script failed", error: error)
        }
        return false
    }

    private static let foldersScript = #"""
        set -e
        # Only a folder this script made, or an empty one: DRAKKAR_DEMO_ROOT may name a real repository.
        if [ -n "$(ls -A "$DEMO" 2>/dev/null)" ] && [ ! -e "$DEMO/.drakkar-harness" ]; then
          echo "Not a harness folder, left as is: $DEMO" >&2; exit 1
        fi
        rm -rf "$DEMO"; mkdir -p "$DEMO/shop"; touch "$DEMO/.drakkar-harness"; cd "$DEMO"
        printf '#!/bin/sh\nprintf "\\033[38;5;173m✻\\033[0m claude (stand-in)\\n> "\nexec cat\n' > fake-claude.sh
        chmod +x fake-claude.sh
        for NAME in api web; do
          git init -q -b main "shop/$NAME"
          ( cd "shop/$NAME"
            git config user.email demo@drakkar.dev; git config user.name Demo
            mkdir -p src
            printf 'def login(user):\n    return user.token\n' > src/auth.py
            printf '# %s\n' "$NAME" > README.md
            git add -A; git commit -qm 'Start' )
        done
        """#

    private static let changesScript = #"""
        set -e
        for NAME in api web; do
          cd "$WORKSPACE/$NAME"
          printf 'def login(user):\n    check(user)\n    return user.token\n' > src/auth.py
          git commit -qam 'Check the user before the token'
          printf '\nSign-in is checked first.\n' >> README.md
          printf 'def check(user):\n    return user.active\n' > src/check.py
        done
        """#
}
#endif
