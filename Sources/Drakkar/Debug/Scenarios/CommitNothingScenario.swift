#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Commit… of a clean copy, then of one with a change.
///
/// ⌘K in a clean main checkout opens no window: a notice says Nothing to commit. After an edit ⌘K opens Commit read
/// already, the branch in its title and the file ticked; Commit waits for a message, and is off again with the
/// file cleared.
enum CommitNothingScenario {
    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/CommitStore.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "⌘K in a clean checkout: notice Nothing to commit, no window; after an edit ⌘K opens Commit with main in "
            + "its title and the file ticked; Commit waits for a message and is off with the file cleared"
    ) { s in
        let repo = try await s.prepare("Make shop with cart.txt committed") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⌘K (Commit…) with nothing changed") {
            try s.user.press("k", .command, in: window)
        } expect: {
            // The line under the title starts with the project, as every notice of a project does.
            _ = try s.notice("Nothing to commit", saying: "shop · No changes on main", in: window)
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "no Commit window", got: "it opened")
        }
        await s.shot("commit-nothing-notice", of: window)

        try await s.prepare("claude edits cart.txt") {
            try s.disk.write("cart\nedited\n", to: "cart.txt", in: repo)
        }

        try await s.step("Press ⌘K (Commit…) again") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.label("main", in: window, inside: dialog)
            try ScenarioCheckFailure.requireEqual(
                try CommitScenario.tick(of: "cart.txt", in: dialog, s: s),
                1,
                "the box of cart.txt"
            )
            // No message yet: Commit waits.
            let commit = try s.ui.button("Commit 1 file", in: window, inside: dialog)
            try s.check(!commit.isEnabled, "Commit off", got: "on")
        }
        await s.shot("commit-with-change", of: window)

        try await s.step("Type the message “Edit the cart”") {
            s.user.type("Edit the cart", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try s.ui.button("Commit 1 file", in: window, inside: dialog)
            try s.check(commit.isEnabled, "Commit on", got: "off")
        }

        try await s.step("Clear the box of cart.txt") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try CommitScenario.fileRow("cart.txt", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(
                try CommitScenario.tick(of: "cart.txt", in: dialog, s: s),
                0,
                "the box of cart.txt"
            )
            let commit = try s.ui.button("Commit", in: window, inside: dialog)
            try s.check(!commit.isEnabled, "Commit off with no file", got: "on")
        }

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
        }
    }
}
#endif
