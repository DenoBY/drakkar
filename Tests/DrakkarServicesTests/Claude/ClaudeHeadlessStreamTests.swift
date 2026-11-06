import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Claude headless stream")
struct ClaudeHeadlessStreamTests {
    private let session = "08af1bdd-0379-4d6b-afe7-51a697272eaf"

    private func parse(_ lines: [String], exitStatus: Int32 = 0, errorOutput: String = "") -> AgentHeadlessResult {
        var parser = ClaudeStreamParser()
        _ = parser.consume(Data(lines.map { $0 + "\n" }.joined().utf8))
        return parser.finish(exitStatus: exitStatus, errorOutput: Data(errorOutput.utf8))
    }

    @Test("A line of the output reads for a person: what the agent said and called, a script's line as it is")
    func readableLines() {
        let read = { (line: String) in ClaudeStreamParser.readableLines(of: Data(line.utf8)) }
        #expect(read("2 new messages") == ["2 new messages"])
        #expect(read(#"{"type":"system","subtype":"init","session_id":"\#(session)"}"#).isEmpty)
        #expect(read(#"{"type":"result","subtype":"success","is_error":false}"#).isEmpty)
        let parts = { (part: String) in #"{"type":"assistant","message":{"content":[\#(part)]}}"# }
        #expect(read(parts(#"{"type":"text","text":"One\nTwo"}"#)) == ["One", "Two"])
        #expect(
            read(parts(#"{"type":"tool_use","name":"Skill","input":{"skill":"notes"}}"#)) == ["⏺ Loading skill notes"]
        )
        #expect(read(parts(#"{"type":"tool_use","name":"mcp__logs__search","input":{}}"#)) == ["⏺ logs.search"])
        #expect(read(#"{"not":"ours"}"#) == [#"{"not":"ours"}"#])
    }

    @Test("is_error with subtype success is a failure, its text the reason, even when claude exits 0")
    func errorInSuccess() {
        let result = parse([
            """
            {"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","api_error_status":403,\
            "result":"API Error: 403 network_edge_blocked","session_id":"\(session)"}
            """
        ])
        #expect(result.isError)
        #expect(result.failureReason == "API Error: 403 network_edge_blocked")
        #expect(result.sessionID == session)
        #expect(result.exitStatus == 0)
    }

    @Test("A failure without text names how it ended")
    func errorWithoutText() {
        let result = parse([#"{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error"}"#])
        #expect(result.isError)
        #expect(result.failureReason == "The agent reported a failure: api_error.")
    }

    @Test("A success has no failure and keeps its text and tokens; cost goes nowhere")
    func success() {
        let result = parse([
            """
            {"type":"result","subtype":"success","is_error":false,"result":"All good.","session_id":"\(session)",\
            "total_cost_usd":0.5,"usage":{"input_tokens":10,"cache_creation_input_tokens":200,\
            "cache_read_input_tokens":3000,"output_tokens":40},"permission_denials":[]}
            """
        ])
        #expect(!result.isError)
        #expect(result.failureReason == nil)
        #expect(result.lastText == "All good.")
        #expect(result.tokens == AutomationTokens(input: 3210, output: 40))
        #expect(result.permissionDenials.isEmpty)
    }

    @Test("permission_denials reach the result, one name per refusal, as automations name the tools")
    func denials() {
        let result = parse([
            """
            {"type":"result","subtype":"success","is_error":false,"result":"Done.","permission_denials":[\
            {"tool_name":"Write","tool_use_id":"a","tool_input":{"file_path":"/x"}},\
            {"tool_name":"Bash","tool_use_id":"b","tool_input":{"command":"ls"}},\
            {"tool_name":"mcp__prod-logs__search","tool_use_id":"c","tool_input":{}},\
            {"tool_name":"Write","tool_use_id":"d","tool_input":{"file_path":"/y"}}]}
            """
        ])
        #expect(!result.isError)
        #expect(result.permissionDenials == ["Write", "bash", "prod-logs.search", "Write"])
    }

    @Test("A run cut off before its result still tells the refusals it saw, and fails")
    func refusalsWithoutResult() {
        let result = parse(
            [#"{"type":"system","subtype":"permission_denied","tool_name":"mcp__a__b"}"#],
            exitStatus: 137,
            errorOutput: "killed\n"
        )
        #expect(result.isError)
        #expect(result.permissionDenials == ["a.b"])
        #expect(result.failureReason == "The agent ended with status 137: killed")
    }

    @Test("A non-zero exit fails a run whose result calls it fine")
    func exitOverSuccess() {
        let result = parse([#"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#], exitStatus: 1)
        #expect(result.isError)
        #expect(result.failureReason == "The agent ended with status 1.")
    }

    @Test("Exit 0 without a result line is a failure")
    func noResult() {
        let result = parse([#"{"type":"system","subtype":"init","session_id":"\#(session)"}"#])
        #expect(result.isError)
        #expect(result.failureReason == "The agent ended without telling how its run went.")
        #expect(result.sessionID == session)
    }

    @Test("A result line without a verdict, or of an error kind, is a failure")
    func noVerdict() {
        #expect(parse([#"{"type":"result","subtype":"success","result":"x"}"#]).isError)
        #expect(parse([#"{"type":"result","subtype":"error_max_turns","is_error":false}"#]).isError)
    }

    @Test("The last text comes from the assistant when the result has none")
    func lastText() {
        let result = parse([
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"First"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"Last"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":""}"#,
        ])
        #expect(result.lastText == "Last")
    }

    @Test("Events come as lines complete, with lines and characters cut anywhere between pieces")
    func eventsAcrossChunks() {
        let text = """
            {"type":"system","subtype":"init","session_id":"\(session)"}
            {"type":"assistant","message":{"content":[{"type":"text","text":"Привет"},\
            {"type":"tool_use","name":"Write","input":{"file_path":"data/a.txt"}},\
            {"type":"tool_use","name":"mcp__logs__search","input":{}}]}}
            {"type":"system","subtype":"permission_denied","tool_name":"Bash"}
            {"type":"system","subtype":"thinking_tokens","estimated_tokens":5}
            {"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}
            not json at all
            {"type":"user","message":{"role":"user","content":"a text, not a list"}}
            {"type":"result","subtype":"success","is_error":false,"result":"Готово"}
            """
        var parser = ClaudeStreamParser()
        var events: [AgentHeadlessEvent] = []
        for byte in Data(text.utf8) {
            events += parser.consume(Data([byte]))
        }
        let result = parser.finish(exitStatus: 0)
        #expect(
            events == [
                .started(sessionID: session),
                .text("Привет"),
                .toolUse(name: "Write", detail: "data/a.txt"),
                .toolUse(name: "logs.search", detail: nil),
                .toolRefused(name: "bash"),
            ]
        )
        #expect(!result.isError)
        #expect(result.lastText == "Готово", "the last line has no newline")
    }

    @Test("Tool names read from an automation's settings")
    func toolNames() {
        #expect(AgentHeadlessTool(name: "bash", folders: []) == .shell)
        #expect(AgentHeadlessTool(name: "logs.search", folders: []) == .mcp(server: "logs", tool: "search"))
        #expect(AgentHeadlessTool(name: "a.b.c", folders: []) == .mcp(server: "a", tool: "b.c"))
        #expect(AgentHeadlessTool(name: "logs", folders: []) == nil)
        #expect(AgentHeadlessTool(name: ".x", folders: []) == nil)
        #expect(AgentHeadlessTool(name: "x.", folders: []) == nil)
        #expect(AgentHeadlessTool(name: "bash(git log)", folders: []) == .command("git log"))
        #expect(AgentHeadlessTool(name: "bash(git.log)", folders: []) == .command("git.log"))
        #expect(AgentHeadlessTool(name: "web-search", folders: []) == .webSearch)
        #expect(AgentHeadlessTool(name: "web-fetch", folders: []) == .webFetch)
        #expect(AgentHeadlessTool(name: "subagents", folders: []) == .subagents)
        #expect(AgentHeadlessTool(name: "web.search", folders: []) == .mcp(server: "web", tool: "search"))
        for name in ["bash()", "bash( git log)", "bash(git log; rm x)", "bash(git log\ntouch x)", "bash(git *)"] {
            #expect(AgentHeadlessTool(name: name, folders: []) == nil, "\(name)")
        }
        #expect(AgentHeadlessTool(name: "websearch", folders: []) == nil)
        let tools: [AgentHeadlessTool] = [
            .shell, .command("git log"), .webSearch, .webFetch, .subagents, .mcp(server: "a", tool: "b.c"),
        ]
        for tool in tools {
            #expect(AgentHeadlessTool(name: tool.name, folders: []) == tool)
        }
    }

    @Test(
        "A tool of a connection in a folder reads with the folder, whose dot claude spells as _ and Drakkar reads back"
    )
    func folderNames() throws {
        #expect(
            AgentHeadlessTool(name: "primrose.landing.exec", folders: ["primrose"])
                == .mcp(server: "primrose.landing", tool: "exec")
        )
        #expect(
            AgentHeadlessTool(name: "primrose.landing.exec", folders: [])
                == .mcp(server: "primrose", tool: "landing.exec")
        )
        #expect(
            AgentHeadlessTool(name: "primrose.landing", folders: ["primrose"])
                == .mcp(server: "primrose", tool: "landing")
        )

        let servers = ClaudeHeadlessCommand.serverNames(of: ["primrose.landing", "logs"])
        #expect(
            ClaudeHeadlessCommand.neutralToolName("mcp__primrose_landing__exec", servers: servers)
                == "primrose.landing.exec"
        )
        #expect(ClaudeHeadlessCommand.neutralToolName("mcp__logs__search", servers: servers) == "logs.search")
        #expect(ClaudeHeadlessCommand.neutralToolName("mcp__other_x__y", servers: servers) == "other_x.y")

        let refused = #"{"type":"system","subtype":"permission_denied","tool_name":"mcp__primrose_landing__exec"}"#
        var parser = ClaudeStreamParser(servers: ["primrose.landing"])
        #expect(parser.consume(Data((refused + "\n").utf8)) == [.toolRefused(name: "primrose.landing.exec")])

        let config = try ClaudeHeadlessFiles.mcpConfigJSON(for: [
            AgentMCPServer(name: "primrose.landing", transport: .http(MCPHTTPServer(url: "https://x")))
        ])
        let block = try JSONDecoder().decode(JSONValue.self, from: config)["mcpServers"]
        #expect(block?["primrose_landing"] != nil && block?["primrose.landing"] == nil)
        #expect(throws: MCPServerNameClash.self) {
            try ClaudeHeadlessFiles.mcpConfigJSON(for: [
                AgentMCPServer(name: "primrose.landing", transport: .http(MCPHTTPServer(url: "https://x"))),
                AgentMCPServer(name: "primrose_landing", transport: .http(MCPHTTPServer(url: "https://y"))),
            ])
        }
    }

    @Test("Claude's own tools come back by an automation's names: a refused command is bash, Agent is subagents")
    func neutralNames() {
        let calls =
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{}},"#
            + #"{"type":"tool_use","name":"WebSearch","input":{}},{"type":"tool_use","name":"WebFetch","input":{}}]}}"#
        var parser = ClaudeStreamParser()
        #expect(
            parser.consume(Data((calls + "\n").utf8)) == [
                .toolUse(name: "subagents", detail: nil),
                .toolUse(name: "web-search", detail: nil),
                .toolUse(name: "web-fetch", detail: nil),
            ]
        )
        let denials = ["Bash", "WebFetch", "WebSearch", "Agent"].map { #"{"tool_name":"\#($0)"}"# }
        let result = parse([
            #"{"type":"result","subtype":"success","is_error":false,"result":"","permission_denials":["#
                + denials.joined(separator: ",") + "]}"
        ])
        #expect(result.permissionDenials == ["bash", "web-fetch", "web-search", "subagents"])
    }
}
