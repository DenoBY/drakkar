import Foundation
import os

/// Where Claude Code sends hook events, and the token that proves a request came from Drakkar.
package struct HookEndpoint: Sendable, Hashable {
    /// `http://127.0.0.1:<port>/hook` of the running `HookServer`.
    package var url: URL
    package var token: String

    package init(url: URL, token: String) {
        self.url = url
        self.token = token
    }

    /// `http://127.0.0.1:<port>/mcp`, Drakkar's MCP server on the same listener.
    package var mcpURL: URL {
        url.deletingLastPathComponent().appending(path: "mcp")
    }

    /// Returns where the hooks of a flow line post.
    ///
    /// - Parameters:
    ///   - line: The line's id.
    ///   - check: The fingerprint of the line as the hook was written (`FlowLine.checkFingerprint`).
    ///   - limit: The line's time limit; the server waits that long plus a margin for the check.
    /// - Returns: `http://127.0.0.1:<port>/flow?line=<id>&check=<fingerprint>&limit=<seconds>`.
    package func flowURL(line: String, check: String, limit: Duration) -> URL {
        url.deletingLastPathComponent().appending(path: "flow").appending(queryItems: [
            URLQueryItem(name: "line", value: line),
            URLQueryItem(name: "check", value: check),
            URLQueryItem(name: "limit", value: String(limit.components.seconds)),
        ])
    }
}

