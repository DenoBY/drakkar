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
    /// - FAKE_CODEX_OFFLINE=1 waits for the network until it is stopped.
    private static let fakeCodexScript = #"""
        #!/bin/sh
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

        var runner: CodexHeadlessRunner {
            CodexHeadlessRunner(
                runner: TestProcesses(),
                proxy: { [proxy] in proxy },
                locate: { [program] _ in .found(program) },
                searchesPath: false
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
        #expect(arguments.contains("\"\(files)/secrets\"=\"deny\"") && arguments.contains("\"\(files)/tmp\"=\"write\""))
        #expect(arguments.contains("mcp_servers.one=") && !arguments.contains("mcp_servers.off="))
        #expect(arguments.contains("- digest: How to sum up (file: \(PathKey.real(fixture.folder))/skills/d/SKILL.md)"))
        #expect(try fixture.recorded("server").contains("export KEY=hidden1\n"))
        let environment = try fixture.recorded("env")
        #expect(environment.contains("MY_TOKEN=given") && environment.contains("=hidden2"))
        #expect(!FileManager.default.fileExists(atPath: fixture.files.path(percentEncoded: false)))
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
