import CryptoKit
import DrakkarCore
import Foundation
import os

/// The `hooks/hooks.json` of a flow plugin: one hook per enabled line that runs at a hook event.
///
/// Drakkar's own lines are `http` hooks to ``HookEndpoint/flowURL(line:check:limit:)`` with the same
/// `X-Drakkar-Token` / `X-Drakkar-Agent` headers as ``HookSettings``, filled by Claude Code from the
/// pane's environment (`allowedEnvVars`), so the file holds no secret. Which event and filter each
/// kind gets:
///
/// - on each message → `UserPromptSubmit`;
/// - around tools → `PreToolUse` / `PostToolUse` / `PostToolUseFailure`; plain tool names become one
///   `matcher` (`Edit, Write` → `Edit|Write`), a tool with a pattern (`Bash: git commit*`) its own
///   hook with `matcher: Bash` and `if: Bash(git commit *)`, as `if` holds exactly one rule;
/// - before finishing → `Stop`, plus one `UserPromptSubmit` hook when a check runs only on files
///   changed in the reply, so Drakkar can take the snapshot it compares against;
/// - when a role finishes → `SubagentStop` with `matcher: ^drakkar:<role>$` (it matches `agent_type`);
/// - other hooks → their event, matcher and handler as written.
///
/// The URL's `limit` is the line's whole budget (`FlowLine.checkBudget`: its time limit, plus the
/// snapshot limit for a check on changed files); the server answers by that plus 5 s, and `timeout`
/// is the budget plus ``timeoutMargin``, so Claude Code never cancels a check Drakkar is still
/// answering. The URL's `check` is the line's ``fingerprint(of:)``: a running session keeps these hooks
/// until claude restarts, and Drakkar runs a check only while the line still reads as its hook was
/// written. The caller leaves out lines that wait for the user's Allow by passing them disabled.
package enum FlowHooks {
    /// Seconds Claude Code waits beyond a line's budget: the server's 5 s and 10 s more.
    static let timeoutMargin: Int64 = 15

    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// The text of `hooks/hooks.json` for `flow`.
    ///
    /// - Parameters:
    ///   - flow: The flow, with the lines that may not run already disabled.
    ///   - endpoint: The running hook server.
    /// - Returns: The JSON, `nil` when no line needs a hook.
    package static func json(for flow: Flow, endpoint: HookEndpoint) -> String? {
        var events: [String: [[String: Any]]] = [:]
        var snapshotLine: FlowLine?
        for line in flow.lines where line.enabled {
            for (event, group) in groups(for: line, endpoint: endpoint) {
                events[event, default: []].append(group)
            }
            if case .finishCheck(let check) = line.kind, check.condition == .filesChanged, snapshotLine == nil {
                snapshotLine = line
            }
        }
        if let line = snapshotLine {
            // The check line's own URL: Drakkar takes the snapshot when this line gets UserPromptSubmit.
            events["UserPromptSubmit", default: []].append(
                ["hooks": [handler(line: line, endpoint: endpoint)]]
            )
        }
        guard !events.isEmpty else { return nil }
        let file: [String: Any] = [
            "description": "Checks of the Drakkar flow \u{201C}\(flow.name)\u{201D}.",
            "hooks": events,
        ]
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: file,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        else { return nil }
        return (String(bytes: data, encoding: .utf8) ?? "") + "\n"
    }

    /// The matcher groups of one line, by event.
    private static func groups(for line: FlowLine, endpoint: HookEndpoint) -> [(String, [String: Any])] {
        let own = { [handler(line: line, endpoint: endpoint)] }
        switch line.kind {
        case .messageCommand:
            return [("UserPromptSubmit", ["hooks": own()])]
        case .toolCheck(let check):
            return toolFilters(check.tools).map { filter in
                var hooks = own()
                if let rule = filter.rule { hooks[0]["if"] = rule }
                var group: [String: Any] = ["hooks": hooks]
                if let matcher = filter.matcher { group["matcher"] = matcher }
                return (event(of: check.timing), group)
            }
        case .finishCheck:
            return [("Stop", ["hooks": own()])]
        case .roleDone(let done):
            return [("SubagentStop", ["matcher": "^\(FlowPluginWriter.pluginName):\(done.role)$", "hooks": own()])]
        case .rawHook(let hook):
            return rawGroup(hook).map { [(hook.event, $0)] } ?? []
        case .rule, .ruleWhenFits, .skill, .role, .plugin:
            return []
        }
    }

    private static func event(of timing: FlowToolCheck.Timing) -> String {
        switch timing {
        case .before: "PreToolUse"
        case .after: "PostToolUse"
        case .afterFailure: "PostToolUseFailure"
        }
    }

    /// An other hook's matcher group as written; `nil` when its handler is not a JSON object.
    private static func rawGroup(_ hook: FlowRawHook) -> [String: Any]? {
        guard let data = hook.handler.data(using: .utf8),
            let handler = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            log.error("A flow hook's handler is not a JSON object; the hook is left out")
            return nil
        }
        var group: [String: Any] = ["hooks": [handler]]
        if !hook.matcher.isEmpty { group["matcher"] = hook.matcher }
        return group
    }

    /// An `http` hook to the line's check on the hook server.
    private static func handler(line: FlowLine, endpoint: HookEndpoint) -> [String: Any] {
        let limit = line.checkBudget ?? FlowLine.defaultTimeLimit
        return [
            "type": "http",
            "url": endpoint.flowURL(line: line.id, check: fingerprint(of: line) ?? "", limit: limit).absoluteString,
            "headers": [
                HookSettings.tokenHeader: "${\(ClaudeEnvironment.token)}",
                HookSettings.agentHeader: "${\(ClaudeEnvironment.agentID)}",
            ],
            "allowedEnvVars": [ClaudeEnvironment.token, ClaudeEnvironment.agentID],
            "timeout": limit.components.seconds + timeoutMargin,
        ]
    }

    /// The SHA-256 of the line's `FlowLine.checkText`, in hex; `nil` for a line without a check.
    package static func fingerprint(of line: FlowLine) -> String? {
        line.checkText.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: - Tools

    /// Whether a call of `tool` is one the hooks of `tools` fire for, by tool name only: the pattern of
    /// `Tool: pattern` is Claude Code's to match.
    ///
    /// A name with characters other than letters, digits and `_` is a regular expression, as in a
    /// `matcher`; `*` is every tool.
    package static func matches(tool: String?, tools: String) -> Bool {
        toolFilters(tools).contains { filter in
            guard let matcher = filter.matcher else { return true }
            guard let tool else { return false }
            return matcher.split(separator: "|").map(String.init).contains { name in
                if name == "*" { return true }
                if name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return name == tool }
                return tool.range(of: name, options: .regularExpression) != nil
            }
        }
    }

    /// One hook's filter on tool calls: `matcher` on the tool name, `if` with one permission rule.
    struct ToolFilter: Hashable {
        var matcher: String?
        var rule: String?
    }

    /// Turns the tools of an around-tools check into hook filters.
    ///
    /// Items are separated by commas. A plain name (`Edit`, `mcp__drakkar__list_workspaces`; `|` also
    /// separates names) joins the one `matcher` of all plain names. `Tool: pattern` or
    /// `Tool(pattern)` gets its own filter. For Bash a `*` glued to the end of the pattern gets a space
    /// before it (`git commit*` → `git commit *`), as Claude Code's rule syntax wants a word boundary.
    ///
    /// - Returns: The filters; one without a matcher (every tool) for empty `tools`.
    static func toolFilters(_ tools: String) -> [ToolFilter] {
        var names: [String] = []
        var patterned: [ToolFilter] = []
        for item in tools.split(separator: ",") {
            let text = item.trimmingCharacters(in: .whitespaces)
            if let (tool, pattern) = splitPattern(text) {
                patterned.append(ToolFilter(matcher: tool, rule: "\(tool)(\(normalized(pattern, for: tool)))"))
            } else {
                names += text.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter {
                    !$0.isEmpty
                }
            }
        }
        var filters: [ToolFilter] = []
        if !names.isEmpty {
            var seen: Set<String> = []
            filters.append(ToolFilter(matcher: names.filter { seen.insert($0).inserted }.joined(separator: "|")))
        }
        filters += patterned
        return filters.isEmpty ? [ToolFilter()] : filters
    }

    /// `Tool: pattern` or `Tool(pattern)` split in two; `nil` for a plain name.
    ///
    /// `Tool(pattern)` is tried first when its `(` comes before any `:`, so Claude Code's own prefix
    /// form `Bash(git commit:*)` keeps the colon in its pattern.
    package static func splitPattern(_ text: String) -> (String, String)? {
        let colon = text.firstIndex(of: ":")
        if text.hasSuffix(")"), let open = text.firstIndex(of: "("), colon.map({ open < $0 }) ?? true {
            let tool = text[..<open].trimmingCharacters(in: .whitespaces)
            let pattern = text[text.index(after: open)..<text.index(before: text.endIndex)]
            guard !tool.isEmpty, !pattern.isEmpty else { return nil }
            return (tool, String(pattern))
        }
        if let colon {
            let tool = text[..<colon].trimmingCharacters(in: .whitespaces)
            let pattern = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !tool.isEmpty, !pattern.isEmpty, !tool.contains(" ") else { return nil }
            return (tool, pattern)
        }
        return nil
    }

    private static func normalized(_ pattern: String, for tool: String) -> String {
        guard tool == "Bash", pattern.count > 1, pattern.hasSuffix("*") else { return pattern }
        let before = pattern.dropLast()
        guard let last = before.last, !last.isWhitespace, last != ":" else { return pattern }
        return before + " *"
    }
}
