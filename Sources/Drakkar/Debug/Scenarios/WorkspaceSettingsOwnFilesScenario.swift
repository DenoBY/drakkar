#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings of a project on two machines: the order of the files, a line inside another's folder, and what
/// each machine keeps its own.
///
/// sundial lives on this Mac and HardBox, a second checkout on this Mac standing in for the server. Its `.claude/` holds
/// only `settings.local.json` on both and `worktrees/` on this Mac. On every machine, folders come first, then files,
/// each by name with the dotted first: `.ai/`, `prompts/` with `review.md` a step in under it, `notes.md`. Only on This
/// Mac: `.claude/` with `settings.local.json` under it, then `docs/`, `.env`, `.env.testing`; under `.claude/` `Nothing to
/// share yet: settings.local.json and worktrees/ stay on each machine.` A right click on `.claude/` shows Share with
/// all machines… grey with `nothing to share`, one on `settings.local.json` Share with all machines grey with `each
/// machine's own`, each with why on hover, as the name of `settings.local.json` has.
enum WorkspaceSettingsOwnFilesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceFilesPart.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceCopyRows.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsForm.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Parts.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Copies.swift",
            "Sources/DrakkarModel/Worktrees/AgentSettingsFolder.swift",
            "Sources/DrakkarModel/Claude/ClaudeAgent.swift",
        ),
        summary:
            "sundial on this Mac and HardBox (a checkout on this Mac standing in), .claude/ holding only each "
            + "machine's own: the files show folders first, then files, by name with the dotted first, review.md a "
            + "step in under prompts/ and settings.local.json under .claude/; under .claude/ Nothing to share yet; "
            + "Share with all machines… of .claude/ grey with nothing to share, Share with all machines of "
            + "settings.local.json grey with each machine's own, each saying why on hover"
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        let repos = try await makeCheckouts(s: s)
        for repo in [repos.box, repos.mac] { _ = try await s.openProject(repo) }
        let window = try s.ui.projectWindow(of: repos.mac)
        try await s.useWholeScreen(window)
        try await open(repos, in: window, s: s)
        try await lookAtFiles(in: window, s: s)
        try await claudeMenu(in: window, s: s)
        try await localMenu(in: window, s: s)
    }

    private static let local = ".claude/settings.local.json"
    private static let nothingToShare = "Nothing to share yet: settings.local.json and worktrees/ stay on each machine."
    private static let localHint =
        "settings.local.json is Claude Code's own on each machine: its permissions and paths."

    /// sundial's checkouts: this Mac's, and the one standing in for HardBox.
    private struct Checkouts {
        let mac: URL
        let box: URL
    }

    /// sundial on both machines, git ignoring what the files list: `.claude/` holds `settings.local.json` on both and
    /// an agent's copy in `worktrees/` on this Mac.
    private static func makeCheckouts(s: ScenarioContext) async throws -> Checkouts {
        try await s.prepare("Make sundial and a checkout standing in for it on HardBox") {
            let ignore = [".gitignore": ".env\n.env.testing\nnotes.md\ndocs/\nprompts/\n.ai/\n.claude/\n"]
            let mac = try await s.disk.makeGitRepository("sundial")
            let box = try await s.disk.makeGitRepository("sundial-hardbox")
            for repo in [mac, box] {
                try await s.disk.commit("Ignore the files", writing: ignore, in: repo)
                try s.disk.write("{}\n", to: local, in: repo)
            }
            try s.disk.write("gitdir: /elsewhere\n", to: ".claude/worktrees/agent-a1b2c3d/.git", in: mac)
            for (path, text) in [
                ("docs/guide.md", "guide\n"), (".env", "MAC=1\n"), (".env.testing", "TEST=1\n"),
                ("notes.md", "notes\n"), ("prompts/review.md", "Review it.\n"), (".ai/rules.md", "Rules.\n"),
            ] {
                try s.disk.write(text, to: path, in: mac)
            }
            return Checkouts(mac: mac, box: box)
        }
    }

    /// Keeps `.ai/`, `prompts/`, `prompts/review.md` and `notes.md` on every machine, `docs/`, `.env.testing` and
    /// `.env` this Mac's own, and opens Workspace settings on both machines.
    private static func open(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("Share .ai/, prompts/ and notes.md, open Workspace settings: a server needs Docker") {
            let mac = try s.ui.project(at: repos.mac)
            let box = try s.ui.project(at: repos.box)
            for place in [mac, box] {
                let shown = place.settings.snapshot()
                place.settings.saveWorkspaceSettings(
                    setup: nil,
                    teardown: nil,
                    copy: [local, ".env.testing", "docs/", ".env"],
                    shown: shown
                )
                place.settings.saveSharedCopyList(
                    SharedCopyList(copy: ["prompts/review.md"], sync: ["notes.md", "prompts", ".ai"])
                )
            }
            let controller = try s.found(
                window.windowController as? ProjectWindowController,
                "the window's controller"
            )
            controller.showWorkspaceSettings(
                for: mac,
                machines: [
                    WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                    WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
                ]
            )
        }
    }

    /// The files in order, a line inside another's folder a step in under it by its short name, and the line under
    /// `.claude/`.
    private static func lookAtFiles(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at the files", within: .seconds(30)) {
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(nothingToShare, in: window, s: s)
            let order = [
                "On every machine", ".ai/", "prompts/", "review.md", "notes.md", "Only on This Mac", ".claude/",
                "settings.local.json", "docs/", ".env", ".env.testing", nothingToShare,
            ]
            let frames = try order.map { try frame(of: $0, in: window, s: s) }
            // Top to bottom, the note under `.claude/` before the line nested under it.
            let shown = [0, 1, 2, 3, 4, 5, 6, 11, 7, 8, 9, 10].map { frames[$0] }
            try s.check(
                zip(shown, shown.dropFirst()).allSatisfy { $0.midY > $1.midY },
                "the files top to bottom: "
                    + [0, 1, 2, 3, 4, 5, 6, 11, 7, 8, 9, 10].map { order[$0] }
                    .joined(separator: ", "),
                got: zip(order, frames).map { "\($0) \(Int($1.midY))" }.joined(separator: " | ")
            )
            let step = WorkspaceSettingsMetrics.treeIndent
            for (inner, outer) in [(3, 2), (7, 6)] {
                try s.check(
                    abs(frames[inner].minX - frames[outer].minX - step) < 2,
                    "\(order[inner]) a step of \(step) in under \(order[outer])",
                    got: "\(frames[inner].minX - frames[outer].minX)"
                )
            }
            let review = try element("review.md", in: window, s: s)
            // Shared, it says next where it is the same.
            try s.check(
                review.help?.hasPrefix("prompts/review.md") == true,
                "the tooltip of review.md naming prompts/review.md",
                got: review.help ?? "none"
            )
            let settings = try element("settings.local.json", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(settings.help, localHint, "the tooltip of settings.local.json")
            for title in [".claude/", local] { _ = try area(title, in: window, s: s) }
        }
        await s.shot("own-files", of: window)
    }

    /// A right click on `.claude/`: Share with all machines… grey, `nothing to share` at its right, why on hover.
    private static func claudeMenu(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click .claude/") {
            try s.user.showMenu(of: try area(".claude/", in: window, s: s))
        } expect: {
            try requireGrey(
                "Share with all machines…",
                note: "nothing to share",
                hint: nothingToShare,
                in: window,
                s: s
            )
        }
        await s.shot("claude-menu", of: window)
        try await closeMenu(in: window, s: s)
    }

    /// A right click on `settings.local.json`: Share with all machines grey, `each machine's own` at its right.
    private static func localMenu(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click settings.local.json") {
            try s.user.showMenu(of: try area(local, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Send to HardBox", in: window)
            try requireGrey("Share with all machines", note: "each machine's own", hint: localHint, in: window, s: s)
        }
        await s.shot("local-menu", of: window)
        try await closeMenu(in: window, s: s)
    }

    /// Fails unless the open menu has `title` grey, `note` at its right and `hint` on hover.
    private static func requireGrey(
        _ title: String,
        note: String,
        hint: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let item = try s.ui.menuItem(title, in: window)
        try s.check(!item.isAccessibilityEnabled(), "\(title) grey", got: "enabled")
        let texts = UIProbe.subtree(item).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(texts.contains(note), "“\(note)” at its right", got: texts.joined(separator: " | "))
        for label in UIProbe.subtree(item).compactMap({ $0 as? NSTextField }) {
            try s.check(
                label.fittingSize.width <= label.frame.width + 0.5,
                "“\(label.stringValue)” shown whole",
                got: "\(label.fittingSize.width) wide in \(label.frame.width)"
            )
        }
        try ScenarioCheckFailure.requireEqual(item.toolTip, hint, "the tooltip of \(title)")
    }

    private static func closeMenu(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!s.ui.views(in: window).contains { $0 is PopupMenu }, "the menu closed", got: "still open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "the card still open", got: "closed")
        }
    }

    /// The area of the right click of the line `title`.
    private static func area(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let area = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == title }
        return try s.found(area, "the row of \(title)")
    }

    /// The first text of `window` that reads `text`, with its tooltip.
    private static func element(
        _ text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws -> (frame: NSRect, help: String?) {
        let found = AccessibleElement.all(in: window).first { $0.role == .staticText && $0.name == text }
        let element = try s.found(found, "“\(text)” on the card")
        let frame = try s.found(element.object.accessibilityFrame?(), "where “\(text)” is")
        return (frame, element.object.accessibilityHelp?() ?? nil)
    }

    /// The frame on screen of the first text of `window` that reads `text`.
    private static func frame(of text: String, in window: NSWindow, s: ScenarioContext) throws -> NSRect {
        try element(text, in: window, s: s).frame
    }
}
#endif
