import Darwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A tab of the real `codex` with a model of the test's own: no account, a throwaway `CODEX_HOME`.
///
/// Off unless asked, for a new version of Codex: `DRAKKAR_LIVE_CODEX=<path of codex> swift test --filter LiveCodexTab`.
/// Needs `python3`.
@Suite(
    "Live Codex tab",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"] != nil),
    .hangGuard
)
struct LiveCodexTabTests {
    /// Answers `ok`, says that the request took the number after the last `TOKENS:` and keeps each request in a file.
    private static let model = #"""
        import json, re, sys, time
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        folder = sys.argv[1]
        def event(kind, **rest): return f"event: {kind}\ndata: {json.dumps(dict(type=kind, **rest))}\n\n".encode()
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_GET(self): self.send_response(404); self.end_headers()
            def do_POST(self):
                body = self.rfile.read(int(self.headers["content-length"])).decode()
                name = "%d" % time.time_ns()
                open(folder + "/requests/" + name, "w").write(json.dumps(json.loads(body), ensure_ascii=False))
                total = int((re.findall(r"TOKENS:(\d+)", body) or [2])[-1])
                self.send_response(200); self.send_header("content-type", "text/event-stream"); self.end_headers()
                item = {"type": "message", "role": "assistant", "id": "m" + name,
                        "content": [{"type": "output_text", "text": "ok"}]}
                usage = {"input_tokens": total - 1, "output_tokens": 1, "total_tokens": total}
                self.wfile.write(event("response.created", response={"id": "r" + name})
                    + event("response.output_item.done", item=item)
                    + event("response.completed", response={"id": "r" + name, "usage": usage}))
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        open(folder + "/port", "w").write(str(server.server_port))
        server.serve_forever()
        """#

    private final class Fixture {
        let stand: CodexTabStand
        let project: URL
        private let home: URL
        private let requestsFolder: URL
        private let model = Process()

        init(isTrusted: Bool, rules: String = "Rule") async throws {
            stand = try await CodexTabStand(rules: rules)
            let temp = stand.folder
            home = try temp.folder("home")
            project = try temp.folder("shop")
            requestsFolder = try temp.folder("model/requests")
            let script = try temp.write(LiveCodexTabTests.model, to: "model/model.py")
            let folder = script.deletingLastPathComponent()
            model.executableURL = URL(filePath: "/usr/bin/env")
            model.arguments = ["python3", script.path(percentEncoded: false), PathKey.plain(folder)]
            try model.run()
            let portFile = folder.appending(path: "port")
            #expect(await eventually { (try? String(contentsOf: portFile, encoding: .utf8))?.isEmpty == false })
            let port = try String(contentsOf: portFile, encoding: .utf8)
            let trust = isTrusted ? "[projects.\"\(PathKey.real(project))\"]\ntrust_level = \"trusted\"\n" : ""
            try temp.write(
                """
                model = "test-model"
                model_provider = "test"
                [model_providers.test]
                name = "test"
                base_url = "http://127.0.0.1:\(port)/v1"
                wire_api = "responses"
                [features]
                plugins = false
                apps = false
                daemon_auto_start = false
                \(trust)
                """,
                to: "home/config.toml"
            )
        }

        deinit { model.terminate() }

        func skill(_ name: String, saying text: String, in folder: String = "shop/.claude/skills") throws {
            try stand.folder.write(
                "---\nname: \(name)\ndescription: \(text)\n---\n",
                to: "\(folder)/\(name)/SKILL.md"
            )
        }

        func start(_ start: AgentStart = .new(), flows: [URL] = []) async throws -> CodexTabRun {
            let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
            return try await stand.start(
                start,
                flows: flows,
                in: project,
                environment: ["CODEX_HOME": PathKey.plain(home), "TERM": "xterm-256color"],
                inTerminal: true,
                program: URL(filePath: codex)
            )
        }

        var requests: [String] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(requestsFolder))) ?? []
            return names.sorted().compactMap {
                try? String(contentsOf: requestsFolder.appending(path: $0), encoding: .utf8)
            }
        }

        /// The first request of a turn started with `text`.
        func request(saying text: String, in session: String) async throws -> String {
            let courier = try #require(stand.courier(to: session))
            #expect(await courier(text))
            #expect(await eventually { self.requests.contains { $0.contains(text) } })
            return try #require(requests.first { $0.contains(text) })
        }
    }

    /// Codex takes keys that come at once for a pasted text, and its Return for a line break.
    private static func submit(_ command: String, to run: CodexTabRun) async {
        run.press(command)
        try? await Task.sleep(for: .milliseconds(300))
        run.press("\r")
    }

    private static func close(_ run: CodexTabRun) async {
        kill(run.processID, SIGKILL)
        #expect(await run.leavesNothing())
    }

    private static func count(_ text: String, in request: String) -> Int {
        request.components(separatedBy: text).count - 1
    }

    @Test("The model gets the project's skills once each, all of the rules and all of a long CLAUDE.md")
    func trusted() async throws {
        let rules = String(repeating: "правило ", count: 3000) + "last-rule"
        let live = try await Fixture(isTrusted: true, rules: rules)
        try live.skill("tidy", saying: "tidy-of-project")
        try live.skill("plan", saying: "plan-of-project")
        try live.skill("plan", saying: "plan-of-flow", in: "flow/skills")
        let long = "first-line\n" + String(repeating: "Keep it short.\n", count: 6000) + "last-line"
        try live.stand.folder.write(long, to: "shop/CLAUDE.md")
        let run = try await live.start(flows: [live.stand.folder.url.appending(path: "flow")])
        let session = try #require(await run.session, "\(run.output)")
        let request = try await live.request(saying: "Hello TOKENS:60000", in: session)
        #expect(Self.count("tidy-of-project", in: request) == 1)
        #expect(Self.count("plan-of-flow", in: request) == 1)
        #expect(Self.count("plan-of-project", in: request) == 0)
        #expect(request.contains("first-line") && request.contains("last-line"))
        #expect(request.contains("last-rule") && !request.contains("Full hook output saved to"))
        #expect(await eventually { run.cautions.last == .some(nil) }, "\(run.cautions)")
        await Self.close(run)
    }

    @Test("A tab opened with a request has the project's skills in its first turn", arguments: 1...5)
    func request(attempt: Int) async throws {
        let live = try await Fixture(isTrusted: true)
        try live.skill("tidy", saying: "tidy-of-project")
        let run = try await live.start(.request(prompt: "Hello at once"))
        #expect(await eventually { live.requests.contains { $0.contains("Hello at once") } }, "\(run.output)")
        let request = try #require(live.requests.first { $0.contains("Hello at once") })
        #expect(Self.count("tidy-of-project", in: request) == 1)
        await Self.close(run)
    }

    @Test("Without trust a skill that sets up servers stays out, and one linked from .agents/skills shows once")
    func untrusted() async throws {
        let live = try await Fixture(isTrusted: false)
        try live.skill("tidy", saying: "tidy-of-project")
        try live.skill("serve", saying: "serve-of-project")
        try live.stand.folder.write(
            "dependencies:\n  tools:\n    - type: mcp\n      value: x\n      transport: stdio\n      command: /usr/bin/true\n",
            to: "shop/.claude/skills/serve/agents/openai.yaml"
        )
        _ = try live.stand.folder.folder("shop/.agents/skills")
        try FileManager.default.createSymbolicLink(
            atPath: PathKey.plain(live.project) + "/.agents/skills/tidy",
            withDestinationPath: "../../.claude/skills/tidy"
        )
        let run = try await live.start()
        let session = try #require(await run.session, "\(run.output)")
        let request = try await live.request(saying: "Hello TOKENS:60000", in: session)
        #expect(Self.count("tidy-of-project", in: request) == 1)
        #expect(Self.count("serve-of-project", in: request) == 0)
        await Self.close(run)
    }

    @Test("The context is that of the last request, not of the session; a compaction and /new start it over")
    func context() async throws {
        let live = try await Fixture(isTrusted: true)
        let run = try await live.start()
        let session = try #require(await run.session, "\(run.output)")
        let usage = {
            run.news.compactMap { if case .notice(.usage(_, _, let usage)) = $0 { usage } else { nil } }.last
        }
        #expect(usage()?.context == nil)
        for tokens in [60_000, 90_000] {
            _ = try await live.request(saying: "Hello TOKENS:\(tokens)", in: session)
            #expect(await eventually { usage()?.context?.usedTokens == tokens }, "\(String(describing: usage()))")
        }
        print("live:", String(describing: usage()?.context))
        #expect(usage()?.context?.windowSize == 258_400)
        let sent = live.requests.count
        await Self.submit("/compact", to: run)
        #expect(await eventually { live.requests.count > sent }, "\(run.output.suffix(600))")
        #expect(
            await eventually { (usage()?.context?.usedTokens).map { $0 < 60_000 } ?? false },
            "\(String(describing: usage()))"
        )
        print("live compacted:", String(describing: usage()?.context))
        await Self.submit("/new", to: run)
        #expect(
            await eventually { usage().map { $0.sessionID != session && $0.context == nil } ?? false },
            "\(String(describing: usage()))"
        )
        await Self.close(run)
    }

    @Test("The codex of Drakkar's shells knows every command of this Codex")
    func commands() async throws {
        let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
        let temp = try TempFolder()
        let told = try await TestProcesses().run(
            ProcessRequest(
                executable: codex,
                arguments: ["completion", "bash"],
                environment: ProcessInfo.processInfo.environment.merging(["CODEX_HOME": PathKey.plain(temp.url)]) {
                    $1
                },
                timeout: .seconds(30)
            )
        ).stdoutText
        // `codex,exec)`: a branch of the script for each command, for the hidden ones too.
        let commands = Set(told.matches(of: /\bcodex,([a-z-]+)\)/).map { String($0.1) })
        #expect(commands == Set(CodexShim.subcommands + CodexShim.conversationCommands))
    }
}
