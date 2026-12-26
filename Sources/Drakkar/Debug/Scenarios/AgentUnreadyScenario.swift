#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A second agent that can't start yet: too old, signed out, then one that refuses Drakkar's hooks; and what Settings
/// and the menus say of the two agents.
enum AgentUnreadyScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Agents/AgentCheck.swift",
            "Sources/DrakkarModel/Agents/AgentCaution.swift",
            "Sources/DrakkarState/Agents/AgentPrograms.swift",
            "Sources/DrakkarState/Agents/AgentRemedy.swift",
            "Sources/DrakkarUI/Tabs/AgentUnreadyMessage.swift",
            "Sources/DrakkarUI/Tabs/ExitStrip.swift",
            "Sources/DrakkarUI/Tabs/NewAgentTabButton.swift",
            "Sources/DrakkarUI/Components/FooterSplitButton.swift",
            "Sources/DrakkarUI/Sidebar/SidebarLimitsView.swift",
        ),
        summary:
            "An old Codex says so in its tab; Open Claude here starts Claude in its place; Update runs codex update in "
            + "a new tab, then the tab asks to sign in; Sign in… runs codex login, then Codex starts; refused hooks show "
            + "an amber strip, which Restart takes away; Settings › Agents makes Codex the main one and + lists it first",
        otherAgents: [.codex]
    ) { s in
        let codexFolder = s.root.url.appending(path: "codex-stand-in", directoryHint: .isDirectory)
        let repo = try await s.prepare("Make fig, and give its tabs an old Codex") {
            let repo = try await s.disk.makeGitRepository("fig")
            try standIn(in: codexFolder, state: "FAKE_CODEX_VERSION=0.171.2")
            var settings = s.app.store.settings
            settings.agentPaths[.codex] = codexFolder.appending(path: "codex").path(percentEncoded: false)
            await s.app.store.appSettings.save(settings)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.step("Wait for the look at the programs of the launch") {
        } expect: {
            try s.check(s.app.store.agentPrograms.isInstalled(.codex), "Codex found", got: "not looked for yet")
        }

        let replaced = try await openUnready("too old", in: project, window: window, s: s)
        await s.shot("too-old", of: window)
        try await s.step("Click Open Claude here", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Open Claude here", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(replaced.kind, .claude, "what the pane runs")
            try requireScreen(FakeClaude.banner, of: replaced, s: s)
        }

        let codex = try await openUnready("too old", in: project, window: window, s: s)
        try await s.step(
            "Click Update: codex update runs in a new tab, then Codex is looked at again",
            within: .seconds(30)
        ) {
            try s.user.press(try s.ui.button("Update", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.activeTab?.primaryKind, .shell, "the tab in front")
            try ScenarioCheckFailure.requireEqual(codex.statusWord, "not signed in", "the word of Codex's tab")
        }
        await s.shot("update-tab", of: window)
        try await show(codex, in: project, s: s)
        try await s.step("Look at Codex's tab: it asks to sign in") {
        } expect: {
            _ = try s.ui.label("Codex isn't signed in", in: window)
            _ = try s.ui.button("Sign in…", in: window)
        }
        await s.shot("signed-out", of: window)
        try await s.step("Click Sign in…: codex login runs in a new tab, then Codex starts", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Sign in…", in: window))
        } expect: {
            try s.check(codex.launch.unready == nil, "Codex ready", got: codex.statusWord)
            try s.check(codex.launch.caution == nil || codex.command != nil, "Codex started", got: "no command")
        }
        try await show(codex, in: project, s: s)

        let strip = "The flow’s checks are off here"
        try await s.step("Look at Codex's tab: it refused Drakkar's hooks", within: .seconds(30)) {
        } expect: {
            try requireScreen("Fake codex", of: codex, s: s)
            _ = try s.ui.label(strip, in: window)
            _ = try s.ui.label("Codex didn’t accept them.", in: window)
            try s.check(!codex.displayStatus.isFailure, "no failure in its status", got: codex.statusWord)
        }
        await s.shot("hooks-refused", of: window)
        try standIn(in: codexFolder, state: "")
        let refusing = codex.generation
        try await s.step("Click Restart", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Restart", in: window))
        } expect: {
            try s.check(codex.generation > refusing, "another Codex", got: "the same one")
            try requireScreen("Fake codex", of: codex, s: s)
            try s.check(s.ui.labels(strip, in: window).isEmpty, "the strip gone", got: "still there")
            try ScenarioCheckFailure.requireEqual(codex.statusWord, "idle", "its status")
        }
        await s.shot("restarted", of: window)
        try await makeMain(in: window, project: project, s: s)
    }

    private static func makeMain(in window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        var opened: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            opened = try s.ui.settingsWindow()
        }
        let settings = try s.found(opened, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()
        try await s.step("Click Agents in the list", within: .seconds(20)) {
            try s.user.press(try s.ui.accessibleButton("Agents", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Agents", in: settings)
            for text in ["Main agent", "0.180.0 · chosen here"] {
                try s.check(s.ui.showsText(text, in: settings), "“\(text)” on the page", got: "missing")
            }
        }
        await s.shot("settings-agents", of: settings)
        try await s.step("Pick Codex as the main agent") {
            try s.user.press(try s.ui.accessibleButton("Codex", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(s.app.store.settings.mainAgent, .codex, "the main agent")
        }
        try await s.step("Press ⇧⌘W (Close Window) in Settings, then ⌘T") {
            try s.user.press("W", .command, in: settings)
            try s.user.press("t", .command, in: window)
        } expect: {
            let rows = s.ui.menuItems(in: window).map { $0.accessibilityLabel() ?? "" }
            try ScenarioCheckFailure.requireEqual(rows, ["Codex", "Claude", "Shell"], "the menu's rows")
        }
        await s.shot("menu-codex-first", of: window)
        try await s.step("Press Esc, then ⇧⌘N (New workspace with options)") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            try s.user.press("N", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("New workspace", in: window)
            _ = try s.ui.label("Agent", in: window, inside: dialog)
            try s.check(s.ui.labels("Shell", in: window).isEmpty, "only agents to choose from", got: "a shell")
        }
        await s.shot("new-workspace", of: window)
        try await s.step("Press Esc, then close every tab") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            var settings = s.app.store.settings
            settings.askBeforeClosingWorkingAgent = false
            settings.askBeforeClosingRunningPane = false
            await s.app.store.appSettings.save(settings)
            for tab in project.openTabs { project.tabState.requestClose(tab) }
        } expect: {
            _ = try s.ui.label("No tab open", in: window)
            _ = try s.ui.button("New Codex tab", in: window)
        }
        await s.shot("no-tab-open", of: window)
    }

    private static func openUnready(
        _ word: String,
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> PaneModel {
        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Codex", in: window)
        }
        var opened: PaneModel?
        try await s.step("Click Codex", within: .seconds(20)) {
            try s.user.press(try s.ui.menuItem("Codex", in: window))
        } expect: {
            let pane = try s.found(project.activeTab?.agentPane, "its pane")
            try ScenarioCheckFailure.requireEqual(pane.statusWord, word, "the word of its tab")
            _ = try s.ui.label("Codex 0.171.2 is too old", in: window)
            opened = pane
        }
        return try s.found(opened, "Codex's pane")
    }

    private static func show(_ pane: PaneModel, in project: ProjectStore, s: ScenarioContext) async throws {
        try await s.prepare("Show Codex's tab") {
            let tab = try s.found(project.tab(of: pane), "its tab")
            project.tabState.activate(tab)
        }
    }

    private static func requireScreen(_ text: String, of pane: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
    }

    /// Writes a `codex` that runs the stand-in with the variables of `state`: `update` makes it new and signed out,
    /// `login` signs it in and has it refuse Drakkar's hooks.
    private static func standIn(in folder: URL, state: String) throws {
        let fakeClaude = URL(filePath: ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"] ?? "")
        let fake = fakeClaude.deletingLastPathComponent().appending(path: "fake-codex.sh").path(percentEncoded: false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((state + "\n").utf8).write(to: folder.appending(path: "state"))
        let script = """
            #!/bin/sh
            state="$(dirname "$0")/state"
            case "$1 $2" in
            "update ") echo FAKE_CODEX_SIGNED_OUT=1 >"$state"; echo "Updated codex."; exit 0 ;;
            "login ") echo FAKE_CODEX_REFUSES_HOOKS=1 >"$state"; echo "Successfully logged in"; exit 0 ;;
            esac
            set -a; . "$state"; set +a
            exec "\(fake)" "$@"

            """
        let program = folder.appending(path: "codex")
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: program.path(percentEncoded: false)
        )
    }
}
#endif
