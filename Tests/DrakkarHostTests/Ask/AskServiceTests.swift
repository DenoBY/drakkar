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
    /// - FAKE_CLAUDE_HANG=1 keeps it running after the first piece, until it is stopped, and notes it in `hanging`;
    ///   =late makes it end a second after SIGTERM, which it notes in `term`; =stubborn makes it ignore SIGTERM;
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
            printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"r","name":"Read","input":{"file_path":"%s"}}]}}\n{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"r"}]}}\n' "$FAKE_CLAUDE_READ"
        delta='{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}}}\n'
        [ -z "$partial" ] || printf "$delta" 'Because '
        case "${FAKE_CLAUDE_HANG:-}" in
        '') ;;
        late)
            trap ': >"$FAKE_CLAUDE_RECORD/term"; kill $!; sleep 1; exit 143' TERM
            sleep 600 </dev/null >/dev/null 2>&1 &
            : >"$FAKE_CLAUDE_RECORD/hanging"
            wait $!
            ;;
        stubborn)
            trap '' TERM
            : >"$FAKE_CLAUDE_RECORD/hanging"
            exec sleep 600
            ;;
        *)
            : >"$FAKE_CLAUDE_RECORD/hanging"
            exec sleep 600
            ;;
        esac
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
        ///   - stopGrace: Time between the stop of a question and the kill of its program.
        ///   - killWait: How long after the kill a stopped question's program may take to be gone.
        /// - Throws: When the folders can't be made or the host can't be reached.
        init(
            variables: [String: String] = [:],
            findsProgram: Bool = true,
            reads: String? = nil,
            stopGrace: Duration = .milliseconds(200),
            killWait: Duration = .seconds(600)
        ) async throws {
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
                    stopGrace: stopGrace,
                    killWait: killWait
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

        func question(
            _ session: AskSession,
            model: String? = nil,
            text: String = "Why cache sessions?"
        ) -> AskQuestion {
            AskQuestion(agent: .claude, project: project, copy: project, session: session, model: model, text: text)
        }

        /// Every line of `question` up to its end.
        func lines(of question: AskQuestion) async -> [AskLine] {
            var lines: [AskLine] = []
            for await line in ask.ask(question).lines { lines.append(line) }
            return lines
        }

        /// A question whose program hangs.
        struct Held {
            let id: UUID
            let pid: Int32
            /// Reads its lines to their end.
            let reading: Task<[AskLine], Never>
        }

        /// Starts `question` and reads its lines in the background, until its program hangs.
        func held(_ question: AskQuestion) async throws -> Held {
            let (id, lines) = ask.ask(question)
            let reading = Task {
                var read: [AskLine] = []
                for await line in lines { read.append(line) }
                return read
            }
            try #require(await eventually { has("hanging") })
            let pid = try #require(Int32(try recorded("pid").trimmingCharacters(in: .whitespacesAndNewlines)))
            return Held(id: id, pid: pid, reading: reading)
        }

        func has(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: record.appending(path: name).path(percentEncoded: false))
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

        func settings() throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: Data(try recorded("settings").utf8))
        }

        /// The folders the sandbox of the last run keeps commands from writing in.
        func deniedWrites() throws -> [String]? {
            try settings()["sandbox"]?["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue)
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

    @Test("A read is told in words an earlier client shows, its end by an empty piece that client takes too")
    func reading() async throws {
        let bench = try await Bench(reads: "daemon/conn.py")
        let lines = await bench.lines(of: bench.question(.new(Self.session)))
        #expect(lines.prefix(3) == [.started(sessionID: Self.session), .reading("files…"), .textDelta("")])
    }

    @Test("The agent starts in the copy with the question on stdin, read-only")
    func start() async throws {
        let bench = try await Bench()
        _ = await bench.lines(of: bench.question(.new(Self.session), text: "-Why\ncache?"))
        #expect(try bench.recorded("stdin") == "-Why\ncache?")
        let copy = String(bench.copy.path(percentEncoded: false).dropLast())
        #expect(try bench.recorded("cwd") == copy + "\n")
        #expect(try bench.value(after: "--session-id") == Self.session)
        #expect(try bench.value(after: "--tools") == "Read,Grep,Glob,Bash")
        #expect(try bench.recorded("settings-mode") == "600\n")
        #expect(try bench.deniedWrites() == [copy])
        #expect(try bench.settings()["sandbox"]?["failIfUnavailable"]?.boolValue == true)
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

    @Test("The question's model reaches the agent; a question without one, as an earlier client sends, names none")
    func model() async throws {
        let bench = try await Bench()
        _ = await bench.lines(of: bench.question(.resume(Self.session), model: "haiku"))
        #expect(try bench.value(after: "--model") == "haiku")
        _ = await bench.lines(of: bench.question(.resume(Self.session)))
        #expect(try !bench.arguments().contains("--model"))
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
        #expect(kill(pid, 0) != 0)
        while let line = await iterator.next() { read.append(line) }
        #expect(!read.contains(.finished))
    }

    @Test("A stop answers once a program that takes its time to end is gone")
    func stopLateExit() async throws {
        let bench = try await Bench(variables: ["FAKE_CLAUDE_HANG": "late"])
        let held = try await bench.held(bench.question(.new(Self.session)))
        try await bench.ask.stop(held.id)
        #expect(kill(held.pid, 0) != 0)
        #expect(!(await held.reading.value).contains(.finished))
    }

    @Test("A stop of a program that outlives its kill fails, and the question ends")
    func stopStubborn() async throws {
        let bench = try await Bench(variables: ["FAKE_CLAUDE_HANG": "stubborn"], killWait: .milliseconds(300))
        let held = try await bench.held(bench.question(.new(Self.session)))
        defer { kill(held.pid, SIGKILL) }
        await #expect(throws: HostError.internal) { try await bench.ask.stop(held.id) }
        #expect(kill(held.pid, 0) == 0)
        _ = await held.reading.value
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

    @Test("The copy's own folder of session transcripts is read-only beside it, once a session ran there")
    func sessions() async throws {
        let bench = try await Bench()
        _ = await bench.lines(of: bench.question(.new(Self.session)))
        #expect(try !bench.arguments().contains("--add-dir"))
        #expect(try !bench.recorded("args").contains("Past sessions"))
        let folder = ClaudeFolders(root: bench.claude).projectFolders(for: bench.copy)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = await bench.lines(of: bench.question(.resume(Self.session)))
        let sessions = PathKey.real(folder)
        #expect(try bench.value(after: "--add-dir") == sessions)
        let line = "Past sessions of agents in this copy are in \(sessions) as JSONL transcripts"
        #expect(try bench.recorded("args").contains(line))
        #expect(try bench.deniedWrites() == [PathKey.real(bench.copy), sessions])
    }

    @Test("A stop of a question another stop came for first returns once its program is gone too")
    func stopWhileStopping() async throws {
        let bench = try await Bench(variables: ["FAKE_CLAUDE_HANG": "late"])
        let held = try await bench.held(bench.question(.new(Self.session)))
        let first = Task { try await bench.ask.stop(held.id) }
        try #require(await eventually { bench.has("term") })
        try await bench.ask.stop(held.id)
        #expect(kill(held.pid, 0) != 0)
        try await first.value
        _ = await held.reading.value
    }
}
