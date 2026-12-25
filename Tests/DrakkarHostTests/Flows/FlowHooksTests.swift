import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Flow hooks")
struct FlowHooksTests {
    static let flow = Flow(
        slug: "work",
        name: "Work",
        lines: [
            FlowLine(id: "rule", title: "Rule", kind: .rule(text: "Be brief.")),
            FlowLine(
                id: "branch",
                title: "Branch",
                kind: .messageCommand(FlowCommand(command: "git branch --show-current", timeLimit: .seconds(5)))
            ),
            FlowLine(
                id: "no-commit",
                title: "No commit without tests",
                kind: .toolCheck(
                    FlowToolCheck(timing: .before, tools: "Bash: git commit*", action: .command("swift test"))
                )
            ),
            FlowLine(
                id: "lint",
                title: "Lint",
                kind: .toolCheck(
                    FlowToolCheck(
                        timing: .after,
                        tools: "Edit, Write",
                        action: .command("swiftlint lint \"$FILE\""),
                        timeLimit: .seconds(30)
                    )
                )
            ),
            FlowLine(
                id: "tests",
                title: "Tests",
                kind: .finishCheck(
                    FlowFinishCheck(action: .command("swift test"), timeLimit: .seconds(600))
                )
            ),
            FlowLine(
                id: "changelog",
                title: "Changelog",
                kind: .finishCheck(FlowFinishCheck(action: .reminder("Update CHANGELOG.md.")))
            ),
            FlowLine(
                id: "reviewer-done",
                title: "Reviewer done",
                kind: .roleDone(FlowRoleDone(role: "reviewer", command: "swift build"))
            ),
            FlowLine(
                id: "notify",
                title: "Notify",
                kind: .rawHook(
                    FlowRawHook(
                        event: "Notification",
                        matcher: "idle_prompt",
                        handler: #"{"type": "command", "command": "say done"}"#
                    )
                )
            ),
            FlowLine(
                id: "off",
                title: "Off",
                enabled: false,
                kind: .messageCommand(FlowCommand(command: "echo off"))
            ),
        ]
    )

    private func files(_ flow: Flow = Self.flow) -> [String: ClaudeFlowPlugin.PluginFile] {
        ClaudeFlowHooks.built.files(of: flow)
    }

    private func hooksFile() throws -> String {
        let file = try #require(files()["hooks/hooks.json"])
        return try #require(String(bytes: file.data, encoding: .utf8))
    }

    private func hooks() throws -> [String: [[String: Any]]] {
        let object = try JSONSerialization.jsonObject(with: Data(try hooksFile().utf8)) as? [String: Any]
        return try #require(object?["hooks"] as? [String: [[String: Any]]])
    }

    private func handler(_ group: [String: Any]?) throws -> [String: Any] {
        try #require((group?["hooks"] as? [[String: Any]])?.first)
    }

    private func command(_ mode: String, _ line: String) -> String {
        #"sh "${CLAUDE_PLUGIN_ROOT}/scripts/check.sh" \#(mode) \#(line)"#
    }

    @Test("Each line gets its event, matcher, if and timeout; disabled lines and rules none")
    func entries() throws {
        let hooks = try hooks()
        #expect(
            Set(hooks.keys) == [
                "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SubagentStop", "Notification",
            ]
        )
        #expect(hooks["UserPromptSubmit"]?.count == 1)
        let branch = try handler(hooks["UserPromptSubmit"]?.first)
        #expect(branch["type"] as? String == "command")
        #expect(branch["command"] as? String == command("message", "branch"))
        #expect(branch["timeout"] as? Int == 5)

        let commit = try handler(hooks["PreToolUse"]?.first)
        #expect(hooks["PreToolUse"]?.first?["matcher"] as? String == "Bash")
        #expect(commit["command"] as? String == command("before", "no-commit"))
        #expect(commit["if"] as? String == "Bash(git commit *)")
        #expect(commit["timeout"] as? Int == 120)

        let lint = try handler(hooks["PostToolUse"]?.first)
        #expect(hooks["PostToolUse"]?.first?["matcher"] as? String == "Edit|Write")
        #expect(lint["command"] as? String == command("after", "lint"))
        #expect(lint["if"] == nil)

