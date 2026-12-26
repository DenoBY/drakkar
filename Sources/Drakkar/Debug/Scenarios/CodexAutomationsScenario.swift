#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// An automation of Codex on this Mac, run by the real background program with `Scripts/fake-codex.sh`.
enum CodexAutomationsScenario {
    private static let title = "Restart the importer?"
    static let prompt = """
        Look at the importer.
        try git log -1
        try npm install left
        mcp inbox_ask {"title": "\(title)", "context": "It hangs.", "options": [{"label": "Restart", "outcome": "I restart it"}, {"label": "Leave it", "outcome": "Nothing changes"}]}
        """

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Claude/Headless/ClaudeModelsQuestion.swift",
            "Sources/DrakkarModel/Codex/CodexContinuation.swift",
            "Sources/DrakkarModel/Codex/Headless/",
            "Sources/DrakkarHost/Codex/Headless/",
            "Sources/DrakkarHost/Automations/AutomationRunSteps.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationGeneral.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationTools.swift",
            "Sources/DrakkarState/Automations/InboxPanes.swift",
            "Sources/Drakkar/Codex/",
        ),
        summary:
            "A new automation takes the main agent, Codex; another agent takes the model to Default and says so; Tools "
            + "shows Network for Codex and greys what only Claude has; a run keeps to the commands turned on and asks "
            + "in the Inbox; the answer goes on with its session; Continue in terminal opens a Codex tab in the run's "
            + "frame, even after the automation went to Claude",
        otherAgents: [.codex]
    ) { s in
        let run = try await InboxRun.start(s)
        try await s.prepare("Codex is the main agent, and the background program finds its stand-in") {
            var settings = s.app.store.settings
            settings.chosenMainAgent = .codex
            settings.agentPaths[.codex] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CODEX"]
            await s.app.store.appSettings.save(settings)
            await s.app.store.agentPrograms.refresh(.start)
        }
        let settings = try await openPage(run)
        let slug = try await add(run, settings: settings)
        try await switchAgents(run, settings: settings, slug: slug)
        try await tools(run, settings: settings, slug: slug)
        let item = try await runs(run, slug: slug)
        try await continueInTerminal(run, item: item, slug: slug)
        try await answer(run, item: item)
    }

    private static func automation(_ run: InboxRun, _ slug: String) throws(ScenarioCheckFailure) -> Automation {
        try run.s.found(run.s.app.store.automations.entry(slug: slug)?.automation, "the automation")
    }

    // MARK: - The form

    private static func openPage(_ run: InboxRun) async throws -> NSWindow {
        let s = run.s
        s.ui.exposeSwiftUIAccessibility()
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: run.window)
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Agents: the main agent's hint names the Inbox") {
            try s.user.press(try s.ui.accessibleButton("Agents", in: settings))
        } expect: {
            try s.check(
                s.ui.showsText(
                    "Opens with ⌘N, in a new tab, Ask and Scratch; you can pick another one there. Tasks from the "
                        + "Inbox start it too. Automations and conversations you have keep their agent.",
                    in: settings
                ),
                "the hint",
                got: "another"
            )
        }
        await s.shot("agents-hint", of: settings)
        try await s.step("Click Automations") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Add", in: settings)
        }
        return settings
    }

    private static func add(_ run: InboxRun, settings: NSWindow) async throws -> String {
        let s = run.s
        var slug = ""
        try await s.step("Click Add: the new automation is Codex's, with its default model") {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            let entry = try s.found(s.app.store.automations.entries.first, "its row")
            slug = entry.slug
            try ScenarioCheckFailure.requireEqual(entry.automation?.agent, .codex, "its agent")
            try ScenarioCheckFailure.requireEqual(entry.automation?.model, nil, "its model")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleButton("Agent", in: settings).value,
                "Codex",
                "the field Agent"
            )
        }
        await s.shot("general-codex", of: settings)
        return slug
    }

    private static func pick(_ choice: String, of field: String, _ run: InboxRun, settings: NSWindow) async throws {
        let s = run.s
        try await s.step("Click \(field)") {
            try s.user.press(try s.ui.accessibleButton(field, in: settings))
        } expect: {
            _ = try AutomationsSettingsScenario.option(choice, of: field, in: settings, s: s)
        }
        await s.shot("list-\(field.lowercased())-\(choice.lowercased())", of: settings)
        try await s.step("Choose \(choice)") {
            try s.user.press(try AutomationsSettingsScenario.option(choice, of: field, in: settings, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleButton(field, in: settings).value,
                choice,
                "the field \(field)"
            )
        }
    }

    private static func switchAgents(_ run: InboxRun, settings: NSWindow, slug: String) async throws {
        let s = run.s
        let lost = "Model set to Default: Sonnet 5.6 is not a model of Codex."
        try await pick("Claude", of: "Agent", run, settings: settings)
        try await pick("Sonnet 5.6", of: "Model", run, settings: settings)
        try await pick("Codex", of: "Agent", run, settings: settings)
        try await s.step("Look under Agent: the model went to Default, and the line says so") {
        } expect: {
            try s.check(s.ui.showsText(lost, in: settings), "the line", got: "none")
            let automation = try automation(run, slug)
            try ScenarioCheckFailure.requireEqual(automation.agent, .codex, "the agent in the file")
            try ScenarioCheckFailure.requireEqual(automation.model, nil, "the model in the file")
        }
        await s.shot("general-model-lost", of: settings)
        try await pick("GPT-7-Nova", of: "Model", run, settings: settings)
        try await s.step("Look under Agent: the line went with the choice, a model only Codex told of") {
        } expect: {
            try s.check(!s.ui.showsText(lost, in: settings), "no line", got: "one")
            let model = try automation(run, slug).model
            try ScenarioCheckFailure.requireEqual(model, "gpt-7-nova", "the model in the file")
        }
    }

    private static func tools(_ run: InboxRun, settings: NSWindow, slug: String) async throws {
        let s = run.s
        try await s.prepare("Web fetch was on for Claude, and one command is") {
            guard case .saved = await save(run, slug, { $0.tools = ["bash(git log)", "web-fetch"] }) else {
                throw ScenarioCheckFailure(expected: "the tools saved", actual: "refused")
            }
        }
        try await s.step("Click Tools: Network is there and off, Web fetch is greyed with why") {
            try s.user.press(
                try s.found(
                    s.ui.accessibleElements(in: settings).first { $0.role == .button && $0.name.hasPrefix("Tools") },
                    "the section Tools",
                    got: s.ui.buttonSummary(in: settings)
                )
            )
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try element("Network", settings, s).value,
                "off",
                "Network"
            )
            for text in [
                "Web fetch, Not in Codex · was on for Claude",
                "Off: curl, git fetch and the like fail. Connections work either way.",
                "Read-only commands like ls, cat and grep also run, only inside this automation’s folders and its project.",
            ] { try s.check(s.ui.showsText(text, in: settings), text, got: "not there") }
        }
        await s.shot("tools-codex", of: settings)
        try await s.step("Click Network: on, and it says what that means") {
            try s.user.press(try element("Network", settings, s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try automation(run, slug).tools,
                ["bash(git log)", "web-fetch", "network"],
                "the tools in the file"
            )
            try s.check(
                s.ui.showsText(
                    "Commands can send what they read anywhere. Turn it on only for automations you trust.",
                    in: settings
                ),
                "what it means",
                got: "not there"
            )
        }
        await s.shot("tools-codex-network", of: settings)
        try await s.prepare("Settings closes") { settings.close() }
    }

    private static func element(_ name: String, _ window: NSWindow, _ s: ScenarioContext) throws(ScenarioCheckFailure)
        -> AccessibleElement
    {
        try s.found(
            s.ui.accessibleElements(in: window).first { $0.name == name },
            name,
            got: s.ui.buttonSummary(in: window)
        )
    }

    private enum Saved { case saved, refused }

    private static func save(_ run: InboxRun, _ slug: String, _ change: (inout Automation) -> Void) async -> Saved {
        let automations = run.s.app.store.automations
        guard var automation = automations.entry(slug: slug)?.automation else { return .refused }
        change(&automation)
        do {
            try await automations.apply([.settings(automation)], in: slug)
            await automations.refresh()
            return .saved
        } catch {
            return .refused
        }
    }

    // MARK: - The run

    static func runs(_ run: InboxRun, slug: String) async throws -> InboxItem {
        let s = run.s
        let automations = s.app.store.automations
        try await s.prepare("The prompt asks: one command turned on, one not, then a question") {
            try await automations.apply(
                [.write(path: Automation.promptFileName, data: Data(prompt.utf8), executable: false)],
                in: slug
            )
            await automations.refresh()
        }
        let id = try automation(run, slug).id
        var found: InboxItem?
        try await s.step("Run now: the question comes to the Inbox, Codex's", within: .seconds(60)) {
            Task { try? await automations.runNow(id) }
        } expect: {
            found = try s.found(run.inbox.items.first { $0.automationID == id }, "the item")
            let ended = await automations.runs(of: id).first
            try ScenarioCheckFailure.requireEqual(ended?.status, .done, "the run")
            try ScenarioCheckFailure.requireEqual(ended?.permissionDenials, ["bash"], "the refused command")
            try ScenarioCheckFailure.requireEqual(found?.agent, .codex, "its agent")
            try ScenarioCheckFailure.requireEqual(found?.title, title, "its title")
        }
        let item = try s.found(found, "the item")
        try await s.step("Press ⌘8: its row is in the Inbox") {
            try s.user.press("8", .command, in: run.window)
        } expect: {
            _ = try run.row(title)
        }
        _ = try await run.selectRow(title)
        try await s.step("Look at its card: the answers and Continue in terminal") {
        } expect: {
            _ = try run.pressable("Restart")
            _ = try run.iconButton("Continue in terminal")
        }
        await s.shot("inbox-question", of: run.window)
        return item
    }

    private static func continueInTerminal(_ run: InboxRun, item: InboxItem, slug: String) async throws {
        let (s, window) = (run.s, run.window)
        try await s.prepare("The automation went to Claude meanwhile") {
            _ = await save(run, slug) { $0 = $0.continued(by: .claude) }
        }
        try await s.step("Click Continue in terminal: Codex goes on with its session", within: .seconds(30)) {
            try s.user.press(try run.iconButton("Continue in terminal"))
        } expect: {
            let pane = try s.found(run.panes.pane(ofItem: item.id), "the item's pane", got: s.ui.summary(of: window))
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "the pane's agent")
            let session = try s.found(run.inbox.item(item.id)?.sessionID, "the run's session")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(session), "the session in the window", got: s.tail(screen))
        }
        let records = try s.found(run.inbox.supportFolder, "the data folder").url
            .appending(path: "codex/tabs", directoryHint: .isDirectory)
        try await s.step("Look at its server's options: the run's frame and the run's server alone") {
        } expect: {
            let names =
                (try? FileManager.default.contentsOfDirectory(atPath: records.path(percentEncoded: false))) ?? []
            let file = try s.found(names.first { $0.hasSuffix(".options") }, "its options", got: "\(names)")
            let options = try String(contentsOf: records.appending(path: file), encoding: .utf8)
            for word in [
                "permissions={drakkar={", #"default_permissions="drakkar""#, #"approval_policy="on-request""#,
                "network={enabled=false}", "mcp_servers={\"drakkar\"=", #""own"={command="false",enabled=false}"#,
            ] { try s.check(options.contains(word), word, got: options) }
        }
        await s.shot("inbox-terminal", of: window)
        try await s.step("The session ends: the card is back") {
            run.panes.end(ofItem: item.id)
        } expect: {
            _ = try run.pressable("Restart")
        }
    }

    static func answer(_ run: InboxRun, item: InboxItem) async throws {
        let s = run.s
        let automations = s.app.store.automations
        try await s.step("Click Restart: the answer goes on with Codex's session", within: .seconds(60)) {
            try s.user.press(try run.pressable("Restart"))
        } expect: {
            let last = try s.found(await automations.runs(of: item.automationID).first, "the run")
            try ScenarioCheckFailure.requireEqual(last.agent, .codex, "its agent")
            try ScenarioCheckFailure.requireEqual(last.status, .done, "its end")
            try ScenarioCheckFailure.requireEqual(last.sessionID, run.inbox.item(item.id)?.sessionID, "its session")
        }
        await s.shot("inbox-answered", of: run.window)
    }
}
#endif
