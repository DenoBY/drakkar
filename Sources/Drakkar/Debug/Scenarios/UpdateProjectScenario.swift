#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Update project ⌥⌘T on a branch behind its upstream with no commits of its own, with untracked files only.
///
/// ⌥⌘T fetches the teammate's second commit and, with nothing to choose, fast-forwards at once with no window: the
/// notice says Updated with both commits, HEAD is at origin and the untracked files stay. With a commit of its own and
/// a newer one on origin, ⌥⌘T opens Update project on the counts its fetch read, with no note on untracked files.
enum UpdateProjectScenario {
    static let untracked = ["deploy/.env.dev": "SECRET=1\n", "logs/access.log": "GET /\n"]

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/UpdateDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/GitActions.swift",
            "Sources/DrakkarState/Git/GitFlow.swift",
            "Sources/DrakkarState/Git/GitFlow+Update.swift",
            "Sources/DrakkarState/Git/GitCommandProject.swift",
            "Sources/DrakkarState/Git/UpdateStore.swift",
            "Sources/DrakkarHost/Git/CLIGitClient.swift",
        ),
        summary:
            "⌥⌘T on a branch behind origin with untracked files only and no commits of its own: no window, the fetch "
            + "brings the second commit and the notice says Updated main: 2 commits, HEAD is at origin and the "
            + "untracked files stay; with a commit of its own and a newer one on origin ⌥⌘T opens Update project on "
            + "↓1 incoming · ↑1 yours, no note on uncommitted changes, Update enabled"
    ) { s in
        let (repo, remote, teammate) = try await s.prepare(
            "Make shop with origin, a teammate's commit fetched, a second one not, and untracked files"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            let remote = try await s.disk.addOrigin("origin.git", to: repo)
            let teammate = try await s.disk.clone(remote, as: "teammate")
            try await s.disk.commit("Teammate's first", writing: ["app/first.txt": "first\n"], in: teammate)
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: teammate)
            try await s.disk.git(["fetch", "-q"], in: repo)
            try await s.disk.commit("Teammate's second", writing: ["app/second.txt": "second\n"], in: teammate)
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: teammate)
            for (path, text) in untracked { try s.disk.write(text, to: path, in: repo) }
            return (repo, remote, teammate)
        }
        let window = try await s.openProject(repo)
        let branch = try await s.disk.git(["branch", "--show-current"], in: repo)

        try await s.step("Press ⌥⌘T (Update project…)", within: .seconds(30)) {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            // Its own fetch brings the second commit.
            _ = try s.notice("Updated \(branch): 2 commits", in: window)
            try s.check(s.ui.dialog("Update project", in: window) == nil, "no Update project", got: "open")
            let head = try await s.disk.hash(in: repo)
            let upstream = try await s.disk.hash(in: remote)
            try ScenarioCheckFailure.requireEqual(head, upstream, "\(branch) after the update")
            for (path, text) in untracked {
                try ScenarioCheckFailure.requireEqual(try s.disk.read(path, in: repo), text, path)
            }
            let stashes = try await s.disk.git(["stash", "list"], in: repo)
            try ScenarioCheckFailure.requireEqual(stashes, "", "the stash list")
        }
        await s.shot("updated", of: window)

        try await s.prepare("shop commits its own, and the teammate pushes a third") {
            try await s.disk.commit("Mine", writing: ["app/mine.txt": "mine\n"], in: repo)
            try await s.disk.commit("Teammate's third", writing: ["app/third.txt": "third\n"], in: teammate)
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: teammate)
        }
        try await s.step("Press ⌥⌘T (Update project…) again", within: .seconds(30)) {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            _ = try s.ui.label("origin/\(branch)", in: window, inside: dialog)
            _ = try s.ui.label("↓1 incoming · ↑1 yours", in: window, inside: dialog)
            let notes = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                !notes.contains { $0.contains("Uncommitted changes") },
                "no note on uncommitted changes",
                got: "\(notes.filter { $0.contains("Uncommitted") })"
            )
            let update = try s.ui.button("Update", in: window, inside: dialog)
            try s.check(update.isEnabled, "Update enabled", got: "disabled")
        }
        await s.shot("update-open", of: window)
    }
}
#endif
