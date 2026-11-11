import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Flow hooks")
struct FlowHooksTests {
    static let hookURL = "http://127.0.0.1:4711/hook"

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
                    FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(600))
                )
            ),
            FlowLine(
                id: "review",
                title: "Review",
                kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "")))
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

    private func hooks(_ flow: Flow) throws -> [String: [[String: Any]]] {
        let text = try #require(FlowHooks.json(for: flow, hookURL: Self.hookURL))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return try #require(object["hooks"] as? [String: [[String: Any]]])
    }

    private func handler(_ group: [String: Any]) throws -> [String: Any] {
        try #require((group["hooks"] as? [[String: Any]])?.first)
    }

    /// The fingerprint in the hook URL of line `id` of ``flow``.
    private func check(_ id: String) throws -> String {
        try #require(Self.flow.line(id)?.checkFingerprint)
    }

    @Test("A line's fingerprint changes with what it runs, its tools and its time limit, not with its title")
    func fingerprint() throws {
        let line = try #require(Self.flow.line("no-commit"))
        let fingerprint = try #require(line.checkFingerprint)
        var renamed = line
        renamed.title = "Another title"
        #expect(renamed.checkFingerprint == fingerprint)
        guard case .toolCheck(let check) = line.kind else {
            Issue.record("expected an around-tools line")
            return
        }
        for changed in [
            FlowToolCheck(timing: check.timing, tools: "Bash", action: check.action, timeLimit: check.timeLimit),
            FlowToolCheck(timing: check.timing, tools: check.tools, action: .command("x"), timeLimit: check.timeLimit),
            FlowToolCheck(timing: .after, tools: check.tools, action: check.action, timeLimit: check.timeLimit),
            FlowToolCheck(timing: check.timing, tools: check.tools, action: check.action, timeLimit: .seconds(7)),
        ] {
            var other = line
            other.kind = .toolCheck(changed)
            #expect(other.checkFingerprint != fingerprint)
        }
        #expect(FlowLine(id: "r", title: "R", kind: .rule(text: "Be brief.")).checkFingerprint == nil)
    }

    @Test("A tool call matches the line's tool names, a pattern's tool, a regular expression or every tool")
    func toolMatch() {
        #expect(ClaudeToolFilters.matches(tool: "Edit", tools: "Edit, Write"))
        #expect(!ClaudeToolFilters.matches(tool: "Bash", tools: "Edit, Write"))
        #expect(ClaudeToolFilters.matches(tool: "Bash", tools: "Bash: git commit*"))
        #expect(!ClaudeToolFilters.matches(tool: "Edit", tools: "Bash: git commit*"))
        #expect(ClaudeToolFilters.matches(tool: "mcp__drakkar__flow_get", tools: "mcp__drakkar__.*"))
        #expect(ClaudeToolFilters.matches(tool: "Read", tools: ""))
        #expect(!ClaudeToolFilters.matches(tool: nil, tools: "Edit"))
    }

    @Test("Each line gets its event, matcher, if and timeout; disabled lines and rules none")
    func entries() throws {
        let hooks = try hooks(Self.flow)
        #expect(
            Set(hooks.keys) == [
                "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SubagentStop", "Notification",
            ]
        )

        let prompt = try #require(hooks["UserPromptSubmit"])
        #expect(prompt.count == 2)
        let branch = try handler(prompt[0])
        #expect(
            branch["url"] as? String == "http://127.0.0.1:4711/flow?line=branch&check=\(try check("branch"))&limit=5"
        )
        #expect(branch["timeout"] as? Int == 20)
        // The snapshot for "files changed" goes to the check's own line.
        // The snapshot's 30 s are part of the budget of a check on changed files.
        #expect(
            try handler(prompt[1])["url"] as? String
                == "http://127.0.0.1:4711/flow?line=tests&check=\(try check("tests"))&limit=630"
        )

        let before = try #require(hooks["PreToolUse"]?.first)
        #expect(before["matcher"] as? String == "Bash")
        let commit = try handler(before)
        #expect(commit["if"] as? String == "Bash(git commit *)")
        #expect(commit["timeout"] as? Int == 135)

        let after = try #require(hooks["PostToolUse"]?.first)
        #expect(after["matcher"] as? String == "Edit|Write")
        #expect(try handler(after)["if"] == nil)

        let stop = try #require(hooks["Stop"])
        #expect(stop.count == 2)
        #expect(stop.allSatisfy { $0["matcher"] == nil })
        #expect(try handler(stop[0])["timeout"] as? Int == 645)

        let done = try #require(hooks["SubagentStop"]?.first)
        #expect(done["matcher"] as? String == "^drakkar:reviewer$")

        let raw = try #require(hooks["Notification"]?.first)
        #expect(raw["matcher"] as? String == "idle_prompt")
        #expect(try handler(raw) as? [String: String] == ["type": "command", "command": "say done"])
    }

    @Test("Drakkar's hooks carry the headers through allowedEnvVars, never the token itself")
    func headers() throws {
        let text = try #require(FlowHooks.json(for: Self.flow, hookURL: Self.hookURL))
        let hook = try handler(try #require(try hooks(Self.flow)["Stop"]?.first))
        #expect(hook["type"] as? String == "http")
        #expect(
            hook["headers"] as? [String: String] == [
                "X-Drakkar-Token": "${DRAKKAR_TOKEN}", "X-Drakkar-Agent": "${DRAKKAR_AGENT_ID}",
            ]
        )
        #expect(hook["allowedEnvVars"] as? [String] == ["DRAKKAR_TOKEN", "DRAKKAR_AGENT_ID"])
        #expect(!text.contains("\"t\""))
    }

    @Test("A flow with no line that runs at an event has no hooks file; a broken raw hook is left out")
    func none() {
        let rules = Flow(slug: "a", name: "A", lines: [FlowLine(id: "r", title: "R", kind: .rule(text: "x"))])
        #expect(FlowHooks.json(for: rules, hookURL: Self.hookURL) == nil)
        let broken = Flow(
            slug: "a",
            name: "A",
            lines: [FlowLine(id: "h", title: "H", kind: .rawHook(FlowRawHook(event: "Stop", handler: "{not json")))]
        )
        #expect(FlowHooks.json(for: broken, hookURL: Self.hookURL) == nil)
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
        let text = try #require(FlowHooks.json(for: Self.flow, hookURL: Self.hookURL))
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let written = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        #expect(text == (String(bytes: written, encoding: .utf8) ?? "") + "\n")
        #expect(text.contains(#""timeout" : 135"#))
    }

    @Test("The builder adds hooks.json once the hooks' URL is known, and rebuilds when it changes")
    func builder() async throws {
        let folder = try LocalDisk().makeFolder(named: "flow-hooks")
        defer { try? FileManager.default.removeItem(at: folder) }
        let builder = FlowPluginBuilder(setup: FlowPluginSetup(root: folder), platform: InProcessHost.systemPlatform)
        let file = builder.builtFolder(of: "work").appending(path: "hooks/hooks.json").path(percentEncoded: false)
        try await builder.build(Self.flow)
        #expect(!FileManager.default.fileExists(atPath: file))

        await builder.useHookURL(Self.hookURL)
        try await builder.build(Self.flow)
        #expect(
            String(bytes: FileManager.default.contents(atPath: file) ?? Data(), encoding: .utf8)?.contains(":4711/flow")
                == true
        )

        await builder.useHookURL("http://127.0.0.1:5000/hook")
        try await builder.build(Self.flow)
        #expect(
            String(bytes: FileManager.default.contents(atPath: file) ?? Data(), encoding: .utf8)?.contains(":5000/flow")
                == true
        )
    }
}
