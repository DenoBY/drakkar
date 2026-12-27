#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Ask and Scratch with Codex beside Claude, answered by `Scripts/fake-codex.sh`.
enum SecondAgentScenario {
    private static let question = "Who clears the cache?"
    private static let followUp = "And who fills it?"
    private static let prompt = "Sum up the news"
    private static let flowText = "In my flow checks, the rule tests:"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Ask/",
            "Sources/DrakkarUI/Ask/",
            "Sources/DrakkarModel/Codex/Headless/",
            "Sources/DrakkarHost/Codex/Headless/",
            "Sources/DrakkarHost/Codex/CodexRollouts.swift",
            "Sources/DrakkarHost/Agents/Headless/",
            "Sources/DrakkarState/Scratch/",
            "Sources/DrakkarUI/Scratch/ScratchTabStrip.swift",
            "Sources/DrakkarUI/Settings/SettingsScratch.swift",
            "Sources/DrakkarServices/Settings/ScratchModesStep.swift",
        ),
        summary:
            "Ask offers Claude and Codex until the first question; Codex answers, a follow-up resumes its own session and "
            + "Open in terminal goes on with it in the same frame; the list of conversations marks whose each is; Scratch "
            + "opens Codex "
            + "from +, in the permission mode Settings give it, with text typed and not sent; the next launch goes "
            + "on with its session",
        launches: 2,
        otherAgents: [.codex]
    ) { s in
        let run = try await ScratchRun.start(s)
        if s.launch == 1 {
            try await ask(run)
            try await settings(run)
            try await scratch(run)
        } else {
            try await tabIsBack(run)
        }
    }

    // MARK: - Ask

    private static func ask(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let copy = project.main.path
        try await s.step("Press ⇧⌘A: Claude is to answer") {
            try s.user.press("A", .command, in: window)
        } expect: {
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            try s.check(panel.inputHasKeyboard, "the keyboard in the field", got: "elsewhere")
            _ = try agentButton("Claude", in: window, s: s)
        }
        try await s.step("Look under the field: the model Claude goes to by itself") {
        } expect: {
            _ = try modelButton("Opus 5.6", in: window, s: s)
        }
        try await s.step("Click Claude under the field") {
            try s.user.press(try agentButton("Claude", in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Codex", in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 2, "the rows")
        }
        await s.shot("ask-agents", of: window)
        try await s.step("Click Codex") {
            try s.user.press(try s.ui.menuItem("Codex", in: window))
        } expect: {
            _ = try agentButton("Codex", in: window, s: s)
            _ = try modelButton("GPT-7-Nova", in: window, s: s)
        }
        await s.shot("ask-codex-picked", of: window)
        try await send(question, messages: 1, run)
        await s.shot("ask-codex-answered", of: window)
        let first = try s.found(project.ask.openConversation(of: copy), "the conversation")
        try await s.step("Look for the agent's name: it can't be changed now") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(first.agent, .codex, "who answered")
            try s.check((try? agentButton("Codex", in: window, s: s)) == nil, "no name to pick", got: "one")
            try ScenarioCheckFailure.requireEqual(first.model, nil, "the model picked")
        }
        try await s.step("Click the model") {
            try s.user.press(try modelButton("GPT-7-Nova", in: window, s: s))
        } expect: {
            for name in ["Default", "GPT-7-Nova", "GPT-6-Luna"] { _ = try s.ui.menuItem(name, in: window) }
        }
        await s.shot("ask-models", of: window)
        try await s.step("Click GPT-6-Luna: it answers from the next question on") {
            try s.user.press(try s.ui.menuItem("GPT-6-Luna", in: window))
        } expect: {
            _ = try modelButton("GPT-6-Luna", in: window, s: s)
            let open = try s.found(project.ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.model, "gpt-6-luna", "the model picked")
        }
        try await send(followUp, messages: 2, run)
        try await s.step("Look at the conversation: the same session") {
        } expect: {
            let open = try s.found(project.ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.sessionID, first.sessionID, "its session")
            try ScenarioCheckFailure.requireEqual(project.ask.conversations.count, 1, "the conversations")
        }
        try await openMenu(run)
        try await s.step("Look at the list: Codex's mark") {
        } expect: {
            let row = try s.ui.menuItem(question, in: window)
            let marked = UIProbe.subtree(row).compactMap { $0 as? TextLabel }.contains {
                $0.stringValue == AgentKind.codex.mark
            }
            try s.check(marked, "Codex's mark in the row", got: "none")
        }
        await s.shot("ask-list", of: window)
        try await s.prepare("Codex keeps the frame of the question with its session, as the real one") {
            let folder = s.root.url.appending(path: "home/.codex/sessions/2026/12/26", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let settings = #"{"type":"turn_context","payload":{"active_permission_profile":{"id":"drakkar"}}}"#
            let file = folder.appending(path: "rollout-2026-12-26T10-00-00-\(first.sessionID).jsonl")
            try Data((settings + "\n").utf8).write(to: file)
        }
        try await s.step("Click Open in terminal", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Open in terminal", in: window))
        } expect: {
            let pane = try s.found(project.activeTab?.agentPane, "the agent's tab")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "its agent")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(first.sessionID), "the same session in its window", got: s.tail(screen))
        }
        await s.shot("ask-in-terminal", of: window)
        let records = LaunchEnvironment.scenarioFolder(root: s.root.url).url
            .appending(path: "codex/tabs", directoryHint: .isDirectory)
        try await s.step("Look at its server's options: the frame of the question, and leave to ask") {
        } expect: {
            let names =
                (try? FileManager.default.contentsOfDirectory(atPath: records.path(percentEncoded: false))) ?? []
            let file = try s.found(names.first { $0.hasSuffix(".options") }, "its options", got: "\(names)")
            let options = try String(contentsOf: records.appending(path: file), encoding: .utf8)
            for word in [
                "permissions={drakkar={", "\"\(PathKey.real(copy))\"=\"read\"", #"approval_policy="on-request""#,
                "network={enabled=false}",
            ] { try s.check(options.contains(word), word, got: options) }
            try s.check(!options.contains(#"="write""#), "nothing to write", got: options)
        }
    }

    private static func agentButton(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
        let button = UIProbe.subtree(panel).compactMap { $0 as? ChromeButton }.first {
            $0.title.hasSuffix(" \(name)") && !$0.isHiddenOrHasHiddenAncestor
        }
        return try s.found(button, "\(name) to pick under the field")
    }

    private static func modelButton(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
        let button = UIProbe.subtree(panel).compactMap { $0 as? ChromeButton }.first {
            $0.title == name && !$0.isHiddenOrHasHiddenAncestor
        }
        return try s.found(button, "the model \(name) under the field")
    }

    private static func send(_ text: String, messages: Int, _ run: ScratchRun) async throws {
        let (s, window, ask) = (run.s, run.window, run.project.ask)
        let copy = run.project.main.path
        try await s.step("Type “\(text)” and press ↵", within: .seconds(20)) {
            s.user.type(text + "\n", in: window)
        } expect: {
            let open = try s.found(ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.messages.count, messages, "its messages")
            try ScenarioCheckFailure.requireEqual(ask.answerState(of: open.sessionID), .done, "the answer")
            try ScenarioCheckFailure.requireEqual(open.messages.last?.answer, "Fake codex: \(text)", "its words")
        }
    }

    private static func openMenu(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Click the conversation's title") {
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            let title = UIProbe.subtree(panel).compactMap { $0 as? AskTitleButton }.first
            try s.user.press(try s.found(title, "the panel's title"))
        } expect: {
            _ = try s.ui.menuItem("Open in terminal", in: window)
        }
    }

    // MARK: - Settings

    private static func settings(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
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
            let hint =
                "Opens with ⌘N, in a new tab, Ask and Scratch; you can pick another one there. "
                + "Tasks from the Inbox start it too. Automations and conversations you have keep their agent."
            try s.check(s.ui.showsText(hint, in: settings), "“\(hint)”", got: "missing")
        }
        await s.shot("settings-agents", of: settings)
        try await s.step("Click Scratch in the list") {
            try s.user.press(try s.ui.accessibleButton("Scratch", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Scratch", in: settings)
            for text in ["PERMISSION MODE", "Claude", "Codex", "Asks before edits and commands."] {
                try s.check(s.ui.showsText(text, in: settings), "“\(text)” on the page", got: "missing")
            }
        }
        await s.shot("settings-scratch", of: settings)
        try await s.prepare("Codex gets Ask outside folder, Claude keeps Manual") {
            var changed = s.app.store.settings
            changed.scratch[permissionModeOf: .codex] = CodexPermissionMode.askOutsideFolder.id
            await s.app.store.appSettings.save(changed)
        }
        await s.shot("settings-scratch-codex", of: settings)
        try await s.step("Press ⇧⌘W (Close Window) in Settings") {
            try s.user.press("W", .command, in: settings)
        } expect: {
            try s.check(!settings.isVisible, "Settings closed", got: "open")
        }
    }

    // MARK: - Scratch

    private static func scratch(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.step("Press ⌘J: the main agent, Claude") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            _ = try run.agent()
        }
        let claude = try run.agent()
        try await s.prepare("Its claude rests: the stand-in sends no hooks") { run.send(.sessionStart, from: claude) }
        try await s.step("Press ⌘T: Claude, Codex and Shell") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Codex", in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 3, "the rows")
        }
        await s.shot("scratch-plus", of: window)
        try await s.step("Press 2: Codex in the Scratch folder", within: .seconds(30)) {
            s.user.pressInFocus("2", [], in: window)
        } expect: {
            let pane = try codex(run)
            try s.requireTyping(into: pane, in: window)
            try ScenarioCheckFailure.requireEqual(pane.directory, run.scratch.folderFromSettings, "its folder")
            try s.check(pane.sessionID != nil, "its session", got: "none")
        }
        let words = s.root.url.appending(path: "codex-arguments")
        try await s.step("Look at the rights its server got") {
            s.user.type("args \(PathKey.plain(words))\n", in: window)
        } expect: {
            let arguments = try String(contentsOf: words, encoding: .utf8)
            for option in [#"sandbox_mode="workspace-write""#, #"approval_policy="on-request""#] {
                try s.check(arguments.contains(option), option, got: arguments)
            }
        }
        await s.shot("scratch-codex", of: window)

        try await s.prepare("Codex is the main agent") { await makeMain(.codex, s) }
        try await s.step(
            "Ask Scratch from Flows: a new Codex with the text in its prompt, not sent",
            within: .seconds(30)
        ) {
            run.scratch.ask(flowText)
        } expect: {
            let pane = try codex(run)
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("› " + flowText), "“\(flowText)” in the prompt", got: s.tail(screen))
            try s.check(!screen.contains("Fake codex: " + flowText), "nothing sent", got: s.tail(screen))
        }
        await s.shot("scratch-from-flows", of: window)
        try await history(run)
        try await s.prepare("Claude is the main agent again") { await makeMain(.claude, s) }
        try await s.quitForNextLaunch(from: run.window)
    }

    private static func history(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let last = run.scratch.activeTab
        try await s.step("Press ⇧⌘[: the first Codex") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.check(run.scratch.activeTab !== last, "another tab in front", got: "the same")
            try s.requireTyping(into: try codex(run), in: window)
        }
        try await s.step("Ask it something") {
            s.user.type(prompt + "\n", in: window)
        } expect: {
            let pane = try codex(run)
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Fake codex: " + prompt), "its answer", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(pane.displayStatus, .done, "its status")
        }
        let session = try s.found(run.scratch.activeTab?.session, "its session")
        try await s.step("Press ⌘W") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.count, 2, "the tabs")
        }
        try await s.step("Click the earlier sessions") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(prompt, in: window)
        }
        await s.shot("scratch-history", of: window)
        try await s.step("Click it: Codex goes on with it in a new tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(prompt, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try codex(run).sessionID, session, "its session")
        }
    }

    private static func makeMain(_ agent: AgentKind, _ s: ScenarioContext) async {
        var changed = s.app.store.settings
        changed.chosenMainAgent = agent
        await s.app.store.appSettings.save(changed)
    }

    private static func tabIsBack(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let session = try s.found(run.scratch.activeTab?.session, "the session of the tab in front")
        try await s.step("Press ⌘J: Codex goes on with its session", within: .seconds(30)) {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            let pane = try codex(run)
            try ScenarioCheckFailure.requireEqual(pane.sessionID, session, "its session")
            try ScenarioCheckFailure.requireEqual(
                run.scratch.tabs.map(\.agent),
                [.claude, .codex, .codex],
                "the agents of the tabs"
            )
        }
        let pane = try codex(run)
        try await s.step("Look at its rights: those of the settings, whatever the session had") {
            s.user.type("rights\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Rights: workspaceWrite, on-request"), "its rights", got: s.tail(screen))
        }
        await s.shot("scratch-next-launch", of: window)
    }

    private static func codex(_ run: ScratchRun) throws -> PaneModel {
        let pane = try run.s.found(run.scratch.activeTab?.pane, "the tab in front")
        try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "its agent")
        let screen = try run.s.ui.screen(of: pane)
        try run.s.check(screen.contains("Fake codex"), "“Fake codex” in its terminal", got: run.s.tail(screen))
        return pane
    }
}
#endif
