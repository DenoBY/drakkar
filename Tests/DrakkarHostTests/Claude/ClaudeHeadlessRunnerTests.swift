import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Runs through the host's runner with a fake `claude`, a `/bin/sh` script that keeps what it was given, on macOS and
/// Linux alike.
@Suite("Claude headless runner", .hangGuard)
struct ClaudeHeadlessRunnerTests {
    /// Stands in for `claude -p`: `--version` prints FAKE_CLAUDE_VERSION, by default a version new enough for every
    /// flag, and a set but empty one prints nothing and fails. A run reads the prompt from stdin to its end and
    /// answers in stream-json, as `claude` does:
    /// - FAKE_CLAUDE_RECORD=<folder> keeps what it got: `args` (one a line), `stdin`, `env`, `cwd`, and a copy of
    ///   what lives only as long as the run: `mcp-config` with `mcp-config-mode`, `plugin-files`, and `settings` with
    ///   `settings-mode` when `--settings` names a file;
    /// - FAKE_CLAUDE_OUTPUT=<file> is printed in place of the usual init, text and successful result;
    /// - FAKE_CLAUDE_STATUS=<n> is its exit status, FAKE_CLAUDE_STDERR=<text> goes to stderr;
    /// - FAKE_CLAUDE_HANG=1 keeps it running after the output, until it is stopped.
    ///
    /// A resume goes on in its session, a new run gets one of its own.
    private static let fakeClaudeScript = #"""
        #!/bin/sh
        previous=
        resume=
        mcp_config=
        plugin=
        settings=
        for argument in "$@"; do
            [ "$previous" = --resume ] && resume=$argument
            [ "$previous" = --settings ] && settings=$argument
            [ "$previous" = --mcp-config ] && mcp_config=$argument
            [ "$previous" = --plugin-dir ] && plugin=$argument
            if [ "$argument" = --version ]; then
                [ -n "${FAKE_CLAUDE_VERSION-2.1.317}" ] || exit 1
                printf '%s (Claude Code)\n' "${FAKE_CLAUDE_VERSION-2.1.317}"
                exit 0
            fi
            previous=$argument
        done
        session=${resume:-6f1c1a52-0b7e-4c43-9a8d-3f1e2d4c5b6a}
        [ -z "${FAKE_CLAUDE_RECORD:-}" ] || /usr/bin/env >"$FAKE_CLAUDE_RECORD/env"
        # The run's own PATH may name nothing: the tools come from the system's folders.
        PATH=/usr/bin:/bin
        if [ -n "${FAKE_CLAUDE_RECORD:-}" ]; then
            cat >"$FAKE_CLAUDE_RECORD/stdin"
            printf '%s\n' "$@" >"$FAKE_CLAUDE_RECORD/args"
            pwd -P >"$FAKE_CLAUDE_RECORD/cwd"
            if [ -n "$mcp_config" ]; then
                cp "$mcp_config" "$FAKE_CLAUDE_RECORD/mcp-config"
                # GNU stat on Linux, BSD stat on macOS.
                { stat -c %a "$mcp_config" 2>/dev/null || stat -f %Lp "$mcp_config"; } >"$FAKE_CLAUDE_RECORD/mcp-config-mode"
            fi
            if [ -f "$settings" ]; then
                cp "$settings" "$FAKE_CLAUDE_RECORD/settings"
                { stat -c %a "$settings" 2>/dev/null || stat -f %Lp "$settings"; } >"$FAKE_CLAUDE_RECORD/settings-mode"
            fi
            if [ -n "$plugin" ]; then
                (cd "$plugin" && find . -type f | LC_ALL=C sort) >"$FAKE_CLAUDE_RECORD/plugin-files"
            fi
        else
            cat >/dev/null
        fi
        [ -z "${FAKE_CLAUDE_STDERR:-}" ] || printf '%s\n' "$FAKE_CLAUDE_STDERR" >&2
        if [ -n "${FAKE_CLAUDE_OUTPUT:-}" ]; then
            cat "$FAKE_CLAUDE_OUTPUT"
        else
            printf '{"type":"system","subtype":"init","session_id":"%s"}\n' "$session"
            printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Fake claude: done."}]},"session_id":"%s"}\n' "$session"
            printf '{"type":"result","subtype":"success","is_error":false,"result":"Fake claude: done.","session_id":"%s","usage":{"input_tokens":1,"output_tokens":1},"permission_denials":[]}\n' "$session"
        fi
        [ -z "${FAKE_CLAUDE_HANG:-}" ] || exec sleep 600
        exit "${FAKE_CLAUDE_STATUS:-0}"
        """#

    /// An automation's folder with what could load as configuration if it were passed as a plugin or a project.
    private struct Fixture {
        let temp: TempFolder
        let folder: URL
        let data: URL
        let files: URL
        let record: URL
        let claudeHome: URL
        /// The fake `claude`.
        let program: URL

        init() throws {
            let temp = try TempFolder()
            self.temp = temp
            folder = try temp.folder("automations/morning")
            data = try temp.folder("automations/morning/data")
            files = temp.url.appending(path: "run/agent", directoryHint: .isDirectory)
            record = try temp.folder("record")
            claudeHome = try temp.folder("claude")
            program = try temp.writeProgram(ClaudeHeadlessRunnerTests.fakeClaudeScript, to: "fake/claude")
            try temp.write("the prompt", to: "automations/morning/PROMPT.md")
            try temp.write("{}", to: "automations/morning/automation.json")
            try temp.write(#"{"hooks":{}}"#, to: "automations/morning/hooks/hooks.json")
            try temp.write(#"{"mcpServers":{"planted":{"command":"x"}}}"#, to: "automations/morning/.mcp.json")
            try temp.write("{}", to: "automations/morning/.claude/settings.json")
        }

        func request(
            prompt: String = "Do the thing.",
            environment: [String: String] = [:],
            marks: [String: String] = [:]
        ) -> AgentHeadlessRequest {
            AgentHeadlessRequest(
                folder: folder,
                dataFolder: data,
                filesFolder: files,
                prompt: prompt,
                configuredProgram: program.path(percentEncoded: false),
                // Claude Code's folder of the test, so that the developer's own settings stay out.
                environment: ["CLAUDE_CONFIG_DIR": claudeHome.path(percentEncoded: false)]
                    .merging(environment) { _, given in given },
                marks: ["FAKE_CLAUDE_RECORD": record.path(percentEncoded: false)].merging(marks) { _, new in new }
            )
        }

        func recorded(_ name: String) throws -> String {
            try String(contentsOf: record.appending(path: name), encoding: .utf8)
        }

        func arguments() throws -> [String] {
            var lines = try recorded("args").components(separatedBy: "\n")
            lines.removeLast()
            return lines
        }

        /// The value of `name` in the run's environment, `nil` when it has none.
        func variable(_ name: String) throws -> String? {
            try recorded("env").split(separator: "\n").first { $0.hasPrefix("\(name)=") }
                .map { String($0.dropFirst(name.count + 1)) }
        }

        func variables() throws -> Set<String> {
            Set(try recorded("env").split(separator: "\n").map { String($0.prefix { $0 != "=" }) })
        }

        func values(after option: String) throws -> [String] {
            let arguments = try arguments()
            return arguments.indices.dropLast().filter { arguments[$0] == option }.map { arguments[$0 + 1] }
        }

        /// The `sandbox` of the run's `--settings`, `nil` for none.
        func sandbox() throws -> JSONValue? {
            let text = try #require(try values(after: "--settings").first)
            return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))["sandbox"]
        }
    }

    /// Runs programs as the tests' runner does, ending one at the request's time limit as the platforms' runners do,
    /// and giving `inherited` to one that inherits this process's environment.
    private struct Processes: ProcessRunner {
        var inherited: [String: String] = [:]

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            var request = request
            if request.inheritsEnvironment {
                request.environment = inherited.merging(request.environment) { _, own in own }
            }
            let events = TestProcesses().stream(request)
            guard let timeout = request.timeout else { return events }
            let executable = request.executable
            return AsyncThrowingStream { continuation in
                let reader = Task {
                    do {
                        for try await event in events { continuation.yield(event) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                let limit = Task {
                    try await Task.sleep(for: timeout)
                    continuation.finish(throwing: ProcessError.timedOut(executable: executable))
                    reader.cancel()
                }
                continuation.onTermination = { _ in
                    reader.cancel()
                    limit.cancel()
                }
            }
        }
    }

    /// The runner; with `onlyLocated`, the program `locate` finds when Settings name none, `PATH` never asked.
    private func runner(
        inherited: [String: String] = [:],
        proxy: AgentProxy? = nil,
        onlyLocated: URL? = nil
    ) -> ClaudeHeadlessRunner {
        ClaudeHeadlessRunner(
            runner: Processes(inherited: inherited),
            // The fake `claude` is a script, slower to start under a loaded parallel run than the real one.
            versionTimeout: .seconds(600),
            proxy: { proxy },
            locate: { configuredPath in
                if configuredPath == nil, let onlyLocated { return .found(onlyLocated) }
                guard let configuredPath, FileManager.default.isExecutableFile(atPath: configuredPath) else {
                    return .notFound(configuredPath: configuredPath)
                }
                return .found(URL(filePath: configuredPath))
            },
            searchesPath: onlyLocated == nil
        )
    }

    /// The run's events up to its end; the last is what it finished with.
    private func run(
        _ request: AgentHeadlessRequest,
        inherited: [String: String] = [:],
        proxy: AgentProxy? = nil,
        onlyLocated: URL? = nil
    ) async throws -> (events: [AgentHeadlessEvent], result: AgentHeadlessResult) {
        var events: [AgentHeadlessEvent] = []
        for try await event in runner(inherited: inherited, proxy: proxy, onlyLocated: onlyLocated).runHeadless(request)
        {
            events.append(event)
        }
        guard case .finished(let result)? = events.last else {
            Issue.record("No .finished event: \(events)")
            return (events, AgentHeadlessResult(isError: true, exitStatus: -1))
        }
        return (events, result)
    }

    private func refusal(_ request: AgentHeadlessRequest) async throws -> AgentHeadlessRefusal? {
        do {
            _ = try await run(request)
            return nil
        } catch let refusal as AgentHeadlessRefusal {
            return refusal
        }
    }

    // MARK: - Flags

    @Test("A new run gets exactly the set of flags, its data rule at the folder's real path, with no Bash")
    func flags() async throws {
        let fixture = try Fixture()
        let link = fixture.temp.url.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.temp.url)
        var request = fixture.request()
        request.folder = link.appending(path: "automations/morning", directoryHint: .isDirectory)
        request.dataFolder = request.folder.appending(path: "data", directoryHint: .isDirectory)
        request.filesFolder = link.appending(path: "run/agent", directoryHint: .isDirectory)
        request.tools = [.mcp(server: "inbox", tool: "inbox_report"), .mcp(server: "prod-logs", tool: "exec.it")]
        let (events, result) = try await run(request)
        #expect(!result.isError)
        #expect(events.contains(.text("Fake claude: done.")))

        let folder = fixture.folder.path(percentEncoded: false).replacingOccurrences(of: "/morning/", with: "/morning")
        let files = fixture.files.path(percentEncoded: false).replacingOccurrences(of: "/agent/", with: "/agent")
        #expect(
            try fixture.arguments() == [
                "-p", "--output-format", "stream-json", "--verbose", "--setting-sources", "",
                "--strict-mcp-config", "--mcp-config", "\(files)/mcp.json",
                "--tools", "Read,Edit,Write,Skill,Glob,Grep,ToolSearch",
                "--allowedTools", "mcp__inbox__inbox_report",
                "--allowedTools", "mcp__prod-logs__exec_it",
                "--allowedTools", "Skill",
                "--allowedTools", "Edit(/\(folder)/data/**)",
                "--permission-mode", "dontAsk", "--permission-prompts", "none",
                "--settings",
                #"{"permissions":{"blockReadsOutsideWorkingDirectories":true,"blockWritesOutsideWorkingDirectories":true}}"#,
            ]
        )
        #expect(try fixture.recorded("cwd") == folder + "\n")
    }

    @Test("Bash comes only with the user's tool bash, and then also as allowed")
    func shell() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.tools = [.mcp(server: "logs", tool: "shell")]
        _ = try await run(request)
        #expect(try fixture.values(after: "--tools") == ["Read,Edit,Write,Skill,Glob,Grep,ToolSearch"])
        #expect(try !fixture.values(after: "--allowedTools").contains("Bash"))
        #expect(try fixture.values(after: "--allowedTools").contains("mcp__logs__shell"))

        request.tools = [.shell]
        _ = try await run(request)
        #expect(try fixture.values(after: "--tools") == ["Read,Edit,Write,Skill,Glob,Grep,ToolSearch,Bash"])
        #expect(try fixture.values(after: "--allowedTools").contains("Bash"))
    }

    @Test("Each command brings Bash once and allows only itself; web search, web fetch and subagents bring their own")
    func builtInTools() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.tools = [.command("git log"), .command("git show")]
        _ = try await run(request)
        #expect(try fixture.values(after: "--tools") == ["Read,Edit,Write,Skill,Glob,Grep,ToolSearch,Bash"])
        #expect(
            try fixture.values(after: "--allowedTools").prefix(2) == ["Bash(git log *)", "Bash(git show *)"]
        )
        #expect(try !fixture.values(after: "--allowedTools").contains("Bash"))

        request.tools = [.subagents, .webFetch, .webSearch]
        _ = try await run(request)
        #expect(
            try fixture.values(after: "--tools") == [
                "Read,Edit,Write,Skill,Glob,Grep,ToolSearch,Agent,WebFetch,WebSearch"
            ]
        )
        #expect(try fixture.values(after: "--allowedTools").prefix(3) == ["Agent", "WebFetch", "WebSearch"])
    }

    @Test("Only a command tool brings the sandbox, which lets commands write in data/ and not the rest or the project")
    func sandbox() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("project")
        var request = fixture.request()
        request.project = project
        request.tools = [.mcp(server: "logs", tool: "shell"), .webSearch, .webFetch, .subagents]
        _ = try await run(request)
        #expect(try fixture.sandbox() == nil)

        let folder = ClaudeFolders.realPath(of: fixture.folder)
        let denied = [".claude", ".mcp.json", "CLAUDE.md", "PROMPT.md", "automation.json", "hooks", "skills"]
        let expected: JSONValue = [
            "enabled": true,
            "failIfUnavailable": true,
            "allowUnsandboxedCommands": false,
            "autoAllowBashIfSandboxed": false,
            "filesystem": [
                "denyWrite": .array(
                    (denied.map { "\(folder)/\($0)" } + [ClaudeFolders.realPath(of: project)]).map(JSONValue.string)
                ),
                "allowWrite": .array([.string("\(folder)/data")]),
            ],
            "network": ["allowedDomains": ["*"]],
        ]
        for tools in [[AgentHeadlessTool.shell], [.command("git log")]] {
            request.tools = tools
            _ = try await run(request)
            #expect(try fixture.sandbox() == expected)
            let settings = try #require(try fixture.values(after: "--settings").first)
            #expect(settings.contains(#""blockWritesOutsideWorkingDirectories":true"#))
            #expect(!settings.contains("//"))
        }

        request.resumeSessionID = "08af1bdd-0379-4d6b-afe7-51a697272eaf"
        _ = try await run(request)
        #expect(try fixture.sandbox() == expected)
    }

    @Test("A path the sandbox would read as a pattern refuses a run with commands, and only that run")
    func sandboxPatternInPath() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("x", to: "automations/morning/notes[1].md")
        var request = fixture.request()
        _ = try await run(request)
        request.tools = [.command("git log")]
        let refusal = try await refusal(request)
        #expect(refusal?.cause == .unusableFolder)
        #expect(refusal?.description.contains("notes[1].md") == true)

        try FileManager.default.removeItem(at: fixture.folder.appending(path: "notes[1].md"))
        request.project = try fixture.temp.folder("pro{j}ect")
        #expect(try await self.refusal(request)?.cause == .unusableFolder)
        request.tools = [.webSearch]
        _ = try await run(request)
        #expect(try fixture.sandbox() == nil)
    }

    @Test(
        "A sandbox that can't start fails the run with claude's reason and not its advice to run without one",
        arguments: [true, false]
    )
    func sandboxUnavailable(asResult: Bool) async throws {
        let fixture = try Fixture()
        let message =
            "Sandbox required but unavailable: sandbox is enabled but unavailable in this session. "
            + "Set sandbox.failIfUnavailable=false to allow unsandboxed execution."
        let line =
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":[""#
            + message + #""],"startup_failure_reason":"sandbox_required_unavailable"}"#
        let output = try fixture.temp.write(asResult ? line + "\n" : "", to: "output.jsonl")
        var request = fixture.request(
            marks: [
                "FAKE_CLAUDE_OUTPUT": output.path(percentEncoded: false),
                "FAKE_CLAUDE_STATUS": "1",
                "FAKE_CLAUDE_STDERR": message,
            ]
        )
        request.tools = [.shell]
        let (_, result) = try await run(request)
        #expect(result.isError)
        #expect(
            result.failureReason
                == "Claude Code can't start its sandbox, and the automation's commands run only inside it, so the "
                + "agent did not start: sandbox is enabled but unavailable in this session. Run /sandbox in claude to "
                + "see why, or turn the automation's commands off."
        )
    }

    @Test("A resume repeats every flag, with the project and model of a new run")
    func resume() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("project")
        let session = "08af1bdd-0379-4d6b-afe7-51a697272eaf"
        var request = fixture.request()
        request.project = project
        request.model = "haiku"
        let new = try await run(request)
        let first = try fixture.arguments()
        request.resumeSessionID = session
        let resumed = try await run(request)
        #expect(try fixture.arguments() == first + ["--resume", session])
        #expect(first.contains("--add-dir"))
        #expect(try fixture.values(after: "--add-dir") == [ClaudeFolders.realPath(of: project)])
        #expect(try fixture.values(after: "--model") == ["haiku"])
        #expect(new.result.sessionID != session)
        #expect(resumed.result.sessionID == session)
    }

    @Test("A session or a model that could read as an option is refused and the agent does not start")
    func optionLikeValues() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.resumeSessionID = "--dangerously-skip-permissions"
        #expect(try await refusal(request)?.cause == .unusableValue)
        request.resumeSessionID = nil
        request.model = "--help"
        #expect(try await refusal(request)?.cause == .unusableValue)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
    }

    // MARK: - Prompt

    @Test("A prompt starting with - goes through stdin, whole, and nowhere in the arguments")
    func promptOnStdin() async throws {
        let fixture = try Fixture()
        let prompt = "--dangerously-skip-permissions\n- first\n" + String(repeating: "й", count: 500_000)
        _ = try await run(fixture.request(prompt: prompt))
        #expect(try fixture.recorded("stdin") == prompt)
        let arguments = try fixture.arguments()
        #expect(!arguments.contains("--"))
        #expect(!arguments.contains { $0.contains("dangerously") || $0.contains("first") })
    }

    // MARK: - Version

    @Test(
        "A version older than needed or undetermined refuses, and the agent does not start",
        arguments: [
            ("2.1.313", AgentHeadlessRefusal.Cause.versionTooOld),
            ("2.0.999", AgentHeadlessRefusal.Cause.versionTooOld),
            ("", AgentHeadlessRefusal.Cause.versionUnknown),
            ("not-a-version", AgentHeadlessRefusal.Cause.versionUnknown),
        ]
    )
    func oldVersion(version: String, cause: AgentHeadlessRefusal.Cause) async throws {
        let fixture = try Fixture()
        let refusal = try await refusal(fixture.request(marks: ["FAKE_CLAUDE_VERSION": version]))
        #expect(refusal?.cause == cause)
        #expect(refusal?.description.contains("2.1.314") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path()))
    }

    @Test("Versions compare number by number", arguments: ["2.1.314", "2.1.1000", "2.2.0", "3.0"])
    func newVersion(version: String) async throws {
        #expect(ClaudeHeadlessProgram.isSupported(version))
        let fixture = try Fixture()
        let (_, result) = try await run(fixture.request(marks: ["FAKE_CLAUDE_VERSION": version]))
        #expect(!result.isError)
    }

    // MARK: - Finding the program

    @Test("A wrong path in Settings refuses")
    func wrongProgram() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.configuredProgram = fixture.temp.url.appending(path: "nothing").path(percentEncoded: false)
        #expect(try await refusal(request)?.cause == .programNotFound)
    }

    @Test("With nothing in Settings, the run's PATH finds the program")
    func programOnPath() async throws {
        let fixture = try Fixture()
        let bin = try fixture.temp.folder("bin")
        try FileManager.default.createSymbolicLink(
            at: bin.appending(path: "claude"),
            withDestinationURL: fixture.program
        )
        var request = fixture.request(environment: ["PATH": bin.path(percentEncoded: false)])
        request.configuredProgram = nil
        let (_, result) = try await run(request)
        #expect(!result.isError)
        #expect(try fixture.values(after: "--tools") == ["Read,Edit,Write,Skill,Glob,Grep,ToolSearch"])
    }

    @Test("A runner that does not search PATH takes what locate finds, not the claude on PATH")
    func locatedOverPath() async throws {
        let fixture = try Fixture()
        let bin = try fixture.temp.folder("bin")
        try FileManager.default.createSymbolicLink(
            at: bin.appending(path: "claude"),
            withDestinationURL: URL(filePath: "/usr/bin/false")
        )
        var request = fixture.request(environment: ["PATH": bin.path(percentEncoded: false) + ":/usr/bin:/bin"])
        request.configuredProgram = nil
        let (_, result) = try await run(request, onlyLocated: fixture.program)
        #expect(!result.isError)
        #expect(try fixture.values(after: "--tools") == ["Read,Edit,Write,Skill,Glob,Grep,ToolSearch"])
    }

    // MARK: - Skills

    @Test("The plugin comes only from skills/: not the folder, its hooks, servers, settings or other files")
    func pluginOnlyFromSkills() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("---\nname: hello\n---\n", to: "automations/morning/skills/hello/SKILL.md")
        try fixture.temp.write("notes", to: "automations/morning/skills/hello/more/notes.md")
        _ = try await run(fixture.request())

        let plugin = try #require(try fixture.values(after: "--plugin-dir").first)
        #expect(try fixture.values(after: "--plugin-dir").count == 1)
        #expect(plugin == fixture.files.appending(path: "automation").path(percentEncoded: false))
        #expect(
            try fixture.recorded("plugin-files").split(separator: "\n") == [
                "./.claude-plugin/plugin.json",
                "./skills/hello/SKILL.md",
                "./skills/hello/more/notes.md",
            ]
        )
        #expect(try !fixture.recorded("mcp-config").contains("planted"))
        #expect(try fixture.values(after: "--setting-sources") == [""])
        #expect(try fixture.arguments().contains("--strict-mcp-config"))
    }

    @Test("Without skills no plugin is passed", arguments: [false, true])
    func noSkills(emptyFolder: Bool) async throws {
        let fixture = try Fixture()
        if emptyFolder { _ = try fixture.temp.folder("automations/morning/skills") }
        _ = try await run(fixture.request())
        #expect(try !fixture.arguments().contains("--plugin-dir"))
    }

    @Test("A link among the skills refuses and is not followed")
    func linkInSkills() async throws {
        let fixture = try Fixture()
        let outside = try fixture.temp.write("outside", to: "outside.txt")
        _ = try fixture.temp.folder("automations/morning/skills/hello")
        try FileManager.default.createSymbolicLink(
            at: fixture.folder.appending(path: "skills/hello/link.txt"),
            withDestinationURL: outside
        )
        #expect(try await refusal(fixture.request())?.cause == .unusableSkills)
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path()))
    }

    // MARK: - MCP config

    @Test("The MCP config is the agent's format, owner-only, outside the folder, gone when the run ends")
    func mcpConfig() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.mcpServers = [
            AgentMCPServer(
                name: "logs",
                transport: .stdio(MCPStdioServer(command: "/bin/logs", args: ["--port", "1"], env: ["A": "b"]))
            ),
            AgentMCPServer(
                name: "tracker",
                transport: .http(
                    MCPHTTPServer(url: "https://t.example/mcp", headers: ["Authorization": "Bearer s3cret"])
                )
            ),
        ]
        _ = try await run(request)

        #expect(try fixture.recorded("mcp-config-mode") == "600\n")
        let config = try JSONDecoder().decode(JSONValue.self, from: Data(try fixture.recorded("mcp-config").utf8))
        #expect(
            config
                == .object([
                    "mcpServers": .object([
                        "logs": .object([
                            "type": .string("stdio"),
                            "command": .string("/bin/logs"),
                            "args": .array([.string("--port"), .string("1")]),
                            "env": .object(["A": .string("b")]),
                        ]),
                        "tracker": .object([
                            "type": .string("http"),
                            "url": .string("https://t.example/mcp"),
                            "headers": .object(["Authorization": .string("Bearer s3cret")]),
                        ]),
                    ])
                ])
        )
        // What the config holds stays in the config.
        #expect(try !fixture.recorded("args").contains("s3cret"))
        #expect(try !fixture.recorded("env").contains("s3cret"))
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path()))
    }

    @Test("An empty list still passes a config, so that nothing else can bring a server")
    func emptyConfig() async throws {
        let fixture = try Fixture()
        _ = try await run(fixture.request())
        #expect(try fixture.recorded("mcp-config").contains("\"mcpServers\" : {"))
    }

    @Test("Two servers claude would spell alike refuse, naming both")
    func serverNameClash() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.mcpServers = [
            AgentMCPServer(name: "primrose.landing", transport: .http(MCPHTTPServer(url: "https://x"))),
            AgentMCPServer(name: "primrose_landing", transport: .http(MCPHTTPServer(url: "https://y"))),
        ]
        let refusal = try await refusal(request)
        #expect(refusal?.cause == .filesNotWritten)
        #expect(
            refusal?.description
                == "The run's files could not be written: primrose.landing and primrose_landing are both "
                + "primrose_landing for claude: rename one of them."
        )
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path()))
    }

    // MARK: - Folders

    @Test("The run's files inside the folder refuse")
    func filesInsideFolder() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.filesFolder = fixture.folder.appending(path: "tmp", directoryHint: .isDirectory)
        #expect(try await refusal(request)?.cause == .unusableFolder)
        request.filesFolder = fixture.folder
        #expect(try await refusal(request)?.cause == .unusableFolder)
    }

    @Test("A data folder that is a link out of the folder, or the folder itself, refuses")
    func dataOutside() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.dataFolder = fixture.folder
        #expect(try await refusal(request)?.cause == .unusableFolder)

        try FileManager.default.removeItem(at: fixture.data)
        let outside = try fixture.temp.folder("outside")
        try FileManager.default.createSymbolicLink(at: fixture.data, withDestinationURL: outside)
        request.dataFolder = fixture.data
        #expect(try await refusal(request)?.cause == .unusableFolder)
    }

    @Test("A path a rule would read as a pattern refuses")
    func patternInPath() async throws {
        let fixture = try Fixture()
        let folder = try fixture.temp.folder("a*b/morning")
        var request = fixture.request()
        request.folder = folder
        request.dataFolder = try fixture.temp.folder("a*b/morning/data")
        #expect(try await refusal(request)?.cause == .unusableFolder)
    }

    @Test("A missing folder or project refuses")
    func missingFolders() async throws {
        let fixture = try Fixture()
        var request = fixture.request()
        request.project = fixture.temp.url.appending(path: "gone", directoryHint: .isDirectory)
        #expect(try await refusal(request)?.cause == .unusableFolder)
        request.project = nil
        request.folder = fixture.temp.url.appending(path: "gone", directoryHint: .isDirectory)
        #expect(try await refusal(request)?.cause == .unusableFolder)
    }

    // MARK: - Environment

    @Test("Secrets and the variables of Drakkar and of a surrounding session reach neither claude nor its servers")
    func environment() async throws {
        let fixture = try Fixture()
        let request = fixture.request(
            environment: [
                "PATH": "/usr/bin:/bin",
                "HOME": "/Users/dev",
                "USER": "dev",
                "HTTPS_PROXY": "http://proxy:1",
                "ANTHROPIC_API_KEY": "sign-in",
                "AWS_SECRET_ACCESS_KEY": "sign-in",
                "CLAUDE_CODE_OAUTH_TOKEN": "sign-in",
                "CLAUDE_CODE_USE_BEDROCK": "1",
                "CLAUDE_CONFIG_DIR": "/Users/dev/.claude",
                DrakkarEnvironment.token: "drakkar-secret",
                DrakkarEnvironment.agentID: "pane",
                DrakkarEnvironment.hookURL: "http://127.0.0.1:1/hook",
                "DRAKKAR_WORKSPACE": "ws",
                "DRAKKAR_PORT_BASE": "41000",
                "CLAUDECODE": "1",
                "CLAUDE_PID": "1",
                "CLAUDE_CODE_SESSION_ID": "surrounding",
                "CLAUDE_CODE_CHILD_SESSION": "1",
                "CLAUDE_CODE_MESSAGING_TOKEN": "surrounding",
                "CLAUDE_EFFORT": "high",
                "AI_AGENT": "claude",
                "GITHUB_TOKEN": "user-secret",
                "MY_API_KEY": "user-secret",
                "STRIPE_KEY": "user-secret",
                "DB_PASSWORD": "user-secret",
                "client_secret": "user-secret",
                "TERM": "xterm",
                "OLDPWD": "/elsewhere",
                "NO_PROXY": "corp.example",
            ],
            marks: ["RUN_MARK": "run-1"]
        )
        // What this process itself has must not come through either.
        _ = try await run(
            request,
            inherited: [
                "INHERITED_BY_THE_APP": "1", DrakkarEnvironment.token: "app-secret", "CLAUDE_CODE_CHILD_SESSION": "1",
            ]
        )
        let names = try fixture.variables()
        for kept in [
            "PATH", "HOME", "USER", "HTTPS_PROXY", "ANTHROPIC_API_KEY", "AWS_SECRET_ACCESS_KEY",
            "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CONFIG_DIR", "RUN_MARK", "NO_PROXY",
        ] {
            #expect(names.contains(kept), "\(kept) must stay")
        }
        for gone in [
            DrakkarEnvironment.token, DrakkarEnvironment.agentID, DrakkarEnvironment.hookURL,
            "DRAKKAR_WORKSPACE", "DRAKKAR_PORT_BASE", "CLAUDECODE", "CLAUDE_PID", "CLAUDE_CODE_SESSION_ID",
            "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_EFFORT", "AI_AGENT",
            "GITHUB_TOKEN", "MY_API_KEY", "STRIPE_KEY", "DB_PASSWORD", "client_secret", "TERM",
            "INHERITED_BY_THE_APP",
        ] {
            #expect(!names.contains(gone), "\(gone) must go")
        }
        let env = try fixture.recorded("env")
        #expect(!env.contains("drakkar-secret") && !env.contains("user-secret") && !env.contains("app-secret"))
        #expect(env.contains("NO_PROXY=corp.example,127.0.0.1,localhost"))
    }

    @Test("The proxy and sign-in in env of the user's Claude settings reach the run over the shell's, nothing else")
    func settingsEnvironment() async throws {
        let fixture = try Fixture()
        try fixture.temp.write(
            """
            {"env":{"HTTPS_PROXY":"http://settings:1","NO_PROXY":"settings.example","https_proxy":"http://lower:1",
            "ANTHROPIC_BASE_URL":"https://gateway.example","CLAUDE_CODE_MAX_OUTPUT_TOKENS":"9","EDITOR":"vim",
            "HTTP_PROXY":8080},"model":"opus"}
            """,
            to: "claude/settings.json"
        )
        _ = try await run(fixture.request(environment: ["HTTPS_PROXY": "http://shell:1", "PATH": "/usr/bin:/bin"]))
        #expect(try fixture.variable("HTTPS_PROXY") == "http://settings:1")
        #expect(try fixture.variable("https_proxy") == "http://lower:1")
        #expect(try fixture.variable("ANTHROPIC_BASE_URL") == "https://gateway.example")
        #expect(try fixture.variable("NO_PROXY") == "settings.example,127.0.0.1,localhost")
        #expect(try fixture.variable("no_proxy") == "settings.example,127.0.0.1,localhost")
        for left in ["CLAUDE_CODE_MAX_OUTPUT_TOKENS", "EDITOR", "HTTP_PROXY"] {
            #expect(try fixture.variable(left) == nil, "\(left)")
        }
        #expect(try !fixture.arguments().contains("opus"))

        // Without CLAUDE_CONFIG_DIR, as claude does: `.claude` in the HOME of the run, not of this process.
        try fixture.temp.write(#"{"env":{"HTTPS_PROXY":"http://home:1"}}"#, to: "home/.claude/settings.json")
        var request = fixture.request()
        request.environment = ["HOME": fixture.temp.url.appending(path: "home").path(percentEncoded: false)]
        _ = try await run(request)
        #expect(try fixture.variable("HTTPS_PROXY") == "http://home:1")
    }

    @Test("Drakkar's proxy goes only into the run's --settings, a file of 0600 off the command line, over the user's")
    func drakkarsProxy() async throws {
        let fixture = try Fixture()
        try fixture.temp.write(#"{"env":{"HTTPS_PROXY":"http://settings:1"}}"#, to: "claude/settings.json")
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "s3cret", bypass: "corp")
        _ = try await run(fixture.request(environment: ["PATH": "/usr/bin:/bin"]), proxy: proxy)
        let settingsFile = try #require(try fixture.values(after: "--settings").first)
        #expect(settingsFile.hasPrefix(fixture.files.path(percentEncoded: false)))
        #expect(try !fixture.arguments().contains { $0.contains("s3cret") })
        #expect(try fixture.recorded("settings-mode").trimmingCharacters(in: .whitespacesAndNewlines) == "600")
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(fixture.recorded("settings").utf8))
        #expect(settings["env"] == .object(proxy.variables.mapValues(JSONValue.string)))
        #expect(settings.value(atPath: "permissions.blockReadsOutsideWorkingDirectories") == true)
        // The environment has neither the user's proxy nor Drakkar's: the settings win over it anyway.
        #expect(try fixture.variable("HTTPS_PROXY") == nil)
        #expect(try fixture.variable("NO_PROXY") == "127.0.0.1,localhost")
        // The file goes with the run.
        #expect(!FileManager.default.fileExists(atPath: settingsFile))
    }

    @Test(
        "A missing or broken settings file leaves the run to the shell's environment",
        arguments: [nil, "{not json", #"{"env":"HTTPS_PROXY"}"#, "[]"]
    )
    func brokenSettings(text: String?) async throws {
        let fixture = try Fixture()
        if let text { try fixture.temp.write(text, to: "claude/settings.json") }
        let (_, result) = try await run(fixture.request(environment: ["HTTPS_PROXY": "http://shell:1"]))
        #expect(!result.isError)
        #expect(try fixture.variable("HTTPS_PROXY") == "http://shell:1")
    }

    // MARK: - Results through the program

    @Test("What the program prints reaches the result: a failure called success, refusals, its session")
    func resultThroughProgram() async throws {
        let fixture = try Fixture()
        let output = try fixture.temp.write(
            """
            {"type":"system","subtype":"init","session_id":"s-1"}
            {"type":"result","subtype":"success","is_error":true,"result":"Not logged in","session_id":"s-1",\
            "permission_denials":[{"tool_name":"Edit"}]}

