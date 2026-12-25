import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// A real Claude Code turn on a server, its hooks through the host's listener and its session through `sessions.*`,
/// by hand only. `DRAKKAR_LIVE_CLAUDE_AGENT` is the docker container whose user `dev` is signed in to Claude;
/// `DRAKKAR_LIVE_CLAUDE_AGENT_HOME` the home of a host of the test's own there, its `claude/config` a link to the
/// user's signed-in `~/.claude`; `DRAKKAR_LIVE_CLAUDE_AGENT_HOST` its `drakkar-host`.
@Suite(
    "Claude Code's hooks and sessions on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE_AGENT"] != nil)
)
struct LiveClaudeAgentTests {
    private let environment = ProcessInfo.processInfo.environment

    private var container: String { environment["DRAKKAR_LIVE_CLAUDE_AGENT"] ?? "" }
    private var home: String { environment["DRAKKAR_LIVE_CLAUDE_AGENT_HOME"] ?? "" }
    private var program: String { environment["DRAKKAR_LIVE_CLAUDE_AGENT_HOST"] ?? "" }

    /// Runs `script` in the container as `dev`, returning what it printed.
    private func run(_ script: String) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/local/bin/docker")
        process.arguments = ["exec", "-i", "-u", "dev", container, "bash", "-c", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
    }

    @Test("A turn's hooks are events on agents, its status line usage, and its session lists and reads")
    func turn() async throws {
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-agent", name: "Live agent"),
                requiresExactBuild: false
            )
        )
        let proxy = [
            "/usr/local/bin/docker", "exec", "-i", "-u", "dev", "-e", "HOME=\(home)", container, program, "proxy",
            "--stdio",
        ]
        _ = try await client.connect(over: try ProcessTransport(proxy))
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        _ = try await deliveries.next()
        let endpoint = try run("cat \(home)/.drakkar-host/machines/*/state/hooks.json").output
        let hooks = try JSONDecoder().decode([String: JSONValue].self, from: Data(endpoint.utf8))
        let port = try #require(hooks["port"]?.intValue)
        let token = try #require(hooks["token"]?.stringValue)
        let session = UUID().uuidString.lowercased()
        let project = "/tmp/drakkar-live-project"
        let support = "\(home)/.drakkar-host/machines/$(ls \(home)/.drakkar-host/machines)/support"
        let variables = [
            "export HOME=/home/dev CLAUDE_CONFIG_DIR=/home/dev/.claude CLAUDE_CODE_PROJECT_DIR_NAME=drakkar-live-ws",
            "DISABLE_AUTOUPDATER=1 DRAKKAR_TOKEN=\(token) DRAKKAR_AGENT_ID=pane-live",
            "DRAKKAR_HOOK_URL=http://127.0.0.1:\(port)/hook NO_PROXY=127.0.0.1,localhost &&",
        ].joined(separator: " ")
        // `-p`: a folder the user never trusted would stop an interactive start at its question.
        let claude = try run(
            "mkdir -p \(project) && cd \(project) && \(variables) timeout 120 /home/dev/.local/bin/claude -p"
                + " --session-id \(session) --settings \(support)/claude-hooks.json"
                + " 'Reply with the single word ok, nothing else.'"
        )
        print("live: claude -p exit \(claude.status): \(claude.output.prefix(80))")
        // Only the status line of an interactive start runs it: the script gets what Claude Code would give it.
        let line = try run(
            "\(variables) printf '%s' '{\"session_id\":\"\(session)\",\"model\":{\"display_name\":\"Opus\"},"
                + "\"context_window\":{\"used_percentage\":12}}' | \(support)/statusline"
        )
        print("live: status line printed \(line.output.debugDescription)")
        let watchdog = Task {
            try await Task.sleep(for: .seconds(30))
            await client.disconnect()
        }
        var kinds: [String] = []
        var statuses: [AgentStatus] = []
        var usage: AgentUsage?
        while usage == nil || !statuses.contains(.done), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery else { continue }
            let body = event.body
            kinds.append(body.kind)
            switch body {
            case .agentNotice(.event(let told), _):
                #expect(told.paneID == "pane-live" && told.sessionID == session)
                if let status = told.status { statuses.append(status) }
            case .agentNotice(.usage(_, _, let told), _): usage = told
            case .agentNotice(.turn, _): break
            default: Issue.record("An agent's notice \(body.kind) does not read")
            }
        }
        watchdog.cancel()
        print("live: agents events \(kinds), statuses \(statuses), usage \(usage?.model ?? "none")")
        #expect(statuses.first == .working && statuses.contains(.done) && usage?.model == "Opus")
        // No line of the user's on the server: the model goes to the window's status bar, nothing is printed.
        #expect(line.output.isEmpty)
        let file = try run("ls /home/dev/.claude/projects/drakkar-live-ws/\(session).jsonl").output
        print("live: transcript under the workspace's name: \(file.trimmingCharacters(in: .whitespacesAndNewlines))")
        let sessions = HostSessionStore(client: client)
        let transcript = try await sessions.transcript(
            at: URL(filePath: "/home/dev/.claude/projects/drakkar-live-ws/\(session).jsonl"),
            of: .claude
        )
        print("live: transcript items \(transcript.count)")
        #expect(!transcript.isEmpty)
        let listed = await sessions.sessions(
            in: SessionScope(directories: [URL(filePath: project, directoryHint: .isDirectory)])
        )
        print("live: listed by the project's path: \(listed.contains { $0.id == session })")
        await client.disconnect()
    }
}
