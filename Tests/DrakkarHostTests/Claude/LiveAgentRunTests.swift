import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// An agent a live server's host launches itself, by hand only.
///
/// `agent.run` starts a real Claude Code in a session there; signed in, its turn's hooks are events on the host's
/// `agents` topic and it calls Drakkar's tools through the host's MCP server. `DRAKKAR_LIVE_AGENT_RUN` is the docker
/// container; `DRAKKAR_LIVE_AGENT_RUN_HOME` a home prepared there, a version of its `claude/versions/` a link to a
/// Claude Code, which each test copies into a home of its own beside it (`<home>-<tag>`) and runs its host in;
/// `DRAKKAR_LIVE_AGENT_RUN_HOST` the `drakkar-host`. Without `DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN` its `claude/config` holds no sign-in: the test checks the
/// launch up to Claude Code's first screen; with it (the config signed in) a whole turn.
@Suite(
    "An agent a live server's host launches",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN"] != nil),
    HangGuard(looks: 1000)
)
struct LiveAgentRunTests {
    private let environment = ProcessInfo.processInfo.environment

    private var container: String { environment["DRAKKAR_LIVE_AGENT_RUN"] ?? "" }
    /// The home prepared for the tests; each test runs its host in a copy of its own (``ownHome(_:)``).
    private var preparedHome: String { environment["DRAKKAR_LIVE_AGENT_RUN_HOME"] ?? "" }
    private var program: String { environment["DRAKKAR_LIVE_AGENT_RUN_HOST"] ?? "" }
    private var signedIn: Bool { environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil }

