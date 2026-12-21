#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An agent of a project calls a fake MCP server bound to its project through Drakkar with `connection_call`, its key
/// filled in by Drakkar, the answer as the server gave it; it starts with the plain secret bound to its project in its
/// environment, and so does a `claude` typed in a shell of the project.
///
/// The agent of Scratch, bound to nothing, gets the secret, lists the server and calls it too. Unbound, the server is
/// refused at the project agent's next call and left out of its list.
enum ConnectionCallScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarLocalFiles/Connections/",
            "Sources/DrakkarServices/Connections/MacConnectionGateway.swift",
            "Sources/DrakkarModel/MCP/ConnectionCall.swift",
            "Sources/DrakkarState/Automations/AppStore+ConnectionTools.swift",
            "Sources/DrakkarHost/Tools/HostEngine+ConnectionTools.swift",
            "Sources/DrakkarModel/MCP/ConnectionToolRules.swift",
            "Sources/DrakkarState/Automations/AutomationToolBroker.swift",
            "Sources/DrakkarHost/Tools/AutomationTools.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Start.swift",
            "Sources/DrakkarHost/Claude/AgentFiles/ClaudeShim.swift",
            "Sources/DrakkarServices/HookServer/HookServer.swift",
            "Sources/DrakkarModel/Automations/ConnectionEnv.swift",
        ),
        summary:
            "A claude of a project gets ZABBIX_TOKEN bound to its project in its env, so does one typed in a shell; it "
            + "lists tracker with its tools and calls it with connection_call, the key filled in by Drakkar; Scratch's "
            + "claude gets ZABBIX_TOKEN and calls tracker too; an automation the agent saves with tracker's echo waits "
            + "for Allow, and Scratch lists it; unbound, tracker is refused, no longer listed, and no automation of the "
            + "project's agent takes it"
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let root = project.project.root.path(percentEncoded: false)
        let connections = s.app.store.connections
        try await s.prepare(
            "tracker, a stdio server that answers with its KEY, and ZABBIX_TOKEN, both bound to backend"
        ) {
            let script = try writeServer(in: repo.deletingLastPathComponent())
            let server = MCPStdioServer(command: script.path(percentEncoded: false), env: ["KEY": "${KEY}"])
            try await connections.save(Connection(name: "tracker", kind: .mcpStdio(server)), replacing: nil)
            try await connections.setValue("tracker-key-42", for: "KEY", in: "tracker")
            try await connections.save(try Connection.secret(name: "ZABBIX_TOKEN"), replacing: nil)
            try await connections.setValue("zbx-7", for: "ZABBIX_TOKEN", in: "ZABBIX_TOKEN")
            let binding = ConnectionBinding(projects: [root])
            try await connections.bind(connection: "tracker", to: binding, notifying: false)
            try await connections.bind(connection: "ZABBIX_TOKEN", to: binding, notifying: false)
        }

        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")
        try await s.step("Look at the agent's environment") {
        } expect: {
            let environment = try s.found(pane.command?.environment, "the claude pane's environment")
            try ScenarioCheckFailure.requireEqual(environment["ZABBIX_TOKEN"], "zbx-7", "ZABBIX_TOKEN of the agent")
            try s.check(environment["KEY"] == nil, "no MCP key in the env", got: "KEY there")
        }
        try await shellClaude(beside: pane, in: project, window: window, s: s)

        var listed = ""
        try await s.prepare("The agent lists its connections") {
            listed = try await call(AutomationMCPTools.connectionList, [:], as: pane, s: s).text
        }
        try await s.step("Look at the list") {
        } expect: {
            try s.check(listed.contains("\"connection\":\"tracker\""), "tracker for the agent", got: listed)
            try s.check(listed.contains("\"name\":\"echo\""), "tracker's tool echo", got: listed)
            try s.check(listed.contains("\"env\":\"ZABBIX_TOKEN\""), "the secret's variable", got: listed)
            try s.check(!listed.contains("tracker-key-42"), "no key in the list", got: listed)
        }

        var answer = MCPToolResult(text: "")
        try await s.prepare("The agent calls tracker's echo with connection_call") {
            answer = try await call(
                AutomationMCPTools.connectionCall,
                ["connection": "tracker", "tool": "echo", "arguments": ["text": "hi"]],
                as: pane,
                s: s
            )
        }
        try await s.step("Look at the answer") {
        } expect: {
            try s.check(!answer.isError, "an answer", got: answer.text)
            try ScenarioCheckFailure.requireEqual(answer.text, "key tracker-key-42", "the answer as the server gave it")
        }
        try await saveAutomation(as: pane, s: s)
        try await scratchCalls(beside: window, s: s)

        try await s.prepare("The user binds tracker to nobody") {
            _ = try await connections.bind(connection: "tracker", to: .none, notifying: false)
        }
        try await s.prepare("The agent calls tracker again") {
            answer = try await call(
                AutomationMCPTools.connectionCall,
                ["connection": "tracker", "tool": "echo"],
                as: pane,
                s: s
            )
        }
        try await s.step("Look at the refusal") {
        } expect: {
            try s.check(answer.isError, "a refusal", got: answer.text)
            try s.check(
                answer.text.hasPrefix("tracker is not one of this project's connections"),
                "why",
                got: answer.text
            )
        }
        try await s.prepare("The agent lists its connections again") {
            listed = try await call(AutomationMCPTools.connectionList, [:], as: pane, s: s).text
        }
        try await s.step("Look at the list") {
        } expect: {
            // Bound to no project, it is not this project's: its agent lists only what is bound to its project.
            try s.check(!listed.contains("\"tracker\""), "no tracker", got: listed)
            try s.check(listed.contains("\"env\":\"ZABBIX_TOKEN\""), "ZABBIX_TOKEN still there", got: listed)
        }
        try await s.prepare("The agent saves an automation that takes tracker's echo") {
            answer = try await call(AutomationMCPTools.automationSave, automation("Tracker again"), as: pane, s: s)
        }
        try await s.step("Look at the refusal") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                answer.text,
                "tracker can't be used by this automation: it isn't bound to the automation's project. Leave it out, "
                    + "or ask the user to bind it to the project in Settings › Connections.",
                "why"
            )
            try s.check(
                !s.app.store.automations.entries.contains { $0.displayName == "Tracker again" },
                "no automation saved",
                got: "Tracker again saved"
            )
        }
    }

    /// The arguments of `automation_save` of a new automation `name` that takes tracker's echo.
    private static func automation(_ name: String) -> JSONValue {
        ["name": .string(name), "prompt": "Ask tracker.", "tools": ["tracker.echo"]]
    }

    /// Has the agent of `pane` save an automation that takes tracker's echo, bound to its project: it waits for Allow.
    private static func saveAutomation(as pane: PaneModel, s: ScenarioContext) async throws {
        var answer = MCPToolResult(text: "")
        try await s.prepare("The agent saves an automation that takes tracker's echo") {
            answer = try await call(AutomationMCPTools.automationSave, automation("Tracker check"), as: pane, s: s)
        }
        try await s.step("Look at the answer and at Automations") {
        } expect: {
            try s.check(!answer.isError, "an answer", got: answer.text)
            try s.check(answer.text.contains("\"waits_for_allow\":true"), "it waits for Allow", got: answer.text)
            try s.check(answer.text.contains("on this Mac, not in your branch"), "where it is", got: answer.text)
            let entry = s.app.store.automations.entries.first { $0.displayName == "Tracker check" }
            let saved = try s.found(entry, "Tracker check among the automations")
            try s.check(saved.allowRequest != nil, "the row waits for Allow", got: "allowed")
            try ScenarioCheckFailure.requireEqual(
                s.app.store.automations.author(of: saved)?.agent,
                .claude,
                "the agent the yellow block names"
            )
        }
    }

    /// Opens Scratch and checks that its agent, which tracker and ZABBIX_TOKEN are not bound to, gets ZABBIX_TOKEN,
    /// lists tracker and calls it.
    private static func scratchCalls(beside window: NSWindow, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        try await s.step("Press ⌘J (Scratch)", within: .seconds(30)) {
            try s.user.press("j", .command, in: window)
        } expect: {
            try s.check(scratch.isShown, "the Scratch window on screen", got: "hidden")
            let agent = try s.found(scratch.pane, "the Scratch agent")
            let environment = try s.found(agent.command?.environment, "the Scratch agent's environment")
            try ScenarioCheckFailure.requireEqual(environment["ZABBIX_TOKEN"], "zbx-7", "ZABBIX_TOKEN of Scratch")
        }
        let agent = try s.found(scratch.pane, "the Scratch agent")
        var listed = ""
        try await s.prepare("Scratch's agent lists its connections") {
            listed = try await call(AutomationMCPTools.connectionList, [:], as: agent, s: s).text
        }
        try await s.step("Look at Scratch's list") {
        } expect: {
            try s.check(listed.contains("\"connection\":\"tracker\""), "tracker, bound only to backend", got: listed)
            try s.check(listed.contains("\"env\":\"ZABBIX_TOKEN\""), "the secret's variable", got: listed)
        }
        var answer = MCPToolResult(text: "")
        try await s.prepare("Scratch's agent calls tracker's echo with connection_call") {
            answer = try await call(
                AutomationMCPTools.connectionCall,
                ["connection": "tracker", "tool": "echo"],
                as: agent,
                s: s
            )
        }
        try await s.step("Look at Scratch's answer") {
        } expect: {
            try s.check(!answer.isError, "an answer", got: answer.text)
            try ScenarioCheckFailure.requireEqual(answer.text, "key tracker-key-42", "the answer as the server gave it")
        }
        try await s.prepare("Scratch's agent lists the automations") {
            answer = try await call(AutomationMCPTools.automationList, [:], as: agent, s: s)
        }
        try await s.step("Look at Scratch's automations") {
        } expect: {
            try s.check(answer.text.contains("\"name\":\"Tracker check\""), "the agent's automation", got: answer.text)
            try s.check(answer.text.contains("\"state\":\"waits_for_allow\""), "waiting for Allow", got: answer.text)
        }
    }

    /// Opens a shell beside the agent's pane and checks that a `claude` typed there gets ZABBIX_TOKEN from the shim.
    private static func shellClaude(
        beside agent: PaneModel,
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let tab = try s.found(project.activeTab, "the claude tab")
        try await s.step("Press ⌘D (Split Right…)") {
            try s.user.press("d", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }
        var shell: PaneModel?
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(tab.orderedPanes.count, 2, "the panes of the tab")
            let pane = try s.found(tab.focusedPane, "a focused pane")
            try s.check(
                pane !== agent && pane.kind == .shell,
                "the new shell pane focused",
                got: "the \(pane.kind) pane"
            )
            try s.requireTyping(into: pane, in: window)
            // Typing before the shell's prompt may be lost.
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell at its prompt",
                got: "the shell still starting"
            )
            shell = pane
        }
        let shellPane = try s.found(shell, "the shell pane")
        try await s.step("Type claude in the shell") {
            s.user.type("claude\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: shellPane)
            try s.check(screen.contains(FakeClaude.banner), "the stand-in's banner", got: s.tail(screen))
        }
        try await s.step("Ask the claude of the shell for ZABBIX_TOKEN") {
            s.user.type("env ZABBIX_TOKEN\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: shellPane)
            try s.check(
                screen.contains(FakeClaude.environment("ZABBIX_TOKEN") + "zbx-7"),
                "ZABBIX_TOKEN of the shell's claude",
                got: s.tail(screen)
            )
        }
        try await s.step("Type /exit") {
            s.user.type("/exit\n", in: window)
        } expect: {
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell back at its prompt",
                got: "still running"
            )
        }
    }

    /// A stdio MCP server in a script that answers each call with the `KEY` it was started with.
    private static func writeServer(in folder: URL) throws -> URL {
        let script = folder.appending(path: "tracker-server.sh")
        let text = #"""
            #!/bin/sh
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *initialized*) ;;
                *initialize*) reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"t","version":"1"}}' ;;
                *tools*list*) reply '{"tools":[{"name":"echo","description":"Echoes","inputSchema":{"type":"object"}}]}' ;;
                *tools*call*) reply "{\"content\":[{\"type\":\"text\",\"text\":\"key $KEY\"}]}" ;;
              esac
            done

            """#
        try Data(text.utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        return script
    }

    /// Calls one of Drakkar's tools over its MCP server as the agent of `pane`.
    static func call(
        _ tool: String,
        _ arguments: JSONValue,
        as pane: PaneModel,
        s: ScenarioContext
    ) async throws -> MCPToolResult {
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let url = try s.found(environment[DrakkarEnvironment.hookURL].flatMap { URL(string: $0) }, "the hook URL")
        let token = try s.found(environment[DrakkarEnvironment.token], "the token")
        var request = URLRequest(url: HookEndpoint(url: url, token: token).mcpURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: HookHeader.token)
        request.setValue(pane.agentID, forHTTPHeaderField: HookHeader.agent)
        let body: JSONValue = [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": .string(tool), "arguments": arguments],
        ]
        request.httpBody = try JSONEncoder().encode(body)
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to 127.0.0.1, whatever proxy the Mac has.
        configuration.connectionProxyDictionary = [:]
        let (data, _) = try await URLSession(configuration: configuration).data(for: request)
        let reply = try JSONDecoder().decode(JSONValue.self, from: data)
        let result = try s.found(reply["result"], "the tool's result")
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return MCPToolResult(text: text, isError: result["isError"]?.boolValue ?? false)
    }
}
#endif
