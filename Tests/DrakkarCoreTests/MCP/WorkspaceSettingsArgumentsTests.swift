import DrakkarCore
import Foundation
import Testing

@Suite("Workspace settings tool arguments")
struct WorkspaceSettingsArgumentsTests {
    private func parsed(_ arguments: [String: LSPAny]) throws -> WorkspaceSettingsArguments {
        try WorkspaceSettingsArguments.parse(arguments).get()
    }

    private func failure(_ arguments: [String: LSPAny]) -> String? {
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
    }

    @Test("Shape errors name the field in one sentence")
    func shapeErrors() {
        #expect(failure([:]) == "Pass at least one of setup, teardown or copy.")
        #expect(failure(["setup": .null]) == "Pass at least one of setup, teardown or copy.")
        #expect(failure(["ports": 3]) == "`ports` is not a workspace setting: pass setup, teardown or copy.")
        #expect(failure(["setup": 1]) == "`setup` must be a string, \"\" for none.")
        #expect(failure(["teardown": ["make clean"]]) == "`teardown` must be a string, \"\" for none.")
        #expect(failure(["copy": ".env*"])?.hasPrefix("`copy` must be an array") == true)
        #expect(failure(["copy": [".env", 2]]) == "copy[1] must be a string.")
    }

    @Test("The tool is listed with a closed schema and known to the protocol")
    func definition() throws {
        let tools = WorkspaceSettingsMCPTools.definitions()
        #expect(tools.map(\.name) == ["save_workspace_settings", "workspace_settings", "run_workspace_setup"])
        #expect(Set(tools.map(\.name)) == WorkspaceSettingsMCPTools.names)
        let tool = try #require(tools.first)
        #expect(tool.inputSchema["additionalProperties"] == false)
        #expect(tool.inputSchema.value(atPath: "properties.setup.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.teardown.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.copy.items.type") == "string")
        #expect(tool.description.contains("you, the agent"))
        let copyDescription = try #require(tool.inputSchema.value(atPath: "properties.copy.description")?.stringValue)
        #expect(copyDescription.contains(".claude/settings.local.json is not among them"))
        #expect(copyDescription.contains("keep it in the list"))

        let body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"save_workspace_settings","arguments":{"copy":[]}}}"#
                .utf8
        )
        #expect(
            MCPProtocol.step(for: body)
                == .callTool(id: .number(1), name: "save_workspace_settings", arguments: ["copy": []])
        )
    }

    @Test("workspace_settings is read-only and takes nothing; run_workspace_setup takes one workspace")
    func readAndRunDefinitions() throws {
        let tools = Dictionary(uniqueKeysWithValues: WorkspaceSettingsMCPTools.definitions().map { ($0.name, $0) })
        let read = try #require(tools[WorkspaceSettingsMCPTools.workspaceSettings])
        #expect(read.description.hasPrefix("Read-only:"))
        #expect(read.description.contains("check, review or diagnose"))
        #expect(read.description.contains("tell the user what you would change before you fix it"))
        #expect(read.inputSchema["additionalProperties"] == false)
        #expect(read.inputSchema["properties"] == [:])
        let run = try #require(tools[WorkspaceSettingsMCPTools.runWorkspaceSetup])
        #expect(run.description.contains("fix or check the workspace setup"))
        #expect(run.description.contains("only a setup the user allowed"))
        #expect(run.inputSchema.value(atPath: "properties.workspace.type") == "string")
        #expect(run.inputSchema["additionalProperties"] == false)
        let body = Data(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"workspace_settings","arguments":{}}}"#
                .utf8
        )
        #expect(MCPProtocol.step(for: body) == .callTool(id: .number(2), name: "workspace_settings", arguments: [:]))
    }

    @Test("The copy description says .drakkar/ is left out as the agent roots are")
    func copyLeavesDrakkarOut() throws {
        let tool = try #require(WorkspaceSettingsMCPTools.definitions().first)
        #expect(String(describing: tool.inputSchema).contains("Drakkar brings them itself. So is .drakkar/."))
    }
}
