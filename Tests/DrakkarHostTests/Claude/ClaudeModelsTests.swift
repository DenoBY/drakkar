import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Models Claude Code tells", .hangGuard)
struct ClaudeModelsTests {
    private static let answer = #"""
        {"type":"system","subtype":"status"}
        {"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"account":{"email":"a@example.com"},"models":[{"value":"default","displayName":"Default (recommended)","resolvedModel":"claude-opus-5-6"},{"value":"opus","displayName":"Opus 5.6","resolvedModel":"claude-opus-5-6"},{"value":"fable","displayName":"Fable 5.2","overflow":false},{"value":"new"},{"value":"claude-opus-5","displayName":"Opus 5","overflow":true}]}}}
        """#
    private static let told = ToldAgentModels(models: [
        AgentModel(id: "opus", label: "Opus 5.6"), AgentModel(id: "fable", label: "Fable 5.2"),
        AgentModel(id: "new", label: "new"),
    ])

    private static func settings(applying model: String) -> String {
        #"{"type":"control_response","response":{"subtype":"success","request_id":"settings","response":{"effective":{"env":{"KEY":"secret"}},"applied":{"model":"\#(model)"}}}}"#
    }

    struct Choice: Sendable {
        var settings: String
        var variable: String?
        var named: String?
    }

    private struct Fixture {
        let temp: TempFolder
        let program: URL
        let processes = RecordingProcesses()

        init(answer: String, version: String = "2.1.358") throws {
            temp = try TempFolder()
            try temp.write(answer + "\n", to: "answer")
            let folder = PathKey.plain(temp.url)
            program = try temp.writeProgram(
                """
                #!/bin/sh
                [ "$1" = --version ] && { echo '\(version) (Claude Code)'; exit 0; }
                previous=
                for argument in "$@"; do
                    [ "$previous" = --settings ] && cat "$argument" >'\(folder)/settings'
                    previous=$argument
                done
                cat >'\(folder)/stdin'
                cat '\(folder)/answer'
                """,
                to: "claude"
            )
        }

        func adapter(
            configured: URL? = nil,
            proxy: AgentProxy? = nil,
            environment own: [String: String] = [:]
        ) -> ClaudeHostAdapter {
            let runner = ClaudeHeadlessRunner(
                runner: processes,
                versionTimeout: .seconds(600),
                proxy: { proxy },
                locate: { path in
                    guard let path, FileManager.default.isExecutableFile(atPath: path) else {
                        return .notFound(configuredPath: path)
                    }
                    return .found(URL(filePath: path))
                }
            )
            let path = PathKey.plain(configured ?? program)
            let environment = [
                "PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": PathKey.plain(temp.url), "ANTHROPIC_API_KEY": "key",
                "DRAKKAR_TOKEN": "token",
            ].merging(own) { $1 }
            return ClaudeHostAdapter(folders: ClaudeFolders(root: temp.url)) {
                try await runner.models(configuredProgram: path, environment: environment)
            }
        }
    }

    @Test("Its models are those of its own picker, without the older ones and its default")
    func models() async throws {
        let fixture = try Fixture(answer: Self.answer)
        #expect(await fixture.adapter().modelsToldByProgram() == Self.told)
        let asked = try String(contentsOf: fixture.temp.url.appending(path: "stdin"), encoding: .utf8)
        #expect(asked.hasSuffix("\n") && asked.contains(#""subtype":"initialize""#))
        #expect(asked.contains(#""subtype":"get_settings""#))
    }

    @Test(
        "Its default is the model it says it applies, by the picker's name for it, else by its id",
        arguments: [("claude-opus-5-6", "Opus 5.6"), ("claude-opus-5-6[1m]", "claude-opus-5-6[1m]")]
    )
    func defaultModel(applied: String, label: String) async throws {
        let fixture = try Fixture(answer: Self.answer + "\n" + Self.settings(applying: applied))
        let told = await fixture.adapter().modelsToldByProgram()
        #expect(told?.models == Self.told.models)
        #expect(told?.defaultModel == AgentModel(id: applied, label: label))
    }

    @Test(
        "The model the user's settings choose is named to it, as a tab takes it: a variable before the setting",
        arguments: [
            Choice(settings: #"{"model":"sonnet"}"#, named: "sonnet"),
            Choice(settings: #"{"model":"sonnet"}"#, variable: "haiku", named: "haiku"),
            Choice(
                settings: #"{"model":"sonnet","env":{"ANTHROPIC_MODEL":"fable"}}"#,
                variable: "haiku",
                named: "fable"
            ),
            Choice(settings: #"{"model":""}"#), Choice(settings: #"{"model":"-p"}"#), Choice(settings: "broken"),
        ]
    )
    func usersModel(choice: Choice) async throws {
        let fixture = try Fixture(answer: Self.answer)
        try fixture.temp.write(choice.settings, to: "settings.json")
        let environment = choice.variable.map { ["ANTHROPIC_MODEL": $0] } ?? [:]
        _ = await fixture.adapter(environment: environment).modelsToldByProgram()
        let arguments = try #require(fixture.processes.requests.last).arguments
        #expect(arguments.firstIndex(of: "--model").map { arguments[$0 + 1] } == choice.named)
    }

    @Test("It is asked as an automation runs, for a limited time, and leaves no session, hooks or servers")
    func request() async throws {
        let fixture = try Fixture(answer: Self.answer)
        let proxy = AgentProxy(address: "http://proxy.example:3128")
        #expect(await fixture.adapter(proxy: proxy).modelsToldByProgram() == Self.told)
        let request = try #require(fixture.processes.requests.last)
        #expect(request.timeout == .seconds(15) && request.stopsProcessGroup && !request.inheritsEnvironment)
        #expect(request.environment["ANTHROPIC_API_KEY"] == "key" && request.environment["DRAKKAR_TOKEN"] == nil)
        #expect(Set(request.arguments).isSuperset(of: ["--no-session-persistence", "--strict-mcp-config"]))
        let sources = try #require(request.arguments.firstIndex(of: "--setting-sources"))
        #expect(request.arguments[sources + 1].isEmpty)

        let settings = try String(contentsOf: fixture.temp.url.appending(path: "settings"), encoding: .utf8)
        #expect(settings.contains("proxy.example"))
        #expect(!request.arguments.joined().contains("proxy.example"))
        let file = try #require(request.arguments.last)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test("One that is missing, old or tells none leaves Drakkar's own list, with Fable in it")
    func fallback() async throws {
        let silent = try Fixture(answer: #"{"type":"result","subtype":"success"}"#)
        #expect(await silent.adapter().modelsToldByProgram() == nil)
        #expect(await silent.adapter(configured: URL(filePath: "/nowhere/claude")).modelsToldByProgram() == nil)
        let old = try Fixture(answer: Self.answer, version: "2.1.300")
        #expect(await old.adapter().modelsToldByProgram() == nil)
        #expect(AgentKind.claude.models.map(\.id) == ["opus", "fable", "sonnet", "haiku"])
    }
}

/// `DRAKKAR_LIVE_CLAUDE_MODELS` is the path of the user's signed-in `claude`; the question takes no turn of a model.
@Suite(
    "Models of a live Claude Code",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE_MODELS"] != nil)
)
struct LiveClaudeModelsTests {
    @Test("It tells its models by their short names")
    func models() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["DRAKKAR_LIVE_CLAUDE_MODELS"])
        let runner = ClaudeHeadlessRunner(
            runner: TestProcesses(),
            locate: { _ in .found(URL(filePath: path)) },
            searchesPath: false
        )
        let told = try await runner.models(configuredProgram: nil, environment: environment)
        print("live: \(told.models.map { "\($0.id) = \($0.label)" })")
        print("live default: \(told.defaultModel?.label ?? "not told")")
        #expect(told.defaultModel != nil)
        #expect(Set(told.models.map(\.id)).isSuperset(of: ["opus", "sonnet", "haiku"]))
    }
}
