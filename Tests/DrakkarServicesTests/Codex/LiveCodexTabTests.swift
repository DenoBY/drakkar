import Darwin
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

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
    /// Answers `ok`, or to a message with `SCRIPT:<base64>` the items in it, says that the request took the number after
    /// the last `TOKENS:` and keeps each request in a file.
    private static let model = #"""
        import base64, json, re, sys, time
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
                items = [{"type": "message", "role": "assistant", "id": "m" + name,
                          "content": [{"type": "output_text", "text": "ok"}]}]
                last = json.dumps(json.loads(body)["input"][-1])
                time.sleep(float((re.findall(r"DELAY:([0-9.]+)", last) or [0])[-1]))
                script = re.search(r"SCRIPT:([A-Za-z0-9+/=]+)", last)
                if script: items = json.loads(base64.b64decode(script.group(1)))
                usage = {"input_tokens": total - 1, "output_tokens": 1, "total_tokens": total}
                self.wfile.write(event("response.created", response={"id": "r" + name})
                    + b"".join(event("response.output_item.done", item=item) for item in items)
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

        init(isTrusted: Bool, rules: String = "Rule", model name: String = "test-model") async throws {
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
                model = "\(name)"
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

        func start(
            _ start: AgentStart = .new(),
            flows: [URL] = [],
            profile: AgentLaunchProfile = .regular
        ) async throws -> CodexTabRun {
            let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
            return try await stand.start(
                start,
                flows: flows,
                in: project,
                profile: profile,
                environment: environment.merging(["TERM": "xterm-256color"]) { $1 },
                inTerminal: true,
                program: URL(filePath: codex)
            )
        }

        private var environment: [String: String] {
            ["CODEX_HOME": PathKey.plain(home), "HOME": PathKey.plain(stand.folder.url)]
        }

        var config: String {
            get throws { try String(contentsOf: home.appending(path: "config.toml"), encoding: .utf8) }
        }

        var requests: [String] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(requestsFolder))) ?? []
            return names.sorted().compactMap {
                try? String(contentsOf: requestsFolder.appending(path: $0), encoding: .utf8)
            }
        }

        func follow(_ session: String) async throws -> FollowedConversation {
            let folders = CodexFolders(root: home)
            let file = try #require(await eventuallyRead { folders.rollout(ofSession: session) })
            let codex = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"])
            let program = CodexProgram(
                executable: URL(filePath: codex),
                environment: environment
            )
            let server = CodexShortServer(program: { program }, processes: SystemProcessRunner())
            return FollowedConversation(
                CodexConversationFollow(
                    file: file,
                    threads: CodexThreads(server: server, log: nil),
                    follower: DarwinPlatform(processes: SystemProcessRunner()).follower
                )
            )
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
        try? await Task.sleep(for: .seconds(1))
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

    // MARK: - What the tab asks

    /// Its tools are those Codex gives its own models, unlike those of a model it does not know.
    private static let codingModel = "gpt-6-luna"

    private static func script(_ item: JSONValue) throws -> String {
        "SCRIPT:" + (try JSONEncoder().encode([item])).base64EncodedString()
    }

    /// Codex gives its model one tool that runs JavaScript, which calls the others.
    private static func code(_ calls: String...) -> JSONValue {
        [
            "type": "custom_tool_call", "call_id": .string("c" + UUID().uuidString), "name": "exec",
            "namespace": "functions", "input": .string("await Promise.all([\(calls.joined(separator: ", "))])"),
        ]
    }

    private static func call(_ name: String, _ arguments: JSONValue, in space: String = "functions") throws -> JSONValue
    {
        [
            "type": "function_call", "call_id": .string("c" + UUID().uuidString), "name": .string(name),
            "namespace": .string(space), "arguments": .string(try JSONEncoder().encode(arguments).lossyUTF8),
        ]
    }

    private static func command(_ line: String) -> String {
        #"tools.exec_command({cmd: "\#(line)", sandbox_permissions: "require_escalated", justification: "Why not?"})"#
    }

    @Test("What the tab asks is answered away from its window")
    func asks() async throws {
        let live = try await Fixture(isTrusted: true, model: Self.codingModel)
        let source = try #require(live.stand.asks)
        source.setAnswerable(true)
        let log = ToldAsks(of: source)
        let run = try await live.start(profile: .clean(permissionMode: CodexPermissionMode.manual.id))
        let session = try #require(await run.session, "\(run.output)")
        _ = try await live.request(saying: "Hello", in: session)
        let courier = try #require(live.stand.courier(to: session))
        func hand(_ item: JSONValue) async throws { #expect(await courier(try Self.script(item))) }
        func file(_ name: String) -> String? {
            try? String(contentsOf: live.project.appending(path: name), encoding: .utf8)
        }

        try await hand(Self.code(Self.command("echo ran > ran.txt")))
        let command = try await log.ask(0)
        #expect(command.ask.content.command == "echo ran > ran.txt" && command.ask.seat.session == session)
        #expect(await command.delivery.answer(.allow))
        #expect(await eventually { file("ran.txt") == "ran\n" })

        let patch =
            #"*** Begin Patch\n*** Update File: ran.txt\n@@\n-ran\n+again\n*** Add File: b.txt\n+new\n*** End Patch"#
        try await hand(Self.code(#"tools.apply_patch("\#(patch)")"#))
        let edits = try await log.ask(1)
        #expect(edits.ask.title == "Codex wants to edit 2 files")
        #expect(await edits.delivery.answer(.allow))
        #expect(await eventually { file("ran.txt") == "again\n" && file("b.txt") == "new\n" })

        let two = try Self.script(Self.code(Self.command("echo 1 > 1.txt"), Self.command("echo 2 > 2.txt")))
        func spawn(_ name: String) async throws {
            let kid: JSONValue = ["task_name": .string(name), "message": .string(two), "fork_turns": "none"]
            try await hand(Self.call("spawn_agent", kid, in: "collaboration"))
        }
        let window = try #require(await run.windowProcess)
        try await spawn("kid")
        let (first, second) = (try await log.ask(2), try await log.ask(3))
        #expect(first.ask.subagentID != nil && first.ask.subagentID != session)
        #expect(await second.delivery.answer(.allow))
        #expect(await first.delivery.answer(.allow))
        #expect(await eventually { file("1.txt") == "1\n" && file("2.txt") == "2\n" })
        #expect(await run.replacesWindow(window))
        let next = try #require(await run.windowProcess)
        try await spawn("other")
        let (refused, besides) = (try await log.ask(4), try await log.ask(5))
        #expect(await refused.delivery.answer(.deny))
        #expect(await eventually { log.closed == [besides.ask.id] })
        let ended = AgentEvent.Kind.subagentEnded(work: nil, maybeInCopy: false)
        #expect(
            await eventually {
                run.news.contains { $0.event?.kind == ended && $0.event?.subagentID == refused.ask.subagentID }
            }
        )

        #expect(await run.replacesWindow(next))
        #expect(run.news.count { $0.event?.startsSession == true } == 1)

        let left: JSONValue = ["questions": [["title": "Which color?", "options": ["Red", "Green"]]]]
        try await hand(Self.call("request_user_input_async", left))
        #expect(await (try await log.ask(6)).delivery.answer(.replies([.init(options: [1])])))
        #expect(await eventually { live.requests.last?.contains(#"\"answer\":\"Green\""#) == true })
        #expect(log.closed.dropFirst().allSatisfy { $0 == log.appeared[6].ask.id })

        try await hand(Self.code(Self.command("echo no > no.txt")))
        let denied = try await log.ask(7)
        let (sent, told) = (live.requests.count, run.news.count)
        #expect(await denied.delivery.answer(.deny))
        #expect(await eventually { run.news.dropFirst(told).contains { $0.presence?.status == .idle } })
        #expect(live.requests.count == sent)
        #expect(file("no.txt") == nil)

        let config = try live.config
        #expect(await courier("After a denial"))
        #expect(await eventually { live.requests.last?.contains("After a denial") == true })
        #expect(await eventually { run.news.last { $0.presence != nil }?.presence?.status == .idle })
        try await hand(Self.code(Self.command("echo no > no.txt")))
        let again = try await log.ask(8)
        #expect(await again.delivery.answer(.deny))
        #expect(await courier("At once"))
        #expect(await eventually { live.requests.last?.contains("At once") == true })
        #expect(try live.config == config && file("no.txt") == nil)
        await Self.close(run)
    }

    @Test("A followed conversation ends with the answer of each turn, quick or slow", arguments: 1...5)
    func answers(attempt: Int) async throws {
        let live = try await Fixture(isTrusted: attempt.isMultiple(of: 2))
        let delay = [0, 0.3, 1, 3, 8][attempt - 1]
        let run = try await live.start(.request(prompt: "What is in /tmp/photo.jpg? DELAY:\(delay)"))
        let session = try #require(await run.session, "\(run.output)")
        let followed = try await live.follow(session)
        #expect(await followed.ends(answering: 1), "\(followed.items)")
        let courier = try #require(live.stand.courier(to: session))
        for turn in 2...4 {
            #expect(await courier("Turn \(turn) DELAY:\(delay)"))
            #expect(await followed.ends(answering: turn), "\(followed.items)")
        }
        await Self.close(run)
    }

    @Test("What the agent runs is told as it runs, whatever the server of its tab says meanwhile")
    func activity() async throws {
        let live = try await Fixture(isTrusted: true, model: Self.codingModel)
        try live.stand.folder.write("Read me\n", to: "shop/readme.md")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        try #require(Data(base64Encoded: png)).write(to: live.project.appending(path: "photo.png"))
        let run = try await live.start(
            .request(prompt: "Hello"),
            profile: .clean(permissionMode: CodexPermissionMode.fullAccess.id)
        )
        let session = try #require(await run.session, "\(run.output)")
        #expect(await eventually { run.cautions.last == .some(nil) }, "\(run.cautions)")
        let followed = try await live.follow(session)
        let courier = try #require(live.stand.courier(to: session))
        let patch = #"*** Begin Patch\n*** Update File: readme.md\n@@\n-Read me\n+Read it\n*** End Patch"#
        let path = PathKey.plain(live.project) + "/photo.png"
        let calls = [
            #"tools.exec_command({cmd: "cat readme.md; sleep 2"})"#, #"tools.apply_patch("\#(patch)")"#,
            #"tools.view_image({path: "\#(path)"})"#,
        ]
        let endedTurns = { live.stand.hookEvents.all.count { $0.kind.endsTurn } }
        #expect(await eventually { endedTurns() == 1 })
        for (index, call) in calls.enumerated() {
            #expect(await courier(try Self.script(Self.code(call))))
            #expect(await eventually { endedTurns() == index + 2 }, "\(call)")
        }
        let lines = Self.linesAsTold(of: live.stand.hookEvents.all, and: run.news).compactMap(\.self)
        #expect(lines.filter { $0 != "ok" } == ["cat readme.md; sleep 2", "Edit readme.md", "View image"])
        #expect(await followed.ends(answering: calls.count + 1), "\(followed.items)")
        await Self.close(run)
    }

    private static func linesAsTold(of hooks: [AgentEvent], and news: [AgentLiveNews]) -> [String?] {
        var turn = AgentTurn()
        let told =
            hooks.map { ($0.receivedAt, AgentLiveNews.notice(.event($0))) }
            + news.compactMap { news in
                (news.event?.receivedAt ?? news.presence?.statusUpdatedAt).map { ($0, news) }
            }
        var lines: [String?] = []
        for (date, news) in told.sorted(by: { ($0.0 ?? .distantPast) < ($1.0 ?? .distantPast) }) {
            if let event = news.event { turn.apply(event, ask: nil, limitResetsAt: nil, now: date ?? Date()) }
            if let presence = news.presence { turn.adopt(presence) }
            if lines.last != turn.lastLine { lines.append(turn.lastLine) }
        }
        return lines
    }

    @Test("What waits in the queue goes on instead of the running command, the rest after it")
    func queue() async throws {
        let live = try await Fixture(isTrusted: true, model: Self.codingModel)
        let run = try await live.start(profile: .clean(permissionMode: CodexPermissionMode.fullAccess.id))
        let session = try #require(await run.session, "\(run.output)")
        let courier = try #require(live.stand.courier(to: session))
        let send = try #require(live.stand.queueSender(of: session))
        #expect(await courier("Hello"))
        #expect(await eventually { live.requests.last?.contains("Hello") == true })
        #expect(await eventually { run.news.last { $0.presence != nil }?.presence?.status == .idle })
        #expect(try await !send())

        let sleeping = #"tools.exec_command({cmd: "echo began > began.txt; sleep 60", yield_time_ms: 30000})"#
        #expect(await courier(try Self.script(Self.code(sleeping))))
        let began = live.project.appending(path: "began.txt")
        #expect(await eventually { FileManager.default.fileExists(atPath: PathKey.plain(began)) })
        #expect(await courier("First of two"))
        #expect(await courier("Second of two"))
        let sent = live.requests.count
        #expect(try await send())
        #expect(await eventually { live.requests.last?.contains("Second of two") == true })
        let after = live.requests.dropFirst(sent)
        #expect(after.first?.contains("First of two") == true && after.first?.contains("Second of two") == false)
        #expect(try await !send())
        await Self.close(run)
    }

    @Test("A question of Plan mode is answered, and its plan changed and started, away from the window")
    func plan() async throws {
        let live = try await Fixture(isTrusted: true, model: Self.codingModel)
        let source = try #require(live.stand.asks)
        source.setAnswerable(true)
        let log = ToldAsks(of: source)
        let run = try await live.start(profile: .clean(permissionMode: CodexPermissionMode.manual.id))
        let session = try #require(await run.session, "\(run.output)")
        _ = try await live.request(saying: "Hello", in: session)
        func plan(_ text: String) -> JSONValue {
            [
                "type": "message", "role": "assistant", "id": "m",
                "content": [["type": "output_text", "text": .string("<proposed_plan>\n\(text)\n</proposed_plan>")]],
            ]
        }
        await Self.submit("/plan", to: run)
        try? await Task.sleep(for: .seconds(1))
        let options: JSONValue = [["label": "Tea", "description": "Hot"], ["label": "Milk", "description": "Cold"]]
        let drink: JSONValue = ["id": "drink", "header": "Drink", "question": "What to drink?", "options": options]
        await Self.submit(try Self.script(Self.call("request_user_input", ["questions": [drink]])), to: run)
        #expect(await (try await log.ask(0)).delivery.answer(.replies([.init(text: "Water")])))
        #expect(await eventually { live.requests.last?.contains("user_note: Water") == true })

        await Self.submit(try Self.script(plan("# First")), to: run)
        let first = try await log.ask(1)
        #expect(first.ask.content == .plan(PendingAsk.Text("# First\n")))
        #expect(await first.delivery.answer(.changePlan(try Self.script(plan("# Second")))))
        let second = try await log.ask(2)
        #expect(second.ask.content == .plan(PendingAsk.Text("# Second\n")) && log.closed == [first.ask.id])
        let window = try #require(await run.windowProcess)
        let shown = run.output.count
        #expect(await second.delivery.answer(.startPlan(mode: nil)))
        #expect(await eventually { live.requests.last?.contains("Implement the plan.") == true })
        #expect(live.requests.last?.contains("Collaboration Mode: Default") == true)
        #expect(await run.replacesWindow(window))
        #expect(await eventually { run.output.dropFirst(shown).contains("Ask Codex") })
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

private final class FollowedConversation: Sendable {
    private let readings = Collected<TranscriptReading>()
    private let following: Task<Void, any Error>

    init(_ follow: CodexConversationFollow) {
        following = Task { [readings] in for try await reading in follow.readings() { readings.add(reading) } }
    }

    deinit { following.cancel() }

    var items: [TranscriptItem?] { readings.all.last?.items ?? [] }

    func ends(answering turns: Int) async -> Bool {
        await eventually {
            guard case .turnEnd? = self.items.last ?? nil else { return false }
            return self.items.count { $0 == .answer(markdown: "ok") } == turns
        }
    }
}

extension AgentEvent.Kind {
    fileprivate var endsTurn: Bool { if case .turnEnded = self { true } else { false } }
}

extension PendingAsk.Content {
    fileprivate var command: String? {
        guard case .permission(let permission) = self, case .command(let command) = permission.subject else {
            return nil
        }
        return command.text
    }
}

extension AgentEvent {
    fileprivate var startsSession: Bool { if case .sessionStarted = kind { true } else { false } }
}
