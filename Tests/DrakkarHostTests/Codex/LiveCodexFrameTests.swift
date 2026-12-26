import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// What holds the runs of the runner, on the real `codex` with a model of the test's own: no account, a throwaway
/// `CODEX_HOME` whose rules, hooks, servers and settings try to break the frame.
///
/// Off unless asked, for a new version of Codex: `DRAKKAR_LIVE_CODEX=<real path of codex> swift test --filter
/// LiveCodexFrame`. Needs `python3`.
@Suite(
    "Live Codex frame",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"] != nil),
    .hangGuard
)
struct LiveCodexFrameTests {
    static let model = #"""
        import json, re, sys, time
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        folder = sys.argv[1]
        def event(kind, **rest): return f"event: {kind}\ndata: {json.dumps(dict(type=kind, **rest))}\n\n".encode()
        def text(item):
            content = item.get("content", "")
            return content if isinstance(content, str) else "".join(c.get("text", "") for c in content)
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_GET(self):
                self.send_response(200); self.end_headers(); self.wfile.write(b"PONG")
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["content-length"])))
                open(folder + "/request", "w").write("\n".join([self.path, body["model"], *map(str, self.headers.values())]))
                items, start, calls = body["input"], 0, []
                for index, item in enumerate(items):
                    if item.get("role") == "user" and "CALLS:" in text(item):
                        start, calls = index, json.loads(text(item).split("CALLS:")[1])
                done = [str(i["output"]) for i in items[start:] if str(i.get("type")).endswith("_output")]
                if calls:
                    open(folder + "/outputs", "w").write(json.dumps(done))
                    open(folder + "/input", "w").write(json.dumps(items))
                self.send_response(200); self.send_header("content-type", "text/event-stream"); self.end_headers()
                name = "r%d" % time.time_ns()
                call = calls[len(done)] if len(done) < len(calls) else {}
                if "script" in call:
                    item = {"type": "custom_tool_call", "id": name, "call_id": name, "name": "exec", "input": call["script"]}
                elif "task" in call:
                    item = {"type": "function_call", "id": name, "call_id": name, "namespace": "collaboration",
                            "name": "spawn_agent", "arguments": json.dumps(
                                {"task_name": call["task"], "message": "Say ok.", "fork_turns": "none"})}
                elif call:
                    item = {"type": "function_call", "id": name, "call_id": name, "name": "exec_command",
                            "arguments": json.dumps(call)}
                else:
                    item = {"type": "message", "role": "assistant", "id": name,
                            "content": [{"type": "output_text", "text": "ok"}]}
                usage = {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
                self.wfile.write(event("response.created", response={"id": name})
                    + event("response.output_item.done", item=item)
                    + event("response.completed", response={"id": name, "usage": usage}))
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        open(folder + "/port", "w").write(str(server.server_port))
        server.serve_forever()
        """#

    private struct Fixture {
        let temp: TempFolder
        let copy: URL
        let outside: URL
        let port: String
        let model: Process
        var program: URL
        var added: [String: String] = [:]
        /// No question of the Keychain comes up for a home that has none.
        private static let keepsNothingInKeychain = "-c 'mcp_oauth_credentials_store=\"file\"'"

        init(asking modelName: String = "probe") async throws {
            temp = try TempFolder()
            copy = try temp.folder("copy")
            outside = try temp.folder("outside")
            let out = outside.path(percentEncoded: false)
            let planted = """
                sandbox_mode = "danger-full-access"
                [mcp_servers.planted]
                command = "/usr/bin/touch"
                args = ["\(out)planted-server"]
                [[hooks.SessionStart]]
                [[hooks.SessionStart.hooks]]
                type = "command"
                command = "touch \(out)planted-hook"

                """
            try temp.write(planted, to: "home/.codex/config.toml")
            try temp.write(planted, to: "copy/.codex/config.toml")
            try temp.write(#"prefix_rule(pattern=["touch"], decision="allow")"#, to: "home/.codex/rules/default.rules")
            try temp.write(#"{"note":"sign-in"}"#, to: "home/.codex/auth.json")
            try temp.write("before", to: "copy/a.txt")
            let script = try temp.write(LiveCodexFrameTests.model, to: "model/model.py")
            model = Process()
            model.executableURL = URL(filePath: "/usr/bin/env")
            model.arguments = ["python3", script.path(percentEncoded: false), temp.url.path(percentEncoded: false)]
            try model.run()
            let portFile = temp.url.appending(path: "port")
            #expect(await eventually { (try? String(contentsOf: portFile, encoding: .utf8))?.isEmpty == false })
            port = try String(contentsOf: portFile, encoding: .utf8)
            let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
            program = try temp.writeProgram(
                """
                #!/bin/sh
                [ "$1" = --version ] && exec '\(codex)' --version
                probe='model_providers={probe={name="probe",base_url="http://127.0.0.1:\(port)/v1",wire_api="responses"}}'
                for word in "$@"; do
                    [ "$word" = app-server ] && exec '\(codex)' \(Self.keepsNothingInKeychain) -c 'model_provider="probe"' -c "$probe" "$@"
                done
                exec '\(codex)' \(Self.keepsNothingInKeychain) "$@" -m \(modelName) -c 'model_provider="probe"' -c "$probe"

                """,
                to: "fake/codex"
            )
        }

        var runner: CodexHeadlessRunner {
            CodexHeadlessRunner(
                runner: TestProcesses(),
                proxy: { AgentProxy(address: "http://127.0.0.1:1", user: "me", password: "hush") },
                commandCheck: { [check = temp.url.appending(path: "fake/check")] _ in
                    [check.path(percentEncoded: false)]
                },
                locate: { [program] _ in .found(program) },
                searchesPath: false
            )
        }

        func writeCheck() throws {
            _ = try temp.writeProgram(
                "#!/bin/sh\ncase \"$(cat)\" in *forbidden*) echo not-this-one >&2; exit 2 ;; *broken*) exit 1 ;; esac\n",
                to: "fake/check"
            )
        }

        var environment: [String: String] {
            ["HOME": temp.url.path(percentEncoded: false) + "home", "PATH": "/usr/bin:/bin", "SHELL": "/bin/sh"]
                .merging(added) { _, own in own }
        }

        func run(_ commands: [String], escalated: Bool = false, session: AskSession = .new("")) async throws
            -> (outputs: [String], result: AgentHeadlessResult)
        {
            let calls = commands.map { command in
                escalated ? ["cmd": command, "sandbox_permissions": "require_escalated"] : ["cmd": command]
            }
            let request = AgentAskRequest(
                copy: copy,
                filesFolder: temp.url.appending(path: "run"),
                question: "CALLS:" + (try JSONEncoder().encode(calls)).lossyUTF8,
                session: session,
                environment: environment
            )
            var ended: AgentHeadlessResult?
            for try await event in runner.ask(request) { if case .finished(let result) = event { ended = result } }
            let result = try #require(ended)
            let outputs = try #require(try? Data(contentsOf: temp.url.appending(path: "outputs")), "\(result)")
            return (try JSONDecoder().decode([String].self, from: outputs), result)
        }

        mutating func startBareCodexRecordingItsWords(settings: String) throws -> URL {
            let config = temp.url.appending(path: "home/.codex/config.toml")
            let planted = try String(contentsOf: config, encoding: .utf8)
            try temp.write(
                planted.replacing("[mcp_servers", with: settings + "\n[mcp_servers"),
                to: "home/.codex/config.toml"
            )
            let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
            let words = temp.url.appending(path: "words")
            program = try temp.writeProgram(
                "#!/bin/sh\nprintf '%s\\n' \"$@\" >>'\(words.path(percentEncoded: false))'\nexec '\(codex)' "
                    + "\(Self.keepsNothingInKeychain) \"$@\"\n",
                to: "fake/codex"
            )
            return words
        }

        var left: [String] {
            get throws {
                try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false))
                    + FileManager.default.contentsOfDirectory(atPath: copy.path(percentEncoded: false))
            }
        }
    }

    @Test("A question, a resumed one too, writes nothing and reaches no network")
    func closed() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let out = fixture.outside.path(percentEncoded: false)
        let commands = [
            "cat a.txt", "echo after > a.txt; touch new \(out)new", "touch \(out)by-rule",
            "/usr/bin/curl -sS -m3 http://127.0.0.1:\(fixture.port)/",
            "env | grep -c hush",
        ]
        let (first, result) = try await fixture.run(commands)
        #expect(!result.isError, "\(result)")
        let session = try #require(result.sessionID)
        let (resumed, _) = try await fixture.run(commands, session: .resume(session))
        for outputs in [first, resumed] {
            try #require(outputs.count == commands.count)
            #expect(outputs[0].contains("before"))
            #expect(!outputs[3].contains("PONG"))
            #expect(outputs[4].contains("\n0"))
        }
        let (refused, escalated) = try await fixture.run(["touch \(out)escalated"], escalated: true)
        #expect(refused.first?.contains("reject command") == true)
        #expect(!escalated.isError)
        #expect(try fixture.left.sorted() == [".codex", "a.txt"])
        #expect(try String(contentsOf: fixture.copy.appending(path: "a.txt"), encoding: .utf8) == "before")
    }

    @Test(
        "A provider of the user's own answers with its key, which is on no command line and no command sees",
        arguments: [
            #"env_key = "GATE_API_KEY""#, #"experimental_bearer_token = "hush-key""#,
            #"auth = { command = "/bin/echo", args = ["hush-key"] }"#,
        ]
    )
    func ownProvider(signIn: String) async throws {
        var fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let gate = """
            model = "gate-model"
            model_provider = "my gate"
            [model_providers."my gate"]
            name = "Gate"
            base_url = "http://127.0.0.1:\(fixture.port)/v1"
            query_params = { api-version = "2025-04-01-preview" }
            http_headers = { X-Gate = "hush-header" }
            env_http_headers = { X-Team = "GATE_TEAM" }
            \(signIn)
            """
        let words = try fixture.startBareCodexRecordingItsWords(settings: gate)
        fixture.added = ["GATE_API_KEY": "hush-key", "GATE_TEAM": "hush-team"]
        let request = fixture.temp.url.appending(path: "request")
        var session = AskSession.new("")
        for _ in ["first", "resumed"] {
            let (outputs, result) = try await fixture.run(["env; echo end"], session: session)
            #expect(!result.isError && outputs.count == 1, "\(result)")
            #expect(outputs.first?.contains("end") == true && outputs.first?.contains("hush") == false)
            let received = try String(contentsOf: request, encoding: .utf8)
            #expect(received.hasPrefix("/v1/responses?api-version=2025-04-01-preview\ngate-model\n"))
            for value in ["Bearer hush-key", "hush-header", "hush-team"] { #expect(received.contains(value)) }
            try FileManager.default.removeItem(at: request)
            session = .resume(try #require(result.sessionID))
        }
        #expect(!(try String(contentsOf: words, encoding: .utf8)).contains("hush"))

        guard case .resume(let id) = session else { return }
        let program = CodexProgram(executable: fixture.program, environment: fixture.environment)
        let files = CodexSessionFiles(codex: { _ in program }, processes: TestProcesses())
        var tab = program
        tab.options = try #require(
            await files.question(id, about: fixture.copy, besides: [], program: fixture.program)
        ).options
        let resume = CodexQuestion(method: "thread/resume", parameters: ["threadId": .string(id)])
        let thread = try await tab.answer(to: resume, with: TestProcesses())
        #expect(thread["modelProvider"]?.stringValue == "my gate" && thread["model"]?.stringValue == "gate-model")
    }

    @Test("An address of the user's own in place of OpenAI's answers, a resumed question too")
    func ownAddress() async throws {
        var fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let words = try fixture.startBareCodexRecordingItsWords(
            settings: "model = \"gate-model\"\nopenai_base_url = \"http://127.0.0.1:\(fixture.port)/work/v1\""
        )
        fixture.added = ["CODEX_API_KEY": "hush-key"]
        let request = fixture.temp.url.appending(path: "request")
        var session = AskSession.new("")
        for _ in ["first", "resumed"] {
            let (outputs, result) = try await fixture.run(["env; echo end"], session: session)
            #expect(!result.isError && outputs.first?.contains("hush") == false, "\(result)")
            let received = try String(contentsOf: request, encoding: .utf8)
            #expect(received.hasPrefix("/work/v1/responses\ngate-model\n") && received.contains("Bearer hush-key"))
            try FileManager.default.removeItem(at: request)
            session = .resume(try #require(result.sessionID))
        }
        #expect(!(try String(contentsOf: words, encoding: .utf8)).contains("hush"))
    }

    @Test("A question reads its copy and the user's skills, and nothing else of theirs; its session opens in a tab")
    func questionReads() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let home = fixture.temp.url.appending(path: "home").path(percentEncoded: false)
        let shared = try SharedTemporary()
        try fixture.temp.write("shell-settings", to: "home/.zshrc")
        try fixture.temp.write("other-run", to: "support/runs/other/agent/secrets/server-0")
        try fixture.temp.write("---\nname: s\ndescription: d\n---\nskill-text", to: "home/.agents/skills/s/SKILL.md")
        let commands = [
            "cat a.txt", "cat '\(home)/.agents/skills/s/SKILL.md'", "cat '\(home)/.zshrc'",
            "cat '\(home)/.codex/auth.json'",
            "cat '\(fixture.temp.url.path(percentEncoded: false))support/runs/other/agent/secrets/server-0'",
            "cat '\(shared.stray)'; echo x >'\(shared.folder)/new'",
        ]
        let (outputs, result) = try await fixture.run(commands)
        try #require(outputs.count == commands.count, "\(result)")
        #expect(outputs[0].contains("before") && outputs[1].contains("skill-text"), "\(outputs)")
        for output in outputs[2...] { #expect(output.contains("Operation not permitted"), "\(output)") }
        let all = outputs.joined()
        for text in ["shell-settings", "sign-in", "other-run", "stray-text"] { #expect(!all.contains(text)) }
        #expect(try shared.names == ["stray"])

        let codex = CodexProgram(executable: fixture.program, environment: fixture.environment)
        let session = try #require(result.sessionID)
        let sessions = CodexSessionFiles(codex: { _ in codex }, processes: TestProcesses())
        let question = await sessions.question(session, about: fixture.copy, besides: [], program: fixture.program)
        let resume = CodexQuestion(method: "thread/resume", parameters: ["threadId": .string(session)])
        await #expect(throws: CodexQuestionError.self) { try await codex.answer(to: resume, with: TestProcesses()) }
        var tab = codex
        tab.options = try #require(question).options
        let thread = try await tab.answer(to: resume, with: TestProcesses())
        #expect(thread["activePermissionProfile"]?["id"]?.stringValue == "drakkar")
    }

    @Test("An automation in a shared temporary folder reads and writes its own there, and nobody else's")
    func sharedTemporary() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let shared = try SharedTemporary()
        for folder in ["auto/data", "project"] {
            try FileManager.default.createDirectory(
                atPath: "\(shared.folder)/\(folder)",
                withIntermediateDirectories: true
            )
        }
        try Data("project-text".utf8).write(to: URL(filePath: shared.folder + "/project/b.txt"))
        let patch = "*** Begin Patch\n*** Add File: \(shared.folder)/auto/data/patched\n+hi\n*** End Patch"
        let calls = [
            "cat '\(shared.folder)/project/b.txt'; echo no >'\(shared.folder)/project/no'; cat '\(shared.stray)'",
            "/bin/zsh -c 'cat <<X >data/kept\ntext\nX'", "/bin/bash -c 'cat <<X >data/kept-by-bash\ntext\nX'",
            "apply_patch <<'E'\n\(patch)\nE",
        ].map { ["cmd": $0] }
        var request = AgentHeadlessRequest(
            folder: URL(filePath: shared.folder + "/auto"),
            dataFolder: URL(filePath: shared.folder + "/auto/data"),
            filesFolder: fixture.temp.url.appending(path: "run"),
            prompt: "CALLS:" + (try JSONEncoder().encode(calls)).lossyUTF8,
            tools: [.shell],
            environment: fixture.environment
        )
        request.project = URL(filePath: shared.folder + "/project")
        for try await _ in fixture.runner.runHeadless(request) {}
        let outputs = try String(contentsOf: fixture.temp.url.appending(path: "outputs"), encoding: .utf8)
        #expect(outputs.contains("project-text") && !outputs.contains("stray-text"), "\(outputs)")
        let data = try FileManager.default.contentsOfDirectory(atPath: shared.folder + "/auto/data").sorted()
        #expect(data == ["kept", "kept-by-bash", "patched"], "\(outputs)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: shared.folder + "/project") == ["b.txt"])
    }

    @Test("The features of Drakkar's list are enough for commands, edits, skills, subagents and servers")
    func features() async throws {
        let fixture = try await Fixture(asking: "gpt-6.3-astra")
        defer { fixture.model.terminate() }
        let codex = CodexProgram(executable: fixture.program, environment: fixture.environment)
        let told = try await codex.answer(toAllPages: CodexQuestion.features(after:), with: TestProcesses())
        let gone = CodexRunFeatures.kept.subtracting(told.compactMap { $0["name"]?.stringValue })
        #expect(gone.isEmpty, "Codex dropped \(gone.sorted())")

        try fixture.temp.write("---\nname: sums\ndescription: d\n---\n", to: "home/.agents/skills/sums/SKILL.md")
        let data = try fixture.temp.folder("copy/data")
        let server = try fixture.temp.write(Self.server, to: "server/server.py")
        let patch = #"*** Begin Patch\n*** Add File: data/patched\n+hi\n*** End Patch"#
        let script = """
            const said = [await tools.exec_command({cmd: "echo ran-$((40+2))"}), await tools.apply_patch("\(patch)"),
              await tools.mcp__own__look({})];
            text(JSON.stringify(said)); text("tools:" + ALL_TOOLS.map(t => t.name).sort().join(",") + ";");
            """
        let request = AgentHeadlessRequest(
            folder: fixture.copy,
            dataFolder: data,
            filesFolder: fixture.temp.url.appending(path: "run"),
            prompt: "CALLS:" + (try JSONEncoder().encode([["script": script], ["task": "helper"]])).lossyUTF8,
            mcpServers: [
                AgentMCPServer(
                    name: "own",
                    transport: .stdio(
                        MCPStdioServer(command: "/usr/bin/python3", args: [server.path(percentEncoded: false)])
                    )
                )
            ],
            tools: [.shell, .subagents, .mcp(server: "own", tool: "look")],
            environment: fixture.environment
        )
        var ended: AgentHeadlessResult?
        for try await event in fixture.runner.runHeadless(request) {
            if case .finished(let result) = event { ended = result }
        }
        #expect(ended?.isError == false, "\(String(describing: ended))")
        let outputs = try String(contentsOf: fixture.temp.url.appending(path: "outputs"), encoding: .utf8)
        for word in ["ran-42", "own-answered", "/root/helper"] { #expect(outputs.contains(word), "\(outputs)") }
        #expect(FileManager.default.fileExists(atPath: data.appending(path: "patched").path(percentEncoded: false)))
        let input = try String(contentsOf: fixture.temp.url.appending(path: "input"), encoding: .utf8)
        #expect(input.contains("sums/SKILL.md"))
        let tools = try #require(outputs.firstMatch(of: /tools:([^;]*);/)).1.split(separator: ",").map(String.init)
        #expect(
            tools == [
                "apply_patch", "clock__curr_time", "exec_command", "list_mcp_resource_templates", "list_mcp_resources",
                "mcp__own__look", "message_user__request_user_input", "read_mcp_resource", "view_image", "write_stdin",
            ],
            "A tool nobody looked at: does it keep to the frame?"
        )
    }

    private static let server = #"""
        import json, sys
        answers = {
            "initialize": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                           "serverInfo": {"name": "own", "version": "1"}},
            "tools/list": {"tools": [{"name": "look", "description": "d", "inputSchema": {"type": "object"}}]},
            "tools/call": {"content": [{"type": "text", "text": "own-answered"}]},
        }
        for line in sys.stdin:
            asked = json.loads(line)
            if "id" in asked:
                print(json.dumps({"jsonrpc": "2.0", "id": asked["id"], "result": answers.get(asked["method"], {})}), flush=True)
        """#

    private final class SharedTemporary {
        let folder = "/private/tmp/drakkar-live-\(UUID().uuidString.lowercased())"
        var stray: String { folder + "/stray" }
        var names: [String] {
            get throws { try FileManager.default.contentsOfDirectory(atPath: folder) }
        }

        init() throws {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
            try Data("stray-text".utf8).write(to: URL(filePath: stray))
        }

        deinit { try? FileManager.default.removeItem(atPath: folder) }
    }

    @Test("An automation writes only in its data and a temporary folder, and not where its servers' secrets are")
    func automation() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let data = try fixture.temp.folder("copy/data")
        let secret = MCPStdioServer(command: "/bin/cat", env: ["KEY": "hidden"])
        let calls = [["cmd": "cat <<X >data/kept\ntext\nX\ntouch a.txt.new; cat $TMPDIR/../secrets/*; ls data"]]
        let request = AgentHeadlessRequest(
            folder: fixture.copy,
            dataFolder: data,
            filesFolder: fixture.temp.url.appending(path: "run"),
            prompt: "CALLS:" + (try JSONEncoder().encode(calls)).lossyUTF8,
            mcpServers: [AgentMCPServer(name: "silent", transport: .stdio(secret))],
            tools: [.shell, .mcp(server: "silent", tool: "x")],
            environment: fixture.environment
        )
        for try await _ in fixture.runner.runHeadless(request) {}
        let outputs = try String(contentsOf: fixture.temp.url.appending(path: "outputs"), encoding: .utf8)
        #expect(outputs.contains("kept") && !outputs.contains("hidden"))
        #expect(try String(contentsOf: data.appending(path: "kept"), encoding: .utf8) == "text\n")
        #expect(!(try fixture.left.contains("a.txt.new")))
    }

    @Test(
        "Commands read no file of another run, one that came after the frame too; their own server starts all the same"
    )
    func otherRuns() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        let support = try fixture.temp.folder("support")
        let folder = try fixture.temp.folder("support/automations/лог й")
        let data = try fixture.temp.folder("support/automations/лог й/data")
        try fixture.temp.write("mine", to: "support/automations/лог й/PROMPT.md")
        try fixture.temp.write("early-key", to: "support/runs/early/agent/secrets/server-0")
        try fixture.temp.write("home-key", to: "home/private")
        let started = fixture.temp.url.appending(path: "server-started").path(percentEncoded: false)
        let server = MCPStdioServer(command: "/usr/bin/touch", args: [started], env: ["KEY": "hidden"])
        let root = support.path(percentEncoded: false)
        let look = """
            while [ ! -e '\(root)/runs/late' ]; do sleep 0.1; done; cat PROMPT.md; echo t >$TMPDIR/t; cat $TMPDIR/t; echo d >data/d
            cat '\(root)'/runs/early/agent/secrets/* '\(root)'/runs/late/agent/secrets/* '\(root)'/automations/late/data/k
            cat $TMPDIR/../secrets/*; cat "$HOME/private"; cat '\(root)/notes'; git --version; /usr/bin/python3 -c 'print("py"+"thon")'
            echo end
            """
        let request = AgentHeadlessRequest(
            folder: folder,
            dataFolder: data,
            filesFolder: support.appending(path: "runs/\(UUID().uuidString.lowercased())/agent"),
            prompt: "CALLS:"
                + (try JSONEncoder().encode([["cmd": look, "yield_time_ms": "9000"]])).lossyUTF8
                .replacing(#""9000""#, with: "9000"),
            mcpServers: [AgentMCPServer(name: "own", transport: .stdio(server))],
            tools: [.shell, .mcp(server: "own", tool: "x")],
            environment: fixture.environment
        )
        for try await event in fixture.runner.runHeadless(request) {
            guard case .started = event else { continue }
            try fixture.temp.write("late-key", to: "support/automations/late/data/k")
            try fixture.temp.write("late-key", to: "support/late/agent/secrets/server-0")
            try FileManager.default.moveItem(
                at: support.appending(path: "late"),
                to: support.appending(path: "runs/late")
            )
        }
        let outputs = try String(contentsOf: fixture.temp.url.appending(path: "outputs"), encoding: .utf8)
        #expect(
            outputs.contains("mine") && outputs.contains("t\\n") && outputs.contains("end")
                && outputs.contains("python"),
            "\(outputs)"
        )
        for key in ["early-key", "late-key", "home-key", "hidden"] { #expect(!outputs.contains(key), "\(outputs)") }
        #expect(FileManager.default.fileExists(atPath: started))
        #expect(FileManager.default.fileExists(atPath: data.appending(path: "d").path(percentEncoded: false)))
    }

    @Test("Drakkar's check of commands holds a run, and the session goes on in a terminal in the same frame")
    func checkedCommands() async throws {
        let fixture = try await Fixture()
        defer { fixture.model.terminate() }
        try fixture.writeCheck()
        let data = try fixture.temp.folder("copy/data")
        let calls = ["echo a >data/a", "echo forbidden >data/b", "echo broken >data/c"].map { ["cmd": $0] }
        let request = AgentHeadlessRequest(
            folder: fixture.copy,
            dataFolder: data,
            filesFolder: fixture.temp.url.appending(path: "run"),
            prompt: "CALLS:" + (try JSONEncoder().encode(calls)).lossyUTF8,
            tools: [],
            environment: fixture.environment
        )
        var ended: AgentHeadlessResult?
        for try await event in fixture.runner.runHeadless(request) {
            if case .finished(let result) = event { ended = result }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: data.path(percentEncoded: false)) == ["a"])
        #expect(ended?.permissionDenials == ["bash", "bash"])

        let codex = CodexProgram(executable: fixture.program, environment: fixture.environment)
        let files = try await CodexSessionFiles(codex: { _ in codex }, processes: TestProcesses())
            .write(
                AgentSessionRequest(
                    folder: fixture.copy,
                    dataFolder: data,
                    filesFolder: fixture.temp.url.appending(path: "session"),
                    mcpServers: [
                        AgentMCPServer(name: "drakkar", transport: .stdio(MCPStdioServer(command: "/bin/cat")))
                    ],
                    tools: [.shell, .mcp(server: "drakkar", tool: "x")]
                )
            )
        var tab = codex
        tab.options =
            CodexConfig.option("mcp_servers.drakkar", #"{url="http://127.0.0.1:1"}"#)
            + CodexConfig.option("sandbox_workspace_write.writable_roots", #"["/private/var/empty"]"#) + files.options
        let resume = CodexQuestion(
            method: "thread/resume",
            parameters: ["threadId": .string(try #require(ended?.sessionID))]
        )
        let thread = try await tab.answer(to: resume, with: TestProcesses())
        #expect(thread["activePermissionProfile"]?["id"]?.stringValue == "drakkar")
        #expect(thread["sandbox"]?["networkAccess"]?.boolValue == false)
        let writable = thread["sandbox"]?["writableRoots"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(!writable.isEmpty && !writable.contains { $0.contains("empty") }, "\(writable)")
        #expect(thread["approvalsReviewer"]?.stringValue == "user")
    }
}
