import DrakkarModel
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
/// answering. The URL's `check` is the line's `FlowLine.checkFingerprint`: a running session keeps these hooks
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
            return ClaudeToolFilters.filters(check.tools).map { filter in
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
        ClaudeFlowChecks.event(of: timing.moment).rawName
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
            "url": endpoint.flowURL(line: line.id, check: line.checkFingerprint ?? "", limit: limit).absoluteString,
            "headers": [
                HookHeader.token: "${\(DrakkarEnvironment.token)}",
                HookHeader.agent: "${\(DrakkarEnvironment.agentID)}",
            ],
            "allowedEnvVars": [DrakkarEnvironment.token, DrakkarEnvironment.agentID],
            "timeout": limit.components.seconds + timeoutMargin,
        ]
    }
}
