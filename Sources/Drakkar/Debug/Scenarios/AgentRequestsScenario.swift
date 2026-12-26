#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum AgentRequestsScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Agents/AgentRequest.swift",
            "Sources/DrakkarLocalFiles/AgentRequestsFile.swift",
            "Sources/DrakkarState/AgentRequests/",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarModel/Flows/FlowRequest.swift",
            "Sources/DrakkarServices/Flows/FileFlowStore+Requests.swift",
            "Sources/DrakkarState/Flows/FlowsStore+Proposals.swift",
            "Sources/DrakkarState/Flows/FlowToolBroker.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceCommandsRequest.swift",
            "Sources/DrakkarModel/MCP/WorkspaceSettingsWords+Requests.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+Requests.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/AskedWorkspaceCommands+Words.swift",
            "Sources/DrakkarState/Notices/AppNotices+WorkspaceRequests.swift",
            "Sources/DrakkarHost/Tools/FlowTools.swift",
            "Sources/DrakkarModel/Automations/ConnectionRequest.swift",
            "Sources/DrakkarServices/Connections/ConnectionsConfig+Requests.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Requests.swift",
            "Sources/DrakkarHost/Tools/ConnectionTools.swift",
            "Sources/DrakkarHost/Connections/EngineConnections.swift",
            "Sources/DrakkarModel/Automations/AutomationChange.swift",
            "Sources/DrakkarHost/Automations/FileAutomationStore+Requests.swift",
            "Sources/DrakkarState/Automations/AutomationsStore+Requests.swift",
            "Sources/DrakkarHost/Tools/AutomationTools.swift",
        ).adding(Scenarios.notices),
        summary: "A project's claude changes a rule of its flow with Drakkar's tools: the rule stays as it is, the "
            + "notice says what claude wants, Show opens the box, Allow writes the change; its deletion of the rule is declined "
            + "on the notice; a check it adds is allowed on the notice. The same with the project's setup in "
            + "Workspace settings, the old setup working. The same with a connection: it works as it was "
            + "until Allow, its deletion is declined, and declining one it adds deletes it with an Undo; and with an "
            + "automation: the version allowed can run until Allow, and declining one it adds puts it in the Trash"
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")
        let windowID = try s.found(s.app.store.appWindows.window(of: project)?.id, "the window of backend")
        try await s.prepare("Drakkar is in front, its window key") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = windowID
        }
        // Settings is SwiftUI: its buttons are pressed through the accessibility tree, as VoiceOver does.
        s.ui.exposeSwiftUIAccessibility()
        try await flowLine(as: pane, window: window, s: s)
        try await workspaceCommands(as: pane, project: project, window: window, s: s)
        try await connection(as: pane, of: repo, window: window, s: s)
        try await automation(as: pane, of: repo, window: window, s: s)
    }

    private static let rule = FlowLine(
        FlowPlace(kind: .rule, name: "use-tabs"),
        title: "Use tabs",
        text: "Indent with tabs."
    )

    private static func flowLine(as pane: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        let flows = s.app.store.flows
        let slug = "mine"
        try await s.prepare("The project's own flow Mine with the user's rule Use tabs") {
            _ = try await ask(FlowMCPTools.flowSave, ["action": "create", "name": "Mine"], as: pane, s: s)
            try await flows.saveLine(rule, in: slug, approvedByUser: true)
        }

        try await s.prepare("The agent changes the rule") {
            let change: JSONValue = ["path": .string(rule.id), "text": "Indent with 4 spaces."]
            let answer = try await ask(FlowMCPTools.flowFileSave, change, as: pane, s: s)
            try s.check(answer.text.contains("Not changed yet"), "an answer that it waits", got: answer.text)
        }
        let wantsChange = "Claude wants to change a rule · Use tabs"
        try await s.step("Look at the notice and at the rule") {
        } expect: {
            let notice = try s.notice(wantsChange, saying: "backend · main · waits for Allow", in: window)
            _ = try s.ui.button("Decline", in: window, inside: notice)
            try ScenarioCheckFailure.requireEqual(flows.flow(slug)?.line(rule.id), rule, "the rule, as it was")
        }
        await s.shot("flow-notice", of: window)

        var shown: NSWindow?
        try await s.step("Click Show") {
            let notice = try s.notice(wantsChange, in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Added", count: 1, in: settings),
                ["use-tabs.md\nIndent with 4 spaces."],
                "what comes"
            )
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Removed", count: 1, in: settings),
                ["use-tabs.md\nIndent with tabs."],
                "what goes"
            )
            _ = try s.ui.accessibleButton("Decline", in: settings)
            shown = settings
        }
        let settings = try s.found(shown, "the Settings window")
        await s.shot("flow-box", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let line = flows.flow(slug)?.line(rule.id)
            try ScenarioCheckFailure.requireEqual(line?.text, "Indent with 4 spaces.", "the rule")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
        }

        try await s.prepare("The agent deletes the rule") {
            _ = try await ask(FlowMCPTools.flowFileDelete, ["path": .string(rule.id)], as: pane, s: s)
        }
        let wantsRemoval = "Claude wants to remove a rule · Use tabs"
        try await s.step("Click Decline on the notice") {
            let notice = try s.notice(wantsRemoval, in: window)
            try s.user.press(try s.ui.button("Decline", in: window, inside: notice))
        } expect: {
            try s.check(flows.requests.isEmpty, "nothing waits", got: "\(flows.requests.count) requests")
            try s.check(flows.flow(slug)?.line(rule.id) != nil, "the rule still there", got: "gone")
        }

        let hook = "claude/hooks/status"
        try await s.prepare("The agent adds a hook run on each message, then its script") {
            let hooks =
                #"{"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "sh status.sh"}]}]}}"#
            let file: JSONValue = [
                "path": .string("\(hook)/hook.json"), "name": "Status", "about": "Shows the status",
                "text": .string(hooks),
            ]
            _ = try await ask(FlowMCPTools.flowFileSave, file, as: pane, s: s)
            let script: JSONValue = ["path": .string("\(hook)/status.sh"), "text": "git status\n"]
            _ = try await ask(FlowMCPTools.flowFileSave, script, as: pane, s: s)
        }
        let wantsHook = "Claude wants to add a hook · Status"
        try await s.step("Click Show on the notice") {
            try s.check(flows.isAwaitingApproval(hook, in: slug), "the hook waiting", got: "not waiting")
            let notice = try s.notice(wantsHook, in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            let rows = s.ui.texts(after: "Added", count: 2, in: settings)
            try s.check(
                rows.contains("status.sh\ngit status\n"),
                "the script it runs",
                got: rows.joined(separator: " | ")
            )
        }
        await s.shot("flow-hook-box", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(hook, in: slug), "the hook allowed", got: "still waiting")
        }
    }

    private static func workspaceCommands(
        as pane: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let tool = WorkspaceSettingsMCPTools.saveWorkspaceSettings
        let setup = { project.settings.snapshot().setup }
        try await s.prepare("The user's own setup make up, which the agent changes") {
            let shown = project.settings.snapshot()
            project.settings.saveWorkspaceSettings(setup: "make up", teardown: nil, copy: shown.copy, shown: shown)
            let answer = try await ask(tool, ["setup": "npm ci"], as: pane, s: s)
            try s.check(answer.text.contains("not changed yet"), "an answer that it waits", got: answer.text)
        }
        let wantsChange = "Claude wants to change a command · Setup"
        try await s.step("Look at the notice and at the setup") {
        } expect: {
            let notice = try s.notice(wantsChange, saying: "backend · main · waits for Allow", in: window)
            _ = try s.ui.button("Decline", in: window, inside: notice)
            try ScenarioCheckFailure.requireEqual(setup(), "make up", "the setup, as it was")
            try s.check(project.settings.snapshot().runsWithoutAsking, "the setup allowed to run", got: "held back")
        }
        await s.shot("workspace-notice", of: window)

        let head = "The agent wants to change this command. It works as it is until you allow it:"
        try await s.step("Click Show") {
            let notice = try s.notice(wantsChange, in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Added", count: 1, in: window),
                ["npm ci"],
                "what comes"
            )
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Removed", count: 1, in: window),
                ["make up"],
                "what goes"
            )
            _ = try s.ui.accessibleButton("Decline", in: window)
        }
        await s.shot("workspace-box", of: window)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(setup(), "npm ci", "the setup")
            try s.check(s.ui.accessibleButtons("Allow", in: window).isEmpty, "no Allow left", got: "an Allow")
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(s.ui.accessibleButtons("Done", in: window).isEmpty, "the sheet closed", got: "open")
        }

        try await s.prepare("The agent removes the setup and adds a teardown") {
            _ = try await ask(tool, ["setup": "", "teardown": "make down"], as: pane, s: s)
        }
        try await s.step("Click Decline on the notice") {
            let notice = try s.notice("Claude wants to change commands · Setup and teardown", in: window)
            try s.user.press(try s.ui.button("Decline", in: window, inside: notice))
        } expect: {
            let settings = project.settings.snapshot()
            try s.check(settings.asked == nil, "nothing waits", got: "a request")
            try ScenarioCheckFailure.requireEqual(settings.setup, "npm ci", "the setup")
            try s.check(settings.teardown == nil, "no teardown", got: settings.teardown ?? "")
        }
    }

    private static func box(_ name: String = "box", host: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: host, user: "deploy", key: .file("~/.ssh/id_ed25519"))))
    }

    private static func connection(as pane: PaneModel, of repo: URL, window: NSWindow, s: ScenarioContext) async throws
    {
        let connections = s.app.store.connections
        let was = box(host: "old.example.com")
        try await s.prepare("The project's connection box, and the agent moves it to another host") {
            try await connections.save(was, replacing: nil)
            let binding = ConnectionBinding(projects: [repo.path(percentEncoded: false)])
            try await connections.bind(connection: "box", to: binding, notifying: false)
            let change: JSONValue = [
                "name": "box", "kind": "ssh", "host": "new.example.com", "user": "deploy",
                "key_file": "~/.ssh/id_ed25519",
            ]
            let answer = try await ask(AutomationMCPTools.connectionSave, change, as: pane, s: s)
            try s.check(answer.text.contains("Not changed yet"), "an answer that it waits", got: answer.text)
        }
        let wantsChange = "Claude wants to change a connection · box"
        try await s.step("Look at the notice and at the connection") {
        } expect: {
            _ = try s.notice(wantsChange, saying: "backend · main · waits for Allow", in: window)
            try ScenarioCheckFailure.requireEqual(connections.entry(named: "box")?.allowed, was, "box, as it was")
        }

        var shown: NSWindow?
        try await s.step("Click Show") {
            let notice = try s.notice(wantsChange, in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Added", count: 1, in: settings),
                ["server deploy@new.example.com"],
                "what comes"
            )
            _ = try s.ui.accessibleButton("Decline", in: settings)
            shown = settings
        }
        let settings = try s.found(shown, "the Settings window")
        await s.shot("connection-box", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let now = box(host: "new.example.com")
            try ScenarioCheckFailure.requireEqual(connections.entry(named: "box")?.allowed, now, "box")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
        }

        try await s.prepare("The agent deletes the connection") {
            _ = try await ask(AutomationMCPTools.connectionDelete, ["name": "box"], as: pane, s: s)
        }
        let wantsRemoval = "Claude wants to remove a connection · box"
        try await s.step("Look at the notice of the deletion") {
        } expect: {
            _ = try s.notice(wantsRemoval, in: window)
        }
        try await s.step("Click Decline on the notice") {
            let notice = try s.notice(wantsRemoval, in: window)
            try s.user.press(try s.ui.button("Decline", in: window, inside: notice))
        } expect: {
            try s.check(connections.snapshot.requests.isEmpty, "nothing waits", got: "a request")
            try s.check(connections.entry(named: "box")?.allowed != nil, "box still works", got: "gone")
        }

        try await s.prepare("The agent adds a connection") {
            let edge: JSONValue = ["name": "edge", "kind": "ssh", "host": "edge.example.com", "user": "deploy"]
            _ = try await ask(AutomationMCPTools.connectionSave, edge, as: pane, s: s)
        }
        let wantsNew = "Claude wants to add a connection · edge"
        try await s.step("Look at the notice of the new connection") {
        } expect: {
            _ = try s.notice(wantsNew, in: window)
        }
        try await s.step("Click Decline on the notice") {
            let notice = try s.notice(wantsNew, in: window)
            try s.user.press(try s.ui.button("Decline", in: window, inside: notice))
        } expect: {
            try s.check(connections.entry(named: "edge") == nil, "edge gone", got: "still there")
            try s.check(connections.canUndoDelete("edge"), "its Undo", got: "none")
        }
    }

    private static func automation(as pane: PaneModel, of repo: URL, window: NSWindow, s: ScenarioContext) async throws
    {
        let automations = s.app.store.automations
        let logs = Automation(id: UUID(), name: "Morning logs", projectPath: PathKey.plain(repo))
        var slug = ""
        func prompt() async throws -> String {
            String(bytes: try await automations.read(Automation.promptFileName, in: slug), encoding: .utf8) ?? ""
        }
        try await s.prepare("The project's automation Morning logs, and the agent changes its prompt") {
            slug = try await automations.create(logs, prompt: "Read the logs.").slug
            let change: JSONValue = ["automation": "Morning logs", "prompt": "Read the logs of today."]
            let answer = try await ask(AutomationMCPTools.automationSave, change, as: pane, s: s)
            try s.check(answer.text.contains("Not changed yet"), "an answer that it waits", got: answer.text)
        }
        let wantsChange = "Claude wants to change an automation · Morning logs"
        var read = ""
        try await s.prepare("Read the prompt") { read = try await prompt() }
        try await s.step("Look at the notice and at the automation") {
        } expect: {
            _ = try s.notice(wantsChange, saying: "backend · main · waits for Allow", in: window)
            try ScenarioCheckFailure.requireEqual(read, "Read the logs.", "the prompt, as it was")
            let entry = try s.found(automations.entry(slug: slug), "Morning logs")
            try s.check(automations.canRunNow(entry), "it can run now", got: "\(entry.status)")
        }

        var shown: NSWindow?
        try await s.step("Click Show") {
            let notice = try s.notice(wantsChange, in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Added", count: 1, in: settings),
                ["PROMPT.md\nRead the logs of today."],
                "what comes"
            )
            try ScenarioCheckFailure.requireEqual(
                s.ui.texts(after: "Removed", count: 1, in: settings),
                ["PROMPT.md\nRead the logs."],
                "what goes"
            )
            _ = try s.ui.accessibleButton("Decline", in: settings)
            shown = settings
        }
        let settings = try s.found(shown, "the Settings window")
        await s.shot("automation-box", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let entry = try s.found(automations.entry(slug: slug), "Morning logs")
            try s.check(entry.asked == nil && entry.isRunnable, "nothing waits", got: "\(entry.status)")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
        }
        try await s.prepare("Read the prompt again; the agent adds an automation") {
            read = try await prompt()
            let new: JSONValue = ["name": "Nightly", "prompt": "Check the build."]
            _ = try await ask(AutomationMCPTools.automationSave, new, as: pane, s: s)
        }
        let wantsNew = "Claude wants to add an automation · Nightly"
        try await s.step("Look at the prompt and at the notice") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(read, "Read the logs of today.", "the prompt")
            _ = try s.notice(wantsNew, in: window)
        }
        try await s.step("Click Decline on the notice") {
            let notice = try s.notice(wantsNew, in: window)
            try s.user.press(try s.ui.button("Decline", in: window, inside: notice))
        } expect: {
            let names = automations.entries.map(\.displayName)
            try ScenarioCheckFailure.requireEqual(names, ["Morning logs"], "the automations left")
        }
    }

    private static func ask(_ tool: String, _ arguments: JSONValue, as pane: PaneModel, s: ScenarioContext) async throws
        -> MCPToolResult
    {
        let answer = try await ConnectionCallScenario.call(tool, arguments, as: pane, s: s)
        try s.check(!answer.isError, "an answer of \(tool)", got: answer.text)
        return answer
    }
}
#endif
