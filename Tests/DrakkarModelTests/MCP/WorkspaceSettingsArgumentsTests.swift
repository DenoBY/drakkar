import DrakkarModel
import Foundation
import Testing

@Suite("Workspace settings tool arguments")
struct WorkspaceSettingsArgumentsTests {
    private func parsed(_ arguments: [String: JSONValue]) throws -> WorkspaceSettingsArguments {
        try WorkspaceSettingsArguments.parse(arguments).get()
    }

    private func failure(_ arguments: [String: JSONValue]) -> String? {
        if case .failure(let error) = WorkspaceSettingsArguments.parse(arguments) { return error.message }
        return nil
    }

    @Test("A field left out or null stays as it is")
    func leftOut() throws {
        let setupOnly = try parsed(["setup": "npm ci", "teardown": .null])
        #expect(setupOnly == WorkspaceSettingsArguments(setup: .set("npm ci")))
        #expect(try parsed(["copy": [".env*"]]) == WorkspaceSettingsArguments(copy: .set([".env*"])))
    }

    @Test("Setup and teardown are normalized; blank clears them")
    func commands() throws {
        let arguments = try parsed(["setup": "  npm ci\n", "teardown": " \n "])
        #expect(arguments.setup == .set("npm ci"))
        #expect(arguments.teardown == .clear)
        #expect(arguments.copy == .unchanged)
        #expect(try parsed(["teardown": ""]).teardown == .clear)
    }

    @Test("full_setup is normalized like the others: set, blank clears it, left out or null keeps it")
    func fullSetup() throws {
        #expect(try parsed(["full_setup": " make full\n"]) == WorkspaceSettingsArguments(fullSetup: .set("make full")))
        #expect(try parsed(["full_setup": ""]).fullSetup == .clear)
        #expect(try parsed(["full_setup": " \n"]).fullSetup == .clear)
        #expect(try parsed(["setup": "npm ci"]).fullSetup == .unchanged)
        #expect(try parsed(["setup": "npm ci", "full_setup": .null]).fullSetup == .unchanged)
        #expect(failure(["full_setup": .null]) == "Pass at least one of setup, full_setup, teardown, copy or shared.")
    }

    @Test("The copy list is trimmed and keeps its order without repeats; an empty list copies nothing")
    func copyList() throws {
        let arguments = try parsed(["copy": [" vendor/ ", ".env*", "vendor/", "storage/*.key"]])
        #expect(arguments.copy == .set(["vendor/", ".env*", "storage/*.key"]))
        #expect(try parsed(["copy": []]).copy == .set([]))
    }

