import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The checks of the old flow format as Claude Code runs what they became: each command of `hooks.json` by `sh -c`, the
/// hook's JSON on stdin.
@Suite("Old flow checks as hooks", .hangGuard)
struct OldFlowCheckScriptTests {
    private struct Plugin {
        static let processes = SystemProcessRunner()
        let temp: TempFolder
        let folder: URL
        let project: URL

        init(_ line: OldFlowLine) throws {
            // A space, as in Application Support.
            temp = try TempFolder()
            project = try temp.folder("the project")
            let hook = try #require(OldFlowHooks.hook(of: line, named: line.id))
            let place = FlowPlace(agent: .claude, kind: .hook, name: line.id)
            let flow = Flow(slug: "w", name: "W", lines: [FlowLine(place, text: hook.text, files: hook.files)])
            folder = try temp.folder("Application Support/plugin")
            for (path, file) in ClaudeFlowPlugin.files(of: flow) {
                let url = folder.appending(path: path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try file.data.write(to: url)
                #expect(chmod(url.path(percentEncoded: false), file.executable ? 0o555 : 0o444) == 0)
            }
        }

        func run(_ event: String, _ input: String, environment: [String: String] = [:]) async throws -> ProcessResult {
            let file = folder.appending(path: "hooks/hooks.json").path(percentEncoded: false)
            let hooks = try JSONDecoder().decode(
                JSONValue.self,
                from: try #require(FileManager.default.contents(atPath: file))
            )
            let handler = try #require(hooks["hooks"]?[event]?.arrayValue?.first?["hooks"]?.arrayValue?.first)
            let root = folder.path(percentEncoded: false)
            let command = try #require(handler["command"]?.stringValue)
                .replacing("${CLAUDE_PLUGIN_ROOT}", with: root.hasSuffix("/") ? String(root.dropLast()) : root)
            return try await Plugin.processes.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", command],
                    environment: ["CLAUDE_PROJECT_DIR": project.path(percentEncoded: false)]
                        .merging(environment) { _, given in given },
                    input: Data(input.utf8)
                )
            )
        }
    }

    private static func line(_ kind: OldFlowLine.Kind) -> OldFlowLine {
        OldFlowLine(id: "gate", title: "The \"gate\" $HOME", enabled: true, about: "", kind: kind)
    }

    private static func tool(_ timing: OldToolCheck.Timing, _ command: String) -> OldFlowLine {
        line(.toolCheck(OldToolCheck(timing: timing, tools: "Edit", action: .command(command))))
    }

    private static let editInput = #"{"tool_name":"Edit","tool_input":{"file_path":"/tmp/a b.swift","new_string":"x"}}"#

    @Test(
        "Around a tool any failure exits 2 with the output, a pass says nothing",
        arguments: [
            (OldToolCheck.Timing.before, "PreToolUse"), (.after, "PostToolUse"),
            (.afterFailure, "PostToolUseFailure"),
        ]
    )
    func aroundTools(timing: OldToolCheck.Timing, event: String) async throws {
        let failing = try Plugin(Self.tool(timing, "echo out; echo broken >&2; exit 1"))
        let failed = try await failing.run(event, Self.editInput)
        #expect(failed.status == 2)
        #expect(failed.stdout.isEmpty)
        let head = "Check \u{201C}The \"gate\" $HOME\u{201D} failed (exit status 1).\n\n"
        #expect(failed.stderrText == head + "out\nbroken\n")

        let passed = try await Plugin(Self.tool(timing, "echo fine")).run(event, Self.editInput)
        #expect(passed.status == 0 && passed.stdout.isEmpty && passed.stderr.isEmpty)
    }

    @Test("A command that starts with #! runs by that line, never by sh, which would deny every edit")
    func program() async throws {
        let command = "#!/usr/bin/awk -f\nBEGIN { print \"by awk\"; exit 1 }"
        let failed = try await Plugin(Self.tool(.before, command)).run("PreToolUse", Self.editInput)
        #expect(failed.status == 2)
        #expect(failed.stderrText.contains("(exit status 1).\n\nby awk"))
        let passing = "#!/usr/bin/awk -f\nBEGIN { exit 0 }"
        #expect(try await Plugin(Self.tool(.before, passing)).run("PreToolUse", Self.editInput).status == 0)
    }

    @Test("The command gets the hook on stdin, runs where the session started and sees no token of Drakkar's")
    func surroundings() async throws {
        let plugin = try Plugin(Self.tool(.before, #"cat; pwd; echo "token:$DRAKKAR_TOKEN:"; exit 1"#))
        let failed = try await plugin.run("PreToolUse", Self.editInput, environment: ["DRAKKAR_TOKEN": "s3cret"])
        #expect(failed.stderrText.contains(Self.editInput))
        #expect(failed.stderrText.contains("/the project\n"))
        #expect(failed.stderrText.contains("token::"))
    }

    @Test(
        "After a tool the edited file is $FILE, the call's own and unescaped",
        arguments: [
            (
                #"{"tool_input":{"file_path":"/tmp/a b.swift"},"tool_response":{"file_path":"/other"}}"#,
                "/tmp/a b.swift"
            ),
            (#"{"tool_input":{"content":"\"file_path\":\"/fake\"","file_path":"/tmp/й\"q\\.txt"}}"#, #"/tmp/й"q\.txt"#),
            (#"{"tool_input":{"command":"ls"}}"#, ""),
            (#"{"tool_input":{"query":"x"},"tool_response":{"file_path":"/other"}}"#, ""),
        ]
    )
    func editedFile(input: String, file: String) async throws {
        let plugin = try Plugin(Self.tool(.after, #"printf '[%s]' "$FILE"; exit 1"#))
        #expect(try await plugin.run("PostToolUse", input).stderrText.contains("[\(file)]"))
    }

    @Test("On a message the output is context whatever the status: exit 2 would erase the user's prompt")
    func message() async throws {
        func run(_ command: String) async throws -> ProcessResult {
            try await Plugin(Self.line(.messageCommand(OldCommand(command: command))))
                .run("UserPromptSubmit", #"{"prompt":"hi"}"#)
        }
        let name = "Flow line \u{201C}The \"gate\" $HOME\u{201D}"
        let fine = try await run("echo main")
        #expect(fine.status == 0 && fine.stdoutText == "Output of \(name):\nmain\n")
        let failed = try await run("echo oops >&2; exit 2")
        #expect(failed.status == 0 && failed.stderr.isEmpty)
        #expect(failed.stdoutText == "Output of \(name) (exit status 2):\noops\n")
        #expect(try await run("exit 3").stdoutText == "Output of \(name) (exit status 3).\n")
        #expect(try await run("true").stdout.isEmpty)
    }

    @Test(
        "Before finishing and after a role a failure sends the agent back once: a held stop is let go",
        arguments: [
            (OldFlowLine.Kind.finishCheck(OldFinishCheck(action: .command("echo red; exit 1"))), "Stop"),
            (.roleDone(OldRoleDone(role: "reviewer", command: "echo red; exit 1")), "SubagentStop"),
        ]
    )
    func finish(kind: OldFlowLine.Kind, event: String) async throws {
        let plugin = try Plugin(Self.line(kind))
        let failed = try await plugin.run(event, #"{"stop_hook_active":false}"#)
        #expect(failed.status == 2 && failed.stderrText.contains("red"))
        let quoted = #"{"last_assistant_message":"\"stop_hook_active\":true","stop_hook_active":false}"#
        #expect(try await plugin.run(event, quoted).status == 2)
        for held in [#"{"stop_hook_active":true}"#, #"{"stop_hook_active": true}"#] {
            let let_go = try await plugin.run(event, held)
            #expect(let_go.status == 0 && let_go.stderr.isEmpty)
        }
    }

    @Test("A reminder is additionalContext; before finishing it comes once")
    func reminder() async throws {
        let text = "Use \"feat:\" — и по делу."
        let before = try await Plugin(
            Self.line(.toolCheck(OldToolCheck(timing: .before, tools: "Bash", action: .reminder(text))))
        ).run("PreToolUse", Self.editInput)
        let output = try JSONDecoder().decode(JSONValue.self, from: before.stdout)
        #expect(before.status == 0)
        #expect(output["hookSpecificOutput"]?["hookEventName"] == "PreToolUse")
        #expect(output["hookSpecificOutput"]?["additionalContext"]?.stringValue == text)

        let finish = try Plugin(Self.line(.finishCheck(OldFinishCheck(action: .reminder(text)))))
        #expect(try await finish.run("Stop", #"{"stop_hook_active":false}"#).stdoutText.contains(#""Stop""#))
        #expect(try await finish.run("Stop", #"{"stop_hook_active":true}"#).stdout.isEmpty)
    }

    // Workaround: swift-corelibs Process tells of an exit only once every descendant is gone. Remove when it does not.
    #if os(macOS)
        @Test(
            "A program the command leaves running does not hold the check, and nothing is left in the temporary folder"
        )
        func leavesServer() async throws {
            let plugin = try Plugin(Self.tool(.before, "sleep 30 & echo $!; exit 1"))
            let folder = try plugin.temp.folder("tmp").path(percentEncoded: false)
            let started = ContinuousClock.now
            let failed = try await plugin.run("PreToolUse", Self.editInput, environment: ["TMPDIR": folder])
            #expect(failed.status == 2)
            #expect(ContinuousClock.now - started < .seconds(20))
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder).isEmpty)
            let pid = try #require(failed.stderrText.split(separator: "\n").last.flatMap { Int32($0) })
            #expect(kill(pid, SIGKILL) == 0)
        }
    #endif

    @Test("An input larger than the system lets into an environment is read whole, whatever the user exports")
    func largeInput() async throws {
        let plugin = try Plugin(Self.tool(.before, "wc -c; exit 1"))
        let input = #"{"tool_input":{"content":"\#(String(repeating: "x", count: 2_000_000))"}}"#
        let names = ["input", "output", "files", "shown", "name", "status"]
        let environment = Dictionary(uniqueKeysWithValues: names.map { ($0, "mine") })
        #expect(
            try await plugin.run("PreToolUse", input, environment: environment).stderrText.contains(
                "\(input.utf8.count)"
            )
        )
    }

    @Test("Of a long output the agent gets the end, from the start of a line")
    func longOutput() async throws {
        let command = #"i=0; while [ $i -lt 2000 ]; do echo "строка $i"; i=$((i+1)); done; exit 1"#
        let failed = try await Plugin(Self.tool(.before, command)).run("PreToolUse", Self.editInput)
        let lines = failed.stderrText.split(separator: "\n").dropFirst()
        #expect(lines.last == "строка 1999")
        #expect(lines.allSatisfy { $0.hasPrefix("строка ") })
        #expect((7000...8300).contains(failed.stderr.count))
    }

    // MARK: - A script of the user's

    private static let commentsLine: OldFlowLine = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Fixtures/OldFlows/default/bez-lisnih-kommentariev.md")
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)),
            let line = try? OldFlowFile.parseLine(data, id: "no-needless-comments", reserved: [])
        else { fatalError("The fixture \(file) does not read") }
        return line
    }()

    @Test(
        "A Python check that remembers its objections: a clean edit passes, a comment is denied, the repeat passes",
        .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"))
    )
    func needlessComments() async throws {
        let plugin = try Plugin(Self.commentsLine)
        let project = plugin.project.path(percentEncoded: false)
        let made = try await Plugin.processes.run(
            ProcessRequest(executable: "/usr/bin/env", arguments: ["git", "init", "-q", project])
        )
        #expect(made.status == 0)
        func edit(_ text: String) async throws -> ProcessResult {
            let input: JSONValue = [
                "tool_name": "Edit", "cwd": .string(project),
                "tool_input": [
                    "file_path": .string(project + "main.swift"), "old_string": "let a = 1",
                    "new_string": .string(text),
                ],
            ]
            return try await plugin.run(
                "PreToolUse",
                String(bytes: try JSONEncoder().encode(input), encoding: .utf8) ?? ""
            )
        }
        #expect(try await edit("let a = 2").status == 0)
        let denied = try await edit("// Sets a.\nlet a = 2")
        #expect(denied.status == 2)
        #expect(denied.stderrText.contains("it adds comments") && denied.stderrText.contains("// Sets a."))
        #expect(try await edit("// Sets a.\nlet a = 2").status == 0)
        #expect(try await edit("// Another one.\nlet a = 2").status == 2)
    }
}
