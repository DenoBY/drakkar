import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `hooks/hooks.json` of a flow plugin: one hook per enabled line that runs at a hook event.
///
/// Drakkar's own lines are `http` hooks to ``flowURL(hookURL:line:check:limit:)`` on the machine's hook server, with
/// the same `X-Drakkar-Token` / `X-Drakkar-Agent` headers as the agents' hook settings, filled by Claude Code from the
/// agent's environment (`allowedEnvVars`), so the file holds no secret. Which event and filter each kind gets:
///
/// - on each message → `UserPromptSubmit`;
/// - around tools → `PreToolUse` / `PostToolUse` / `PostToolUseFailure`; plain tool names become one `matcher`
///   (`Edit, Write` → `Edit|Write`), a tool with a pattern (`Bash: git commit*`) its own hook with `matcher: Bash` and
///   `if: Bash(git commit *)`, as `if` holds exactly one rule;
/// - before finishing → `Stop`, plus one `UserPromptSubmit` hook when a check runs only on files changed in the reply,
///   so Drakkar can take the snapshot it compares against;
/// - when a role finishes → `SubagentStop` with `matcher: ^drakkar:<role>$` (it matches `agent_type`);
/// - other hooks → their event, matcher and handler as written.
///
/// The URL's `limit` is the line's whole budget (`FlowLine.checkBudget`: its time limit, plus the snapshot limit for a
/// check on changed files); the server answers by that plus 5 s, and `timeout` is the budget plus ``timeoutMargin``,
/// so Claude Code never cancels a check Drakkar is still answering. The URL's `check` is the line's
/// `FlowLine.checkFingerprint`: a running session keeps these hooks until claude restarts, and Drakkar runs a check
/// only while the line still reads as its hook was written. The caller leaves out lines that wait for the user's
/// Allow by passing them disabled.
package enum FlowHooks {
    /// Seconds Claude Code waits beyond a line's budget: the server's 5 s and 10 s more.
    static let timeoutMargin: Int64 = 15

    /// The text of `hooks/hooks.json` for `flow`.
    ///
    /// - Parameters:
    ///   - flow: The flow, with the lines that may not run already disabled.
    ///   - hookURL: Where the machine's agents' hooks post, `http://127.0.0.1:<port>/hook`.
    ///   - log: Where a hook left out is told.
    /// - Returns: The JSON, `nil` when no line needs a hook.
    package static func json(for flow: Flow, hookURL: String, log: (any HostLog)? = nil) -> String? {
        var events: [String: [JSONValue]] = [:]
        var snapshotLine: FlowLine?
        for line in flow.lines where line.enabled {
            for (event, group) in groups(for: line, hookURL: hookURL, log: log) {
                events[event, default: []].append(group)
            }
            if case .finishCheck(let check) = line.kind, check.condition == .filesChanged, snapshotLine == nil {
                snapshotLine = line
            }
        }
        if let line = snapshotLine {
            // The check line's own URL: Drakkar takes the snapshot when this line gets UserPromptSubmit.
            events["UserPromptSubmit", default: []].append(
                .object(["hooks": .array([handler(line: line, hookURL: hookURL)])])
            )
        }
        guard !events.isEmpty else { return nil }
        let file = JSONValue.object([
            "description": .string("Checks of the Drakkar flow \u{201C}\(flow.name)\u{201D}."),
            "hooks": .object(events.mapValues { .array($0) }),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(file) else { return nil }
        return (String(bytes: data, encoding: .utf8) ?? "") + "\n"
    }

    /// Where the hook of a flow line posts: the `/flow` route beside `/hook`.
    ///
    /// - Parameters:
    ///   - hookURL: `http://127.0.0.1:<port>/hook`.
    ///   - line: The line's id.
    ///   - check: The fingerprint of the line as the hook was written (`FlowLine.checkFingerprint`).
    ///   - limit: The line's budget; the server waits that long plus a margin for the check.
    /// - Returns: `http://127.0.0.1:<port>/flow?line=<id>&check=<fingerprint>&limit=<seconds>`.
    package static func flowURL(hookURL: String, line: String, check: String, limit: Duration) -> String {
        let base = hookURL.lastIndex(of: "/").map { String(hookURL[...$0]) } ?? hookURL + "/"
        return base + "flow?line=\(escaped(line))&check=\(escaped(check))&limit=\(limit.components.seconds)"
    }

    /// `value` with every byte but the unreserved characters of a URL percent-encoded.
    private static func escaped(_ value: String) -> String {
        var text = ""
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                UInt8(ascii: "~"):
                text.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                let digits = Array("0123456789ABCDEF")
                text += "%\(digits[Int(byte >> 4)])\(digits[Int(byte & 0x0F)])"
            }
        }
        return text
    }

    /// The matcher groups of one line, by event.
    private static func groups(for line: FlowLine, hookURL: String, log: (any HostLog)?) -> [(String, JSONValue)] {
        let own = { [handler(line: line, hookURL: hookURL)] }
        switch line.kind {
        case .messageCommand:
            return [("UserPromptSubmit", .object(["hooks": .array(own())]))]
        case .toolCheck(let check):
            return ClaudeToolFilters.filters(check.tools).map { filter in
                var hook = handler(line: line, hookURL: hookURL)
                if let rule = filter.rule, case .object(var fields) = hook {
                    fields["if"] = .string(rule)
                    hook = .object(fields)
                }
                var group: [String: JSONValue] = ["hooks": .array([hook])]
                if let matcher = filter.matcher { group["matcher"] = .string(matcher) }
                return (ClaudeFlowChecks.event(of: check.timing.moment).rawName, .object(group))
            }
        case .finishCheck:
            return [("Stop", .object(["hooks": .array(own())]))]
        case .roleDone(let done):
            let matcher = JSONValue.string("^\(ClaudeFlowPlugin.pluginName):\(done.role)$")
            return [("SubagentStop", .object(["matcher": matcher, "hooks": .array(own())]))]
        case .rawHook(let hook):
            return rawGroup(hook, log: log).map { [(hook.event, $0)] } ?? []
        case .rule, .ruleWhenFits, .skill, .role, .plugin:
            return []
        }
    }

    /// An other hook's matcher group as written; `nil` when its handler is not a JSON object.
    private static func rawGroup(_ hook: FlowRawHook, log: (any HostLog)?) -> JSONValue? {
        guard let handler = try? JSONDecoder().decode(JSONValue.self, from: Data(hook.handler.utf8)),
            case .object = handler
        else {
            log?.error("A flow hook's handler is not a JSON object; the hook is left out")
            return nil
        }
        var group: [String: JSONValue] = ["hooks": .array([handler])]
        if !hook.matcher.isEmpty { group["matcher"] = .string(hook.matcher) }
        return .object(group)
    }

    /// An `http` hook to the line's check on the hook server.
    private static func handler(line: FlowLine, hookURL: String) -> JSONValue {
        let limit = line.checkBudget ?? FlowLine.defaultTimeLimit
        let url = flowURL(hookURL: hookURL, line: line.id, check: line.checkFingerprint ?? "", limit: limit)
        return .object([
            "type": .string("http"),
            "url": .string(url),
            "headers": .object([
                HookHeader.token: .string("${\(DrakkarEnvironment.token)}"),
                HookHeader.agent: .string("${\(DrakkarEnvironment.agentID)}"),
            ]),
            "allowedEnvVars": .array([.string(DrakkarEnvironment.token), .string(DrakkarEnvironment.agentID)]),
            "timeout": .number(Double(limit.components.seconds + timeoutMargin)),
        ])
    }
}
