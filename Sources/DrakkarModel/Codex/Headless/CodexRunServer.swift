#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Every user of the machine can read a command line: secrets go into a script or into variables, never there.
package struct CodexRunServer: Sendable, Hashable {
    package enum Start: Sendable, Hashable {
        case script(String)
        case url(String, headerVariables: [String: String])
    }

    package var start: Start
    package var tools: [String]

    package init(start: Start, tools: [String]) {
        self.start = start
        self.tools = tools
    }

    var settings: String {
        let place =
            switch start {
            case .script(let path): ["command=\(CodexConfig.text(path))"]
            case .url(let url, let headers):
                [
                    "url=\(CodexConfig.text(url))",
                    "env_http_headers={"
                        + headers.sorted { $0.key < $1.key }
                        .map { "\(CodexConfig.text($0.key))=\(CodexConfig.text($0.value))" }.joined(separator: ",")
                        + "}",
                ]
            }
        let rules = [
            "enabled_tools=\(CodexConfig.list(tools.sorted()))",
            #"default_tools_approval_mode="approve""#,
            "tool_timeout_sec=\(HookLimits.standard.connectionCall.components.seconds)",
        ]
        return "{\((place + rules).joined(separator: ","))}"
    }

    package static func script(for server: MCPStdioServer, environment: [String: String]) throws(AgentHeadlessRefusal)
        -> String
    {
        for name in server.env.keys where !isVariable(name) {
            throw AgentHeadlessRefusal(
                cause: .unusableValue,
                description: "This variable's name can't be used: \(name)"
            )
        }
        let variables = environment.filter { isVariable($0.key) }.merging(server.env) { _, own in own }
        let exports = variables.sorted { $0.key < $1.key }.map { "export \($0.key)=\(ShellQuote.word($0.value))" }
        let command = ([server.command] + server.args).map(ShellQuote.word).joined(separator: " ")
        return (["#!/bin/sh"] + exports + ["exec \(command)"]).joined(separator: "\n") + "\n"
    }

    private static func isVariable(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
    }
}
