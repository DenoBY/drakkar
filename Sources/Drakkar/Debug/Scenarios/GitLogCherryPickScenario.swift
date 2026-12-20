#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Cherry-pick in a commit's right-click menu of the Git log: a commit of `topic` lands on main as a new one with
/// View commits; the same changes again are nothing to cherry-pick; a commit that clashes with main stops as a
/// cherry-pick in the main checkout, the bar reading Cherry-picking <hash> with Abort cherry-pick, and Cherry-pick
/// turns off with `cherry-picking` until it ends.
enum GitLogCherryPickScenario {
    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitFeature+Integration.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogPanelState.swift",
            "Sources/DrakkarUI/Git/GitCommitDetails.swift",
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarState/Git/CommitCherryPick.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Integrate.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Operation.swift",
        ).adding(Scenarios.notices, Scenarios.hostGit),
        summary:
            "Git log › Cherry-pick: a topic commit lands on main with its notice, again is nothing to cherry-pick, a "
            + "clashing one stops as a cherry-pick with its bar, and Cherry-pick is off while it waits"
    ) { s in
        let (repo, pick, clash) = try await s.prepare(
            "Make shop: topic's Receipt font adds a file, its Clash changes README.md, which main changes too"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Receipt font", writing: ["font.txt": "Geist\n"], in: repo)
            let pick = try await s.disk.hash(in: repo)
            try await s.disk.commit("Clash", writing: ["README.md": "# clash\n"], in: repo)
            let clash = try await s.disk.hash(in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main work", writing: ["README.md": "# main\n"], in: repo)
            return (repo, pick, clash)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
        }
        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            _ = try s.ui.drawnRow("Receipt font", inListLabeled: "Commits", in: window)
        }

        try await pickFromMenu("Receipt font", window: window, s: s)
        try await s.step("Click Cherry-pick") {
            try s.user.press(try s.ui.menuItem("Cherry-pick", in: window))
        } expect: {
            let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
            try ScenarioCheckFailure.requireEqual(subject, "Receipt font", "main's last commit")
            let notice = try s.notice("Cherry-picked \(pick.prefix(7)) into main", saying: "shop · 1 file", in: window)
            _ = try s.ui.button("View commits", in: window, inside: notice)
        }
        await s.shot("picked", of: window)

        try await pickFromMenu(pick: pick, window: window, s: s)
        try await s.step("Click Cherry-pick") {
            try s.user.press(try s.ui.menuItem("Cherry-pick", in: window))
        } expect: {
            _ = try s.notice("Nothing to cherry-pick", saying: "shop · main already has these changes", in: window)
        }

        try await pickFromMenu("Clash", window: window, s: s)
        try await s.step("Click Cherry-pick") {
            try s.user.press(try s.ui.menuItem("Cherry-pick", in: window))
        } expect: {
            let stop = try s.found(project.gitState.inProgress, "a cherry-pick stopped in the main checkout")
            try ScenarioCheckFailure.requireEqual(stop.kind, .cherryPick, "the stop")
            _ = try s.notice(
                "Cherry-pick stopped on conflicts",
                saying: "shop · Cherry-picking \(clash.prefix(7)) · 1 file with conflicts",
                in: window
            )
            _ = try s.ui.button("Abort cherry-pick", in: window)
        }
        await s.shot("stopped", of: window)

        try await pickFromMenu("Clash", enabled: false, window: window, s: s)
        await s.shot("cherry-pick-off", of: window)
    }

    /// Right-clicks the commit `subject` in the log; its menu has Cherry-pick, on or off with `cherry-picking`.
    private static func pickFromMenu(
        _ subject: String? = nil,
        pick: String? = nil,
        enabled: Bool = true,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        // The topic commit's subject is main's newest too once it is picked: the older row is topic's.
        let name = subject ?? "Receipt font"
        try await s.step("Right-click the commit “\(name)”\(pick == nil ? "" : " of topic")") {
            try s.user.rightClick(at: try rowPoint(name, last: pick != nil, in: window, s: s), in: window)
        } expect: {
            let item = try s.ui.menuItem("Cherry-pick", in: window)
            let on = item.isAccessibilityEnabled()
            try s.check(on == enabled, "Cherry-pick \(enabled ? "on" : "off")", got: on ? "on" : "off")
            guard !enabled else { return }
            let notes = UIProbe.subtree(item).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                notes.contains("cherry-picking"),
                "the note cherry-picking",
                got: notes.joined(separator: " | ")
            )
        }
        guard !enabled else { return }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.views(in: window).allSatisfy { !($0 is PopupMenu) }, "the menu closed", got: "open")
        }
    }

    /// The middle of the log's row `name`, its last one with that name when `last`, in the window's coordinates.
    private static func rowPoint(_ name: String, last: Bool, in window: NSWindow, s: ScenarioContext) throws -> NSPoint
    {
        let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
        let matching = rows.filter { $0.name == name }
        let row = try s.found(last ? matching.last : matching.first, "the commit \(name)")
        let element = try s.found(row.object as? NSAccessibilityElement, "the row's element")
        let list = try s.found(element.accessibilityParent() as? NSView, "the list drawing the row")
        let frame = element.accessibilityFrameInParentSpace()
        return list.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
    }
}
#endif