/// The settings file passed to `claude --settings` that reports agent status to Drakkar.
///
/// The file holds the hooks and `worktree.baseRef: "head"`, so worktrees of subagents and
/// `--worktree` branch from the workspace HEAD instead of `origin/<default>`, and
/// `permissions.allow` for Drakkar's MCP tools: without it Claude Code refuses their calls in its
/// default permission mode, and the tools themselves never do anything destructive. `statusLine` is
/// Drakkar's proxy (``StatusLineScript``): it overrides the user's own, which it runs itself in the
/// Mine mode. Everything else stays with the user's `~/.claude/settings.json`, which Claude Code
/// merges with this file.
package enum HookSettings {
    /// Name of the file in the Application Support folder.
    package static let fileName = "claude-hooks.json"

    /// Header carrying `DRAKKAR_TOKEN`.
    package static let tokenHeader = "X-Drakkar-Token"
    /// Header carrying `DRAKKAR_AGENT_ID`.
    package static let agentHeader = "X-Drakkar-Agent"
    /// Header naming the agent that sends the request, by the raw value of its `AgentKind`.
    ///
    /// Written as is, so it arrives even when the variables in the other headers were left unfilled.
    /// Missing means the default agent.
    package static let agentKindHeader = "X-Drakkar-Agent-Kind"

    /// Events sent over HTTP: everything `ClaudeHookEvent.agentStatus` reads, plus `SessionEnd` and
    /// `SubagentStop`, after which Drakkar removes a subagent's clean copy.
    ///
    /// `Notification` is left out on purpose: it arrives 6–60 s late and would undo newer events.
    package static let httpEvents = [
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "PostToolUseFailure",
        "PermissionRequest",
        "Elicitation",
        "ElicitationResult",
        "Stop",
        "StopFailure",
        "SessionEnd",
        "SubagentStop",
    ]

    /// Seconds Claude Code waits for Drakkar before going on; the default of 600 would freeze an
    /// agent for ten minutes if Drakkar hung.
    static let timeoutSeconds = 5

    /// Seconds the `Stop` hook waits in the background for reports of the workspaces the agent created;
    /// by then Drakkar answers with none (`HookServerTiming.reportWait`), and the reports wait for the
    /// next `Stop`.
    package static let reportWaitSeconds = 86_400

    /// The settings JSON for `endpoint`.
    ///
    /// Schema of `type: "http"` hooks, checked against https://code.claude.com/docs/en/hooks
    /// (Claude Code 2.1.296): `url`, `headers` whose values interpolate only the variables named
    /// in `allowedEnvVars`, `timeout` in seconds. The JSON input is the POST body; an empty 2xx
    /// reply changes nothing, and a failed request is a non-blocking error. `SessionStart`
    /// supports only `command` and `mcp_tool` hooks, so it posts the same body with `curl`.
    /// `WorktreeCreate` and `WorktreeRemove` run `WorktreeHooks` scripts: they work without Drakkar
    /// and its hook server, and a failed create would fail the subagent. `Stop` also runs
    /// ``reportsCommand`` with `asyncRewake` (Claude Code 2.1.310): in the background, and its exit
    /// status 2 wakes the agent with what it wrote to stderr.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server.
    ///   - worktreeHooks: The scripts `WorktreeHooks.write(in:)` wrote; `nil` leaves Claude Code's
    ///     own worktrees.
    ///   - statusLine: The script `StatusLineScript.write(in:)` wrote; `nil` leaves the user's own line.
    /// - Returns: The JSON of the settings file.
    package static func json(
        for endpoint: HookEndpoint,
        worktreeHooks: WorktreeHooks.Paths? = nil,
        statusLine: URL? = nil
    ) -> Data {
        var hooks: [String: [Matcher]] = [:]
        let http = Handler.http(url: endpoint.url.absoluteString, timeout: timeoutSeconds)
        for event in httpEvents {
            hooks[event] = [Matcher(hooks: [http])]
        }
        hooks["Stop"] = [Matcher(hooks: [http, .reports(reportsCommand, timeout: reportWaitSeconds + 60)])]
        // `SubagentStart` takes the same command: its reply adds context to the subagent, which
        // does not inherit the `SessionStart` context of its parent.
        let contextHook = [Matcher(hooks: [.command(sessionStartCommand, timeout: timeoutSeconds)])]
        hooks["SessionStart"] = contextHook
        hooks["SubagentStart"] = contextHook
        if let worktreeHooks {
            let create = Handler.command(
                WorktreeHooks.command(worktreeHooks.create),
                timeout: WorktreeHooks.createTimeout
            )
            let remove = Handler.command(
                WorktreeHooks.command(worktreeHooks.remove),
                timeout: WorktreeHooks.removeTimeout
            )
            hooks["WorktreeCreate"] = [Matcher(hooks: [create])]
            hooks["WorktreeRemove"] = [Matcher(hooks: [remove])]
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let file = File(
            hooks: hooks,
            worktree: Worktree(baseRef: "head"),
            permissions: Permissions(allow: [MCPConfig.permission]),
            statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) }
        )
        // The value holds only strings and integers; encoding cannot fail.
        return (try? encoder.encode(file)) ?? Data()
    }

    /// Posts the hook input to `DRAKKAR_HOOK_URL` and prints the reply.
    ///
    /// Claude Code adds what a `SessionStart` hook prints to Claude's context, so only the reply
    /// body reaches stdout: empty, or the hook's JSON output with `additionalContext` for a linked
    /// workspace. `-f` keeps an error reply out of it, curl's own messages go nowhere, and the exit
    /// status is always 0.
    ///
    /// The headers reach curl as a config on descriptor 3, written by a POSIX `sh` here-document,
    /// so the token never shows in the argument list `ps` prints. Stdin stays the hook input.
    static let sessionStartCommand = [
        #"[ -n "${\#(ClaudeEnvironment.hookURL)}" ] || exit 0"#,
        #"curl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(ClaudeEnvironment.hookURL)}" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(tokenHeader): ${\#(ClaudeEnvironment.token)}""#,
        #"header = "\#(agentHeader): ${\#(ClaudeEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        "exit 0",
    ].joined(separator: "\n")

    /// Waits for the reports of the workspaces the agent created, and wakes the agent with them.
    ///
    /// Claude Code runs it in the background once the agent's turn ends. Drakkar answers once a report is
    /// in, or with nothing once no workspace holds the agent or its next turn starts: a reply with
    /// reports goes to stderr with exit status 2, which wakes the agent with it as feedback of its `Stop`.
    /// No reports, a failed request or a dropped connection exit 0 silently; the reports wait for the
    /// next `Stop`. Headers go as in ``sessionStartCommand``.
    static let reportsCommand = [
        #"[ -n "${\#(ClaudeEnvironment.hookURL)}" ] || exit 0"#,
        #"reports=$(curl -s -f -m \#(reportWaitSeconds + 30) -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(ClaudeEnvironment.hookURL)%/hook}/reports" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(tokenHeader): ${\#(ClaudeEnvironment.token)}""#,
        #"header = "\#(agentHeader): ${\#(ClaudeEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        ") || exit 0",
        #"[ -n "$reports" ] || exit 0"#,
        #"printf '%s\n' "$reports" >&2"#,
        "exit 2",
    ].joined(separator: "\n")

    /// Writes the settings for `endpoint`, the worktree hook scripts and the status line proxy into
    /// `folder`, replacing the files of an earlier launch.
    ///
    /// When a script cannot be written the settings go without it: Claude Code makes its worktrees
    /// itself, and the user's own status line stays.
    ///
    /// - Returns: The path to pass to `claude --settings`.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func write(for endpoint: HookEndpoint, in folder: AppSupportFolder) throws(PersistenceError) -> URL {
        let scripts: WorktreeHooks.Paths?
        do {
            scripts = try WorktreeHooks.write(in: folder)
        } catch {
            scripts = nil
            log.error("Worktree hooks not written: \(String(describing: error), privacy: .private)")
        }
        let statusLine: URL?
        do {
            statusLine = try StatusLineScript.write(in: folder)
        } catch {
            // The user's own line, if any, stays.
            statusLine = nil
            log.error("Status line script not written: \(String(describing: error), privacy: .private)")
        }
        let file = folder.file(fileName)
        try JSONFile.write(json(for: endpoint, worktreeHooks: scripts, statusLine: statusLine), to: file)
        return file
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "claude")

    private struct File: Encodable {
        var hooks: [String: [Matcher]]
        var worktree: Worktree
        var permissions: Permissions
        var statusLine: StatusLine?
    }

    /// Claude Code's `statusLine`: a command that reads the session's state on stdin and prints the line.
    private struct StatusLine: Encodable {
        var type = "command"
        var command: String
    }

    /// Rules Claude Code adds to the user's own; `allow` runs a tool without asking.
    private struct Permissions: Encodable {
        var allow: [String]
    }

    /// Claude Code's `worktree` settings; `baseRef` is `fresh` (origin/<default>) or `head`.
    private struct Worktree: Encodable {
        var baseRef: String
    }

    /// A matcher group; without `matcher` it fires on every occurrence of the event.
    private struct Matcher: Encodable {
        var hooks: [Handler]
    }

    private enum Handler: Encodable {
        case http(url: String, timeout: Int)
        case command(String, timeout: Int)
        /// A command run in the background whose exit status 2 wakes the agent.
        case reports(String, timeout: Int)

        private enum CodingKeys: String, CodingKey {
            case type, url, headers, allowedEnvVars, timeout, command, async, asyncRewake
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .http(let url, let timeout):
                try container.encode("http", forKey: .type)
                try container.encode(url, forKey: .url)
                try container.encode(
                    [
                        HookSettings.tokenHeader: "${\(ClaudeEnvironment.token)}",
                        HookSettings.agentHeader: "${\(ClaudeEnvironment.agentID)}",
                    ],
                    forKey: .headers
                )
                try container.encode([ClaudeEnvironment.token, ClaudeEnvironment.agentID], forKey: .allowedEnvVars)
                try container.encode(timeout, forKey: .timeout)
            case .command(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
            case .reports(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
                try container.encode(true, forKey: .async)
                try container.encode(true, forKey: .asyncRewake)
            }
        }
    }
}

/// Environment variables Drakkar sets for `claude` in a pane.
package enum ClaudeEnvironment {
    /// Id of the pane; comes back in hook requests so events reach the right tab.
    package static let agentID = "DRAKKAR_AGENT_ID"
    /// Secret of the running Drakkar; requests without it are refused.
    package static let token = DrakkarEnvironment.token
    /// URL of the hook server, for the `SessionStart` command hook.
    package static let hookURL = "DRAKKAR_HOOK_URL"
    /// Makes `claude` read the `CLAUDE.md` of the folders added with `--add-dir`, which it skips by default.
    static let additionalDirectoriesClaudeMD = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"
}