    @Test("A copy pattern must be a non-empty path inside the project, not an option")
    func badPatterns() {
        #expect(failure(["copy": ["vendor/", "  "]]) == "copy[1] is empty.")
        #expect(
            failure(["copy": ["/Users/me/app/vendor"]])
                == "copy[0] must be relative to the project root, such as `vendor/`."
        )
        #expect(failure(["copy": ["~/.env"]])?.hasPrefix("copy[0] must be relative") == true)
        #expect(failure(["copy": ["../secrets"]]) == "copy[0] must stay inside the project: `..` is not allowed.")
        #expect(failure(["copy": ["vendor/../../x"]])?.contains("`..`") == true)
        #expect(failure(["copy": ["--output=x"]]) == "copy[0] must be a pattern, not an option starting with `-`.")
        #expect(failure(["copy": ["a..b", ".env.local"]]) == nil)
        #expect(failure(["copy": ["/Vendor/", "/notes.md"]]) == nil)
        #expect(failure(["copy": ["//"]])?.hasPrefix("copy[0] must be relative") == true)
    }

    @Test("Shape errors name the field in one sentence")
    func shapeErrors() {
        #expect(failure([:]) == "Pass at least one of setup, full_setup, teardown, copy or shared.")
        #expect(failure(["setup": .null]) == "Pass at least one of setup, full_setup, teardown, copy or shared.")
        #expect(
            failure(["ports": 3])
                == "`ports` is not a workspace setting: pass setup, full_setup, teardown, copy or shared."
        )
        #expect(failure(["full_setup": true]) == "`full_setup` must be a string, \"\" for none.")
        #expect(failure(["setup": 1]) == "`setup` must be a string, \"\" for none.")
        #expect(failure(["teardown": ["make clean"]]) == "`teardown` must be a string, \"\" for none.")
        #expect(failure(["copy": ".env*"])?.hasPrefix("`copy` must be an array") == true)
        #expect(
            failure(["copy": [".env", 2]])
                == "copy[1] must be a string or {\"path\": \"…\", \"mode\": \"copy\" or \"sync\"}."
        )
        let unknownMode = failure(["copy": [["path": "notes", "mode": "linked"]]])
        #expect(unknownMode?.hasPrefix("copy[0] must be a string or") == true)
        #expect(failure(["copy": [["path": "notes"]]])?.hasPrefix("copy[0] must be a string or") == true)
        #expect(
            failure(["copy": [["path": "notes", "mode": "sync", "extra": 1]]])?.hasPrefix("copy[0] must be") == true
        )
    }

    @Test("The old mode names copied and synced still read as copy and sync")
    func oldModeNames() throws {
        let arguments = try parsed([
            "copy": [["path": "vendor/", "mode": "copied"], ["path": "notes/", "mode": "synced"]]
        ])
        #expect(arguments.copy == .set(["vendor/"]))
        #expect(arguments.synced == ["notes"])
    }

    @Test("An entry is a string, copy, or an object with its mode; sync paths are normalized without repeats")
    func copyModes() throws {
        let arguments = try parsed([
            "copy": [
                ".env*", ["path": "vendor/", "mode": "copy"], ["path": "notes/", "mode": "sync"],
                ["path": "notes", "mode": "sync"],
            ]
        ])
        #expect(arguments.copy == .set([".env*", "vendor/"]))
        #expect(arguments.synced == ["notes"])
        #expect(failure(["copy": [["path": "../notes", "mode": "sync"]]])?.contains("`..`") == true)
    }

    @Test("The tool is listed with a closed schema and known to the protocol")
    func definition() throws {
        let tools = WorkspaceSettingsMCPTools.definitions(agents: TestAgents.registry)
        #expect(
            tools.map(\.name) == [
                "save_workspace_settings", "workspace_settings", "run_workspace_setup", "try_workspace_setup",
                "workspace_setup_guide",
            ]
        )
        #expect(Set(tools.map(\.name)) == WorkspaceSettingsMCPTools.names)
        let tool = try #require(tools.first)
        #expect(tool.inputSchema["additionalProperties"] == false)
        #expect(tool.inputSchema.value(atPath: "properties.setup.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.teardown.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.full_setup.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.project.type") == "string")
        #expect(tool.description.contains("Read workspace_setup_guide first."))
        let entries = tool.inputSchema.value(atPath: "properties.copy.items.anyOf")?.arrayValue ?? []
        #expect(entries.first?["type"] == "string")
        #expect(entries.last?.value(atPath: "properties.mode.enum") == ["copy", "sync"])
        #expect(tool.description.contains("you, the agent"))
        let copyDescription = try #require(tool.inputSchema.value(atPath: "properties.copy.description")?.stringValue)
        #expect(copyDescription.contains("A string is a copy entry"))
        #expect(copyDescription.contains(#"{"path": "notes/", "mode": "sync"}"#))

        let body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"save_workspace_settings","arguments":{"copy":[]}}}"#
                .utf8
        )
        #expect(
            MCPProtocol.step(for: body)
                == .callTool(id: .number(1), name: "save_workspace_settings", arguments: ["copy": []])
        )
    }

    @Test("workspace_settings is read-only and takes project; run_workspace_setup takes workspace, full, project")
    func readAndRunDefinitions() throws {
        let tools = Dictionary(
            uniqueKeysWithValues: WorkspaceSettingsMCPTools.definitions(agents: TestAgents.registry).map {
                ($0.name, $0)
            }
        )
        let read = try #require(tools[WorkspaceSettingsMCPTools.workspaceSettings])
        #expect(read.description.hasPrefix("Read-only:"))
        #expect(read.description.contains("check, review or diagnose"))
        #expect(read.description.contains("tell the user what you would change before you fix it"))
        #expect(read.inputSchema["additionalProperties"] == false)
        #expect(read.inputSchema.value(atPath: "properties.project.type") == "string")
        #expect(!read.description.contains("guide"))
        let run = try #require(tools[WorkspaceSettingsMCPTools.runWorkspaceSetup])
        #expect(run.description.contains("fix or check the workspace setup"))
        #expect(run.description.contains("only a setup the user allowed"))
        #expect(run.inputSchema.value(atPath: "properties.workspace.type") == "string")
        #expect(run.inputSchema.value(atPath: "properties.full.type") == "boolean")
        #expect(run.inputSchema.value(atPath: "properties.project.type") == "string")
        #expect(run.inputSchema["additionalProperties"] == false)
        let body = Data(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"workspace_settings","arguments":{}}}"#
                .utf8
        )
        #expect(MCPProtocol.step(for: body) == .callTool(id: .number(2), name: "workspace_settings", arguments: [:]))
    }

    @Test(
        "try_workspace_setup takes only project and runs only when asked; workspace_setup_guide is read-only and says when"
    )
    func trialAndGuideDefinitions() throws {
        let tools = Dictionary(
            uniqueKeysWithValues: WorkspaceSettingsMCPTools.definitions(agents: TestAgents.registry).map {
                ($0.name, $0)
            }
        )
        let trial = try #require(tools[WorkspaceSettingsMCPTools.tryWorkspaceSetup])
        #expect(trial.inputSchema.value(atPath: "properties.project.type") == "string")
        #expect(trial.inputSchema["additionalProperties"] == false)
        #expect(trial.description.contains("setup-trial-N"))
        #expect(trial.description.contains("call again"))
        #expect(
            trial.description.contains(
                "Use only when the user asks you to set up or fix workspaces, or Drakkar's setup request does"
            )
        )
        let guide = try #require(tools[WorkspaceSettingsMCPTools.workspaceSetupGuide])
        #expect(guide.description.hasPrefix("Read-only:"))
        #expect(guide.description.contains("Read it before saving or changing workspace settings."))
        #expect(guide.inputSchema["properties"] == [:])
        #expect(guide.inputSchema["additionalProperties"] == false)
    }

    @Test("project names a project of a folder of several: trimmed, blank or null for none, never alone")
    func projectArgument() throws {
        #expect(try parsed(["project": " api ", "setup": "npm ci"]).project == "api")
        #expect(try parsed(["project": "  ", "setup": "npm ci"]).project == nil)
        #expect(try parsed(["project": .null, "setup": "npm ci"]).project == nil)
        #expect(failure(["project": "api"]) == "Pass at least one of setup, full_setup, teardown, copy or shared.")
        #expect(
            failure(["project": 3, "setup": "npm ci"])
                == "`project` must be a string: a project's name, as workspace_info lists it."
        )
        #expect(try WorkspaceSettingsArguments.project(nil).get() == nil)
    }

    @Test("The copy description says .drakkar/workspace/ is left out and presets left out keep their mode")
    func copyLeavesDrakkarOut() throws {
        let tool = try #require(WorkspaceSettingsMCPTools.definitions(agents: TestAgents.registry).first)
        let text = String(describing: tool.inputSchema)
        #expect(text.contains(".drakkar/workspace/ is left out: Drakkar brings it itself."))
        #expect(text.contains("CLAUDE.md, .claude and CLAUDE.local.md you leave out keep their mode."))
    }

    @Test("shared takes entries as copy does, a synced path normalized, each once; it alone is a save")
    func sharedArgument() throws {
        let arguments = try parsed([
            "shared": [
                ["path": ".claude/skills/", "mode": "sync"], "notes.md", ["path": ".claude/skills", "mode": "sync"],
                ["path": "notes.md", "mode": "sync"],
            ]
        ])
        #expect(
            arguments.shared == [CopyRow(path: ".claude/skills", mode: .sync), CopyRow(path: "notes.md", mode: .sync)]
        )
        #expect(arguments.copy == .unchanged)
        #expect(try parsed(["shared": .null, "setup": "npm ci"]).shared.isEmpty)
        #expect(failure(["shared": "skills"])?.hasPrefix("`shared` must be an array of entries") == true)
        #expect(failure(["shared": ["../up"]]) == "shared[0] must stay inside the project: `..` is not allowed.")
    }

    @Test("The description of shared says it waits for Allow, only on several machines, and what is refused")
    func sharedDescription() throws {
        let tool = try #require(WorkspaceSettingsMCPTools.definitions(agents: TestAgents.registry).first)
        let text = try #require(tool.inputSchema.value(atPath: "properties.shared.description")?.stringValue)
        #expect(text.hasPrefix("Only on a project on several machines (on one, the save is refused)"))
        #expect(text.contains(#"{"path": "docs/", "mode": "sync"}"#))
        // The example is the first part of an agent's settings folder the adapter offers.
        let claude = try #require(
            WorkspaceSettingsMCPTools.definitions(agents: AgentRegistry([ClaudeAgent.profile])).first
        )
        let example = try #require(claude.inputSchema.value(atPath: "properties.shared.description")?.stringValue)
        #expect(example.contains(#"{"path": ".claude/skills/", "mode": "sync"}"#))
        #expect(text.contains("waits for the user's Allow in Workspace settings: until then it is not shared"))
        #expect(text.contains("only the user takes one back"))
        #expect(tool.description.contains("shared asks for entries kept the same on every machine"))
    }
}
