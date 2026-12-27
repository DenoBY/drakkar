#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The settings file passed to `claude --settings` that reports an agent's status to Drakkar's hook server, on the
/// Mac and on a server alike: what goes in it besides the status hooks is the caller's.
///
/// Schema of `type: "http"` hooks, checked against https://code.claude.com/docs/en/hooks (Claude Code 2.1.296):
/// `url`, `headers` whose values interpolate only the variables named in `allowedEnvVars`, `timeout` in seconds.
/// The JSON input is the POST body; an empty 2xx reply changes nothing, and a failed request is a non-blocking
/// error. `SessionStart` supports only `command` and `mcp_tool` hooks, so it posts the same body with `curl`.
package enum ClaudeHookSettings {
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
    package static let timeoutSeconds = 5

    /// Posts the hook input to `DRAKKAR_HOOK_URL` and prints the reply.
    ///
    /// Claude Code adds what a `SessionStart` hook prints to Claude's context, so only the reply
    /// body reaches stdout: empty, or the hook's JSON output with `additionalContext` for a linked
    /// workspace. `-f` keeps an error reply out of it, curl's own messages go nowhere, and the exit
    /// status is always 0.
    ///
    /// The headers reach curl as a config on descriptor 3, written by a POSIX `sh` here-document,
    /// so the token never shows in the argument list `ps` prints. Stdin stays the hook input.
    package static let sessionStartCommand = [
        #"[ -n "${\#(DrakkarEnvironment.hookURL)}" ] || exit 0"#,
        #"curl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(DrakkarEnvironment.hookURL)}" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(HookHeader.token): \#(HookGate.unexpandedToken)""#,
        #"header = "\#(HookHeader.agent): ${\#(DrakkarEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        "exit 0",
    ].joined(separator: "\n")

    /// The file's contents.
    package struct File: Encodable, Sendable {
        package var hooks: [String: [Matcher]]
        /// Claude Code's `worktree` settings; `baseRef` is `fresh` (origin/<default>) or `head`.
        package var worktree: [String: String]?
        /// Rules Claude Code adds to the user's own; `allow` runs a tool without asking.
        package var permissions: [String: [String]]?
        package var statusLine: StatusLine?
        /// Variables Claude Code puts over those of the user's settings, such as the proxy Drakkar sets.
        package var env: [String: String]?

        package init(
            hooks: [String: [Matcher]],
            worktree: [String: String]? = nil,
            permissions: [String: [String]]? = nil,
            statusLine: StatusLine? = nil,
            env: [String: String]? = nil
        ) {
            self.hooks = hooks
            self.worktree = worktree
            self.permissions = permissions
            self.statusLine = statusLine
            self.env = env
        }

        /// The JSON of the file, keys sorted.
        package var json: Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            // The value holds only strings and integers; encoding cannot fail.
            return (try? encoder.encode(self)) ?? Data()
        }
    }

    /// Claude Code's `statusLine`: a command that reads the session's state on stdin and prints the line.
    package struct StatusLine: Encodable, Sendable {
        var type = "command"
        package var command: String

        package init(command: String) {
            self.command = command
        }
    }

    /// A matcher group; without `matcher` it fires on every occurrence of the event.
    package struct Matcher: Encodable, Sendable {
        package var hooks: [Handler]

        package init(hooks: [Handler]) {
            self.hooks = hooks
        }
    }

    /// One hook of a matcher group.
    package enum Handler: Encodable, Sendable {
        /// A POST to Drakkar's hook server with its token and the agent's pane in headers.
        case http(url: String, timeout: Int)
        case command(String, timeout: Int)
        /// A command run in the background whose exit status 2 wakes the agent.
        case rewaking(String, timeout: Int)

        private enum CodingKeys: String, CodingKey {
            case type, url, headers, allowedEnvVars, timeout, command, async, asyncRewake
        }

        package func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .http(let url, let timeout):
                try container.encode("http", forKey: .type)
                try container.encode(url, forKey: .url)
                try container.encode(
                    [
                        HookHeader.token: HookGate.unexpandedToken,
                        HookHeader.agent: "${\(DrakkarEnvironment.agentID)}",
                    ],
                    forKey: .headers
                )
                try container.encode([DrakkarEnvironment.token, DrakkarEnvironment.agentID], forKey: .allowedEnvVars)
                try container.encode(timeout, forKey: .timeout)
            case .command(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
            case .rewaking(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
                try container.encode(true, forKey: .async)
                try container.encode(true, forKey: .asyncRewake)
            }
        }
    }

    /// The hooks that tell Drakkar what an agent does, which every start has, posting to `hookURL`.
    package static func statusHooks(hookURL: String) -> [String: [Matcher]] {
        var hooks: [String: [Matcher]] = [:]
        let http = Handler.http(url: hookURL, timeout: timeoutSeconds)
        for event in httpEvents {
            hooks[event] = [Matcher(hooks: [http])]
        }
        // Claude Code shows the question at once and takes the first answer, the terminal's or this hook's.
        let ask = Handler.http(
            url: HookRoute.ask.url(besideHookURL: hookURL),
            timeout: HookAddress.askWaitSeconds
        )
        hooks[ClaudeHookEvent.Name.permissionRequest.rawName] = [Matcher(hooks: [http, ask])]
        // `SubagentStart` takes the same command: its reply adds context to the subagent, which
        // does not inherit the `SessionStart` context of its parent.
        let contextHook = [Matcher(hooks: [.command(sessionStartCommand, timeout: timeoutSeconds)])]
        hooks["SessionStart"] = contextHook
        hooks["SubagentStart"] = contextHook
        return hooks
    }

    /// A path quoted for the shell, as a hook's or status line's command.
    package static func command(_ path: String) -> String {
        ShellQuote.quoted(path)
    }
}
