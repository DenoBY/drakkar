import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// An agent a live server's host launches itself, by hand only.
///
/// `agent.run` starts a real Claude Code in a session there; signed in, its turn's hooks are events on the host's
/// `agents` topic and it calls Drakkar's tools through the host's MCP server. `DRAKKAR_LIVE_AGENT_RUN` is the docker container; `DRAKKAR_LIVE_AGENT_RUN_HOME` the home of a host of the test's
/// own there, a version of its `claude/versions/` a link to a Claude Code; `DRAKKAR_LIVE_AGENT_RUN_HOST` its
/// `drakkar-host`. Without `DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN` its `claude/config` holds no sign-in: the test checks the
/// launch up to Claude Code's first screen; with it (the config signed in) a whole turn.
@Suite(
    "An agent a live server's host launches",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN"] != nil)
)
struct LiveAgentRunTests {
    private let environment = ProcessInfo.processInfo.environment

    private var container: String { environment["DRAKKAR_LIVE_AGENT_RUN"] ?? "" }
    private var home: String { environment["DRAKKAR_LIVE_AGENT_RUN_HOME"] ?? "" }
    private var program: String { environment["DRAKKAR_LIVE_AGENT_RUN_HOST"] ?? "" }
    private var signedIn: Bool { environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil }

    @Test("The agent's turn runs in a session, its hooks are events on agents, and it calls Drakkar's tools")
    func turn() async throws {
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-run", name: "Live run"),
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
        let project = "/tmp/drakkar-live-run"
        _ = try run("mkdir -p \(project) && cd \(project) && git init -q 2>/dev/null; true")
        let session = UUID().uuidString.lowercased()
        let prompt =
            "Call the workspace_info tool of the drakkar MCP server once, then reply with the single word ok."
        let launch = try await client.call(
            .agentRun,
            AgentRunParams(
                agent: .claude,
                session: .request(sessionID: session, prompt: prompt),
                cwd: project,
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(
                    agentID: "pane-run",
                    workspace: AgentWorkspace(project: project, folder: project)
                )
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        let screen = try await TerminalScreen.attach(
            id,
            resume: nil,
            size: TerminalSize(cols: 120, rows: 40),
            on: client
        )
        let listed = try await client.call(.terminalList, Empty()).map(\.sessionId)
        #expect(listed.contains(id))
        guard signedIn else {
            // Claude Code without a sign-in stops at its first screen: the host started it, in a session there. The
            // screen places its words by cursor moves, so they come one by one.
            var waited = 0
            while waited < 30, !screen.text.contains("Claude") {
                try await Task.sleep(for: .seconds(1))
                waited += 1
            }
            print("live: screen \(String(screen.text.suffix(600)).debugDescription)")
            #expect(screen.text.contains("Claude"))
            _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            await client.disconnect()
            return
        }
        // A folder the user never trusted asks first: the test answers as the user would, in the terminal.
        let answering = Task {
            var answered = 0
            while !Task.isCancelled, answered < 3 {
                try? await Task.sleep(for: .seconds(2))
                let text = screen.text
                if text.contains("trust") || text.contains("Yes, I accept") {
                    if text.contains("Yes, I accept") { try? screen.type("2") }
                    try? screen.type("\r")
                    answered += 1
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(180))
            await client.disconnect()
        }
        var statuses: [AgentStatus] = []
        while !statuses.contains(.done), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery,
                case .event(let told) = try event.payload.decode(AgentNotice.self), told.paneID == "pane-run"
            else { continue }
            if let status = told.status { statuses.append(status) }
        }
        watchdog.cancel()
        answering.cancel()
        print("live: statuses \(statuses)")
        let tail = String(screen.text.suffix(1500))
        print("live: screen ends \(tail.debugDescription)")
        #expect(statuses.contains(.working) && statuses.contains(.done))
        let transcript = try await HostSessionStore(client: client).transcript(
            at: URL(filePath: "\(home)/.drakkar-host/claude/config/projects/-tmp-drakkar-live-run/\(session).jsonl")
        )
        let tools = transcript.map { String(describing: $0) }.filter { $0.contains("workspace_info") }
        print("live: transcript items \(transcript.count), naming workspace_info \(tools.count)")
        #expect(!tools.isEmpty)
        _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
        await client.disconnect()
    }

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
}
