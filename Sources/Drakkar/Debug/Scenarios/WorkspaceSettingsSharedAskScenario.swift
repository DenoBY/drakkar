#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// An agent asks every machine of a project to keep `.claude/skills/` the same, and the user allows it.
///
/// sundial lives on this Mac and HardBox, a second checkout on this Mac standing in for the server as in
/// `workspace-settings-machines`; `.claude/skills/build/SKILL.md` is only on this Mac. The stand-in claude of a New
/// claude tab asks `save_workspace_settings` to share `.claude/settings.local.json`, which is refused as each machine's
/// own, then `.claude/skills/`, which waits for the user's Allow. Workspace settings show `.claude/skills/` under On
/// every machine with `Waits for you: the agent asks to share it · Allow`, and HardBox has no skill yet. Allow makes
/// the line shared, the warning goes, and the skill reaches HardBox by itself.
enum WorkspaceSettingsSharedAskScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Facts.swift",
            "Sources/DrakkarHost/Tools/HostEngine+SettingsTools.swift",
            "Sources/DrakkarModel/MCP/WorkspaceSettingsMCPTools.swift",
            "Sources/DrakkarModel/MCP/WorkspaceSettingsWords+Shared.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsForm.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceCopyRows.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceFilesPart.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+Commands.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
        ),
        summary:
            "sundial on this Mac and HardBox (a checkout on this Mac standing in): claude asks save_workspace_settings "
            + "to share .claude/settings.local.json, refused as each machine's own, then .claude/skills/, which waits; "
            + "Workspace settings show it under On every machine with Waits for you: the agent asks to share it · "
            + "Allow, HardBox without the skill; Allow shares it and the skill reaches HardBox"
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        let repos = try await makeCheckouts(s: s)
        for repo in [repos.box, repos.mac] { _ = try await s.openProject(repo) }
        let window = try s.ui.projectWindow(of: repos.mac)
        try await s.useWholeScreen(window)
        let pane = try await startClaude(repos, in: window, s: s)
        try await ask(repos, pane: pane, in: window, s: s)
        try await allow(repos, in: window, s: s)
    }

    private static let skill = (path: ".claude/skills/build/SKILL.md", text: "Build it.\n")
    private static let waits = "Waits for you: the agent asks to share it"

    private struct Checkouts {
        let mac: URL
        let box: URL
    }

    /// sundial on this Mac with its skill and its own `settings.local.json`, and on HardBox without them; git ignores
    /// `.claude/`.
    private static func makeCheckouts(s: ScenarioContext) async throws -> Checkouts {
        try await s.prepare("Make sundial and a checkout standing in for it on HardBox") {
            let ignore = [".gitignore": ".claude/\n"]
            let mac = try await s.disk.makeGitRepository("sundial")
            let box = try await s.disk.makeGitRepository("sundial-hardbox")
            for repo in [mac, box] { try await s.disk.commit("Ignore the files", writing: ignore, in: repo) }
            try s.disk.write(skill.text, to: skill.path, in: mac)
            try s.disk.write("{}\n", to: ".claude/settings.local.json", in: mac)
            return Checkouts(mac: mac, box: box)
        }
    }

    /// The two machines as the runner knows them, then New claude tab on this Mac.
    private static func startClaude(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws
        -> PaneModel
    {
        try await s.prepare("Name the checkouts This Mac and HardBox: a server needs Docker") {
            let mac = try s.ui.project(at: repos.mac)
            let box = try s.ui.project(at: repos.box)
            s.app.store.sharedFiles.standIns[SharedFilesRunner.key(of: mac)] = [
                SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: mac),
                SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: box),
            ]
        }
        let project = try s.ui.project(at: repos.mac)
        var started: PaneModel?
        try await s.step("Click New claude tab", within: .seconds(30)) {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            started = pane
        }
        return try s.found(started, "sundial's claude")
    }

    /// claude asks to share `settings.local.json`, refused, then `.claude/skills/`, which waits for Allow.
    private static func ask(_ repos: Checkouts, pane: PaneModel, in window: NSWindow, s: ScenarioContext) async throws {
        let project = try s.ui.project(at: repos.mac)
        let tool = WorkspaceSettingsMCPTools.saveWorkspaceSettings
        try await s.step("claude asks \(tool) to share .claude/settings.local.json", within: .seconds(30)) {
            s.user.type(#"mcp \#(tool) {"shared":[".claude/settings.local.json"]}"# + "\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains(".claude/settings.local.json is each machine's own"),
                "the refusal naming it each machine's own",
                got: s.tail(screen)
            )
            try s.check(project.settings.snapshot().pendingShared.isEmpty, "nothing waiting", got: "a line waits")
        }
        try await s.step("claude asks \(tool) to share .claude/skills/", within: .seconds(30)) {
            s.user.type(#"mcp \#(tool) {"shared":[{"path":".claude/skills/","mode":"sync"}]}"# + "\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains(WorkspaceSettingsWords.sharedSavedNote),
                "“\(WorkspaceSettingsWords.sharedSavedNote)” in the pane",
                got: s.tail(screen)
            )
            let settings = project.settings.snapshot()
            try s.check(
                settings.pendingShared.sync == [".claude/skills"] && !settings.shared.contains(".claude/skills"),
                ".claude/skills waiting, not shared",
                got: "waiting \(settings.pendingShared.rows), shared \(settings.shared.rows)"
            )
        }
        try await s.prepare("Open Workspace settings on both machines, the checkout standing in for HardBox") {
            let box = try s.ui.project(at: repos.box)
            let controller = try s.found(window.windowController as? ProjectWindowController, "the window's controller")
            controller.showWorkspaceSettings(
                for: project,
                machines: [
                    WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: project),
                    WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
                ]
            )
        }
        try await s.step("Look at the files on every machine", within: .seconds(30)) {
        } expect: {
            let shared = try frame(of: "On every machine", in: window, s: s)
            let own = try frame(of: "Only on This Mac", in: window, s: s)
            let skills = try frame(of: ".claude/skills/", in: window, s: s)
            let warning = try frame(of: waits, in: window, s: s)
            try s.check(
                shared.minY > skills.maxY && skills.minY > own.maxY && warning.maxY <= skills.minY + 1,
                ".claude/skills/ under On every machine, the warning under it",
                got: "\(shared), \(skills), \(warning), \(own)"
            )
            _ = try s.ui.accessibleButton("Allow .claude/skills/", in: window)
            try s.check(
                (try? s.disk.read(skill.path, in: repos.box)) == nil,
                "no skill on HardBox yet",
                got: "the skill there"
            )
        }
        await s.shot("asked", of: window)
    }

    /// Allow shares `.claude/skills/`: the warning goes and the skill reaches HardBox.
    private static func allow(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        let project = try s.ui.project(at: repos.mac)
        try await s.step("Click Allow under .claude/skills/", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Allow .claude/skills/", in: window))
        } expect: {
            try s.check(!s.ui.showsText(waits, in: window), "the warning gone", got: "still there")
            let settings = project.settings.snapshot()
            try s.check(
                settings.shared.sync == [".claude/skills"] && settings.pendingShared.isEmpty,
                ".claude/skills shared, nothing waiting",
                got: "shared \(settings.shared.rows), waiting \(settings.pendingShared.rows)"
            )
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(skill.path, in: repos.box),
                skill.text,
                "the skill on HardBox"
            )
            _ = try frame(of: ".claude/skills/", in: window, s: s)
        }
        await s.shot("allowed", of: window)
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the card closed", got: "open")
            try s.check(
                project.settings.snapshot().shared.sync == [".claude/skills"],
                ".claude/skills still shared",
                got: "\(project.settings.snapshot().shared.rows)"
            )
        }
    }

    /// The frame on screen of the first text of `window` that reads `text`.
    private static func frame(of text: String, in window: NSWindow, s: ScenarioContext) throws -> NSRect {
        let frames = AccessibleElement.all(in: window).filter { $0.role == .staticText && $0.name == text }
            .compactMap { $0.object.accessibilityFrame?() }
        return try s.found(frames.first, "“\(text)” on the card")
    }
}
#endif
