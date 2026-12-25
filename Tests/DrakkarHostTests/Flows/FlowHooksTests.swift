import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// The hooks of a built plugin: every `hook.json` of the flow in one `hooks.json`, as the agent's own format has them.
@Suite("Flow hooks")
struct FlowHooksTests {
    static func hook(_ name: String, _ text: String, files: [FlowLineFile] = []) -> FlowLine {
        FlowLine(FlowPlace(agent: .claude, kind: .hook, name: name), text: text, files: files)
    }

    private static func files(_ lines: [FlowLine]) -> [String: ClaudeFlowPlugin.PluginFile] {
        ClaudeFlowPlugin.files(of: Flow(slug: "work", name: "Work", lines: lines))
    }

    private static func hooks(_ files: [String: ClaudeFlowPlugin.PluginFile]) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: try #require(files["hooks/hooks.json"]).data)
    }

    @Test("Hooks of one event stand together in the flow's order; an invented event and key come through as written")
    func merged() throws {
        let files = Self.files([
            Self.hook(
                "a",
                #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "a", "made-up": {"x": 1}}]}]}}"#
            ),
            Self.hook(
                "b",
                #"{"hooks": {"Stop": [{"hooks": [{"type": "prompt", "prompt": "b"}]}], "MadeUpEvent": [{"matcher": "z"}]}, "more": 1}"#
            ),
        ])
        let hooks = try Self.hooks(files)
        #expect(
            hooks["hooks"] == [
                "Stop": [
                    ["hooks": [["type": "command", "command": "a", "made-up": ["x": 1]]]],
                    ["hooks": [["type": "prompt", "prompt": "b"]]],
                ],
                "MadeUpEvent": [["matcher": "z"]],
            ]
        )
        #expect(hooks["more"] == 1)
        #expect(hooks["description"]?.stringValue?.contains("“Work”") == true)
    }

    @Test("A hook's scripts are next to it in the plugin, byte for byte and as executable as they were")
    func scripts() {
        let script = FlowLineFile(path: "check.py", data: Data("#!/usr/bin/python3 -I\nprint(1)\n".utf8))
        let helper = FlowLineFile(path: "lib/words.txt", data: Data([0xFF, 0x00]))
        let files = Self.files([Self.hook("gate", #"{"hooks": {}}"#, files: [script, helper])])
        #expect(files["hooks/gate/check.py"] == .init(data: script.data, executable: true))
        #expect(files["hooks/gate/lib/words.txt"] == .init(data: helper.data, executable: false))
    }

    @Test("A hook that is off, or whose file does not read, is left out; without hooks there is no hooks.json")
    func leftOut() {
        var off = Self.hook("off", #"{"hooks": {"Stop": []}}"#)
        off.enabled = false
        let rule = FlowLine(FlowPlace(kind: .rule, name: "r"), text: "x")
        #expect(Set(Self.files([off, rule, Self.hook("bad", "{oops")]).keys) == [".claude-plugin/plugin.json"])
    }
}
