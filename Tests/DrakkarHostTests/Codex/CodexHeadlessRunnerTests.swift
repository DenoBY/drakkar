import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Codex headless runner", .hangGuard)
struct CodexHeadlessRunnerTests {
    /// Stands in for `codex exec`, `codex --version` and `codex delete`.
    ///
    /// - FAKE_CODEX_RECORD=<folder> keeps `args` (one a line), `stdin`, `env`, `cwd` and `server`, the script of the
    ///   first server;
    /// - FAKE_CODEX_TELLS_NO_FEATURES=1 answers `experimentalFeature/list` with nothing;
    /// - FAKE_CODEX_DISTRUSTS=1 trusts no hook, whatever hash it gets;
    /// - FAKE_CODEX_NO_SANDBOX=1 starts no sandbox;
    /// - FAKE_CODEX_OFFLINE=1 waits for the network until it is stopped.
    private static let fakeCodexScript = #"""
        #!/bin/sh
        for word in "$@"; do
            [ "$word" = app-server ] || continue
            [ -n "${FAKE_CODEX_DISTRUSTS:-}" ] && trust=untrusted
            case "$*" in *'hooks.state={"/<session-flags>/x:0:0"={trusted_hash="sha256:h"}}'*) trust=${trust:-trusted} ;; esac
            while read -r line; do
                id=$(printf '%s' "$line" | /usr/bin/sed -nE 's/.*"id":([0-9]+).*/\1/p')
                case "$line" in
                    *'hooks/list'* | *'hooks\/list'*) echo "{\"id\":$id,\"result\":{\"data\":[{\"hooks\":[{\"key\":\"/home/hooks.json:0:0\",\"currentHash\":\"u\",\"trustStatus\":\"trusted\"},{\"key\":\"/<session-flags>/x:0:0\",\"currentHash\":\"sha256:h\",\"trustStatus\":\"${trust:-untrusted}\"}]}]}}" ;;
                    *'experimentalFeature/list'* | *'experimentalFeature\/list'*)
                        [ -n "${FAKE_CODEX_TELLS_NO_FEATURES:-}" ] && { echo "{\"id\":$id,\"result\":{}}"; continue; }
                        case "$line" in
                            *'"cursor":"2"'*) echo "{\"id\":$id,\"result\":{\"data\":[{\"name\":\"brand_new\",\"enabled\":true,\"defaultEnabled\":true}],\"nextCursor\":null}}" ;;
                            *) echo "{\"id\":$id,\"result\":{\"data\":[{\"name\":\"shell_tool\",\"enabled\":true,\"defaultEnabled\":true},{\"name\":\"apps\",\"enabled\":true,\"defaultEnabled\":true}],\"nextCursor\":\"2\"}}" ;;
                        esac ;;
                    *'config/read'* | *'config\/read'*)
                        [ -z "${FAKE_CODEX_RECORD:-}" ] || : >"$FAKE_CODEX_RECORD/asked"
                        echo "{\"id\":$id,\"result\":{\"config\":${FAKE_CODEX_CONFIG:-null}}}" ;;
                    *) [ -z "$id" ] || echo "{\"id\":$id,\"result\":{}}" ;;
                esac
            done
            exit 0
        done
        if [ "$1" = sandbox ]; then
            printf '%s\n' "$@" >"$FAKE_CODEX_RECORD/sandbox"
            printf '%s' "$CODEX_HOME" >"$FAKE_CODEX_RECORD/sandbox-home"
            [ -z "${FAKE_CODEX_NO_SANDBOX:-}" ] || { echo "bwrap: No permissions to create a new namespace" >&2; exit 1; }
            exit 0
        fi
        [ "$1" = --version ] && { echo "codex-cli ${FAKE_CODEX_VERSION-0.180.0}"; exit 0; }
        [ -z "${FAKE_CODEX_RECORD:-}" ] || /usr/bin/env >"$FAKE_CODEX_RECORD/env"
        PATH=/usr/bin:/bin
        [ -z "${FAKE_CODEX_RECORD:-}" ] || printf '%s\n' "$@" >"$FAKE_CODEX_RECORD/args"
        [ "$1" = delete ] && exit 0
        if [ -n "${FAKE_CODEX_RECORD:-}" ]; then cat >"$FAKE_CODEX_RECORD/stdin"; else cat >/dev/null; fi
        if [ -n "${FAKE_CODEX_RECORD:-}" ]; then
            pwd -P >"$FAKE_CODEX_RECORD/cwd"
            for file in "$(dirname "${TMPDIR:-/none/x}")"/secrets/server-*; do
                [ -f "$file" ] && cp "$file" "$FAKE_CODEX_RECORD/server"
            done
        fi
        echo '{"type":"thread.started","thread_id":"01a2b15d-0663-7171-9758-3be6cbe5f27d"}'
        while [ -n "${FAKE_CODEX_OFFLINE:-}" ]; do
            echo '{"type":"error","message":"Reconnecting... waiting for network (Connection failed)"}'
            sleep 0.1
        done
        echo '{"type":"item.completed","item":{"id":"i","type":"agent_message","text":"Done."}}'
        echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":2}}'
        """#

    private struct Fixture {
        let temp: TempFolder
        let folder: URL
        let files: URL
        let record: URL
        let program: URL
        let proxy: AgentProxy?

        init(proxy: AgentProxy? = nil) throws {
            temp = try TempFolder()
            folder = try temp.folder("place")
            _ = try temp.folder("place/data")
            files = temp.url.appending(path: "run/agent", directoryHint: .isDirectory)
            record = try temp.folder("record")
            program = try temp.writeProgram(CodexHeadlessRunnerTests.fakeCodexScript, to: "fake/codex")
            self.proxy = proxy
        }

        var runner: CodexHeadlessRunner { runner() }

        func runner(sandboxMayBeForbidden: Bool = false) -> CodexHeadlessRunner {
            CodexHeadlessRunner(
                runner: TestProcesses(),
                proxy: { [proxy] in proxy },
                commandCheck: { ["/Drakkar app", "check"] + $0.arguments },
                locate: { [program] _ in .found(program) },
                searchesPath: false,
                sandboxMayBeForbidden: sandboxMayBeForbidden
            )
        }

        var environment: [String: String] {
            [
                "HOME": temp.url.path(percentEncoded: false), "FAKE_CODEX_RECORD": record.path(percentEncoded: false),
                "GITHUB_TOKEN": "leak", "CODEX_API_KEY": "own", "DRAKKAR_TOKEN": "pane", "CODEX_THREAD_ID": "outer",
            ]
        }

        func question(_ session: AskSession = .new("chosen"), adding variables: [String: String] = [:])
            -> AgentAskRequest
        {
            AgentAskRequest(
                copy: folder,
                filesFolder: files,
                question: "Who?",
                session: session,
                environment: environment.merging(variables) { _, new in new }
            )
        }

        func automation(tools: [AgentHeadlessTool], adding variables: [String: String] = [:]) -> AgentHeadlessRequest {
            AgentHeadlessRequest(
                folder: folder,
                dataFolder: folder.appending(path: "data"),
                filesFolder: files,
                prompt: "Go",
                tools: tools,
                environment: environment.merging(variables) { _, new in new }
            )
        }

        func linkWorktree(_ worktree: String, to git: String) throws {
            let root = PathKey.plain(temp.url)
            try temp.write("gitdir: \(root)/\(git)\n", to: "\(worktree)/.git")
            try temp.write("\(root)/\(worktree)/.git\n", to: "\(git)/gitdir")
            try temp.write("ref: refs/heads/main\n", to: "\(git)/../../HEAD")
            _ = try temp.folder("\(git)/../../objects")
        }

        func recorded(_ name: String) throws -> String {
            try String(contentsOf: record.appending(path: name), encoding: .utf8)
        }
    }

    private static func events(_ stream: AsyncThrowingStream<AgentHeadlessEvent, any Error>) async throws
        -> [AgentHeadlessEvent]
    {
        var events: [AgentHeadlessEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private static func result(_ events: [AgentHeadlessEvent]) -> AgentHeadlessResult? {
        guard case .finished(let result) = events.last else { return nil }
        return result
    }

    @Test("A question runs in the copy on stdin, names its own session and leaves no file")
    func question() async throws {
        let fixture = try Fixture()
        let events = try await Self.events(fixture.runner.ask(fixture.question()))
        #expect(events.first == .started(sessionID: "01a2b15d-0663-7171-9758-3be6cbe5f27d"))
        #expect(events.contains(.text("Done.")))
        #expect(Self.result(events)?.isError == false)
        #expect(try fixture.recorded("stdin") == "Who?")
        #expect(try fixture.recorded("cwd") == PathKey.real(fixture.folder) + "\n")
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path(percentEncoded: false)))
    }

    @Test("The proxy's password and the user's secrets are nowhere but the environment that needs them")
    func secrets() async throws {
        let fixture = try Fixture(proxy: AgentProxy(address: "http://proxy:8080", user: "me", password: "hush"))
        _ = try await Self.events(fixture.runner.ask(fixture.question()))
        let environment = try fixture.recorded("env")
        #expect(environment.contains("HTTPS_PROXY=http://me:hush@proxy:8080"))
        #expect(environment.contains("CODEX_API_KEY=own"))
        for left in ["leak", "DRAKKAR_TOKEN", "outer"] { #expect(!environment.contains(left)) }
        let arguments = try fixture.recorded("args")
        #expect(!arguments.contains("hush"))
        let excluded = try #require(arguments.split(separator: "\n").first { $0.hasPrefix("shell_environment_policy") })
        for name in ["HTTPS_PROXY", "https_proxy", "CODEX_API_KEY"] { #expect(excluded.contains("\"\(name)\"")) }
    }

    private static let gate = #"""
        {"model":"gate-model","model_provider":"gate","mcp_servers":{"theirs":{"command":"x"}},"model_providers":{
        "gate":{"name":"Gate","base_url":"http://127.0.0.1:1/v1","env_key":"GATE_API_KEY","auth":null,
        "http_headers":{"X-Gate":"hush-header"}},"other":{"name":"Other","experimental_bearer_token":"hush-other"}}}
        """#

    @Test("A provider of the user's own gets its key and headers in variables that commands do not see")
    func ownProvider() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("model_provider = \"gate\"", to: ".codex/config.toml")
        let variables = ["FAKE_CODEX_CONFIG": Self.gate.replacing("\n", with: ""), "GATE_API_KEY": "hush-key"]
        _ = try await Self.events(fixture.runner.ask(fixture.question(adding: variables)))
        let question = (try fixture.recorded("args"), try fixture.recorded("env"))
        _ = try await Self.events(
            fixture.runner.runHeadless(fixture.automation(tools: [.shell], adding: variables))
        )
        let automation = (try fixture.recorded("args"), try fixture.recorded("env"))
        for (arguments, environment) in [question, automation] {
            #expect(arguments.contains(#"model_provider="gate""#) && arguments.contains("--model\ngate-model\n"))
            #expect(arguments.contains(#""X-Gate"="DRAKKAR_PROVIDER_HEADER_0""#))
            for word in ["hush", "theirs", "\"other\""] { #expect(!arguments.contains(word), "\(word)") }
            let excluded = arguments.split(separator: "\n").first { $0.hasPrefix("shell_environment_policy") }
            for (name, value) in ["GATE_API_KEY": "hush-key", "DRAKKAR_PROVIDER_HEADER_0": "hush-header"] {
                #expect(environment.contains("\(name)=\(value)\n"))
                #expect(excluded?.contains("\"\(name)\"") == true)
            }
        }
        let files = try await Self.session(fixture, config: Self.gate.replacing("\n", with: ""), tools: [.shell])
        #expect(files.options.contains { $0.hasPrefix("shell_environment_policy") && $0.contains("GATE_API_KEY") })
        #expect(!files.options.joined().contains("hush"))
    }

    @Test("Codex is asked for a provider only when the user's settings may name one, and must answer then")
    func providerQuestion() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("model = \"theirs\"", to: ".codex/config.toml")
        _ = try await Self.events(fixture.runner.ask(fixture.question()))
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "asked").path()))
        #expect(!(try fixture.recorded("args")).contains("--model"))
        try FileManager.default.removeItem(at: fixture.record.appending(path: "args"))
        try fixture.temp.write("model_provider = \"gate\"", to: ".codex/config.toml")
        let refusal = await #expect(throws: AgentHeadlessRefusal.self) {
            try await Self.events(fixture.runner.ask(fixture.question()))
        }
        #expect(refusal?.description.contains("which model provider") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
    }

    @Test("A Codex that waits for a network that is not there is stopped and says so")
    func offline() async throws {
        let fixture = try Fixture()
        var question = fixture.question(adding: ["FAKE_CODEX_OFFLINE": "1"])
        let stop = ProcessStop()
        question.stop = stop
        let events = try await Self.events(fixture.runner.ask(question))
        #expect(Self.result(events)?.failureReason == CodexRunFailure.offline.reason)
        #expect(!stop.isStopped)
    }

    @Test("A version older than the frame needs refuses")
    func oldVersion() async throws {
        let fixture = try Fixture()
        let refusal = await #expect(throws: AgentHeadlessRefusal.self) {
            try await Self.events(fixture.runner.ask(fixture.question(adding: ["FAKE_CODEX_VERSION": "0.179.9"])))
        }
        #expect(refusal?.cause == .versionTooOld)
        #expect(refusal?.description.contains("0.180.0") == true)
    }

    @Test("An automation writes in its data and a temporary folder; its servers' secrets go where commands can't look")
    func automation() async throws {
        let fixture = try Fixture()
        try fixture.temp.write(
            "---\nname: digest\ndescription: How to sum up\n---\nText",
            to: "place/skills/d/SKILL.md"
        )
        let request = AgentHeadlessRequest(
            folder: fixture.folder,
            dataFolder: fixture.folder.appending(path: "data"),
            filesFolder: fixture.files,
            prompt: "Go",
            mcpServers: [
                AgentMCPServer(name: "one", transport: .stdio(MCPStdioServer(command: "srv", env: ["KEY": "hidden1"]))),
                AgentMCPServer(name: "off", transport: .stdio(MCPStdioServer(command: "srv"))),
                AgentMCPServer(
                    name: "two",
                    transport: .http(MCPHTTPServer(url: "https://two", headers: ["Authorization": "hidden2"]))
                ),
            ],
            tools: [.mcp(server: "one", tool: "a"), .mcp(server: "two", tool: "b")],
            environment: fixture.environment,
            secrets: ["MY_TOKEN": "given"]
        )
        let events = try await Self.events(fixture.runner.runHeadless(request))
        #expect(Self.result(events)?.tokens == AutomationTokens(input: 1, output: 2))
        let arguments = try fixture.recorded("args")
        for secret in ["hidden1", "hidden2", "given"] { #expect(!arguments.contains(secret)) }
        let files = PathKey.real(fixture.temp.url) + "/run/agent"
        #expect(arguments.contains("\"\(PathKey.real(fixture.folder))/data\"=\"write\""))
        #expect(arguments.contains("\"\(files)/tmp\"=\"write\"") && !arguments.contains("\"\(files)\""))
        #expect(arguments.contains("mcp_servers.one=") && !arguments.contains("mcp_servers.off="))
        #expect(arguments.contains("- digest: How to sum up (file: \(PathKey.real(fixture.folder))/skills/d/SKILL.md)"))
        #expect(try fixture.recorded("server").contains("export KEY=hidden1\n"))
        let environment = try fixture.recorded("env")
        #expect(environment.contains("MY_TOKEN=given") && environment.contains("=hidden2"))
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path(percentEncoded: false)))
    }

    @Test("Commands not all turned on go through Drakkar's check, trusted by its hash; any command needs none")
    func commandCheck() async throws {
        let fixture = try Fixture()
        _ = try await Self.events(
            fixture.runner.runHeadless(fixture.automation(tools: [.command("git log"), .webSearch]))
        )
        let checked = try fixture.recorded("args")
        #expect(checked.contains(#"command="'/Drakkar app' check --agent codex 'git log'""#), "\(checked)")
        #expect(checked.contains(#"onFailure="block""#) && checked.contains("features.hooks=true"))
        #expect(checked.contains(#"hooks.state={"/<session-flags>/x:0:0"={trusted_hash="sha256:h"}}"#))
        #expect(try fixture.recorded("env").contains("GIT_PAGER=cat"))
        _ = try await Self.events(fixture.runner.runHeadless(fixture.automation(tools: [.shell])))
        let any = try fixture.recorded("args")
        #expect(any.contains("features.hooks=false") && !any.contains("hooks.PreToolUse"))
    }

    @Test("A run and a question turn off what is on in this Codex and not on Drakkar's list")
    func features() async throws {
        let fixture = try Fixture()
        for stream in [
            fixture.runner.runHeadless(fixture.automation(tools: [.shell])), fixture.runner.ask(fixture.question()),
        ] {
            _ = try await Self.events(stream)
            let arguments = try fixture.recorded("args")
            #expect(arguments.contains("--disable\napps\n--disable\nbrand_new\n"), "\(arguments)")
            #expect(!arguments.contains("shell_tool"))
        }
    }

    @Test("A Codex that does not tell its features starts nothing")
    func untoldFeatures() async throws {
        let fixture = try Fixture()
        let silent = ["FAKE_CODEX_TELLS_NO_FEATURES": "1"]
        for stream in [
            fixture.runner.runHeadless(fixture.automation(tools: [.shell], adding: silent)),
            fixture.runner.ask(fixture.question(adding: silent)),
        ] {
            let refusal = await #expect(throws: AgentHeadlessRefusal.self) { try await Self.events(stream) }
            #expect(refusal?.description.contains("which of its features are on") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
    }

    @Test("A Codex that does not trust the check of commands starts nothing")
    func distrustedCheck() async throws {
        let fixture = try Fixture()
        let request = fixture.automation(tools: [], adding: ["FAKE_CODEX_DISTRUSTS": "1"])
        let refusal = await #expect(throws: AgentHeadlessRefusal.self) {
            try await Self.events(fixture.runner.runHeadless(request))
        }
        #expect(refusal?.description.contains("check of commands") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
    }

    @Test(
        "Where the machine forbids Codex its sandbox, neither a run nor a question starts, and the words say what to do"
    )
    func forbiddenSandbox() async throws {
        let fixture = try Fixture()
        let runner = fixture.runner(sandboxMayBeForbidden: true)
        let forbidden = ["FAKE_CODEX_NO_SANDBOX": "1"]
        for stream in [
            runner.runHeadless(fixture.automation(tools: [.shell], adding: forbidden)),
            runner.ask(fixture.question(adding: forbidden)),
        ] {
            let refusal = await #expect(throws: AgentHeadlessRefusal.self) { try await Self.events(stream) }
            #expect(refusal?.cause == .noSandbox)
            #expect(refusal?.description.contains("Settings › Machines") == true)
            #expect(refusal?.description.hasSuffix("bwrap: No permissions to create a new namespace") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
        _ = try await Self.events(runner.runHeadless(fixture.automation(tools: [.shell])))
        let (tried, ran) = (try fixture.recorded("sandbox"), try fixture.recorded("args"))
        let frame = try #require(ran.split(separator: "\n").first { $0.hasPrefix("permissions=") })
        #expect(tried.contains(frame) && tried.hasSuffix("--permission-profile\ndrakkar\n--\ntrue\n"), "\(tried)")
        #expect(try fixture.recorded("sandbox-home").hasPrefix(PathKey.real(fixture.temp.url) + "/run/agent/"))
    }

    @Test("Commands read the automation, its project, Codex and the user's programs, and nothing else")
    func reads() async throws {
        let fixture = try Fixture()
        let tools = try fixture.temp.folder("tools/node/bin")
        for path in ["tools/node/lib", "tools/node/var", ".config/git"] { _ = try fixture.temp.folder(path) }
        for path in [".gitconfig", ".config/git/ignore", ".config/git/credentials"] {
            try fixture.temp.write("x", to: path)
        }
        try fixture.linkWorktree("project", to: "main/.git/worktrees/one")
        var request = fixture.automation(tools: [.shell], adding: ["PATH": PathKey.plain(tools)])
        request.project = fixture.temp.url.appending(path: "project", directoryHint: .isDirectory)
        _ = try await Self.events(fixture.runner.runHeadless(request))
        let arguments = try fixture.recorded("args")
        let root = PathKey.real(fixture.temp.url)
        for path in [
            "place", "project", "main/.git", "fake", "tools/node/bin", "tools/node/lib", ".gitconfig",
            ".config/git/ignore",
        ] {
            #expect(arguments.contains("\"\(root)/\(path)\"=\"read\""), "\(path)")
        }
        #expect(arguments.contains(#"":minimal"="read""#) && !arguments.contains(":root"))
        for path in ["tools/node/var", "credentials", "\"\(root)\"", "secrets\"="] {
            #expect(!arguments.contains(path), "\(path)")
        }
    }

    @Test("A question reads its copy, the repositories of the copy and the user's skills, and writes nothing")
    func questionReads() async throws {
        let fixture = try Fixture()
        for path in ["elsewhere/two", "notes"] { _ = try fixture.temp.folder(path) }
        _ = try fixture.temp.folder(".agents/skills/shared")
        _ = try fixture.temp.folder(".codex/skills/own")
        for (link, target) in ["two": "elsewhere/two", "home": "", "notes": "notes"] {
            try FileManager.default.createSymbolicLink(
                at: fixture.temp.url.appending(path: ".codex/skills/\(link)"),
                withDestinationURL: fixture.temp.url.appending(path: target)
            )
        }
        try fixture.temp.write("---\n---\n", to: "elsewhere/two/SKILL.md")
        try fixture.linkWorktree("place/api", to: "main/.git/worktrees/api")
        _ = try await Self.events(fixture.runner.ask(fixture.question()))
        let arguments = try fixture.recorded("args")
        let root = PathKey.real(fixture.temp.url)
        for path in ["place", "fake", "main/.git", ".codex/skills", "elsewhere/two", ".agents/skills"] {
            #expect(arguments.contains("\"\(root)/\(path)\"=\"read\""), "\(path)")
        }
        #expect(arguments.contains(#"":minimal"="read""#) && !arguments.contains(":root"))
        #expect(arguments.contains("\"\(root)/.codex/auth.json\"=\"deny\"") && !arguments.contains("\"\(root)\""))
        #expect(!arguments.contains("=\"write\"") && arguments.contains("network={enabled=false}"))
        #expect(!arguments.contains("\"\(root)/notes\""))
    }

    @Test("What a copy says of its repository opens nothing that repository does not confirm")
    func forgedRepositories() async throws {
        let fixture = try Fixture()
        let root = PathKey.real(fixture.temp.url)
        try fixture.temp.write("key", to: "secret/worktrees/x/key")
        try fixture.temp.write("gitdir: \(root)/secret/worktrees/x\n", to: "place/named/.git")
        try fixture.temp.write("gitdir: \(root)/place/fake/worktrees/y\n", to: "place/common/.git")
        try fixture.temp.write("\(root)/place/common/.git\n", to: "place/fake/worktrees/y/gitdir")
        try fixture.temp.write("\(root)/secret\n", to: "place/fake/worktrees/y/commondir")
        try fixture.linkWorktree("other", to: "theirs/.git/worktrees/other")
        try FileManager.default.createSymbolicLink(
            at: fixture.folder.appending(path: "linked"),
            withDestinationURL: fixture.temp.url.appending(path: "other")
        )
        _ = try fixture.temp.folder("place/borrowed")
        try FileManager.default.createSymbolicLink(
            at: fixture.folder.appending(path: "borrowed/.git"),
            withDestinationURL: fixture.temp.url.appending(path: "other/.git")
        )
        _ = try await Self.events(fixture.runner.ask(fixture.question()))
        let arguments = try fixture.recorded("args")
        for path in ["secret", "theirs", "other"] { #expect(!arguments.contains("\"\(root)/\(path)"), "\(path)") }
        #expect(!arguments.contains("\"\(root)/place/fake"))
    }

    @Test("A copy in a folder named worktrees does not pass for a repository's own", arguments: ["copy", "."])
    func copyAmongWorktrees(asked: String) async throws {
        let fixture = try Fixture()
        try fixture.temp.write("x/.git\n", to: "worktrees/copy/gitdir")
        try fixture.temp.write("gitdir: ..\n", to: "worktrees/copy/x/.git")
        try fixture.temp.write("../y/.git\n", to: "worktrees/evil/gitdir")
        try fixture.temp.write("gitdir: ../evil\n", to: "worktrees/y/.git")
        var question = fixture.question()
        question.copy = fixture.temp.url.appending(path: "worktrees/\(asked)").standardizedFileURL
        _ = try await Self.events(fixture.runner.ask(question))
        #expect(!(try fixture.recorded("args")).contains("\"\(PathKey.real(fixture.temp.url))\"="))
    }

    @Test(
        "A tab gets the frame of a question while Codex keeps it with the session, whoever left it there",
        arguments: [
            ([profiled("turn_context", "drakkar")], true),
            (
                [
                    profiled("turn_context", "drakkar"),
                    #"{"type":"response_item","payload":{"output":"turn_context"}}"#,
                ], true
            ),
            ([profiled("thread_settings_applied", nil), profiled("thread_settings_applied", "drakkar")], true),
            ([profiled("turn_context", "drakkar"), profiled("thread_settings_applied", nil)], false),
            ([profiled("turn_context", ":workspace")], false),
            ([profiled("thread_settings_applied", "drakkar"), profiled("turn_context", nil)], true),
            ([#"{"type":"session_meta","payload":{"cwd":"/x"}}"#], false),
        ]
    )
    func questionInTab(lines: [String], isFramed: Bool) async throws {
        let fixture = try Fixture()
        let id = Self.questionSession
        try fixture.temp.write(
            lines.joined(separator: "\n") + "\n",
            to: ".codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(id).jsonl"
        )
        let sessions = CodexSessionFiles(
            codex: { [environment = fixture.environment] _ in
                CodexProgram(executable: fixture.program, environment: environment)
            },
            processes: TestProcesses()
        )
        let flow = try fixture.temp.folder("flow")
        let found = await sessions.question(id, about: fixture.folder, besides: [flow], program: fixture.program)
        #expect((found != nil) == isFramed)
        guard let found else { return }
        let options = found.options.joined(separator: "\n")
        #expect(found.program == PathKey.real(fixture.program))
        #expect(options.contains("permissions={drakkar={") && options.contains(#"approval_policy="on-request""#))
        #expect(options.contains("\"\(PathKey.real(flow))\"=\"read\"") && !options.contains("=\"write\""))
        #expect(!options.contains("mcp_servers") && !options.contains("features."))
        #expect(!options.contains("shell_environment_policy"))
    }

    private static let questionSession = "01a2b15d-0663-7171-9758-3be6cbe5f27d"

    private static func profiled(_ kind: String, _ profile: String?) -> String {
        let active = profile.map { #","active_permission_profile":{"id":"\#($0)"}"# } ?? ""
        let settings = #""approval_policy":"never"\#(active)"#
        return kind == "turn_context"
            ? #"{"type":"turn_context","payload":{\#(settings)}}"#
            : #"{"type":"event_msg","payload":{"type":"\#(kind)","thread_id":"\#(questionSession)","thread_settings":{\#(settings)}}}"#
    }

    @Test("A project that holds Drakkar's own data starts nothing")
    func projectAroundData() async throws {
        let fixture = try Fixture()
        var request = fixture.automation(tools: [.shell])
        request.project = fixture.temp.url
        let refusal = await #expect(throws: AgentHeadlessRefusal.self) {
            try await Self.events(fixture.runner.runHeadless(request))
        }
        #expect(refusal?.cause == .unusableFolder)
    }

    @Test("Codex is opened with its package, wherever it was installed from")
    func installations() throws {
        let temp = try TempFolder()
        let root = PathKey.real(temp.url)
        try temp.write("{}", to: "releases/1/codex-package.json")
        let installed = [
            "releases/1/bin/codex": "releases/1",
            "lib/node_modules/@openai/codex/bin/codex.js": "lib/node_modules/@openai",
            "Caskroom/codex/1/codex-aarch64": "Caskroom/codex/1",
            "local/bin/codex": "local/bin/codex",
        ]
        for (index, (program, folder)) in installed.enumerated() {
            try temp.write("", to: program)
            let link = temp.url.appending(path: "link-\(index)")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temp.url.appending(path: program))
            let found = CodexInstallation(program: PathKey.plain(link))
            #expect(found.program == "\(root)/\(program)" && found.folder == "\(root)/\(folder)")
        }
    }

    private static func session(
        _ fixture: Fixture,
        config: String?,
        tools: [AgentHeadlessTool],
        reachesNetwork: Bool = false
    ) async throws -> CodexContinuation {
        let environment = fixture.environment.merging(config.map { ["FAKE_CODEX_CONFIG": $0] } ?? [:]) { $1 }
        let sessions = CodexSessionFiles(
            codex: { [program = fixture.program] _ in CodexProgram(executable: program, environment: environment) },
            processes: TestProcesses()
        )
        let own = MCPStdioServer(command: "Drakkar", args: ["mcp:run"], env: ["KEY": "hidden1"])
        return try await sessions.write(
            AgentSessionRequest(
                folder: fixture.folder,
                dataFolder: fixture.folder.appending(path: "data"),
                filesFolder: fixture.files,
                mcpServers: [AgentMCPServer(name: "drakkar", transport: .stdio(own))],
                tools: [.mcp(server: "drakkar", tool: "inbox_report")] + tools,
                reachesNetwork: reachesNetwork,
                model: "gpt-6-luna"
            )
        )
    }

    @Test("A session in a terminal keeps the frame of its run, asks to leave it and turns the user's servers off")
    func session() async throws {
        let fixture = try Fixture()
        let config = #"{"mcp_servers":{"my logs":{"command":"x"},"web":{"url":"https://w"},"drakkar":{"url":"u"}}}"#
        let files = try await Self.session(fixture, config: config, tools: [.shell], reachesNetwork: true)
        let options = files.options.joined(separator: "\n")
        #expect(options.contains("permissions={drakkar={") && options.contains("network={enabled=true}"))
        #expect(options.contains("/data\"=\"write\"") && !options.contains("/secrets\"="))
        #expect(files.program == PathKey.real(fixture.program))
        #expect(options.contains(#"default_permissions="drakkar""#))
        #expect(options.contains(#"approval_policy="on-request""#) && options.contains(#"web_search="disabled""#))
        #expect(options.contains("DRAKKAR_*") && options.contains("features.hooks=true"))
        #expect(options.contains(#""my logs"={command="false",enabled=false}"#))
        #expect(options.contains(#""web"={url="http://127.0.0.1:1",enabled=false}"#))
        #expect(options.contains(#""drakkar_run"={command="#) && options.contains(#""inbox_report""#))
        #expect(!options.contains("hidden1") && !options.contains("--ignore-user-config"))
        let rights = CodexTabRights(options: files.options)
        #expect(rights?.approval == "on-request" && rights?.reviewer == "user")
        #expect(files.environment["TMPDIR"]?.hasSuffix("/tmp") == true)
    }

    @Test("Without any command turned on, a session in a terminal only reads until the user allows more")
    func readingSession() async throws {
        let fixture = try Fixture()
        let files = try await Self.session(fixture, config: "{}", tools: [.command("git log")], reachesNetwork: true)
        let options = files.options.joined(separator: "\n")
        #expect(!options.contains("/data\"=\"write\"") && options.contains("network={enabled=false}"))
    }

    @Test("A session does not go on when Codex does not tell the user's servers")
    func unreadConfig() async throws {
        let fixture = try Fixture()
        let refusal = await #expect(throws: AgentHeadlessRefusal.self) {
            try await Self.session(fixture, config: nil, tools: [])
        }
        #expect(refusal?.description.contains("config.toml") == true)
    }

    @Test("Only a session that ran in the folder is given to codex delete")
    func removal() async throws {
        let fixture = try Fixture()
        let environment = fixture.environment
        await fixture.runner.removeHeadlessSession("--all", ranIn: fixture.folder, environment: environment)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
        let id = "01a2b15d-0663-7171-9758-3be6cbe5f27d"
        let rollout = ".codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(id).jsonl"
        try fixture.temp.write(#"{"payload":{"cwd":"/elsewhere"}}"# + "\n", to: rollout)
        await fixture.runner.removeHeadlessSession(id, ranIn: fixture.folder, environment: environment)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.appending(path: "args").path()))
        try fixture.temp.write(#"{"payload":{"cwd":"\#(PathKey.real(fixture.folder))"}}"# + "\n", to: rollout)
        await fixture.runner.removeHeadlessSession(id, ranIn: fixture.folder, environment: environment)
        #expect(try fixture.recorded("args") == "delete\n--force\n\(id)\n")
    }
}