    @Test("The agent's turn runs in a session, its hooks are events on agents, and it calls Drakkar's tools")
    func turn() async throws {
        let home = try ownHome("r")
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
            let shown = await eventually(looks: 300, every: .milliseconds(100)) { screen.text.contains("Claude") }
            print("live: screen \(String(screen.text.suffix(600)).debugDescription)")
            #expect(shown)
            _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            await client.disconnect()
            return
        }
        // A folder the user never trusted asks first, unless the config trusts it already: the test answers as the user
        // would, in the terminal. Claude Code 2.1.321 offers "No, exit" first, "Yes, I trust this folder" below it.
        let answering = Task {
            for _ in 0..<600 where !Task.isCancelled {
                if screen.text.contains("trust") {
                    try? screen.type("\u{1B}[B\r")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        var statuses: [AgentStatus] = []
        while !statuses.contains(.done), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery,
                case .event(let told) = try event.payload.decode(AgentNotice.self), told.paneID == "pane-run"
            else { continue }
            if let status = told.status { statuses.append(status) }
        }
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

    @Test(
        "A signed-in agent's turn goes on while no client is there and a new daemon takes over; its screen is kept",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil)
    )
    func turnOutlivesTheClientAndAHostUpdate() async throws {
        let home = try ownHome("u")
        let proxy = [
            "/usr/local/bin/docker", "exec", "-i", "-u", "dev", "-e", "HOME=\(home)", container, program, "proxy",
            "--stdio",
        ]
        let identity = HostClient.Identity(
            build: "live",
            client: ClientInfo(kind: .mac, id: "live-update", name: "Live update"),
            requiresExactBuild: false
        )
        let client = HostClient(identity: identity)
        let before = try await client.connect(over: try ProcessTransport(proxy))
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        _ = try await deliveries.next()
        let project = "/tmp/drakkar-live-run"
        _ = try run("mkdir -p \(project) && cd \(project) && git init -q 2>/dev/null; true")
        let prompt =
            "Call the workspace_info tool of the drakkar MCP server once, then reply with the single word updated."
        let launch = try await client.call(
            .agentRun,
            AgentRunParams(
                agent: .claude,
                session: .request(sessionID: UUID().uuidString.lowercased(), prompt: prompt),
                cwd: project,
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(
                    agentID: "pane-update",
                    workspace: AgentWorkspace(project: project, folder: project)
                )
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        var working = false
        while !working, let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery,
                case .event(let told) = try event.payload.decode(AgentNotice.self), told.paneID == "pane-update"
            else { continue }
            working = told.status == .working
        }
        #expect(working)
        // The app quits mid-turn, and a new daemon takes over, as an update of the host does.
        await client.disconnect()
        let replaced = try run("HOME=\(home) \(program) daemon --replace --detach && echo replaced")
        #expect(replaced.output.contains("replaced"), "\(replaced.output)")

        // The old daemon may answer until the new one took over: each look connects anew.
        var again = HostClient(identity: identity)
        let tookOver = await eventually(looks: 600, every: .milliseconds(100)) {
            let client = HostClient(identity: identity)
            guard let after = try? await client.connect(over: try ProcessTransport(proxy)) else { return false }
            guard after.runId != before.runId else {
                await client.disconnect()
                return false
            }
            again = client
            return true
        }
        #expect(tookOver)
        var done = false
        var news = await again.events([.agents]).makeAsyncIterator()
        while !done, let delivery = try? await news.next() {
            switch delivery {
            case .snapshot(_, let snapshots):
                // What the new daemon knows at once: the turn may have ended before this client came.
                let payload = snapshots.first { $0.topic == .agents }?.payload
                let records = (try? payload?.decode([AgentRecord].self)) ?? []
                done = records.contains { $0.agentID == "pane-update" && $0.status == .done }
            case .event(let event):
                guard case .event(let told) = try event.payload.decode(AgentNotice.self), told.paneID == "pane-update"
                else { continue }
                done = told.status == .done
            }
        }
        print("live: done under the new daemon \(done)")
        #expect(done)
        let listed = try await again.call(.terminalList, Empty()).map(\.sessionId)
        #expect(listed.contains(id))
        let screen = try await TerminalScreen.attach(
            id,
            resume: nil,
            size: TerminalSize(cols: 120, rows: 40),
            on: again
        )
        let kept = await eventually(looks: 600, every: .milliseconds(100)) { screen.text.contains("updated") }
        print("live: screen after the update ends \(String(screen.text.suffix(300)).debugDescription)")
        #expect(kept)
        _ = try? await again.call(.terminalClose, TerminalCloseParams(sessionId: id))
        await again.disconnect()
    }

    @Test(
        "A signed-in agent creates a workspace: the host makes it and starts its agent on its task",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil)
    )
    func createsAWorkspace() async throws {
        let home = try ownHome("c")
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-create", name: "Live create"),
                requiresExactBuild: false
            )
        )
        let proxy = [
            "/usr/local/bin/docker", "exec", "-i", "-u", "dev", "-e", "HOME=\(home)", container, program, "proxy",
            "--stdio",
        ]
        _ = try await client.connect(over: try ProcessTransport(proxy))
        var deliveries = await client.events([.agents, .agentStarts]).makeAsyncIterator()
        _ = try await deliveries.next()
        // The workspaces lie in a folder of their own, which the config trusts, so their agents need no answer.
        let project = "/tmp/drakkar-live-create"
        let made = try run(
            "rm -rf \(project) && mkdir -p \(project) && cd \(project) && git init -q -b main && echo live > README.md "
                + "&& git add README.md && git -c user.name=t -c user.email=t@t commit -qm First && echo made"
        )
        #expect(made.output.contains("made"), "\(made.output)")
        let root = URL(filePath: project, directoryHint: .isDirectory)
        _ = try await HostWorkspaceMaker(client: client).layout(
            for: root,
            root: nil,
            legacyFolder: ".worktrees",
            isRepository: true
        )
        _ = try await client.call(
            .agentSettings,
            MacAgentSettings(
                canCreateWorkspaces: true,
                branchTypes: ["feature"],
                projects: [ProjectPreferences(root: root)]
            )
        )
        let prompt =
            #"Call the create_workspaces tool of the drakkar MCP server once with tasks [{"task": "Reply with the "#
            + #"single word ok.", "name": "live-child"}], then reply with the single word ok."#
        let launch = try await client.call(
            .agentRun,
            AgentRunParams(
                agent: .claude,
                session: .request(sessionID: UUID().uuidString.lowercased(), prompt: prompt),
                cwd: project,
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(
                    agentID: "pane-main",
                    workspace: AgentWorkspace(project: project, folder: project)
                )
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        var started: HostStartedAgent?
        var childStatuses: [AgentStatus] = []
        var mainDone = false
        while !(mainDone && childStatuses.contains(.done)), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery else { continue }
            if event.topic == .agentStarts, event.kind == AgentStartsEventKind.started {
                started = try? event.payload.decode(HostStartedAgent.self)
                print("live: started \(String(describing: started))")
                continue
            }
            guard event.topic == .agents, case .event(let told) = try event.payload.decode(AgentNotice.self),
                let status = told.status
            else { continue }
            if told.paneID == "pane-main", status == .done { mainDone = true }
            if let child = started, told.paneID == child.agentID { childStatuses.append(status) }
        }
        print("live: child statuses \(childStatuses)")
        let child = try #require(started)
        #expect(child.workspace.folder.hasPrefix(project + "/.worktrees/"))
        #expect(childStatuses.contains(.working) && childStatuses.contains(.done))
        let branch = try run("git -C \(project) branch --list 'feature/live-child'")
        #expect(branch.output.contains("feature/live-child"), "\(branch.output)")
        for session in [id, child.session] {
            _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: session))
        }
        await client.disconnect()
    }

    @Test(
        "A signed-in agent creates a workspace in a folder of several repositories and adds a project to it",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil)
    )
    func createsAGroupWorkspace() async throws {
        let home = try ownHome("g")
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-group", name: "Live group"),
                requiresExactBuild: false
            )
        )
        let proxy = [
            "/usr/local/bin/docker", "exec", "-i", "-u", "dev", "-e", "HOME=\(home)", container, program, "proxy",
            "--stdio",
        ]
        _ = try await client.connect(over: try ProcessTransport(proxy))
        var deliveries = await client.events([.agents, .agentStarts]).makeAsyncIterator()
        _ = try await deliveries.next()
        // A folder that is no repository, with two: its workspaces go in a workspace root, as they must.
        let project = "/tmp/drakkar-live-group"
        let location = URL(filePath: "/tmp/drakkar-live-group-workspaces", directoryHint: .isDirectory)
        let repository = { (name: String) in
            "mkdir -p \(project)/\(name) && cd \(project)/\(name) && git init -q -b main && echo \(name) > README.md "
                + "&& git add README.md && git -c user.name=t -c user.email=t@t commit -qm First"
        }
        let made = try run(
            "rm -rf \(project) \(location.path(percentEncoded: false)) && \(repository("api")) && \(repository("web")) "
                + "&& echo made"
        )
        #expect(made.output.contains("made"), "\(made.output)")
        let root = URL(filePath: project, directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(for: root, root: location, legacyFolder: ".worktrees", isRepository: false)
        let members = ["api", "web"].map { root.appending(path: $0, directoryHint: .isDirectory) }
        for member in members {
            _ = try await maker.layout(for: member, root: location, legacyFolder: ".worktrees", isRepository: true)
        }
        // The config trusts the workspace's folder, so its agent needs no answer.
        let folder = WorkspaceEnvironment.path(of: layout.workspacesFolder(project: root).appending(path: "live-group"))
        let config = "\(home)/.drakkar-host/claude/config/.claude.json"
        let trusted = try run(
            "sed -i 's#\"projects\":{#\"projects\":{\"\(folder)\":{\"hasTrustDialogAccepted\":true},#' \(config) "
                + "&& grep -c live-group \(config)"
        )
        #expect(trusted.status == 0, "\(trusted.output)")
        _ = try await client.call(
            .agentSettings,
            MacAgentSettings(
                canCreateWorkspaces: true,
                branchTypes: ["feature"],
                projects: ([root] + members).map { ProjectPreferences(root: $0) }
            )
        )
        let prompt =
            #"Call the create_workspaces tool of the drakkar MCP server once with tasks [{"task": "Reply with the "#
            + #"single word ok.", "name": "live-group", "projects": ["api"]}]. Then call its add_workspace_project "#
            + #"tool once with project "web" and workspace "live-group". Then reply with the single word ok."#
        let launch = try await client.call(
            .agentRun,
            AgentRunParams(
                agent: .claude,
                session: .request(sessionID: UUID().uuidString.lowercased(), prompt: prompt),
                cwd: project,
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(
                    agentID: "pane-main",
                    workspace: AgentWorkspace(project: project, folder: project)
                )
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        var started: HostStartedAgent?
        var childDone = false
        var mainDone = false
        while !(mainDone && childDone), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery else { continue }
            if event.topic == .agentStarts, event.kind == AgentStartsEventKind.started {
                started = try? event.payload.decode(HostStartedAgent.self)
                print("live: started \(String(describing: started))")
                continue
            }
            guard event.topic == .agents, case .event(let told) = try event.payload.decode(AgentNotice.self),
                let status = told.status
            else { continue }
            if told.paneID == "pane-main", status == .done { mainDone = true }
            if let child = started, told.paneID == child.agentID, status == .done { childDone = true }
        }
        let child = try #require(started)
        #expect(child.workspace.folder.hasPrefix(folder), "\(child.workspace.folder)")
        let records = await HostWorkspaceGroups(client: client).load() ?? []
        let group = try #require(records.first { $0.root.path(percentEncoded: false).hasPrefix(project) })
        print("live: record \(group.members.map(\.worktree.lastPathComponent))")
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "web"])
        for name in ["api", "web"] {
            let branch = try run("git -C \(project)/\(name) branch --list 'feature/live-group'")
            #expect(branch.output.contains("feature/live-group"), "\(name): \(branch.output)")
            let worktree = try run("test -d \(folder)/\(name) && echo there")
            #expect(worktree.output.contains("there"), "\(name)")
        }
        for session in [id, child.session] {
            _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: session))
        }
        await client.disconnect()
    }

    @Test(
        "A signed-in agent reads its project's workspace settings through the host",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_AGENT_RUN_SIGNED_IN"] != nil)
    )
    func readsWorkspaceSettings() async throws {
        let home = try ownHome("s")
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-settings", name: "Live settings"),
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
        let project = "/tmp/drakkar-live-settings"
        let config = #"{\"setup\":\"echo live > live-setup.txt\"}"#
        let made = try run(
            "rm -rf \(project) && mkdir -p \(project)/.drakkar/workspace && cd \(project) && git init -q -b main "
                + "&& printf '%s' \"\(config)\" > .drakkar/workspace/workspace.json && echo live > README.md "
                + "&& git add -A && git -c user.name=t -c user.email=t@t commit -qm First && echo made"
        )
        #expect(made.output.contains("made"), "\(made.output)")
        let root = URL(filePath: project, directoryHint: .isDirectory)
        _ = try await HostWorkspaceMaker(client: client).layout(
            for: root,
            root: nil,
            legacyFolder: ".worktrees",
            isRepository: true
        )
        _ = try await client.call(
            .agentSettings,
            MacAgentSettings(
                canCreateWorkspaces: true,
                branchTypes: ["feature"],
                projects: [ProjectPreferences(root: root)]
            )
        )
        let session = UUID().uuidString.lowercased()
        let prompt =
            "Call the workspace_settings tool of the drakkar MCP server once, then reply with the single word ok."
        let launch = try await client.call(
            .agentRun,
            AgentRunParams(
                agent: .claude,
                session: .request(sessionID: session, prompt: prompt),
                cwd: project,
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(
                    agentID: "pane-settings",
                    workspace: AgentWorkspace(project: project, folder: project)
                )
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        var statuses: [AgentStatus] = []
        while !statuses.contains(.done), let delivery = try? await deliveries.next() {
            guard case .event(let event) = delivery,
                case .event(let told) = try event.payload.decode(AgentNotice.self), told.paneID == "pane-settings"
            else { continue }
            if let status = told.status { statuses.append(status) }
        }
        print("live: statuses \(statuses)")
        #expect(statuses.contains(.working) && statuses.contains(.done))
        let transcript = try await HostSessionStore(client: client).transcript(
            at: URL(
                filePath: "\(home)/.drakkar-host/claude/config/projects/-tmp-drakkar-live-settings/\(session).jsonl"
            )
        )
        let items = transcript.map { String(describing: $0) }
        // The tool's answer: the file's setup, not yet allowed by the user.
        let answered = items.filter { $0.contains("stored_in") && $0.contains("echo live > live-setup.txt") }
        print("live: transcript items \(items.count), with the settings \(answered.count)")
        #expect(!answered.isEmpty)
        _ = try? await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
        await client.disconnect()
    }

    /// A home of the test's own beside the prepared one, with a copy of its host's Claude Code and config: tests that
    /// share a home share its daemon and its `.claude.json`, which one of them edits, and fail each other.
    ///
    /// The copy keeps the config's links as links. Its path is the prepared one's and `-<tag>`, as short: the host
    /// keeps its sockets in the home only while their paths fit.
    private func ownHome(_ tag: String) throws -> String {
        let home = "\(preparedHome)-\(tag)"
        let made = try run(
            "rm -rf \(home) && mkdir -p \(home)/.drakkar-host && cp -a \(preparedHome)/.drakkar-host/claude "
                + "\(home)/.drakkar-host/ && echo made"
        )
        try #require(made.output.contains("made"), "\(made.output)")
        return home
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
