import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Questions about a copy's code through the host's `ask.*`, answered by a fake `claude`, and the conversations it
/// keeps.
@Suite("Ask service", .hangGuard)
struct AskServiceTests {
    /// Stands in for `claude -p` on macOS and Linux alike.
    ///
    /// `--version` prints a version new enough; a question reads stdin to its end and answers in stream-json, in
    /// pieces with `--include-partial-messages`:
    /// - FAKE_CLAUDE_RECORD=<folder> keeps `args` (one a line), `stdin`, `cwd`, `pid`, and `settings` with
    ///   `settings-mode`;
    /// - FAKE_CLAUDE_HANG=1 keeps it running after the first piece, until it is stopped;
    /// - FAKE_CLAUDE_READ=<path> reads that file with its Read tool before it answers;
    /// - FAKE_CLAUDE_FAIL=1 ends it with an error and status 1, FAKE_CLAUDE_STDERR=<text> goes to stderr.
    private static let fakeClaudeScript = #"""
        #!/bin/sh
        previous=
        session=
        resume=
        settings=
        partial=
        for argument in "$@"; do
            [ "$previous" = --session-id ] && session=$argument
            [ "$previous" = --resume ] && resume=$argument
            [ "$previous" = --settings ] && settings=$argument
            [ "$argument" = --include-partial-messages ] && partial=1
            if [ "$argument" = --version ]; then
                printf '2.1.346 (Claude Code)\n'
                exit 0
            fi
            previous=$argument
        done
        session=${session:-$resume}
        PATH=/usr/bin:/bin
        if [ -n "${FAKE_CLAUDE_RECORD:-}" ]; then
            cat >"$FAKE_CLAUDE_RECORD/stdin"
            printf '%s\n' "$@" >"$FAKE_CLAUDE_RECORD/args"
            pwd -P >"$FAKE_CLAUDE_RECORD/cwd"
            printf '%s\n' "$$" >"$FAKE_CLAUDE_RECORD/pid"
            if [ -f "$settings" ]; then
                cp "$settings" "$FAKE_CLAUDE_RECORD/settings"
                # GNU stat on Linux, BSD stat on macOS.
                { stat -c %a "$settings" 2>/dev/null || stat -f %Lp "$settings"; } >"$FAKE_CLAUDE_RECORD/settings-mode"
            fi
        else
            cat >/dev/null
        fi
        [ -z "${FAKE_CLAUDE_STDERR:-}" ] || printf '%s\n' "$FAKE_CLAUDE_STDERR" >&2
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n' "$session"
        [ -z "${FAKE_CLAUDE_READ:-}" ] ||
            printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"%s"}}]}}\n' "$FAKE_CLAUDE_READ"
        delta='{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}}}\n'
        [ -z "$partial" ] || printf "$delta" 'Because '
        [ -z "${FAKE_CLAUDE_HANG:-}" ] || exec sleep 600
        [ -z "$partial" ] || printf "$delta" 'resume needs it.'
        printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Because resume needs it."}]}}\n'
        if [ -n "${FAKE_CLAUDE_FAIL:-}" ]; then
            printf '{"type":"result","subtype":"success","is_error":true,"result":"API Error: 500","session_id":"%s"}\n' "$session"
            exit 1
        fi
        printf '{"type":"result","subtype":"success","is_error":false,"result":"Because resume needs it.","session_id":"%s"}\n' "$session"
        """#

    private static let session = "08af1bdd-0379-4d6b-afe7-51a697272eaf"

    /// A host with a copy, its data folder and a fake `claude`, and a client of it.
    private struct Bench {
        let temp: TempFolder
        let copy: URL
        let data: URL
        let record: URL
        let claude: URL
        let host: InProcessHost
        let client: HostClient

        /// - Parameters:
        ///   - variables: Variables of the user's environment the questions start from.
        ///   - findsProgram: Whether the fake `claude` is found.
        ///   - reads: A file the fake `claude` reads before it answers: a path from the copy's root, or an absolute one.
        /// - Throws: When the folders can't be made or the host can't be reached.
        init(variables: [String: String] = [:], findsProgram: Bool = true, reads: String? = nil) async throws {
            let temp = try TempFolder()
            self.temp = temp
            copy = try temp.folder("work/sundial")
            data = try temp.folder("data")
            record = try temp.folder("record")
            claude = try temp.folder("claude")
            let program = try temp.writeProgram(AskServiceTests.fakeClaudeScript, to: "fake/claude")
            let copy = copy
            let read = reads.map { $0.hasPrefix("/") ? $0 : copy.appending(path: $0).path(percentEncoded: false) }
            let environment = [
                "FAKE_CLAUDE_READ": read ?? "",
                "CLAUDE_CONFIG_DIR": claude.path(percentEncoded: false),
                "FAKE_CLAUDE_RECORD": record.path(percentEncoded: false),
                "PATH": "/usr/bin:/bin",
            ]
            .merging(variables) { _, given in given }
            let runner = ClaudeHeadlessRunner(
                runner: TestProcesses(),
                // The fake `claude` is a script, slower to start under a loaded parallel run than the real one.
                versionTimeout: .seconds(600),
                locate: { configuredPath in
                    guard findsProgram, let configuredPath else { return .notFound(configuredPath: configuredPath) }
                    return .found(URL(filePath: configuredPath))
                }
            )
            host = InProcessHost(
                storage: .inFolder(data, log: DrakkarLog.silent),
                claude: ClaudeFolders(root: claude),
                ask: AskParts(
                    agents: [.claude: runner],
                    environment: { environment },
                    agentPrograms: { findsProgram ? [.claude: program.path(percentEncoded: false)] : [:] },
                    stopGrace: .milliseconds(200)
                )
            )
            client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "ask", name: "Ask"),
                    requiresExactBuild: true
                )
            )
            try await client.connect(over: await host.connect())
        }

        var ask: HostAsk { HostAsk(client: client) }
        var project: String { copy.path(percentEncoded: false) }

        func question(_ session: AskSession, text: String = "Why cache sessions?") -> AskQuestion {
            AskQuestion(agent: .claude, project: project, copy: project, session: session, text: text)
        }

        /// Every line of `question` up to its end.
        func lines(of question: AskQuestion) async -> [AskLine] {
            var lines: [AskLine] = []
            for await line in ask.ask(question).lines { lines.append(line) }
            return lines
        }

        func recorded(_ name: String) throws -> String {
            try String(contentsOf: record.appending(path: name), encoding: .utf8)
        }

        func arguments() throws -> [String] {
            var lines = try recorded("args").components(separatedBy: "\n")
            lines.removeLast()
            return lines
        }

        func value(after option: String) throws -> String? {
            let arguments = try arguments()
            return arguments.firstIndex(of: option).map { arguments[$0 + 1] }
        }
    }

    @Test("A question streams the pieces of the answer, the whole message in their place, then its end")
    func stream() async throws {
        let bench = try await Bench()
        let lines = await bench.lines(of: bench.question(.new(Self.session)))
        #expect(
            lines == [
                .started(sessionID: Self.session),
                .textDelta("Because "),
                .textDelta("resume needs it."),
                .text("Because resume needs it."),
                .finished,
            ]
        )
    }

    @Test("A file of the copy the agent reads is told by its path from the copy's root; one outside it is not")
    func reading() async throws {
        let inside = try await Bench(reads: "daemon/conn.py")
        let lines = await inside.lines(of: inside.question(.new(Self.session)))
        #expect(lines.prefix(2) == [.started(sessionID: Self.session), .reading("daemon/conn.py")])
        let outside = try await Bench(reads: "/etc/hosts")
        let outsideLines = await outside.lines(of: outside.question(.new(Self.session)))
        #expect(!outsideLines.contains { if case .reading = $0 { true } else { false } })
    }

    @Test("The agent starts in the copy with the question on stdin, read-only, the history beside it")
    func start() async throws {
        let bench = try await Bench()
        _ = await bench.lines(of: bench.question(.new(Self.session), text: "-Why\ncache?"))
        #expect(try bench.recorded("stdin") == "-Why\ncache?")
        let copy = String(bench.copy.path(percentEncoded: false).dropLast())
        #expect(try bench.recorded("cwd") == copy + "\n")
        #expect(try bench.value(after: "--session-id") == Self.session)
        #expect(try bench.value(after: "--tools") == "Read,Grep,Glob,Bash")
        let history = try #require(try bench.value(after: "--add-dir"))
        #expect(history.hasPrefix(bench.data.path(percentEncoded: false) + "ask-history/"))
        let attributes = try FileManager.default.attributesOfItem(atPath: history)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        #expect(try bench.recorded("settings-mode") == "600\n")
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(try bench.recorded("settings").utf8))
        let denied = settings["sandbox"]?["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue)
        #expect(denied == [copy, history])
        #expect(settings["sandbox"]?["failIfUnavailable"]?.boolValue == true)
        let runFiles = bench.data.appending(path: "ask-runs")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: runFiles.path(percentEncoded: false))) ?? []
        #expect(left.isEmpty, "a run's files go with it")
    }

    @Test("A follow-up resumes the conversation's session")
    func followUp() async throws {
        let bench = try await Bench()
        let lines = await bench.lines(of: bench.question(.resume(Self.session)))
        #expect(lines.last == .finished)
        #expect(try bench.value(after: "--resume") == Self.session)
        #expect(try !bench.arguments().contains("--session-id"))
    }

    @Test("A stopped question ends without an end of its own, once its program is gone")
    func stop() async throws {
        let bench = try await Bench(variables: ["FAKE_CLAUDE_HANG": "1"])
        let (id, lines) = bench.ask.ask(bench.question(.new(Self.session)))
        var iterator = lines.makeAsyncIterator()
        var read: [AskLine] = []
        while let line = await iterator.next() {
            read.append(line)
            if line == .textDelta("Because ") { break }
        }
        #expect(read == [.started(sessionID: Self.session), .textDelta("Because ")])
        let pid = try #require(Int32(try bench.recorded("pid").trimmingCharacters(in: .whitespacesAndNewlines)))
        try await bench.ask.stop(id)
        while let line = await iterator.next() { read.append(line) }
        #expect(!read.contains(.finished))
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test("A failure tells the agent's reason and what its program printed besides the answer")
    func failure() async throws {
        let bench = try await Bench(variables: ["FAKE_CLAUDE_FAIL": "1", "FAKE_CLAUDE_STDERR": "rate limited"])
        let lines = await bench.lines(of: bench.question(.new(Self.session)))
        guard case .failed(let reason, let output)? = lines.last else {
            Issue.record("No failure: \(lines)")
            return
        }
        #expect(reason == "API Error: 500")
        #expect(output == "rate limited\n")
    }

    @Test("A machine without claude says so")
    func programNotFound() async throws {
        let bench = try await Bench(findsProgram: false)
        let lines = await bench.lines(of: bench.question(.new(Self.session)))
        guard case .programNotFound? = lines.last else {
            Issue.record("Not a missing program: \(lines)")
            return
        }
        #expect(lines.count == 1)
    }

    @Test("Conversations are kept by project on disk, one in place of another of its session, and deleted")
    func conversations() async throws {
        let bench = try await Bench()
        let first = AskConversation(
            sessionID: Self.session,
            agent: .claude,
            copy: bench.project,
            title: "Why cache sessions?",
            places: ["sundial/conn.py"],
            messages: [
                AskMessage(
                    question: "Why cache sessions?",
                    chips: [AskChip(path: "sundial/conn.py", lines: 52...53)],
                    answer: "Because resume needs it."
                )
            ]
        )
        var second = first
        second.sessionID = "7b2e4c0a-3d9f-4e5a-9c83-2f4a6b0d9e33"
        second.title = "And the lock?"
        try await bench.ask.save(first, project: bench.project)
        try await bench.ask.save(second, project: bench.project)
        #expect(try await bench.ask.conversations(of: bench.project) == [first, second])
        #expect(try await bench.ask.conversations(of: "/elsewhere").isEmpty)
        var finished = first
        finished.isFinished = true
        try await bench.ask.save(finished, project: bench.project)
        #expect(try await bench.ask.conversations(of: bench.project) == [finished, second])
        let files = try FileManager.default.contentsOfDirectory(
            atPath: bench.data.appending(path: "ask-conversations").path(percentEncoded: false)
        )
        #expect(files.count == 1)
        try await bench.ask.delete(sessionID: second.sessionID, project: bench.project)
        #expect(try await bench.ask.conversations(of: bench.project) == [finished])
    }

    @Test("The sessions of the project's conversations stay out of the history, and it goes with its copy")
    func history() async throws {
        let bench = try await Bench()
        let folder = ClaudeFolders(root: bench.claude).projectFolders(for: bench.copy)[0]
        let root = ClaudeFolders.realPath(of: bench.copy)
        let asked = "7b2e4c0a-3d9f-4e5a-9c83-2f4a6b0d9e33"
        let worked = "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"
        for id in [asked, worked] {
            let line = #"""
                {"type":"user","uuid":"u1","parentUuid":null,"cwd":"\#(root)","sessionId":"\#(id)",\#
                "entrypoint":"cli","message":{"role":"user","content":"Prompt of \#(id)"}}
                """#
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((line + "\n").utf8).write(to: folder.appending(path: "\(id).jsonl"))
        }
        try await bench.ask.save(
            AskConversation(sessionID: asked, agent: .claude, copy: bench.project, title: "Asked"),
            project: bench.project
        )
        _ = await bench.lines(of: bench.question(.new(Self.session)))
        let history = URL(filePath: try #require(try bench.value(after: "--add-dir")), directoryHint: .isDirectory)
        let names = try FileManager.default.contentsOfDirectory(atPath: history.path(percentEncoded: false))
        #expect(names == ["\(worked).txt"])
        try await bench.ask.forgetCopy(bench.copy)
        #expect(!FileManager.default.fileExists(atPath: history.path(percentEncoded: false)))
    }
}