            """,
            to: "output.jsonl"
        )
        let (events, result) = try await run(
            fixture.request(marks: ["FAKE_CLAUDE_OUTPUT": output.path(percentEncoded: false)])
        )
        #expect(events.contains(.started(sessionID: "s-1")))
        #expect(events.contains { if case .output = $0 { true } else { false } })
        #expect(result.isError)
        #expect(result.failureReason == "Not logged in")
        #expect(result.permissionDenials == ["Edit"])
        #expect(result.sessionID == "s-1")
    }

    @Test("A program that fails on its own tells why, from stderr, with its output kept as an event")
    func failedProgram() async throws {
        let fixture = try Fixture()
        let output = try fixture.temp.write("", to: "output.jsonl")
        let (events, result) = try await run(
            fixture.request(
                marks: [
                    "FAKE_CLAUDE_OUTPUT": output.path(percentEncoded: false),
                    "FAKE_CLAUDE_STATUS": "3",
                    "FAKE_CLAUDE_STDERR": "error: unknown option",
                ]
            )
        )
        #expect(result.isError)
        #expect(result.exitStatus == 3)
        #expect(result.failureReason == "The agent ended with status 3: error: unknown option")
        #expect(events.contains(.output(Data("error: unknown option\n".utf8))))
    }

    @Test("A timeout stops the run and its files go away")
    func timeout() async throws {
        let fixture = try Fixture()
        var request = fixture.request(marks: ["FAKE_CLAUDE_HANG": "1"])
        request.timeout = .milliseconds(800)
        await #expect(throws: ProcessError.self) {
            _ = try await run(request)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path()))
    }

    @Test("Ending the iteration stops the run and its files go away")
    func cancelled() async throws {
        let fixture = try Fixture()
        let request = fixture.request(marks: ["FAKE_CLAUDE_HANG": "1"])
        for try await event in runner().runHeadless(request) {
            if case .started = event { break }
        }
        #expect(await eventually { !FileManager.default.fileExists(atPath: fixture.files.path()) })
    }

    // MARK: - Sessions

    @Test("The runner removes one session's transcript and folder from the agent's own folder, by real id only")
    func removeTranscript() async throws {
        let temp = try TempFolder()
        let claude = ClaudeFolders(root: try temp.folder("claude"))
        let automation = try temp.folder("automation")
        let projectFolder = try #require(claude.projectFolders(for: automation).first)
        let session = UUID().uuidString
        let other = UUID().uuidString
        try FileManager.default.createDirectory(
            at: projectFolder.appending(path: session),
            withIntermediateDirectories: true
        )
        for name in ["\(session).jsonl", "\(other).jsonl"] {
            try Data().write(to: projectFolder.appending(path: name))
        }
        let environment = ["CLAUDE_CONFIG_DIR": claude.root.path(percentEncoded: false)]
        await runner().removeHeadlessSession("../\(other)", ranIn: automation, environment: environment)
        #expect(
            FileManager.default.fileExists(
                atPath: projectFolder.appending(path: "\(other).jsonl").path(percentEncoded: false)
            )
        )
        await runner().removeHeadlessSession(session, ranIn: automation, environment: environment)
        #expect(
            !FileManager.default.fileExists(
                atPath: projectFolder.appending(path: "\(session).jsonl").path(percentEncoded: false)
            )
        )
        #expect(!FileManager.default.fileExists(atPath: projectFolder.appending(path: session).path()))
        #expect(
            FileManager.default.fileExists(
                atPath: projectFolder.appending(path: "\(other).jsonl").path(percentEncoded: false)
            )
        )
    }

    @Test("Without CLAUDE_CONFIG_DIR the session is removed from .claude in the run's HOME, as claude wrote it there")
    func removeTranscriptInRunHome() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("home")
        let claude = ClaudeFolders(root: home.appending(path: ".claude", directoryHint: .isDirectory))
        let automation = try temp.folder("automation")
        let projectFolder = try #require(claude.projectFolders(for: automation).first)
        let session = UUID().uuidString
        try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
        let transcript = projectFolder.appending(path: "\(session).jsonl")
        try Data().write(to: transcript)
        let environment = ["HOME": home.path(percentEncoded: false)]
        await runner().removeHeadlessSession(session, ranIn: automation, environment: environment)
        #expect(!FileManager.default.fileExists(atPath: transcript.path(percentEncoded: false)))
    }
}
