import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A merge stopped on a conflict: `main · merging` in the title bar, the yellow bar in the Git log with Continue grey while the conflict
/// stays; Abort merge asks and puts main back; a second merge resolved and staged goes on with Continue.
///
/// Drakkar starts no merge that conflicts (Merge and Update project stop before), so git starts it.
enum MergeInProgressScenario {
    static let file = "README.md"
    static let conflicted = "Merge of topic in progress · 1 file with conflicts"
    static let resolved = "Merge of topic in progress · conflicts resolved"
    static let staged = "Merge of topic in progress"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
            "Sources/DrakkarUI/Git/SearchBox.swift",
            "Sources/DrakkarUI/Window/GitLogSlot.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarState/Git/GitScreenServices.swift",
            "Sources/DrakkarState/Project/ProjectStore+GitOperation.swift",
        ),
        summary: "A merge stopped on a conflict: main · merging, the bar, Abort merge; then resolved and Continue"
    ) { s in
        let repo = try await s.prepare("Make shop with branches main and topic that change one line apart") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Topic title", writing: [file: "# shop from topic\n"], in: repo)
            try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main title", writing: [file: "# shop from main\n"], in: repo)
            return repo
        }
        let before = try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            let head = try await s.disk.hash(in: repo)
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
            return head
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Look at the branch in the title bar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.titleBranch(in: window).text,
                "main · merging",
                "the title bar"
            )
        }

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            try requireBar(conflicted, continueEnabled: false, in: window, s: s)
        }
        await s.shot("merge-bar", of: window)

        try await s.step("Click Abort merge") {
            let bar = try s.ui.requireOperationBar(conflicted, in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: bar))
        } expect: {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            _ = try s.ui.label("main goes back to where it was before the merge.", in: window, inside: dialog)
        }
        await s.shot("abort-question", of: window)

        try await s.step("Confirm Abort merge") {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Abort the merge?", in: window) == nil, "the question closed", got: "still open")
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), before, "HEAD")
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
        }

        try await s.prepare("Start git merge topic again; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        try await s.step("Look at the bar of the second merge") {
        } expect: {
            try requireBar(conflicted, continueEnabled: false, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.titleBranch(in: window).text,
                "main · merging",
                "the title bar"
            )
        }

        try await s.prepare("Write \(file) without conflict markers, as an editor saves it") {
            try s.disk.write("# shop from main and topic\n", to: file, in: repo)
        }
        try await s.step("Look at the bar once the markers are gone") {
        } expect: {
            try requireBar(resolved, continueEnabled: true, in: window, s: s)
        }

        try await s.prepare("git add \(file)") {
            _ = try await s.disk.git(["add", "--", file], in: repo)
        }
        try await s.step("Look at the bar once the file is staged") {
        } expect: {
            try requireBar(staged, continueEnabled: true, in: window, s: s)
        }
        await s.shot("merge-resolved", of: window)

        try await s.step("Click Continue") {
            let bar = try s.ui.requireOperationBar(staged, in: window)
            try s.user.press(try s.ui.button("Continue", in: window, inside: bar))
        } expect: {
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let parents = try await s.disk.parents(in: repo)
            let topic = try await s.disk.hash(of: "topic", in: repo)
            try s.check(
                parents == [before, topic],
                "a merge commit of main \(before.prefix(7)) and topic \(topic.prefix(7))",
                got: "HEAD with parents \(parents.map { String($0.prefix(7)) })"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(file, in: repo),
                "# shop from main and topic\n",
                "the merged \(file)"
            )
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
        }
        await s.shot("merged", of: window)
    }

    /// Fails unless the bar reads `text`, its Abort merge enabled and Continue as `continueEnabled`.
    static func requireBar(_ text: String, continueEnabled: Bool, in window: NSWindow, s: ScenarioContext) throws {
        let bar = try s.ui.requireOperationBar(text, in: window)
        let abort = try s.ui.button("Abort merge", in: window, inside: bar)
        try s.check(abort.isEnabled, "Abort merge enabled", got: "disabled")
        let proceed = try s.ui.button("Continue", in: window, inside: bar)
        try s.check(
            proceed.isEnabled == continueEnabled,
            continueEnabled ? "Continue enabled" : "Continue grey while the conflict stays",
            got: proceed.isEnabled ? "enabled" : "grey"
        )
    }
}
