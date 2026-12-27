import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Hook settings")
struct HookSettingsTests {
    private let address = HookAddress(
        hookURL: "http://127.0.0.1:49152/hook",
        mcpURL: "http://127.0.0.1:49152/mcp",
        token: "secret"
    )

    private func settings() throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: HookSettings.json(for: address))
        return try #require(object as? [String: Any])
    }

    private func handler(_ event: String) throws -> [String: Any] {
        let hooks = try #require(try settings()["hooks"] as? [String: Any])
        let groups = try #require(hooks[event] as? [[String: Any]])
        #expect(groups.count == 1)
        #expect(groups[0]["matcher"] == nil)
        let handlers = try #require(groups[0]["hooks"] as? [[String: Any]])
        // Stop also waits for reports (``reportsHook()``), a question for its answer (``askHook()``).
        #expect(handlers.count == (["Stop", "PermissionRequest"].contains(event) ? 2 : 1))
        return handlers[0]
    }

    @Test("The settings of a clean start report status and nothing else")
    func cleanSettings() throws {
        let script = URL(filePath: "/support/hooks/statusline")
        let data = HookSettings.cleanJSON(for: address, statusLine: script)
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(file["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == Set(HookSettings.httpEvents + ["SessionStart", "SubagentStart"]))
        #expect(hooks["WorktreeCreate"] == nil)
        #expect(hooks["WorktreeRemove"] == nil)
        #expect(file["worktree"] == nil)
        #expect(file["permissions"] == nil)
        #expect(file["statusLine"] != nil)
        let text = try #require(String(bytes: data, encoding: .utf8))
        #expect(!text.contains("/reports"))
        #expect(!text.contains("asyncRewake"))
        #expect(!text.contains("mcp__"))
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        let handlers = try #require(stop.first?["hooks"] as? [[String: Any]])
        #expect(handlers.map { $0["type"] as? String } == ["http"])
    }

    @Test("Stop also waits in the background for workspace reports and wakes the agent on exit 2")
    func reportsHook() throws {
        let hooks = try #require(try settings()["hooks"] as? [String: Any])
        let groups = try #require(hooks["Stop"] as? [[String: Any]])
        let handlers = try #require(groups.first?["hooks"] as? [[String: Any]])
        let hook = try #require(handlers.last)
        #expect(hook["type"] as? String == "command")
        #expect(hook["async"] as? Bool == true)
        #expect(hook["asyncRewake"] as? Bool == true)
        #expect(hook["timeout"] as? Int == HookSettings.reportWaitSeconds + 60)
        let command = try #require(hook["command"] as? String)
        #expect(command == HookSettings.reportsCommand)
        #expect(command.contains(#""${DRAKKAR_HOOK_URL%/hook}/reports""#))
        #expect(command.contains("-m \(HookSettings.reportWaitSeconds + 30) "))
        #expect(command.contains("-K /dev/fd/3"))
        #expect(command.hasSuffix("exit 2"))
    }

    @Test("A question also waits a day at /ask for an answer, in a clean start too")
    func askHook() throws {
        for data in [HookSettings.json(for: address), HookSettings.cleanJSON(for: address)] {
            let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let hooks = try #require(file["hooks"] as? [String: Any])
            let groups = try #require(hooks["PermissionRequest"] as? [[String: Any]])
            let handlers = try #require(groups.first?["hooks"] as? [[String: Any]])
            #expect(handlers.map { $0["type"] as? String } == ["http", "http"])
            #expect(
                handlers.map { $0["url"] as? String } == ["http://127.0.0.1:49152/hook", "http://127.0.0.1:49152/ask"]
            )
            #expect(handlers.map { $0["timeout"] as? Int } == [5, 86_400])
            let headers = handlers.map { $0["headers"] as? [String: String] }
            #expect(headers[0] != nil && headers[0] == headers[1])
        }
    }

    @Test("This Mac's proxy goes into env of both settings files, which are 0600 then; without one there is no env")
    func proxyEnvironment() throws {
        let folder = try TempFolder()
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "s").variables
        let profile = ClaudeAgentSupport.Profile(
            statusLine: .server(own: nil),
            tools: true,
            worktreeHooks: false,
            env: proxy
        )
        let written = try ClaudeAgentSupport.write(for: address, profile: profile, in: folder.url)
        for file in [written.settings, try #require(written.cleanSettings)] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            #expect(object?["env"] as? [String: String] == proxy)
            let mode =
                try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[
                    .posixPermissions
                ] as? Int
            #expect(mode == 0o600)
        }
        let none = ClaudeAgentSupport.Profile(statusLine: .server(own: nil), tools: true, worktreeHooks: false)
        let plain = try ClaudeAgentSupport.write(for: address, profile: none, in: folder.url)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: plain.settings)) as? [String: Any]
        #expect(object?["env"] == nil)
    }

    @Test("Without the proxy script the file holds only hooks, worktree and permissions: the user's statusLine stays")
    func onlyHooksAndWorktree() throws {
        #expect(try settings().keys.sorted() == ["hooks", "permissions", "worktree"])
    }

    @Test("statusLine runs Drakkar's proxy, its path quoted for the shell")
    func statusLineProxy() throws {
        let script = URL(filePath: "/Users/me/Library/Application Support/Drakkar/hooks/statusline")
        let data = HookSettings.json(for: address, statusLine: script)
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let statusLine = try #require(file["statusLine"] as? [String: String])
        #expect(
            statusLine == [
                "type": "command", "command": "'/Users/me/Library/Application Support/Drakkar/hooks/statusline'",
            ]
        )
    }

    @Test("Drakkar's MCP tools are allowed without asking, and nothing else is")
    func allowsDrakkarTools() throws {
        let permissions = try #require(try settings()["permissions"] as? [String: Any])
        #expect(permissions.keys.sorted() == ["allow"])
        #expect(permissions["allow"] as? [String] == ["mcp__drakkar"])
    }

    @Test("Worktrees branch from the workspace HEAD, not origin/<default>")
    func worktreeBaseRef() throws {
        let worktree = try #require(try settings()["worktree"] as? [String: Any])
        #expect(worktree["baseRef"] as? String == "head")
    }

    @Test("Status events are http hooks to the endpoint with env-interpolated headers")
    func httpHooks() throws {
        for event in [
            "UserPromptSubmit", "PreToolUse", "PermissionRequest", "Elicitation", "Stop", "StopFailure", "SessionEnd",
            "SubagentStop",
        ] {
            let hook = try handler(event)
            #expect(hook["type"] as? String == "http")
            #expect(hook["url"] as? String == "http://127.0.0.1:49152/hook")
            #expect(hook["timeout"] as? Int == 5)
            let headers = try #require(hook["headers"] as? [String: String])
            #expect(headers == ["X-Drakkar-Token": "${DRAKKAR_TOKEN}", "X-Drakkar-Agent": "${DRAKKAR_AGENT_ID}"])
            #expect(hook["allowedEnvVars"] as? [String] == ["DRAKKAR_TOKEN", "DRAKKAR_AGENT_ID"])
        }
    }

    @Test("The token itself never goes into the file; it comes from the environment")
    func noSecretInFile() throws {
        let text = String(bytes: HookSettings.json(for: address), encoding: .utf8) ?? ""
        #expect(!text.contains("secret"))
    }

    @Test("Notification is not hooked: it arrives too late to carry status")
    func noNotification() throws {
        let hooks = try #require(try settings()["hooks"] as? [String: Any])
        #expect(hooks["Notification"] == nil)
    }

    @Test("SessionStart, which has no http hooks, posts with curl")
    func sessionStartCommand() throws {
        let hook = try handler("SessionStart")
        #expect(hook["type"] as? String == "command")
        let command = try #require(hook["command"] as? String)
        #expect(command.contains("curl"))
        #expect(command.contains(#""${DRAKKAR_HOOK_URL}""#))
        #expect(command.contains(#"header = "X-Drakkar-Token: ${DRAKKAR_TOKEN}""#))
        #expect(command.contains("-K /dev/fd/3"))
        #expect(command.contains("--data-binary @-"))
        #expect(command.contains("curl -s -f "))
        #expect(command.hasSuffix("exit 0"))
    }

    @Test("SubagentStart uses the same curl command as SessionStart")
    func subagentStartCommand() throws {
        let hook = try handler("SubagentStart")
        #expect(hook["type"] as? String == "command")
        #expect(hook["command"] as? String == HookSettings.sessionStartCommand)
    }

    @Test("The SessionStart command passes the token in a config, not in the arguments, and prints only the reply")
    func sessionStartCommandRuns() async throws {
        let folder = try TempFolder()
        let arguments = folder.url.appending(path: "arguments.txt").path(percentEncoded: false)
        let captured = folder.url.appending(path: "request.txt").path(percentEncoded: false)
        // A fake curl on PATH records its arguments, its -K config and stdin instead of sending them.
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" > '\(arguments)'
            while [ $# -gt 0 ]; do [ "$1" = -K ] && cat "$2" > '\(captured)'; shift; done
            cat >> '\(captured)'
            printf '%s' '{"hookSpecificOutput":{}}'
            echo noise >&2
            """
        try folder.writeProgram(script + "\n", to: "bin/curl")
        let runner = TestProcesses()
        let result = try await runner.run(
            ProcessRequest(
                executable: "/bin/sh",
                arguments: ["-c", HookSettings.sessionStartCommand],
                environment: [
                    "PATH": folder.url.appending(path: "bin").path(percentEncoded: false) + ":/usr/bin:/bin",
                    "DRAKKAR_HOOK_URL": "http://127.0.0.1:1/hook",
                    "DRAKKAR_TOKEN": "t0k",
                    "DRAKKAR_AGENT_ID": "pane-7",
                ],
                input: Data(#"{"hook_event_name":"SessionStart"}"#.utf8)
            )
        )
        #expect(result.succeeded)
        #expect(String(bytes: result.stdout, encoding: .utf8) == #"{"hookSpecificOutput":{}}"#)
        #expect(result.stderr.isEmpty)
        let argv = try String(contentsOfFile: arguments, encoding: .utf8)
        #expect(!argv.contains("t0k"))
        #expect(argv.contains("http://127.0.0.1:1/hook"))
        let request = try String(contentsOfFile: captured, encoding: .utf8)
        #expect(request.contains(#"header = "X-Drakkar-Token: t0k""#))
        #expect(request.contains(#"header = "X-Drakkar-Agent: pane-7""#))
        #expect(request.contains(#"{"hook_event_name":"SessionStart"}"#))
    }

    @Test("WorktreeCreate and WorktreeRemove run Drakkar's scripts, their paths quoted for the shell")
    func worktreeHooks() throws {
        let scripts = WorktreeHooks.Paths(
            create: URL(filePath: "/Users/me/Library/Application Support/Drakkar/hooks/worktree-create"),
            remove: URL(filePath: "/Users/me/Library/Application Support/Drakkar/hooks/worktree-remove")
        )
        let data = HookSettings.json(for: address, worktreeHooks: scripts)
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(file["hooks"] as? [String: Any])
        for (event, script) in [("WorktreeCreate", "worktree-create"), ("WorktreeRemove", "worktree-remove")] {
            let groups = try #require(hooks[event] as? [[String: Any]])
            let handler = try #require((groups.first?["hooks"] as? [[String: Any]])?.first)
            #expect(handler["type"] as? String == "command")
            #expect(
                handler["command"] as? String == "'/Users/me/Library/Application Support/Drakkar/hooks/\(script)'"
            )
            #expect((handler["timeout"] as? Int ?? 0) >= 60)
        }
        // Still in the file, though the script decides the base itself.
        #expect((file["worktree"] as? [String: Any])?["baseRef"] as? String == "head")
    }

    @Test("Without the scripts Claude Code keeps its own worktrees")
    func noWorktreeHooksWithoutScripts() throws {
        let hooks = try #require(try settings()["hooks"] as? [String: Any])
        #expect(hooks["WorktreeCreate"] == nil)
        #expect(hooks["WorktreeRemove"] == nil)
    }
}