        let stop = try #require(hooks["Stop"])
        #expect(stop.allSatisfy { $0["matcher"] == nil })
        #expect(
            try stop.map { try handler($0)["command"] as? String } == [
                command("finish", "tests"), command("say-at-finish", "changelog"),
            ]
        )
        #expect(try handler(stop.first)["timeout"] as? Int == 600)

        #expect(hooks["SubagentStop"]?.first?["matcher"] as? String == "^drakkar:reviewer$")
        #expect(try handler(hooks["SubagentStop"]?.first)["command"] as? String == command("finish", "reviewer-done"))

        #expect(hooks["Notification"]?.first?["matcher"] as? String == "idle_prompt")
        #expect(
            try handler(hooks["Notification"]?.first) as? [String: String] == [
                "type": "command", "command": "say done",
            ]
        )
    }

    @Test("Only a check around tools blocks when it runs out of time: on a message that would erase the prompt")
    func onFailure() throws {
        let hooks = try hooks()
        let blocking = try hooks.filter { try handler($0.value.first)["onFailure"] as? String == "block" }
        #expect(Set(blocking.keys) == ["PreToolUse", "PostToolUse"])
    }

    @Test("No hook asks Drakkar's server, and none names its token")
    func noServer() throws {
        let text = try hooksFile()
        for word in ["http", "127.0.0.1", "TOKEN", "allowedEnvVars"] { #expect(!text.contains(word), "\(word)") }
    }

    @Test("A command is a file as written, a program executable; only scripts/check.sh is named in a hook")
    func checkFiles() {
        var flow = Self.flow
        flow.lines.append(
            FlowLine(
                id: "python",
                title: "Python",
                kind: .messageCommand(FlowCommand(command: "#!/usr/bin/python3 -I\nprint(1)"))
            )
        )
        let files = files(flow)
        #expect(files["checks/lint"]?.data == Data("swiftlint lint \"$FILE\"\n".utf8))
        #expect(files["checks/lint"]?.executable == false)
        #expect(files["checks/python"]?.data == Data("#!/usr/bin/python3 -I\nprint(1)\n".utf8))
        #expect(files["checks/python"]?.executable == true)
        #expect(files["checks/off"] == nil)
        #expect(files["checks/changelog"] == nil && files["checks/changelog.json"] != nil)
    }

    @Test("A flow with no line that runs at an event has no hook files; a broken raw hook is left out")
    func none() {
        let rules = Flow(slug: "a", name: "A", lines: [FlowLine(id: "r", title: "R", kind: .rule(text: "x"))])
        #expect(files(rules).isEmpty)
        let broken = Flow(
            slug: "a",
            name: "A",
            lines: [FlowLine(id: "h", title: "H", kind: .rawHook(FlowRawHook(event: "Stop", handler: "{not json")))]
        )
        #expect(files(broken).isEmpty)
    }

    @Test("Tools: names join one matcher, each pattern gets its own if; empty means every tool")
    func toolFilters() {
        typealias Filter = ClaudeToolFilters.Filter
        #expect(ClaudeToolFilters.filters("") == [Filter()])
        #expect(ClaudeToolFilters.filters("Edit, Write") == [Filter(matcher: "Edit|Write")])
        #expect(ClaudeToolFilters.filters("Edit|Write, Edit") == [Filter(matcher: "Edit|Write")])
        #expect(ClaudeToolFilters.filters("Bash: git commit*") == [Filter(matcher: "Bash", rule: "Bash(git commit *)")])
        #expect(ClaudeToolFilters.filters("Bash(npm test)") == [Filter(matcher: "Bash", rule: "Bash(npm test)")])
        #expect(ClaudeToolFilters.filters("Edit: src/*") == [Filter(matcher: "Edit", rule: "Edit(src/*)")])
        #expect(
            ClaudeToolFilters.filters("Write, Bash: git push *, Edit")
                == [Filter(matcher: "Write|Edit"), Filter(matcher: "Bash", rule: "Bash(git push *)")]
        )
    }

    @Test("Claude Code's prefix form Bash(cmd:*) keeps its colon inside the pattern")
    func toolFiltersPrefixForm() {
        typealias Filter = ClaudeToolFilters.Filter
        #expect(ClaudeToolFilters.filters("Bash(git:*)") == [Filter(matcher: "Bash", rule: "Bash(git:*)")])
        #expect(
            ClaudeToolFilters.filters("Bash(npm run test:*)") == [Filter(matcher: "Bash", rule: "Bash(npm run test:*)")]
        )
        #expect(ClaudeToolFilters.filters("mcp__x: run(a)") == [Filter(matcher: "mcp__x", rule: "mcp__x(run(a))")])
    }

    @Test("hooks.json is laid out as JSONSerialization lays it out: pretty, keys sorted, slashes as they are")
    func layout() throws {
        let text = try hooksFile()
        let written = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(with: Data(text.utf8)),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        #expect(text == (String(bytes: written, encoding: .utf8) ?? "") + "\n")
        #expect(text.contains(#""timeout" : 120"#))
    }
}
