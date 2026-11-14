#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Update project ⌥⌘T on a branch behind its upstream, with untracked files only.
///
/// The window opens on the counts of the last fetch and takes the teammate's newer commit once its own fetch
/// is done; untracked files are no uncommitted changes to stash, so it has no note on them. Update closes the
/// window at once, and the notice of the update ends as Updated with both commits; the untracked files stay.
enum UpdateProjectScenario {
    static let untracked = ["deploy/.env.dev": "SECRET=1\n", "logs/access.log": "GET /\n"]

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/UpdateDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/UpdateStore.swift",
            "Sources/DrakkarHost/Git/CLIGitClient.swift",
        ),
        summary:
            "⌥⌘T on a branch behind origin with untracked files only: the counts come without waiting for the "
            + "fetch, no note on uncommitted changes; Update closes the window, the notice ends as Updated with "
            + "both commits, HEAD is at origin and the untracked files stay"
    ) { s in
        let (repo, remote) = try await s.prepare(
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
            return (repo, remote)
        }
        let window = try await s.openProject(repo)
        let branch = try await s.disk.git(["branch", "--show-current"], in: repo)

        try await s.step("Press ⌥⌘T (Update project…)") {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            // Its own fetch brings the second commit into the counts.
            _ = try s.ui.label("↓2 incoming · ↑0 yours", in: window, inside: dialog)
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

        try await s.step("Click Update") {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            try s.user.press(try s.ui.button("Update", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Update project", in: window) == nil, "Update project closed", got: "still open")
            _ = try s.notice("Updated \(branch): 2 commits, 2 files", in: window)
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
    }
}
#endif
