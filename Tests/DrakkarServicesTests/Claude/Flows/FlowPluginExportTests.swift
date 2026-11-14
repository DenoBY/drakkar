import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Flow export")
struct FlowPluginExportTests {
    private static let flow = Flow(
        slug: "strict-review",
        name: "Strict review",
        lines: [
            FlowLine(id: "plan", title: "Plan first", kind: .rule(text: "Write a plan \"first\".")),
            FlowLine(
                id: "notes",
                title: "notes",
                kind: .skill(
                    FlowSkill(
                        name: "notes",
                        when: "Notes",
                        body: "Write.",
                        files: [FlowSkillFolder.file(path: "bin/x.sh", data: Data("echo\n".utf8), executable: true)]
                    )
                )
            ),
            FlowLine(
                id: "reviewer",
                title: "Reviewer",
                kind: .role(FlowRole(callItFor: "Reviews", instructions: "Look."))
            ),
            FlowLine(
                id: "reviewer-done",
                title: "Build",
                kind: .roleDone(FlowRoleDone(role: "reviewer", command: "swift build", timeLimit: .seconds(300)))
            ),
            FlowLine(id: "status", title: "Status", kind: .messageCommand(FlowCommand(command: "git status --short"))),
            FlowLine(
                id: "commit",
                title: "Commit style",
                kind: .toolCheck(
                    FlowToolCheck(timing: .before, tools: "Bash: git commit*", action: .reminder("Use 'feat:'."))
                )
            ),
            FlowLine(
                id: "format",
                title: "Format",
                kind: .toolCheck(
                    FlowToolCheck(timing: .after, tools: "Edit, Write", action: .command(#"swift format -i "$FILE""#))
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
                kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "Check \"it\".")))
            ),
            FlowLine(
                id: "precompact",
                title: "Notes",
                kind: .rawHook(
                    FlowRawHook(event: "PreCompact", handler: #"{"type": "command", "command": "./save.sh"}"#)
                )
            ),
            FlowLine(id: "off", title: "Off", enabled: false, kind: .messageCommand(FlowCommand(command: "rm -rf x"))),
            FlowLine(id: "team", title: "team-conventions", kind: .plugin(name: "team-conventions")),
        ]
    )

    private static var files: [String: String] {
        let plugin = ImportedFlowPlugin(
            slug: "team-conventions",
            source: .git("https://github.com/acme/claude-conventions.git"),
            contents: FlowPluginContents(name: "team-conventions", skills: 4),
            allowKey: nil,
            isAllowed: true,
            loadedFolder: nil
        )
        return FlowPluginExport.files(of: flow, imported: [plugin])
    }

    private static func hooks(_ event: String) throws -> [[String: Any]] {
        let data = Data(try #require(files["hooks/hooks.json"]).utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(object["hooks"] as? [String: Any])
        return hooks[event] as? [[String: Any]] ?? []
    }

    @Test("The export names nothing of Drakkar's server: no URL, port, token or headers")
    func noDrakkarServer() {
        for (path, text) in Self.files {
            for word in ["127.0.0.1", "localhost", "/flow?", "X-Drakkar", "DRAKKAR_", "allowedEnvVars", "http"] {
                #expect(!text.contains(word), "\(path) has \(word)")
            }
        }
    }

    @Test("The plugin is named after the flow; skills and roles as Drakkar builds them; rules in a file")
    func layout() throws {
        let files = Self.files
        #expect(files[".claude-plugin/plugin.json"]?.contains(#""name" : "strict-review""#) == true)
        #expect(files["skills/notes/SKILL.md"] != nil)
        #expect(files["agents/reviewer.md"] != nil)
        #expect(
            files["rules.md"]
                == "Rules of the flow \"Strict review\" for this project; follow them.\n\n## Plan first\nWrite a plan \"first\".\n"
        )
        let start = try Self.hooks("SessionStart")
        let command = try #require((start.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        #expect(command == #"cat "${CLAUDE_PLUGIN_ROOT}/rules.md""#)
        #expect(files["checks/off.sh"] == nil)
        #expect(files["README.md"]?.contains("team-conventions — git · github.com/acme/claude-conventions") == true)
    }

    @Test("Command checks become command hooks with their events, matchers, if and time limits")
    func commandHooks() throws {
        let files = Self.files
        #expect(files["checks/format.sh"] == "swift format -i \"$FILE\"\n")
        #expect(files["checks/tests.sh"] == "swift test\n")
        let post = try #require(try Self.hooks("PostToolUse").first)
        #expect(post["matcher"] as? String == "Edit|Write")
        let format = try #require((post["hooks"] as? [[String: Any]])?.first)
        #expect(format["command"] as? String == #"sh "${CLAUDE_PLUGIN_ROOT}/scripts/check.sh" block format"#)
        #expect(format["timeout"] as? Int == 120)

        let pre = try #require(try Self.hooks("PreToolUse").first)
        #expect(pre["matcher"] as? String == "Bash")
        let commit = try #require((pre["hooks"] as? [[String: Any]])?.first)
        #expect(commit["if"] as? String == "Bash(git commit *)")
        #expect(files["checks/commit.json"]?.contains(#""additionalContext":"Use 'feat:'.""#) == true)

        let stop = try Self.hooks("Stop").compactMap { ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String }
        #expect(stop.contains(#"sh "${CLAUDE_PLUGIN_ROOT}/scripts/check.sh" block tests changed"#))
        #expect(files["checks/review.json"]?.contains("Run the strict-review:reviewer subagent") == true)
        let prompts = try Self.hooks("UserPromptSubmit").compactMap {
            ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String
        }
        #expect(prompts.contains(#"sh "${CLAUDE_PLUGIN_ROOT}/scripts/changed.sh" snapshot"#))
        let done = try #require(try Self.hooks("SubagentStop").first)
        #expect(done["matcher"] as? String == "^strict-review:reviewer$")
        #expect(try Self.hooks("PreCompact").first != nil)
        #expect(files["scripts/check.sh"] != nil && files["scripts/changed.sh"] != nil)
    }

    @Test("A set that is off exports its own lines that are on, named after the set, its About as description")
    func setExport() throws {
        let checking = FlowSet(id: "checking", name: "Checking", about: "Checks before finishing.", enabled: false)
        var flow = Self.flow
        flow.sets = [checking]
        for index in flow.lines.indices where ["notes", "tests", "review", "off"].contains(flow.lines[index].id) {
            flow.lines[index].set = "checking"
        }
        #expect(flow.part(ofSet: "missing") == nil)
        let part = try #require(flow.part(ofSet: "checking"))
        #expect(part.lines.map(\.id) == ["notes", "tests", "review", "off"])
        let files = FlowPluginExport.files(of: part, imported: [], label: .set(checking, of: flow))

        let manifest = try #require(files[".claude-plugin/plugin.json"])
        #expect(manifest.contains(#""name" : "checking""#))
        #expect(manifest.contains(#""description" : "Checks before finishing.""#))
        #expect(files["skills/notes/SKILL.md"] != nil)
        #expect(files["checks/tests.sh"] == "swift test\n")
        #expect(files["checks/review.json"]?.contains("Run the checking:reviewer subagent") == true)
        for left in ["agents/reviewer.md", "rules.md", "checks/off.sh", "checks/status.sh", "checks/reviewer-done.sh"] {
            #expect(files[left] == nil, "\(left)")
        }
        let readme = try #require(files["README.md"])
        let origin = "made from the set \u{201C}Checking\u{201D} of the Drakkar flow \u{201C}Strict review\u{201D}"
        #expect(readme.contains(origin))
        let roles =
            "not part of this plugin; add each yourself as `agents/<role>.md` in this folder, so it is "
            + "`checking:<role>`:\n\n- reviewer\n"
        #expect(readme.contains(roles))
        #expect(!readme.contains("team-conventions"))

        // Without an About the description names the set; the whole flow names no missing role.
        let bare = FlowSet(id: "checking", name: "Checking")
        #expect(FlowExportLabel.set(bare, of: flow).description.contains("the set \u{201C}Checking\u{201D}"))
        #expect(Self.files["README.md"]?.contains("not part of this plugin") == false)
    }

    @Test("check.sh: a failing command exits 2 with its output; a held Stop is let go")
    func checkScript() async throws {
        let temp = try TempFolder()
        try temp.write(FlowPluginExport.checkScript, to: "scripts/check.sh")
        try temp.write("echo broken; exit 3\n", to: "checks/fail.sh")
        let runner = SystemProcessRunner(environment: TestEnvironment.inherited)
        func run(_ input: String) async throws -> ProcessResult {
            try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [temp.url.appending(path: "scripts/check.sh").path, "block", "fail"],
                    environment: ["CLAUDE_PLUGIN_ROOT": temp.url.path(percentEncoded: false)],
                    input: Data(input.utf8)
                )
            )
        }
        let failed = try await run(#"{"hook_event_name":"Stop","stop_hook_active":false}"#)
        #expect(failed.status == 2)
        #expect(failed.stderrText.contains("Check fail failed with status 3."))
        #expect(failed.stderrText.contains("broken"))
        let held = try await run(#"{"hook_event_name":"Stop","stop_hook_active": true}"#)
        #expect(held.status == 0)
    }

    @Test("Export writes a new folder and never over an existing one")
    func write() async throws {
        let temp = try TempFolder()
        let importer = FlowPluginImporter(
            folder: AppSupportFolder(url: temp.url),
            git: TempRepository.client,
            claudeHome: temp.url
        )
        let target = temp.url.appending(path: "out/strict-review", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try await importer.export(Self.flow, imported: [], label: .flow(Self.flow), to: target)
        #expect(FileManager.default.fileExists(atPath: target.appending(path: "hooks/hooks.json").path))
        // Skill folders go whole, executable files staying executable.
        let script = target.appending(path: "skills/notes/bin/x.sh").path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o755)
        await #expect(throws: FlowPluginError.self) {
            try await importer.export(Self.flow, imported: [], label: .flow(Self.flow), to: target)
        }
    }
}
