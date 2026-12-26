import DrakkarModel
import Foundation
import Testing

@Suite("Codex run reader")
struct CodexRunReaderTests {
    private static let start = #"{"type":"thread.started","thread_id":"01a2b15d-0663-7171-9758-3be6cbe5f27d"}"#
    private static let end =
        #"{"type":"turn.completed","usage":{"input_tokens":24482,"cached_input_tokens":21642,"output_tokens":92}}"#
    private static let waiting =
        #"{"type":"error","message":"Reconnecting... waiting for network (Connection failed: error sending request)"}"#

    private static func read(_ lines: [String], status: Int32 = 0, errors: String = "", by reader: CodexRunReader)
        -> (events: [AgentHeadlessEvent], result: AgentHeadlessResult)
    {
        var reader = reader
        let events = reader.consume(Data((lines.joined(separator: "\n") + "\n").utf8))
        return (events, reader.finish(exitStatus: status, errorOutput: Data(errors.utf8)))
    }

    private static func failure(_ message: String) throws -> String {
        let text = try JSONEncoder().encode(message)
        return #"{"type":"turn.failed","error":{"message":\#(text.lossyUTF8)}}"#
    }

    @Test("A question: its session, a remark on the way, a command as a read, and the answer over the remark")
    func answer() {
        let (events, result) = Self.read(
            [
                Self.start,
                #"{"type":"item.completed","item":{"id":"i0","type":"error","message":"Old model.","severity":"warning"}}"#,
                #"{"type":"turn.started"}"#,
                #"{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"I’ll look.","phase":"commentary"}}"#,
                #"{"type":"item.started","item":{"id":"i2","type":"command_execution","command":"/bin/zsh -lc 'git log'","status":"in_progress"}}"#,
                #"{"type":"item.completed","item":{"id":"i2","type":"command_execution","command":"/bin/zsh -lc 'git log'","exit_code":0,"status":"completed"}}"#,
                #"{"type":"item.completed","item":{"id":"i3","type":"agent_message","text":"Nobody.","phase":"final_answer"}}"#,
                Self.end,
            ],
            by: CodexRunReader(tellsReads: true)
        )
        #expect(
            events == [
                .started(sessionID: "01a2b15d-0663-7171-9758-3be6cbe5f27d"), .textDelta("I’ll look.\n\n"),
                .toolUse(name: "bash", detail: "git log"), .readingFiles, .readingEnded, .text("Nobody."),
            ]
        )
        #expect(
            result
                == AgentHeadlessResult(
                    sessionID: "01a2b15d-0663-7171-9758-3be6cbe5f27d",
                    isError: false,
                    tokens: AutomationTokens(input: 24482, output: 92),
                    lastText: "Nobody.",
                    exitStatus: 0
                )
        )
    }

    @Test("Lines cut anywhere read the same; a line that is no JSON says nothing")
    func pieces() {
        var reader = CodexRunReader()
        var events: [AgentHeadlessEvent] = []
        for byte in Data("garbage\n\(Self.start)\n{\"type\":7}\n[]\n".utf8) { events += reader.consume(Data([byte])) }
        #expect(events == [.started(sessionID: "01a2b15d-0663-7171-9758-3be6cbe5f27d")])
        let result = reader.finish(exitStatus: 0, errorOutput: Data())
        #expect(result.failureReason == "The agent ended without telling how its run went.")
    }

    @Test("An automation's tools go by its names; a command refused before it ran is a refusal")
    func tools() {
        let (events, result) = Self.read(
            [
                #"{"type":"item.started","item":{"id":"i1","type":"mcp_tool_call","server":"primrose_logs","tool":"search","arguments":{}}}"#,
                #"{"type":"item.completed","item":{"id":"i2","type":"tool_call","tool":"exec_command"}}"#,
                #"{"type":"item.completed","item":{"id":"i3","type":"tool_call","tool":"message_user"}}"#,
                #"{"type":"item.started","item":{"id":"i4","type":"command_execution","command":"/bin/bash -c \"ls\nls\""}}"#,
                Self.end,
            ],
            by: CodexRunReader(servers: ["primrose.logs"])
        )
        #expect(
            events == [
                .toolUse(name: "primrose.logs.search", detail: nil), .toolRefused(name: "bash"),
                .toolUse(name: "bash", detail: "ls\nls"),
            ]
        )
        #expect(result.permissionDenials == ["bash"])
        #expect(!result.isError)
    }

    @Test("A failure comes in words that tell what to do, or in Codex's own", arguments: toldFailures)
    private func told(_ failure: ToldFailure) throws {
        let (_, result) = Self.read([Self.start, try Self.failure(failure.message)], status: 1, by: CodexRunReader())
        #expect(result.isError)
        #expect(result.failureReason == failure.reason)
        #expect(result.failureCode == failure.code)
    }

    @Test(
        "A run that ended before it began tells the error of its stderr, not the warnings there",
        arguments: [
            ("Error: Not logged in. Run `codex login` or set CODEX_API_KEY.\n", CodexRunFailure.notSignedIn.reason),
            (
                "WARNING: one\nError: thread/resume: no rollout found for thread id 01 (code -32600)\n",
                CodexRunFailure.sessionGone.reason
            ),
            ("note\nError: bad value\n", "The agent ended with status 1: bad value"),
            ("", "The agent ended with status 1."),
        ]
    )
    func earlyEnd(errors: String, reason: String) {
        let (_, result) = Self.read([], status: 1, errors: errors, by: CodexRunReader())
        #expect(result.failureReason == reason)
    }

    @Test("Waiting for the network again and again gives up; any progress between starts the count anew")
    func offline() {
        var reader = CodexRunReader()
        let wait = Data((Self.waiting + "\n").utf8)
        _ = reader.consume(wait + wait)
        _ = reader.consume(Data("{\"type\":\"turn.started\"}\n".utf8))
        _ = reader.consume(wait + wait)
        #expect(!reader.hasGivenUp)
        _ = reader.consume(wait)
        #expect(reader.hasGivenUp)
        let result = reader.finish(exitStatus: 143, errorOutput: Data())
        #expect(result.failureReason == CodexRunFailure.offline.reason)
        #expect(result.failureCode == "offline")
    }

    @Test("A run's output reads for a person: its start, words, tools, refusals, errors and end")
    func readable() {
        let lines = [
            #"{"type":"thread.started","thread_id":"01a2b15d-0663-7171-9758-3be6cbe5f27d"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"Looking.\nNow."}}"#,
            #"{"type":"item.started","item":{"type":"command_execution","command":"/bin/zsh -lc 'git log'"}}"#,
            #"{"type":"item.completed","item":{"type":"command_execution","command":"/bin/zsh -lc 'git log'"}}"#,
            #"{"type":"item.started","item":{"type":"mcp_tool_call","server":"drakkar","tool":"inbox_report"}}"#,
            #"{"type":"item.completed","item":{"type":"tool_call","tool":"exec_command"}}"#,
            #"{"type":"error","message":"Reconnecting... waiting for network"}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":18000,"output_tokens":400}}"#,
            #"{"type":"turn.failed","error":{"message":"{\"error\":{\"message\":\"No such model.\"}}"}}"#,
            "printed by a script",
        ]
        let read = lines.flatMap { CodexRunReader.readableLines(of: Data($0.utf8), servers: []) }
        #expect(
            read.map(\.text) == [
                "session started", "Looking.", "Now.", "⏺ bash  git log", "⏺ drakkar.inbox_report", "  ⎿ bash refused",
                "Codex: Reconnecting... waiting for network", "run ended · 18.4k tokens", "Codex: No such model.",
                "run ended with an error", "printed by a script",
            ]
        )
        #expect(read.first?.kind == .sessionStart)
        #expect(read.compactMap(\.errorText) == ["Reconnecting... waiting for network", "No such model."])
    }

    @Test("Every failure Codex has a code for is explained, and nothing else is")
    func explained() {
        for failure in CodexRunFailure.allCases {
            #expect(CodexAgent().headlessFailureExplanation(of: failure.rawValue)?.whatToDo != nil)
        }
        #expect(CodexAgent().headlessFailureExplanation(of: "network_edge_blocked") == nil)
    }

    @Test("A refusal hidden behind the failed search for the account's address is told by the status Codex prints")
    func refusalWhileRouting() {
        func failure(printing errorOutput: String, hasOwnProvider: Bool = false) -> CodexRunFailure? {
            CodexRunFailure("workspace routing discovery failed", printing: errorOutput, hasOwnProvider: hasOwnProvider)
        }
        let refused = "ERROR failed to refresh available models: unexpected status 403 Forbidden: <html>"
        #expect(failure(printing: refused) == .regionBlocked)
        #expect(failure(printing: #"WARN MCP server unavailable reason="HTTP 403 Forbidden""#) == nil)
        #expect(CodexRunFailure("You’ve hit your usage limit.", printing: refused, hasOwnProvider: false) == nil)
    }
}

private struct ToldFailure: Sendable {
    var message: String
    var reason: String
    var code: String?
}

private let toldFailures = [
    ToldFailure(
        message: "unexpected status 401 Unauthorized: Missing bearer, url: https://api/v1/responses",
        reason: "Codex is not signed in. Run codex login in a terminal, for a server sign in from Settings › Machines, "
            + "and try again.",
        code: "not_signed_in"
    ),
    ToldFailure(
        message: "unexpected status 403 Forbidden: Country, region, or territory not supported, url: https://api",
        reason: "OpenAI refused the request for where it came from (HTTP 403). Check your VPN, or the proxy in "
            + "Settings › Proxy, and try again.",
        code: "region_blocked"
    ),
    ToldFailure(message: "You’ve hit your usage limit.", reason: "You’ve hit your usage limit."),
    ToldFailure(message: #"{"error": {"message": "No such model."}}"#, reason: "No such model."),
]
