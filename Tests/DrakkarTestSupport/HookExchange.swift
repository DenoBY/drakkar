import DrakkarHost
import DrakkarModel
import Foundation
import Testing

package struct HookExchange: Sendable, CustomTestStringConvertible {
    package enum Body: Sendable {
        case empty
        case json(JSONValue)
        case jsonContaining(String)
    }

    package let testDescription: String
    package var method = "POST"
    package var target: String
    package var agentID: String?
    package var hasToken = true
    package var body: String
    package var status: Int
    package var answer = Body.empty

    private init(
        _ description: String,
        to target: String,
        from agentID: String? = Self.unknownPane,
        _ body: String = "{}",
        gives status: Int,
        _ answer: Body = .empty
    ) {
        testDescription = description
        self.target = target
        self.agentID = agentID
        self.body = body
        self.status = status
        self.answer = answer
    }

    private static let unknownPane = "pane-nobody-placed"
    private static let session = "1b6e0009-4c2d-4e8f-9a1b-2c3d4e5f6a7b"
    private static let stop = #"{"hook_event_name":"Stop","session_id":"\#(session)","cwd":"/tmp"}"#

    private static let ask =
        #"{"hook_event_name":"PermissionRequest","session_id":"\#(session)","tool_name":"Bash","tool_input":{"command":"ls"}}"#

    private static func mcp(_ method: String, _ params: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
    }

    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    package static let onEveryMachine: [HookExchange] = [
        HookExchange("a hook", to: HookRoute.hook.rawValue, stop, gives: 200),
        HookExchange("a hook that names no pane", to: HookRoute.hook.rawValue, from: nil, stop, gives: 200),
        HookExchange("an unreadable hook", to: HookRoute.hook.rawValue, "{not json", gives: 400),
        HookExchange(
            "a status line",
            to: HookRoute.statusLine.rawValue,
            #"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#,
            gives: 200
        ),
        HookExchange("an unreadable status line", to: HookRoute.statusLine.rawValue, "{not json", gives: 400),
        HookExchange("a copy that names no folder", to: HookRoute.copy.rawValue, gives: 400),
        HookExchange(
            "a copy of no agent",
            to: HookRoute.copy.rawValue,
            #"{"copy":"/drakkar-no-such-copy","reused":false}"#,
            gives: 404
        ),
        HookExchange("the reports of an unknown pane", to: HookRoute.reports.rawValue, gives: 200),
        HookExchange("the reports of no pane", to: HookRoute.reports.rawValue, from: nil, gives: 200),
        HookExchange("an ask nobody could answer", to: HookRoute.ask.rawValue, ask, gives: 200),
        HookExchange("an ask of no pane", to: HookRoute.ask.rawValue, from: nil, ask, gives: 200),
        HookExchange("an unreadable ask", to: HookRoute.ask.rawValue, "{not json", gives: 200),
        HookExchange(
            "a flow check of a session from before the update",
            to: HookRoute.flow.rawValue + "?line=tests&check=c0ffee&limit=5",
            stop,
            gives: 200,
            .jsonContaining("restart the session to get flow checks")
        ),
        HookExchange("a flow check that names no pane", to: HookRoute.flow.rawValue, from: nil, stop, gives: 200),
        HookExchange(
            "a ping",
            to: HookRoute.mcp.rawValue,
            mcp("ping"),
            gives: 200,
            .json(["jsonrpc": "2.0", "id": 1, "result": [:]])
        ),
        HookExchange(
            "an MCP notification",
            to: HookRoute.mcp.rawValue,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            gives: 202
        ),
        HookExchange(
            "an MCP body that is no request",
            to: HookRoute.mcp.rawValue,
            "nope",
            gives: 400,
            .jsonContaining("Parse error")
        ),
        HookExchange(
            "the tools of an unknown pane",
            to: HookRoute.mcp.rawValue,
            mcp("tools/list"),
            gives: 200,
            .json(["jsonrpc": "2.0", "id": 1, "result": ["tools": []]])
        ),
        HookExchange(
            "the tools of no pane",
            to: HookRoute.mcp.rawValue,
            from: nil,
            mcp("tools/list"),
            gives: 200,
            .json(["jsonrpc": "2.0", "id": 1, "result": ["tools": []]])
        ),
        HookExchange(
            "a tool call of an unknown pane",
            to: HookRoute.mcp.rawValue,
            mcp("tools/call", #"{"name":"workspace_info","arguments":{}}"#),
            gives: 200,
            .jsonContaining(#""isError":true"#)
        ),
        HookExchange("a path no hook server has", to: "/elsewhere", gives: 404),
        HookExchange("a request without the token", to: HookRoute.hook.rawValue, stop, gives: 403)
            .with { $0.hasToken = false },
        HookExchange("a GET", to: HookRoute.mcp.rawValue, "", gives: 405).with { $0.method = "GET" },
    ]

    package func bytes(token: String) -> [UInt8] {
        var lines = ["\(method) \(target) HTTP/1.1", "Host: 127.0.0.1", "Content-Length: \(body.utf8.count)"]
        if hasToken { lines.append("\(HookHeader.token): \(token)") }
        if let agentID { lines.append("\(HookHeader.agent): \(agentID)") }
        return Array((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    package func mismatch(in response: String) -> String? {
        let parts = response.split(separator: "\r\n\r\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].hasPrefix("HTTP/1.1 \(status) ") else { return response }
        let type = parts[0].split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-type:") }
        let isJSON = type?.hasSuffix("application/json") == true
        let matches =
            switch answer {
            case .empty: parts[1].isEmpty && type == nil
            case .json(let json):
                isJSON && (try? JSONDecoder().decode(JSONValue.self, from: Data(parts[1].utf8))) == json
            case .jsonContaining(let text): isJSON && parts[1].contains(text)
            }
        return matches ? nil : response
    }
}
