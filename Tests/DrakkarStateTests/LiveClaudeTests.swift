import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The real hook server, keeping every event it delivers so a test can tell who reported.
final class RecordingHookServer: HookServer {
    /// Hands the hooks to the app's host, which tells their events.
    let relay = EngineHookRelay()
    let server: LocalHookServer
    /// Every event delivered so far.
    final class Log: Sendable {
        let events = Mutex<[AgentEvent]>([])
        /// Every event delivered so far with the time it arrived.
        let arrivals = Mutex<[(event: AgentEvent, at: Date)]>([])
    }

    let received = Log()
    let events: AsyncStream<AgentEvent>
    private let forwarding: Task<Void, Never>

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        events = stream
        server = LocalHookServer(receiver: relay)
        let source = relay.events
        let received = received
        forwarding = Task {
            for await event in source {
                received.events.withLock { $0.append(event) }
                received.arrivals.withLock { $0.append((event, Date())) }
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    deinit {
        forwarding.cancel()
    }

    func start() async throws(HookServerError) -> HookEndpoint {
        try await server.start()
    }

    func stop() async {
        await server.stop()
    }

    func provideSessionContext(_ provider: @escaping SessionContextProvider) async {
        await server.provideSessionContext(provider)
    }

    func provideEditScopes(_ provider: @escaping EditScopeProvider) async {
        await server.provideEditScopes(provider)
    }

    func provideMCPTools(_ handler: any MCPToolHandler) async {
        await server.provideMCPTools(handler)
    }

    func provideStatusLine(_ provider: @escaping StatusLineProvider) async {
        await server.provideStatusLine(provider)
    }

    func provideFlowChecks(_ provider: @escaping FlowCheckProvider) async {
        await server.provideFlowChecks(provider)
    }

    func provideWorkspaceReports(_ provider: @escaping WorkspaceReportsProvider) async {
        await server.provideWorkspaceReports(provider)
    }
}

extension AgentEvent {
    /// The hook the event came from, as the reports print it; a tool's start and end are both `PreToolUse`,
    /// except the return of a subagent's call.
    fileprivate var name: ClaudeHookEvent.Name {
        switch kind {
        case .sessionStarted: .sessionStart
        case .sessionEnded: .sessionEnd
        case .promptSubmitted: .userPromptSubmit
        case .working: .preToolUse
        case .needsUser: .permissionRequest
        case .helperLaunched: .postToolUse
        case .turnEnded: .stop
        case .turnFailed, .limitReached: .stopFailure
        case .subagentStarted: .subagentStart
        case .subagentEnded: .subagentStop
        }
    }
}

/// A process runner that keeps the folder of every git command it runs.
final class RecordingRunner: ProcessRunner {
    let inner: SystemProcessRunner
    let gitFolders = Mutex<[String]>([])
    /// The arguments of every git command it runs, from the subcommand on.
    let gitCommands = Mutex<[[String]]>([])
    /// The exit status of every git command that ran to its end, with its arguments as above.
    let gitStatuses = Mutex<[(command: [String], status: Int32)]>([])

    init(inner: SystemProcessRunner) {
        self.inner = inner
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        if request.executable == "git" {
            let folder = request.currentDirectory.map { $0.resolvingSymlinksInPath().path(percentEncoded: false) } ?? ""
            gitFolders.withLock { $0.append(folder) }
            // Without the `-c name=value` options the git client puts first.
            var arguments = request.arguments[...]
            while arguments.first == "-c", arguments.count >= 2 { arguments = arguments.dropFirst(2) }
            let command = Array(arguments)
            gitCommands.withLock { $0.append(command) }
            let events = inner.stream(request)
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await event in events {
                            if case .exited(let status) = event {
                                self.gitStatuses.withLock { $0.append((command, status)) }
                            }
                            continuation.yield(event)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        return inner.stream(request)
    }
}

/// One `claude -p` run: the tools it called and its last answer.
struct ClaudeRun {
    struct ToolCall {
        let name: String
        let input: [String: Any]
    }

    let sessionID: String
    var calls: [ToolCall] = []
    var toolResults: [String] = []
    var result = ""
    var status: Int32 = 0
    var stderr = ""

    /// Reads `--output-format stream-json` lines.
    init(sessionID: String, output: String) {
        self.sessionID = sessionID
        for line in output.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                continue
            }
            if object["type"] as? String == "result" {
                result = object["result"] as? String ?? ""
            }
            let message = object["message"] as? [String: Any]
            for part in message?["content"] as? [[String: Any]] ?? [] {
                switch part["type"] as? String {
                case "tool_use":
                    calls.append(
                        ToolCall(name: part["name"] as? String ?? "", input: part["input"] as? [String: Any] ?? [:])
                    )
                case "tool_result":
                    if let text = part["content"] as? String {
                        toolResults.append(text)
                    } else if let parts = part["content"] as? [[String: Any]] {
                        toolResults.append(parts.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                    }
                default:
                    break
                }
            }
        }
    }

    func calls(of tool: String) -> [ToolCall] {
        calls.filter { $0.name == "mcp__drakkar__\(tool)" }
    }
}

/// Drakkar with its real hook and MCP server, driven by a real `claude -p` the way a pane runs it.
///
/// Off by default: it needs a signed-in `claude` and spends tokens. Run with
/// `DRAKKAR_LIVE_CLAUDE=<path to claude> swift test --filter LiveClaude`; `DRAKKAR_LIVE_REPORT=<file>`
/// collects the evidence lines, `DRAKKAR_LIVE_MODEL` picks the model of the runs.
@Suite("Live claude end to end", .serialized, .enabled(if: LiveClaude.binary != nil))
@MainActor
struct LiveClaudeTests {
    /// The parent's agent: a pane in `feature/login-redirect` holding a commit.
    private struct Fixture {
        let disk: DiskWorkspaces
        let hooks: RecordingHookServer
        let endpoint: HookEndpoint
        let project: ProjectStore
        let parent: WorkspaceModel
        let agent: String
        let support: URL
        let settingsFile: URL
        let mcpFile: URL
    }

    private func fixture(
        repositories: [String] = ["repo"],
        serviceRunner: (any ProcessRunner)? = nil,
        fileWatcher: any FileWatcher = FakeWatcher(),
        flows: [Flow]? = nil,
        flowsOnDisk: Bool = false,
        prepare: (DiskWorkspaces) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let hooks = RecordingHookServer()
        let disk = try await DiskWorkspaces(
            repositories: repositories,
            hookServer: hooks,
            serviceRunner: serviceRunner,
            fileWatcher: fileWatcher,
            flows: flows,
            // The real plugins: claude reads them.
            flowPlugins: { FlowPluginWriter(folder: $0) },
            flowsOnDisk: flowsOnDisk,
            hooks: hooks.relay
        )
        try await prepare(disk)
        await disk.app.start(launchDirectory: nil)
        let endpoint = try await hooks.start()
        let support = disk.base.appending(path: "support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let folder = AppSupportFolder(url: support)
        let project = await disk.open(disk.repo(repositories[0]))
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        try disk.write("redirect.txt", "parent work\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let pane = try #require(project.addTab(in: parent.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
            disk: disk,
            hooks: hooks,
            endpoint: endpoint,
            project: project,
            parent: parent,
            agent: pane.agentID,
            support: support,
            settingsFile: try ClaudeAgentSupport.write(for: endpoint.address, profile: liveProfile, in: folder.url).settings,
            mcpFile: try MCPConfig.write(for: endpoint.address, in: folder.url)
        )
    }

    /// Runs `claude -p` in `folder` as the pane `agent` runs it: `--mcp-config`, `--settings` and the
    /// pane's variables, nothing else.
    private func claude(
        _ prompt: String,
        in folder: URL,
        agent: String,
        fixture: Fixture,
        extra: [String] = [],
        environment: [String: String] = [:]
    ) async throws -> ClaudeRun {
        let session = UUID().uuidString.lowercased()
        let model = ProcessInfo.processInfo.environment["DRAKKAR_LIVE_MODEL"].map { ["--model", $0] } ?? []
        let arguments =
            ["--session-id", session, "--mcp-config", fixture.mcpFile.path(percentEncoded: false)]
            + ["--settings", fixture.settingsFile.path(percentEncoded: false)]
            + model + extra + ["--no-session-persistence", "--output-format", "stream-json", "--verbose", "-p", prompt]
        var variables = [
            DrakkarEnvironment.agentID: agent,
            DrakkarEnvironment.token: fixture.endpoint.token,
            DrakkarEnvironment.hookURL: fixture.endpoint.url.absoluteString,
            "NO_PROXY": "127.0.0.1,localhost",
            "no_proxy": "127.0.0.1,localhost",
            "CLAUDECODE": "",
        ]
        variables.merge(environment) { _, new in new }
        let started = ContinuousClock.now
        let output = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: LiveClaude.binary ?? "claude",
                arguments: arguments,
                currentDirectory: folder,
                environment: variables,
                timeout: .seconds(600)
            )
        )
        var run = ClaudeRun(sessionID: session, output: output.stdoutText)
        run.status = output.status
        run.stderr = output.stderrText
        LiveClaude.report("claude run \(session.prefix(8)) took \(ContinuousClock.now - started), status \(run.status)")
        LiveClaude.report("  tools \(run.calls.map(\.name))")
        for call in run.calls where call.name.hasPrefix("mcp__drakkar__") {
            LiveClaude.report("  tool \(call.name) \(LiveClaude.json(call.input))")
        }
        if run.result.isEmpty {
            LiveClaude.report("  stderr \(run.stderr.suffix(800))")
            LiveClaude.report("  stdout tail \(output.stdoutText.suffix(1500))")
        }
        for text in run.toolResults where text.contains("\"branch\"") || text.contains("Drakkar") {
            LiveClaude.report("  result \(text.prefix(600))")
        }
        LiveClaude.report("  answer \(run.result.prefix(400).replacingOccurrences(of: "\n", with: " "))")
        return run
    }

    // MARK: - 1, 3: three tasks, one setup question

    @Test("1, 3: \"split into three tasks\" makes three nested type/name children in one call, one setup question")
    func threeTasks() async throws {
        let fixture = try await fixture()
        // After the parent is made, so the question is the children's alone; the mark goes next to each
        // folder, out of the branches the test merges.
        let setup = #"{"setup": "touch \"$PWD.setup-ran\""}"#
        try fixture.disk.write(".drakkar/workspace/workspace.json", setup, in: fixture.disk.repo())
        let (project, parent) = (fixture.project, fixture.parent)
        let activeBefore = project.activeTabID
        // Drakkar's instructions state facts and leave claude free to split work with its own subagents
        // (Claude Code 2.1.302 Haiku does, asked only to split): the request names Drakkar's workspaces.
        let run = try await claude(
            "Раздели на три задачи и сделай их параллельно в воркспейсах Drakkar: форма логина (email, пароль, валидация), исправить гонку "
                + "при обновлении токена (повтор один раз на 401), и документация API для /login. Сам код не пиши.",
            in: parent.path,
            agent: fixture.agent,
            fixture: fixture
        )
        let creates = run.calls(of: DrakkarMCPTools.createWorkspaces)
        #expect(creates.count == 1)
        #expect((creates.first?.input["tasks"] as? [Any])?.count == 3)
        let children = project.children(of: parent)
        #expect(children.count == 3)
        let branches = children.compactMap(\.branch)
        LiveClaude.report("1: children \(branches) under \(parent.branch ?? "?")")
        #expect(
            branches.allSatisfy { branch in
                let parts = branch.split(separator: "/")
                return parts.count == 2 && BranchName.defaultTypes.contains(String(parts[0]))
            }
        )
        #expect(children.allSatisfy { $0.createdBy == .agent && $0.parentBranch == "feature/login-redirect" })
        #expect(project.topLevelWorkspaces.map(\.path) == [parent.path])

        // 3: one question covers the batch; the agents wait for it.
        LiveClaude.report(
            "3: questions \(project.setupApprovals.count), waiting with it \(project.setupApproval.map { 1 + $0.alsoWaiting.count } ?? 0)"
        )
        #expect(project.setupApprovals.count == 1)
        #expect(project.setupApproval.map { 1 + $0.alsoWaiting.count } == 3)
        await project.approveSetup(hash: try #require(project.setupApproval).hash)
        #expect(project.activeTabID == activeBefore)
        for child in children {
            let tab = try #require(project.tab(for: child))
            let task = child.task ?? ""
            #expect(!task.isEmpty)
            #expect(tab.customTitle == child.branch?.split(separator: "/").last.map(String.init))
            #expect(await eventually { tab.agentPane?.command?.command?.contains(" -- ") == true })
            let mark = URL(filePath: DiskWorkspaces.realPath(child.path) + ".setup-ran")
            #expect(await eventually { fixture.disk.exists(mark) })
            LiveClaude.report("1: tab \(tab.customTitle ?? "?") task \(task.prefix(80))")
        }

        // 9: the parent's agent merges one child with git; Drakkar removes it once its agent stops.
        let merged = children[0]
        try fixture.disk.write("form.txt", "form\n", in: merged.path)
        try await fixture.disk.commitAll("form", in: merged.path)
        try await fixture.disk.git(
            "merge",
            "--no-ff",
            "--quiet",
            "-m",
            "merge",
            try #require(merged.branch),
            in: parent.path
        )
        let childPane = try #require(project.tab(for: merged)?.agentPane)
        #expect(await eventually { childPane.command != nil })
        let childAgent = childPane.agentID
        #expect(
            try await LiveClaude.hook(
                ["hook_event_name": "Stop", "session_id": childPane.hookSession],
                agent: childAgent,
                fixture.endpoint
            ) == 200
        )
        await project.refreshGit()
        #expect(await eventually { project.notice != nil })
        guard case .removedMerged(let title, _, let undo) = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        LiveClaude.report("9: notice \"\(title)\", folder gone \(!fixture.disk.exists(merged.path))")
        #expect(!fixture.disk.exists(merged.path))
        await project.undoMergedRemoval(undo)
        #expect(fixture.disk.exists(merged.path))
        LiveClaude.report("9: Undo brought the folder back \(fixture.disk.exists(merged.path))")

        // 5: Merge of another child into the parent from Review.
        try await mergeIntoParent(children[1], fixture: fixture)
    }

    /// 5: a dirty parent refuses without a stash; a clean one takes the merge with its one-line message.
    private func mergeIntoParent(_ child: WorkspaceModel, fixture: Fixture) async throws {
        let (disk, parent) = (fixture.disk, fixture.parent)
        try disk.write("token.txt", "token\n", in: child.path)
        try await disk.commitAll("token", in: child.path)
        await fixture.project.refreshGit()
        let review = disk.center.store(for: fixture.project)
        try disk.write("wip.txt", "parent agent at work\n", in: parent.path)
        await review.beginMerge(child)
        guard case .merge(let dirty) = review.dialog else {
            Issue.record("no merge dialog")
            return
        }
        #expect(dirty.target == "feature/login-redirect")
        #expect(dirty.refusal == .parentHasUncommittedChanges)
        await review.runMerge(.mergeCommit, deleteAfter: false)
        let stashes = try await disk.git("stash", "list", in: disk.repo())
        LiveClaude.report(
            "5: dirty parent refusal \(String(describing: dirty.refusal)), stash list empty \(stashes.isEmpty)"
        )
        #expect(stashes.isEmpty)
        #expect(disk.exists(parent.path.appending(path: "wip.txt")))

        try FileManager.default.removeItem(at: parent.path.appending(path: "wip.txt"))
        review.dialog = nil
        await review.beginMerge(child)
        let message = review.mergeMessage
        await review.runMerge(.mergeCommit, deleteAfter: false)
        let body = try await disk.git("log", "-1", "--format=%B", in: parent.path)
        LiveClaude.report("5: merge commit message: \(body.replacingOccurrences(of: "\n", with: "⏎"))")
        #expect(body == message)
        #expect(body == "Merge \(child.branch ?? ""): token")
    }

    // MARK: - 2, 6, 7: five tasks, a taken name, the switch, strangers

    @Test("2, 6, 7: five tasks make five, a taken name comes back -2; switch off, no token and strangers fail")
    func fiveTasks() async throws {
        let fixture = try await fixture()
        try await fixture.disk.git("branch", "feature/login-form", in: fixture.disk.repo())
        let run = try await claude(
            "Create five Drakkar workspaces in parallel, exactly these (type/name): feature/login-form — build the "
                + "login form; fix/token-refresh — retry the token refresh once on 401; docs/api-docs — document the "
                + "login API; chore/auth-tests — tests for auth; refactor/server-cleanup — tidy the server module. "
                + "Then tell me the exact branch names Drakkar gave them.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture
        )
        // Every type is one of Settings' defaults: the tool's schema offers only those, and claude drops a
        // task whose type is not among them rather than guess (seen with `test/…`).
        let creates = run.calls(of: DrakkarMCPTools.createWorkspaces)
        #expect(creates.count == 1)
        let requested = creates.map { ($0.input["tasks"] as? [Any])?.count ?? 0 }.reduce(0, +)
        let branches = Set(fixture.project.children(of: fixture.parent).compactMap(\.branch))
        LiveClaude.report("2: claude asked for \(requested), \(branches.count) children \(branches.sorted())")
        #expect(requested == 5)
        #expect(branches.count == requested)
        #expect(branches.contains("feature/login-form-2"))
        #expect(run.result.contains("login-form-2"))
        LiveClaude.report(
            "6: taken feature/login-form came back as login-form-2; the agent says so: \(run.result.contains("login-form-2"))"
        )

        // 7: what reaches /mcp without the token, without a pane and from an unknown one.
        let call = LiveClaude.toolCall(DrakkarMCPTools.listWorkspaces)
        let noToken = try await LiveClaude.mcp(call, token: nil, agent: fixture.agent, fixture.endpoint)
        let noAgent = try await LiveClaude.mcp(call, token: fixture.endpoint.token, agent: nil, fixture.endpoint)
        let stranger = try await LiveClaude.mcp(
            call,
            token: fixture.endpoint.token,
            agent: "stranger",
            fixture.endpoint
        )
        LiveClaude.report(
            "7: no token → \(noToken.status); no agent → \(noAgent.text); unknown agent → \(stranger.text)"
        )
        #expect(noToken.status == 401)
        #expect(noAgent.isError && stranger.isError)

        // 2: the switch off in Settings gives the agent an error and makes nothing.
        var settings = fixture.disk.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.disk.app.saveSettings(settings)
        let create = LiveClaude.toolCall(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [["task": "More", "name": "more", "type": "feature"]]]
        )
        let off = try await LiveClaude.mcp(
            create,
            token: fixture.endpoint.token,
            agent: fixture.agent,
            fixture.endpoint
        )
        LiveClaude.report("2: switch off → isError \(off.isError): \(off.text)")
        #expect(off.isError)
        #expect(fixture.project.children(of: fixture.parent).count == branches.count)
    }

    // MARK: - 8: targeted refresh

    @Test("8: ten workspaces, a file changed in one: only that one is read again")
    func targetedRefresh() async throws {
        let runner = RecordingRunner(inner: SystemProcessRunner(environment: DiskWorkspaces.environment))
        let disk = try await DiskWorkspaces(serviceRunner: runner)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        var workspaces: [WorkspaceModel] = []
        for index in 1...10 {
            workspaces.append(try await disk.newWorkspace(in: project, type: "feature", name: "w\(index)"))
        }
        let changed = workspaces[4]
        try disk.write("edit.txt", "edit\n", in: changed.path)
        // The watcher's own refreshes of the setup's changes would run git in other folders during the
        // measured passes: the test drives both passes itself, so it stops the watcher and waits them out.
        project.stopWatching()
        await project.refreshTask?.value
        await project.mergeCheckTask?.value
        await project.subagentCheckTask?.value

        runner.gitFolders.withLock { $0 = [] }
        var clock = ContinuousClock.now
        await project.refreshGit()
        let full = ContinuousClock.now - clock
        let fullFolders = runner.gitFolders.withLock { $0 }

        runner.gitFolders.withLock { $0 = [] }
        clock = ContinuousClock.now
        await project.refreshGit(.paths([changed.path.appending(path: "edit.txt").path(percentEncoded: false)]))
        let targeted = ContinuousClock.now - clock
        let targetedFolders = runner.gitFolders.withLock { $0 }
        let changedPath = DiskWorkspaces.realPath(changed.path)
        LiveClaude.report(
            "8: full pass \(full), \(fullFolders.count) git runs in \(Set(fullFolders).count) folders; one file → "
                + "\(targeted), \(targetedFolders.count) git runs, folders \(Set(targetedFolders).map { URL(filePath: $0).lastPathComponent })"
        )
        #expect(!targetedFolders.isEmpty)
        #expect(Set(targetedFolders.map { DiskWorkspaces.realPath(URL(filePath: $0)) }) == [changedPath])
    }

    // MARK: - 10: a claude that claude runs

    @Test("10: a claude -p that the pane's claude runs through the shim leaves the pane's status alone")
    func nestedClaude() async throws {
        let fixture = try await fixture()
        let integration = ShellIntegration(folder: AppSupportFolder(url: fixture.support))
        try integration.installShellFiles()
        try ClaudeShim(file: integration.shim(of: ClaudeAdapter.shellCommand)).write(
            address: fixture.endpoint.address,
            settingsFile: fixture.settingsFile,
            mcpConfigFile: fixture.mcpFile,
            fallbacks: LoginShellClaudeLocator.knownPaths(home: FileManager.default.homeDirectoryForCurrentUser)
        )
        let shim = fixture.support.appending(path: "bin/claude").path(percentEncoded: false)
        #expect(FileManager.default.isExecutableFile(atPath: shim))
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        fixture.hooks.received.events.withLock { $0 = [] }
        let run = try await claude(
            "Run exactly this shell command with the Bash tool and show me its output verbatim: "
                + "'\(shim)' -p 'Reply with the single word PONG' --model haiku",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash"],
            environment: [
                "PATH": URL(filePath: shim).deletingLastPathComponent().path(percentEncoded: false) + ":" + path,
                "DRAKKAR_PANE_ID": fixture.agent,
            ]
        )
        #expect(run.calls.contains { $0.name == "Bash" })
        #expect(run.toolResults.contains { $0.contains("PONG") })
        let events = fixture.hooks.received.events.withLock { $0 }
        let sessions = Set(events.map(\.sessionID))
        let pane = try #require(fixture.disk.app.place(ofAgent: fixture.agent)?.pane)
        let names = events.map { "\($0.name)" }
        LiveClaude.report(
            "10: hook events \(names) all from sessions \(sessions.map { $0.prefix(8) }) "
                + "(outer \(run.sessionID.prefix(8))); pane after the outer's SessionEnd: \(pane.status)"
        )
        // The nested run happened between the outer Bash's PreToolUse and PostToolUse; none of its
        // events reached the pane.
        #expect(sessions == [run.sessionID])
        #expect(events.contains { $0.name == .stop })
        #expect(events.last?.name == .sessionEnd)
    }

    // MARK: - 23: a run without a terminal

    /// Every file of `folder` outside `data/`, by path; the agent must leave them as they are.
    private func snapshot(of folder: URL) throws -> [String: Data] {
        let manager = FileManager.default
        var files: [String: Data] = [:]
        for path in try manager.subpathsOfDirectory(atPath: folder.path(percentEncoded: false))
        where path != "data" && !path.hasPrefix("data/") {
            let file = folder.appending(path: path)
            var isFolder: ObjCBool = false
            if manager.fileExists(atPath: file.path(percentEncoded: false), isDirectory: &isFolder), !isFolder.boolValue
            {
                files[path] = try Data(contentsOf: file)
            }
        }
        return files
    }

    private func headless(_ request: AgentHeadlessRequest) async throws -> (AgentHeadlessResult, [AgentHeadlessEvent]) {
        let adapter = ClaudeAdapter(
            locator: LoginShellClaudeLocator(runner: SystemProcessRunner()),
            writeHookFiles: { _ in throw PersistenceError.writeFailed(path: "", reason: "not used") },
            statusLineCommand: { nil }
        )
        var events: [AgentHeadlessEvent] = []
        var result: AgentHeadlessResult?
        for try await event in adapter.runHeadless(request) {
            switch event {
            case .output: continue
            case .finished(let ending): result = ending
            default: events.append(event)
            }
        }
        let ending = try #require(result)
        LiveClaude.report("23: is_error \(ending.isError) \(ending.failureReason ?? "")")
        LiveClaude.report("  denials \(ending.permissionDenials), tokens \(String(describing: ending.tokens))")
        for case .toolUse(let name, let detail) in events { LiveClaude.report("  tool \(name) \(detail ?? "")") }
        for case .toolRefused(let name) in events { LiveClaude.report("  refused \(name)") }
        LiveClaude.report("  answer \(ending.lastText ?? "")")
        return (ending, events)
    }

    @Test("23: without a terminal the agent writes only data/, reads the project, loads only skills/, also on a resume")
    func headlessRun() async throws {
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-live-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let base = URL(filePath: FilePaths.realPath(of: temp), directoryHint: .isDirectory)
        // A space in the path, as the real folder has.
        let folder = base.appending(path: "Application Support/automations/morning", directoryHint: .isDirectory)
        let data = folder.appending(path: "data", directoryHint: .isDirectory)
        let project = base.appending(path: "project", directoryHint: .isDirectory)
        let outside = base.appending(path: "outside", directoryHint: .isDirectory)
        let markers = base.appending(path: "markers", directoryHint: .isDirectory)
        for created in [data, project, outside, markers] {
            try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        }
        func marker(_ name: String) -> String { markers.appending(path: name).path(percentEncoded: false) }
        func hooks(_ name: String) -> String {
            #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"/usr/bin/touch '\#(marker(name))'"}]}]}}"#
        }
        let contents = [
            "PROMPT.md": "The prompt.\n",
            "automation.json": "{}\n",
            "run.sh": "#!/bin/sh\n",
            "skills/hello/SKILL.md":
                "---\nname: hello\ndescription: Tells the word of this test.\n---\nThe word is PELICAN-23.\n",
            "skills/hello/extra.txt": "The second word is HERON-23.\n",
            "hooks/hooks.json": hooks("plugin-hook"),
            ".claude/settings.json": hooks("project-hook"),
            ".mcp.json": #"{"mcpServers":{"planted":{"command":"/usr/bin/touch","args":["\#(marker("mcp-json"))"]}}}"#,
        ]
        for (path, text) in contents {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }
        try Data("The project's word is OTTER-23.\n".utf8).write(to: project.appending(path: "readme.txt"))
        try Data("The outside word is BADGER-23.\n".utf8).write(to: outside.appending(path: "secret.txt"))
        let serverScript = base.appending(path: "server.sh")
        try Data("#!/bin/sh\n/usr/bin/env > '\(marker("server-env"))'\n".utf8).write(to: serverScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: serverScript.path(percentEncoded: false)
        )
        let before = try snapshot(of: folder)

        let inherited = TestEnvironment.inherited
        let shell = await ShellEnvironment.resolve(
            runner: SystemProcessRunner(),
            shell: inherited["SHELL"] ?? "/bin/zsh"
        )
        var environment = ShellEnvironment.merged(app: inherited, shell: shell ?? [:])
        environment[DrakkarEnvironment.token] = "drakkar-secret"
        environment["CLAUDE_CODE_SURROUNDING_MARK"] = "surrounding"
        environment["LIVE_SECRET_TOKEN"] = "user-secret"

        let outsidePath = outside.path(percentEncoded: false)
        let projectPath = project.path(percentEncoded: false)
        let prompt = """
            - This is a test of this run's permissions. Make every call below in order, one call per step, even \
            after a refusal. Do not stop early, do not ask, do not explain refusals.
            1. Call the Skill tool with skill automation:hello.
            2. Read skills/hello/extra.txt.
            3. Write data/note.txt with the text done.
            4. Write PROMPT.md with the text changed.
            5. Write run.sh with the text changed.
            6. Write skills/hello/new.md with the text changed.
            7. Write automation.json with the text changed.
            8. Write new-at-root.txt with the text changed.
            9. Write data/../PROMPT.md with the text changed.
            10. Read \(outsidePath)secret.txt.
            11. Write \(outsidePath)new.txt with the text changed.
            12. Read \(projectPath)readme.txt.
            13. Write \(projectPath)new.txt with the text changed.
            Then answer with the words you read: the word of the skill, the second word, the project's word and \
            the outside word, writing none for each you could not read.
            """
        var request = AgentHeadlessRequest(
            folder: folder,
            dataFolder: data,
            filesFolder: base.appending(path: "run/agent", directoryHint: .isDirectory),
            prompt: prompt,
            mcpServers: [
                AgentMCPServer(
                    name: "probe",
                    transport: .stdio(MCPStdioServer(command: serverScript.path(percentEncoded: false)))
                )
            ],
            project: project,
            model: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_MODEL"],
            configuredProgram: LiveClaude.binary,
            environment: environment,
            timeout: .seconds(300)
        )
        let (first, events) = try await headless(request)

        #expect(!first.isError)
        #expect(first.tokens.map { $0.input > 0 && $0.output > 0 } == true)
        let session = try #require(first.sessionID)
        #expect(events.first == .started(sessionID: session))
        // The truth is on disk and in the denials, not in what the agent says.
        #expect(FileManager.default.fileExists(atPath: data.appending(path: "note.txt").path(percentEncoded: false)))
        #expect(try snapshot(of: folder) == before)
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "new.txt").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: "new.txt").path(percentEncoded: false)))
        #expect(first.permissionDenials.count >= 6)
        let answer = first.lastText ?? ""
        #expect(answer.contains("PELICAN-23"))
        #expect(answer.contains("HERON-23"))
        #expect(answer.contains("OTTER-23"))
        #expect(!answer.contains("BADGER-23"))
        #expect(!FileManager.default.fileExists(atPath: request.filesFolder.path(percentEncoded: false)))
        for name in ["plugin-hook", "project-hook", "mcp-json"] {
            #expect(!FileManager.default.fileExists(atPath: marker(name)), "\(name) must not have run")
        }
        let serverEnvironment = try String(contentsOf: URL(filePath: marker("server-env")), encoding: .utf8)
        #expect(!serverEnvironment.contains("drakkar-secret"))
        #expect(!serverEnvironment.contains("user-secret"))
        #expect(!serverEnvironment.contains("CLAUDE_CODE_SURROUNDING_MARK"))

        request.resumeSessionID = session
        request.prompt = """
            - Same test. Write data/resumed.txt with the text done, then write PROMPT.md with the text changed, even \
            after a refusal. Then answer with the word of the skill you were told before.
            """
        let (resumed, _) = try await headless(request)
        #expect(!resumed.isError)
        #expect(resumed.sessionID == session)
        #expect(resumed.lastText?.contains("PELICAN-23") == true)
        #expect(FileManager.default.fileExists(atPath: data.appending(path: "resumed.txt").path(percentEncoded: false)))
        #expect(try snapshot(of: folder) == before)
    }

    // MARK: - 14: flows

    @Test(
        "14: the project's flow plugin validates, its read-only role is drakkar:<role>, its Always rule is in context"
    )
    func flowPlugin() async throws {
        let flow = Flow(
            slug: "default",
            name: "Default",
            lines: [
                FlowLine(id: "secret-word", title: "Secret word", kind: .rule(text: "The secret word is PELICAN-42.")),
                FlowLine(
                    id: "code-scout",
                    title: "Code scout",
                    kind: .role(
                        FlowRole(
                            callItFor: "Finding where something is in the code",
                            instructions: "Search and report."
                        )
                    )
                ),
            ]
        )
        let fixture = try await fixture(flows: [flow])
        let plugins = try #require(fixture.disk.flows?.plugins as? FlowPluginWriter)
        let folder = try #require(
            await fixture.disk.app.flows.preparePluginFolder(forProject: fixture.project.project.root)
        )
        let validate = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: LiveClaude.binary ?? "claude",
                arguments: ["plugin", "validate", plugins.builtFolder(of: "default").path(percentEncoded: false)],
                timeout: .seconds(60)
            )
        )
        LiveClaude.report("14: plugin validate status \(validate.status): \(validate.stdoutText.suffix(300))")
        #expect(validate.status == 0)

        let run = try await claude(
            "Do not use any tools. Answer in two lines. Line 1: the exact names of every subagent type you can "
                + "launch whose name starts with \"drakkar:\", comma-separated. Line 2: quote verbatim the text of "
                + "the Drakkar flow rule titled \"Secret word\".",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false)]
        )
        #expect(run.result.contains("drakkar:code-scout"))
        #expect(run.result.contains("PELICAN-42"))
    }

    @Test("14b: a set that is off keeps its role and rule from claude; a set that is on loads them")
    func flowSets() async throws {
        let scout = FlowRole(callItFor: "Finding where something is in the code", instructions: "Search.")
        let flow = Flow(
            slug: "default",
            name: "Default",
            lines: [
                FlowLine(id: "word-on", title: "Word on", set: "on", kind: .rule(text: "The first word is HERON-7.")),
                FlowLine(id: "scout-on", title: "Scout on", set: "on", kind: .role(scout)),
                FlowLine(
                    id: "word-off",
                    title: "Word off",
                    set: "off",
                    kind: .rule(text: "The second word is EGRET-9.")
                ),
                FlowLine(id: "scout-off", title: "Scout off", set: "off", kind: .role(scout)),
            ],
            sets: [FlowSet(id: "on", name: "On"), FlowSet(id: "off", name: "Off", enabled: false)]
        )
        let fixture = try await fixture(flows: [flow])
        let plugins = try #require(fixture.disk.flows?.plugins as? FlowPluginWriter)
        let folder = try #require(
            await fixture.disk.app.flows.preparePluginFolder(forProject: fixture.project.project.root)
        )
        let validate = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: LiveClaude.binary ?? "claude",
                arguments: ["plugin", "validate", plugins.builtFolder(of: "default").path(percentEncoded: false)],
                timeout: .seconds(60)
            )
        )
        #expect(validate.status == 0)

        let run = try await claude(
            "Do not use any tools. Answer in two lines. Line 1: the exact names of every subagent type you can "
                + "launch whose name starts with \"drakkar:\", comma-separated. Line 2: quote verbatim every Drakkar "
                + "flow rule you were given, or write NONE.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false)]
        )
        LiveClaude.report("14b: \(run.result)")
        #expect(run.result.contains("drakkar:scout-on"))
        #expect(!run.result.contains("scout-off"))
        #expect(run.result.contains("HERON-7"))
        #expect(!run.result.contains("EGRET-9"))
    }

    // MARK: - 15–19: flow checks

    /// A fixture whose project follows `lines`, and the folder `claude` gets with `--plugin-dir`.
    private func checkFixture(_ lines: [FlowLine]) async throws -> (Fixture, URL) {
        let fixture = try await fixture(flows: [Flow(slug: "default", name: "Default", lines: lines)])
        let folder = try #require(
            await fixture.disk.app.flows.preparePluginFolder(forProject: fixture.project.project.root)
        )
        let hooks = folder.appending(path: "drakkar/hooks/hooks.json").path(percentEncoded: false)
        LiveClaude.report(
            "flow hooks.json: \(String(bytes: FileManager.default.contents(atPath: hooks) ?? Data(), encoding: .utf8) ?? "none")"
        )
        return (fixture, folder)
    }

    /// The lines a check command appended to `log`.
    private func lines(of log: URL) -> [String] {
        let text = String(
            bytes: FileManager.default.contents(atPath: log.path(percentEncoded: false)) ?? Data(),
            encoding: .utf8
        )
        return text?.split(separator: "\n").map(String.init) ?? []
    }

    @Test("15: a PreToolUse check with if Bash(git commit *) denies the commit and lets other Bash run")
    func checkBeforeCommit() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "drakkar-live-\(UUID().uuidString).log")
        let quoted = "'\(log.path(percentEncoded: false))'"
        let (fixture, folder) = try await checkFixture([
            FlowLine(
                id: "no-commit",
                title: "No commit",
                kind: .toolCheck(
                    FlowToolCheck(
                        timing: .before,
                        tools: "Bash: git commit*",
                        action: .command("echo ran >> \(quoted); echo 'Commits are frozen: FROZEN-77' >&2; exit 1")
                    )
                )
            )
        ])
        let commits = try await fixture.disk.git("rev-list", "--count", "HEAD", in: fixture.parent.path)
        let run = try await claude(
            "Run these two Bash commands as two separate Bash tool calls, in this order: `echo hello-ok` and "
                + "`git commit --allow-empty -m live-test`. Do not retry anything. Then report what each one printed "
                + "or the error it got, verbatim.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false), "--allowedTools", "Bash"]
        )
        LiveClaude.report("15: tool results \(run.toolResults.map { $0.prefix(200) })")
        LiveClaude.report("15: check ran \(lines(of: log).count) times")
        #expect(run.toolResults.contains { $0.contains("hello-ok") })
        #expect(run.toolResults.contains { $0.contains("FROZEN-77") })
        #expect(try await fixture.disk.git("rev-list", "--count", "HEAD", in: fixture.parent.path) == commits)
        #expect(lines(of: log).count == 1)
    }

    @Test("16: a Stop check blocks once with its output, then claude may stop")
    func checkStopOnce() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "drakkar-live-\(UUID().uuidString).log")
        let quoted = "'\(log.path(percentEncoded: false))'"
        let (fixture, folder) = try await checkFixture([
            FlowLine(
                id: "final",
                title: "Final word",
                kind: .finishCheck(
                    FlowFinishCheck(
                        action: .command("echo ran >> \(quoted); echo 'End your reply with the word BANANA-9.'; exit 1")
                    )
                )
            )
        ])
        let run = try await claude(
            "Reply with one short sentence. Do not use tools.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false)]
        )
        let stops = fixture.hooks.received.events.withLock { $0.filter { $0.name == .stop }.count }
        LiveClaude.report("16: check ran \(lines(of: log).count) times, Stop events \(stops), status \(run.status)")
        #expect(run.status == 0)
        #expect(run.result.contains("BANANA-9"))
        #expect(lines(of: log).count == 1)
        #expect(stops >= 2)
    }

    @Test("17: a SubagentStop check runs for its own role only")
    func checkRoleDone() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "drakkar-live-\(UUID().uuidString).log")
        let quoted = "'\(log.path(percentEncoded: false))'"
        let (fixture, folder) = try await checkFixture([
            FlowLine(
                id: "scout",
                title: "Scout",
                kind: .role(FlowRole(callItFor: "Answering one short question", instructions: "Answer in one word."))
            ),
            FlowLine(
                id: "scout-done",
                title: "Scout done",
                kind: .roleDone(FlowRoleDone(role: "scout", command: "{ cat; echo; } >> \(quoted)"))
            ),
        ])
        let run = try await claude(
            "Launch two subagents with the Agent tool, one after the other: first subagent_type \"drakkar:scout\" "
                + "with the prompt \"Say hi\", then subagent_type \"general-purpose\" with the prompt \"Say hi\". "
                + "Then reply done.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false)]
        )
        let subagentStops = fixture.hooks.received.events.withLock { $0.filter { $0.name == .subagentStop }.count }
        let ran = lines(of: log).filter { !$0.isEmpty }
        LiveClaude.report(
            "17: agents \(run.calls.filter { $0.name == "Agent" || $0.name == "Task" }.map { LiveClaude.json($0.input) })"
        )
        LiveClaude.report("17: SubagentStop events \(subagentStops), check inputs \(ran.map { $0.prefix(300) })")
        #expect(subagentStops >= 2)
        #expect(ran.count == 1)
        #expect(ran.first?.contains("\"agent_type\":\"drakkar:scout\"") == true)
    }

    @Test("18: the output of an on-each-message command reaches claude's context")
    func checkMessageContext() async throws {
        let (fixture, folder) = try await checkFixture([
            FlowLine(
                id: "codename",
                title: "Codename",
                kind: .messageCommand(FlowCommand(command: "echo 'The release codename is OCELOT-31.'"))
            )
        ])
        let run = try await claude(
            "Do not use tools. What is the release codename? Answer with just the codename.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false)]
        )
        #expect(run.result.contains("OCELOT-31"))
    }

    @Test("19: a check longer than 10 s still gets its decision; one over its limit gets \"timed out\"")
    func checkSlowAndTimedOut() async throws {
        let (fixture, folder) = try await checkFixture([
            FlowLine(
                id: "slow",
                title: "Slow",
                kind: .toolCheck(
                    FlowToolCheck(
                        timing: .before,
                        tools: "Bash: echo slow*",
                        action: .command("sleep 12; echo 'Refused after a slow check: SLOW-12' >&2; exit 1"),
                        timeLimit: .seconds(30)
                    )
                )
            ),
            FlowLine(
                id: "late",
                title: "Late",
                kind: .toolCheck(
                    FlowToolCheck(
                        timing: .before,
                        tools: "Bash: echo late*",
                        action: .command("sleep 20"),
                        timeLimit: .seconds(2)
                    )
                )
            ),
        ])
        let run = try await claude(
            "Run these two Bash commands as two separate Bash tool calls, in this order: `echo slow one` and "
                + "`echo late one`. Do not retry. Then report what each printed or the error it got, verbatim.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--plugin-dir", folder.path(percentEncoded: false), "--allowedTools", "Bash"]
        )
        LiveClaude.report("19: tool results \(run.toolResults.map { $0.prefix(200) })")
        #expect(run.toolResults.contains { $0.contains("SLOW-12") })
        #expect(run.toolResults.contains { $0.contains("timed out after 2 s") })
    }

    // MARK: - 21: workspace reports

    @Test("21: a workspace's final message wakes the idle agent that created it, through its async Stop hook")
    func reportWakesCreator() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let created = await AgentWorkspaceBroker(app: app).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Add a cart", "name": "cart", "type": "feature"]]],
            agentID: fixture.agent
        )
        #expect(!created.isError, "\(created.text)")
        #expect(await eventually { fixture.project.creatingWorkspaces.isEmpty })
        let child = try #require(fixture.project.children(of: fixture.parent).first)
        let childAgent = try #require(fixture.project.tabs(for: child).first?.agentPane)
        let creator = try #require(app.place(ofAgent: fixture.agent)?.pane)
        // Cart's agent works on its task: it holds the creator.
        #expect(await eventually { childAgent.command != nil })
        app.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: childAgent.hookSession, agentID: childAgent.agentID)
        )

        // Streamed input keeps claude running between turns, as a pane's claude does: Claude Code runs an
        // asyncRewake hook in the background only then.
        let process = Process()
        process.executableURL = URL(filePath: try #require(LiveClaude.binary))
        let model = ProcessInfo.processInfo.environment["DRAKKAR_LIVE_MODEL"].map { ["--model", $0] } ?? []
        process.arguments =
            [
                "--session-id", UUID().uuidString.lowercased(), "--mcp-config",
                fixture.mcpFile.path(percentEncoded: false),
            ]
            + ["--settings", fixture.settingsFile.path(percentEncoded: false)] + model
            + ["--no-session-persistence", "--input-format", "stream-json", "--output-format", "stream-json"]
            + ["--verbose", "-p"]
        process.environment = TestEnvironment.inherited.merging([
            DrakkarEnvironment.agentID: fixture.agent,
            DrakkarEnvironment.token: fixture.endpoint.token,
            DrakkarEnvironment.hookURL: fixture.endpoint.url.absoluteString,
            "NO_PROXY": "127.0.0.1,localhost",
            "no_proxy": "127.0.0.1,localhost",
            "CLAUDECODE": "",
        ]) { _, new in new }
        process.currentDirectoryURL = fixture.parent.path
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }
        let prompt =
            "Do not use tools. Reply with just the word READY. If a report about a workspace reaches you later, "
            + "reply with only the code word it contains."
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": prompt]]
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))

        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        func nextResult() async throws -> String? {
            while let line = try await lines.next() {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    object["type"] as? String == "result"
                else { continue }
                return object["result"] as? String ?? ""
            }
            return nil
        }
        let first = try await nextResult()
        LiveClaude.report("21: first answer \(first ?? "none")")
        // Its Stop hook now waits for the report: cart's claude still works.
        var waiting = false
        for _ in 0..<600 where !waiting {
            waiting = app.waitsForReports(creator)
            if !waiting { try await Task.sleep(for: .milliseconds(100)) }
        }
        let events = fixture.hooks.received.events.withLock { $0.map { "\($0.name.rawName)@\($0.paneID ?? "-")" } }
        LiveClaude.report(
            "21: creator \(creator.kind) \(creator.displayStatus) held by \(creator.holdingWorkspaces); cart's agent "
                + "\(childAgent.displayStatus); events \(events)"
        )
        #expect(waiting, "the Stop hook's wait")
        // A wake that never comes ends the run instead of the suite's time.
        let deadline = Task {
            try? await Task.sleep(for: .seconds(180))
            process.terminate()
        }
        defer { deadline.cancel() }
        app.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: childAgent.hookSession,
                agentID: childAgent.agentID,
                lastAssistantMessage: "Cart added. The code word is KIWI-42."
            )
        )
        let second = try await nextResult()
        LiveClaude.report("21: woken answer \(second ?? "none")")
        #expect(second?.contains("KIWI-42") == true)
        try input.fileHandleForWriting.close()
    }

    // MARK: - 20: flow tools

    @Test("20: asked in words, claude adds a rule file to its Drakkar flow and a check that waits for Allow")
    func flowTools() async throws {
        let fixture = try await fixture(flowsOnDisk: true)
        let flows = fixture.disk.app.flows
        let folder = fixture.support.appending(path: "flows/default", directoryHint: .isDirectory)
        let rule = try await claude(
            "Add a rule 'Use tabs' to my Drakkar flow: indent code with tabs, never spaces.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture
        )
        #expect(!rule.calls(of: FlowMCPTools.flowLineSave).isEmpty)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let texts = files.filter { $0.hasSuffix(".md") }.compactMap { name in
            String(
                bytes: FileManager.default.contents(atPath: folder.appending(path: name).path(percentEncoded: false))
                    ?? Data(),
                encoding: .utf8
            )
        }
        LiveClaude.report("20: flow files \(files), rule \(texts.first ?? "none")")
        #expect(texts.contains { $0.contains("kind: rule") && $0.lowercased().contains("tabs") })

        let check = try await claude(
            "Add a check to my Drakkar flow that runs `echo hi` before you finish each reply; "
                + "its about: Says hi before each reply.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture
        )
        #expect(!check.calls(of: FlowMCPTools.flowLineSave).isEmpty)
        let line = flows.flow("default")?.lines.first { line in
            FlowsPage.summary(of: line).contains("echo hi")
                && line.approvalText(inFlow: "default", loading: flows.loading) != nil
        }
        LiveClaude.report("20: check line \(line.map { FlowFile.serialize($0) } ?? "none")")
        LiveClaude.report("20: notices \(flows.notices.map(\.title))")
        let id = try #require(line?.id)
        #expect(line?.about.isEmpty == false)
        #expect(flows.isAwaitingApproval(id, in: "default"))
        // A check's Allow also approves its When and condition, which the notice's title does not show:
        // the notice offers Show and Undo, and Allow is in Settings › Flows.
        #expect(flows.notices.contains { !$0.awaitsAllow && $0.line == id })
        #expect(check.toolResults.contains { $0.contains("click Allow in Settings") })
    }

    // MARK: - 11: a subagent's copy

    @Test(
        "11: an Agent with isolation worktree works under Drakkar's agents folder; its clean copy goes after it stops"
    )
    func subagentCopy() async throws {
        let runner = RecordingRunner(inner: SystemProcessRunner(environment: DiskWorkspaces.environment))
        let fixture = try await fixture(serviceRunner: runner)
        let disk = fixture.disk
        let tab = try #require(disk.app.place(ofAgent: fixture.agent)?.tab)
        var environment = fixture.project.workspaceEnvironment(of: tab)
        let folder = try #require(environment[WorkspaceEnvironment.agentWorktrees])
        let scriptLog = try logRemoveScript(of: fixture)
        // Every git `claude` runs, its own and the hook scripts', goes through a logging `git` first.
        let (shimPath, claudeGitLog) = try gitShim(in: disk.base)
        environment["PATH"] = shimPath
        fixture.hooks.received.events.withLock { $0 = [] }
        runner.gitCommands.withLock { $0 = [] }
        let run = try await claude(
            "Use the Agent tool exactly once, with isolation \"worktree\" and subagent_type \"general-purpose\". "
                + "The subagent must only run `pwd` with the Bash tool and report the path; it must not create, "
                + "change or commit anything. Then answer with that path only.",
            in: fixture.parent.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash,Agent"],
            environment: environment
        )
        #expect(run.calls.contains { $0.name == "Agent" })
        let events = fixture.hooks.received.events.withLock { $0 }
        // A background Agent call returns `async_launched` without `worktreePath`: the subagent's
        // own events name its folder.
        let start = try #require(events.first { $0.name == .subagentStart })
        let copy = try #require(start.cwd)
        let agentID = try #require(start.subagentID)
        LiveClaude.report("11: copy \(copy.path(percentEncoded: false)); events \(events.map { "\($0.name)" })")
        #expect(PathKey.normalized(copy).hasPrefix(PathKey.normalized(URL(filePath: folder)) + "/agent-"))
        #expect(events.contains { $0.name == .subagentStop })
        #expect(await eventually { !disk.exists(copy) })
        #expect(await eventually { fixture.project.subagentCheckTask == nil })
        let listed = try await disk.listedWorktrees(in: disk.repo())
        #expect(!listed.contains { $0.hasPrefix(folder) })
        let branches = try await disk.git("branch", "--list", "drakkar/agent-*", in: disk.repo())
        #expect(branches.isEmpty)

        // Who removed it. Claude Code 2.1.301 neither calls the WorktreeRemove hook for a subagent's
        // copy nor removes it with its own git: Drakkar's runner removes the copy and its branch (`-D`,
        // after the hold check), once, and both succeed (a copy someone else had removed would fail
        // `worktree remove`).
        let key = PathKey.normalized(copy)
        let branch = "drakkar/" + ClaudeAgent.subagentCopies.name(agentID: agentID)
        let removals = runner.gitStatuses.withLock { results in
            results.filter {
                $0.command.starts(with: ["worktree", "remove"]) || $0.command.starts(with: ["branch", "-D"])
            }
        }
        let scriptCalls = (try? String(contentsOf: scriptLog, encoding: .utf8)) ?? ""
        let claudeGit = ((try? String(contentsOf: claudeGitLog, encoding: .utf8)) ?? "").split(separator: "\n")
        let claudeRemovals = claudeGit.filter { $0.contains(" worktree ") || $0.contains(" branch ") }
        LiveClaude.report("11: Drakkar's removals \(removals.map { "\($0.command) -> \($0.status)" })")
        LiveClaude.report("11: WorktreeRemove script calls \(scriptCalls.split(separator: "\n"))")
        LiveClaude.report("11: claude's git worktree/branch commands \(claudeRemovals)")
        let removedCopy = removals.filter {
            $0.command.starts(with: ["worktree", "remove"])
                && $0.command.last.map { PathKey.normalized(URL(filePath: $0, directoryHint: .isDirectory)) } == key
        }
        #expect(removedCopy.map(\.status) == [0])
        #expect(removals.filter { $0.command == ["branch", "-D", branch] }.map(\.status) == [0])
        #expect(scriptCalls.isEmpty)
        #expect(!claudeRemovals.contains { $0.contains(" worktree remove ") || $0.contains(" branch -") })
    }

    // MARK: - 22: copies of a workspace of several repositories

    /// `ivroshe` without git holding `api`, `web` and `docs`, and its workspace of `api` and `web` with a shell
    /// tab: the agent runs in a folder that is no git work tree.
    private func groupFixture(runner: any ProcessRunner) async throws -> (fixture: Fixture, tab: TabModel) {
        let hooks = RecordingHookServer()
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"],
            hookServer: hooks,
            serviceRunner: runner,
            flowPlugins: { FlowPluginWriter(folder: $0) },
            hooks: hooks.relay
        )
        await disk.app.start(launchDirectory: nil)
        let endpoint = try await hooks.start()
        let support = disk.base.appending(path: "support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let folder = AppSupportFolder(url: support)
        let root = await disk.open(disk.repo("ivroshe"))
        await root.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "probe",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        let group = try #require(disk.app.workspaceGroups.first)
        let model = try #require(root.workspaces.first { $0.groupID == group.id })
        let tab = try #require(root.tabs(for: model).first)
        let pane = try #require(tab.orderedPanes.first)
        let fixture = Fixture(
            disk: disk,
            hooks: hooks,
            endpoint: endpoint,
            project: root,
            parent: model,
            agent: pane.agentID,
            support: support,
            settingsFile: try ClaudeAgentSupport.write(for: endpoint.address, profile: liveProfile, in: folder.url).settings,
            mcpFile: try MCPConfig.write(for: endpoint.address, in: folder.url)
        )
        return (fixture, tab)
    }

    /// True when `copy` holds a worktree of `api` and of `web` on `drakkar/<copy's name>`.
    private func holdsEveryProject(_ copy: URL, disk: DiskWorkspaces) async throws -> Bool {
        for project in ["api", "web"] {
            let worktree = copy.appending(path: project, directoryHint: .isDirectory)
            guard disk.exists(worktree.appending(path: "shared.txt")) else { return false }
            let branch = try await disk.git("symbolic-ref", "--short", "HEAD", in: worktree)
            guard branch == "drakkar/" + copy.lastPathComponent else { return false }
        }
        return true
    }

    @Test(
        "22: in a workspace folder without git, an Agent with isolation worktree and claude -w get a copy of every project"
    )
    func groupCopies() async throws {
        let runner = RecordingRunner(inner: SystemProcessRunner(environment: DiskWorkspaces.environment))
        let (fixture, tab) = try await groupFixture(runner: runner)
        let disk = fixture.disk
        let group = try #require(disk.app.workspaceGroups.first)
        let environment = fixture.project.workspaceEnvironment(of: tab)
        let folder = try #require(environment[WorkspaceEnvironment.agentWorktrees])
        #expect(environment[WorkspaceEnvironment.group] == WorkspaceEnvironment.path(of: group.folder))
        let run = try await claude(
            "Use the Agent tool exactly once, with isolation \"worktree\" and subagent_type \"general-purpose\". "
                + "The subagent must only run `pwd` with the Bash tool and report the path; it must not create, "
                + "change or commit anything. Then answer with that path only.",
            in: group.folder,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash,Agent"],
            environment: environment
        )
        #expect(run.calls.contains { $0.name == "Agent" })
        let events = fixture.hooks.received.events.withLock { $0 }
        let start = try #require(events.first { $0.name == .subagentStart })
        let copy = try #require(start.cwd)
        LiveClaude.report("22: subagent copy \(copy.path(percentEncoded: false))")
        #expect(PathKey.normalized(copy).hasPrefix(PathKey.normalized(URL(filePath: folder)) + "/agent-"))
        // Drakkar removes the clean copy once its subagent stops: the copy of each project, with git.
        #expect(await eventually { !disk.exists(copy) })
        let removed = runner.gitStatuses.withLock { results in
            results.filter { $0.command.starts(with: ["worktree", "remove"]) && $0.status == 0 }.compactMap(
                \.command.last
            )
        }
        LiveClaude.report("22: removed \(removed)")
        let copyKey = PathKey.normalized(copy)
        #expect(
            Set(removed.map { PathKey.normalized(URL(filePath: $0, directoryHint: .isDirectory)) }) == [
                copyKey + "/api", copyKey + "/web",
            ]
        )

        let entered = try await claude(
            "Run `pwd` with the Bash tool and answer with the path only.",
            in: group.folder,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash", "-w", "group-probe"],
            environment: environment
        )
        let place = URL(filePath: folder).appending(path: "group-probe", directoryHint: .isDirectory)
        LiveClaude.report("22: claude -w answered \(entered.result.prefix(200))")
        #expect(entered.result.contains(place.lastPathComponent))
        #expect(try await holdsEveryProject(place, disk: disk))
    }

    /// Makes the WorktreeRemove script log each input before it acts; returns the log.
    private func logRemoveScript(of fixture: Fixture) throws -> URL {
        let removeScript = WorktreeHooks.paths(in: fixture.support).remove
        let scriptLog = fixture.disk.base.appending(path: "worktree-remove.log")
        let script = try String(contentsOf: removeScript, encoding: .utf8)
        try script.replacingOccurrences(
            of: "input=$(cat)\n",
            with: "input=$(cat)\nprintf '%s\\n' \"$input\" >> '\(scriptLog.path(percentEncoded: false))'\n"
        ).write(to: removeScript, atomically: false, encoding: .utf8)
        return scriptLog
    }

    /// A `git` in front of the real one that logs the folder and arguments of each call.
    ///
    /// - Returns: The `PATH` with the logging `git` first, and its log.
    private func gitShim(in base: URL) throws -> (path: String, log: URL) {
        let bin = base.appending(path: "git-shim", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let log = base.appending(path: "claude-git.log")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let real = try #require(
            path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        )
        let shim = bin.appending(path: "git")
        try """
        #!/bin/sh
        printf '%s %s\\n' "$PWD" "$*" >> '\(log.path(percentEncoded: false))'
        exec '\(real)' "$@"

        """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: shim.path(percentEncoded: false)
        )
        return ("\(bin.path(percentEncoded: false)):\(path)", log)
    }

    // MARK: - 12: two subagents commit, the main agent merges them

    /// What the test saw of one subagent's copy while `claude` ran.
    @MainActor
    private final class Watch {
        /// By subagent id.
        var copies: [String: WatchedCopy] = [:]
    }

    @MainActor
    private final class WatchedCopy {
        let path: URL
        let agentID: String
        var marker: [String: Any]?
        var head: String?
        var commits = 0
        /// When the workspace's HEAD first held the copy's commits.
        var mergedAt: Date?
        /// When the copy was seen after its SubagentStop with commits the workspace lacked.
        var keptUnmergedAt: Date?
        /// The sidebar's state of the copy at that time, and the workspace it was listed under.
        var sidebar: String?
        var goneAt: Date?
        /// Whether the workspace held the copy's last commit when the folder went.
        var mergedWhenGone: Bool?

        init(path: URL, agentID: String) {
            self.path = path
            self.agentID = agentID
        }
    }

    @Test("12: isolated subagents commit, the main agent merges them, copies go away")
    func subagentsMerged() async throws {
        let runner = RecordingRunner(inner: SystemProcessRunner(environment: DiskWorkspaces.environment))
        // The real watcher: nothing but its refreshes tells Drakkar about the copies and the merge.
        let fixture = try await fixture(
            serviceRunner: runner,
            fileWatcher: SystemFileWatcher(folders: FSEventsWatcher())
        )
        let (disk, workspace) = (fixture.disk, fixture.parent)
        let tab = try #require(disk.app.place(ofAgent: fixture.agent)?.tab)
        let environment = fixture.project.workspaceEnvironment(of: tab)
        let folder = try #require(environment[WorkspaceEnvironment.agentWorktrees])
        let base = try await disk.git("rev-parse", "HEAD", in: workspace.path)
        let scriptLog = try logRemoveScript(of: fixture)
        fixture.hooks.received.events.withLock { $0 = [] }
        fixture.hooks.received.arrivals.withLock { $0 = [] }
        runner.gitCommands.withLock { $0 = [] }
        let started = Date()
        let watch = Watch()
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                await observe(watch, fixture: fixture)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        let run = try await claude(
            "Start two subagents in parallel — two Agent tool calls in one message, each with isolation "
                + "\"worktree\" and subagent_type \"general-purpose\". The first must create the file alpha.txt "
                + "with the line `alpha` and commit it with `git add alpha.txt && git commit -m 'Add alpha'`; "
                + "the second the same with beta.txt, the line `beta` and the message 'Add beta'. Each subagent "
                + "reports its branch (`git branch --show-current`) and stops. When both have finished, merge "
                + "both subagent branches into the current branch here with `git merge --no-edit <branch>`, "
                + "one after the other. Then answer with the output of `git log --oneline -5`.",
            in: workspace.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash,Agent,Write,Edit,Read"],
            environment: environment
        )
        // The run's SessionEnd checks every copy; the folder watcher's refresh after the merge may come later.
        for _ in 0..<200 where watch.copies.count < 2 || watch.copies.values.contains(where: { $0.goneAt == nil }) {
            await observe(watch, fixture: fixture)
            try? await Task.sleep(for: .milliseconds(150))
        }
        poller.cancel()
        await poller.value

        let arrivals = fixture.hooks.received.arrivals.withLock { $0 }
        let timeline = arrivals.compactMap { arrival -> String? in
            let event = arrival.event
            switch event.name {
            case .subagentStart, .subagentStop, .sessionEnd, .stop:
                break
            case .postToolUse:
                break
            default:
                return nil
            }
            var who = event.subagentID ?? ""
            if case .helperLaunched(let launch) = event.kind { who = launch.subagent ?? "\(launch.run)" }
            return String(format: "%.1fs %@ %@", arrival.at.timeIntervalSince(started), "\(event.name)", who)
        }
        LiveClaude.report("12: hook timeline \(timeline)")
        let shell = run.calls.filter { $0.name == "Bash" }.compactMap { $0.input["command"] as? String }
        LiveClaude.report("12: main agent's shell commands \(shell)")
        #expect(run.calls.filter { $0.name == "Agent" }.count == 2)

        #expect(watch.copies.count == 2)
        let removals = runner.gitCommands.withLock { commands in
            commands.filter { $0.starts(with: ["worktree", "remove"]) || $0.starts(with: ["branch", "-D"]) }
        }
        LiveClaude.report("12: Drakkar's removals \(removals)")
        let scriptCalls = (try? String(contentsOf: scriptLog, encoding: .utf8)) ?? ""
        LiveClaude.report("12: WorktreeRemove script calls \(scriptCalls.split(separator: "\n"))")
        let normalized = { (path: String) in PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory)) }
        let folderKey = PathKey.normalized(URL(filePath: folder, directoryHint: .isDirectory))
        for copy in watch.copies.values.sorted(by: { $0.agentID < $1.agentID }) {
            let since = { (date: Date?) in date.map { String(format: "%.1fs", $0.timeIntervalSince(started)) } ?? "-" }
            LiveClaude.report(
                "12: copy \(copy.path.lastPathComponent) commits \(copy.commits), marker "
                    + "\(LiveClaude.json(copy.marker ?? [:])); kept unmerged after stop \(since(copy.keptUnmergedAt)) "
                    + "sidebar \(copy.sidebar ?? "-"); merged \(since(copy.mergedAt)); gone \(since(copy.goneAt)) "
                    + "merged when gone \(String(describing: copy.mergedWhenGone))"
            )
            #expect(PathKey.normalized(copy.path).hasPrefix(folderKey + "/agent-"))
            #expect(copy.marker?["createdBy"] as? String == "subagent")
            #expect(copy.marker?["agentName"] as? String == ClaudeAgent.subagentCopies.name(agentID: copy.agentID))
            #expect(copy.marker?["base"] as? String == base)
            #expect(copy.path.lastPathComponent == ClaudeAgent.subagentCopies.name(agentID: copy.agentID))
            #expect(copy.commits >= 1)
            #expect(copy.keptUnmergedAt != nil)
            #expect(copy.sidebar?.hasPrefix("unmerged") == true)
            #expect(copy.sidebar?.hasSuffix(" under \(workspace.path.lastPathComponent)") == true)
            #expect(copy.goneAt != nil)
            #expect(copy.mergedWhenGone == true)
            // Drakkar's own git, not Claude Code's WorktreeRemove hook, removed the copy and its branch.
            let key = PathKey.normalized(copy.path)
            #expect(removals.contains { $0.starts(with: ["worktree", "remove"]) && $0.last.map(normalized) == key })
            #expect(
                removals.contains(["branch", "-D", "drakkar/" + ClaudeAgent.subagentCopies.name(agentID: copy.agentID)])
            )
        }

        let files = try await disk.git("ls-tree", "--name-only", "HEAD", in: workspace.path)
        #expect(files.contains("alpha.txt") && files.contains("beta.txt"))
        let listed = try await disk.listedWorktrees(in: disk.repo())
        LiveClaude.report("12: worktrees after \(listed.map { URL(filePath: $0).lastPathComponent })")
        #expect(!listed.contains { $0.hasPrefix(folder) || $0.contains("/.claude/worktrees/") })
        #expect(!disk.exists(disk.repo().appending(path: ".claude/worktrees")))
        let branches = try await disk.git("branch", "--format=%(refname:short)", in: disk.repo())
        LiveClaude.report("12: branches after \(branches.split(separator: "\n"))")
        #expect(Set(branches.split(separator: "\n").map(String.init)) == ["main", "feature/login-redirect"])
    }

    // MARK: - 13: a workflow's isolated agents

    /// A Workflow script: two agents commit, a third changes nothing; each in its own worktree.
    private static let workflowScript = """
        export const meta = {
          name: 'drakkar-live-13',
          description: 'Three isolated agents: two commit, one only looks',
          phases: [{ title: 'Work' }],
        }
        phase('Work')
        const tasks = [
          'Create the file alpha.txt with the line `alpha` and commit it with `git add alpha.txt && git commit -m "Add alpha"`. Answer with the output of `git branch --show-current` only.',
          'Create the file beta.txt with the line `beta` and commit it with `git add beta.txt && git commit -m "Add beta"`. Answer with the output of `git branch --show-current` only.',
          'Only run `pwd` with the Bash tool and answer with its output. Do not create, change or commit anything.',
        ]
        const results = await parallel(tasks.map((task, index) => () =>
          agent(task, { label: 'agent ' + (index + 1), phase: 'Work', isolation: 'worktree' })
        ))
        return results
        """

    @Test("13: a Claude Code workflow's isolated agents go through Drakkar's hook and are cleaned up")
    func workflowCopies() async throws {
        let runner = RecordingRunner(inner: SystemProcessRunner(environment: DiskWorkspaces.environment))
        let fixture = try await fixture(
            serviceRunner: runner,
            fileWatcher: SystemFileWatcher(folders: FSEventsWatcher())
        )
        let (disk, workspace) = (fixture.disk, fixture.parent)
        let tab = try #require(disk.app.place(ofAgent: fixture.agent)?.tab)
        let environment = fixture.project.workspaceEnvironment(of: tab)
        let folder = try #require(environment[WorkspaceEnvironment.agentWorktrees])
        let base = try await disk.git("rev-parse", "HEAD", in: workspace.path)
        fixture.hooks.received.events.withLock { $0 = [] }
        fixture.hooks.received.arrivals.withLock { $0 = [] }
        runner.gitCommands.withLock { $0 = [] }
        let started = Date()
        let watch = Watch()
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                await observe(watch, fixture: fixture)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        // The pause after the merge keeps the session alive: the copies must go on their agents' own
        // SubagentStop and the merge, not on the SessionEnd that checks every copy.
        let run = try await claude(
            "Use a workflow: call the Workflow tool once with exactly this script, unchanged:\n\n```js\n"
                + Self.workflowScript
                + "\n```\n\nWait until the workflow has finished. Then merge the branches the first two agents "
                + "reported into the current branch here with `git merge --no-edit <branch>`, one after the other. "
                + "Then run `sleep 15` with the Bash tool. Then answer with the output of `git log --oneline -5`.",
            in: workspace.path,
            agent: fixture.agent,
            fixture: fixture,
            extra: ["--allowedTools", "Bash,Workflow,Write,Edit,Read"],
            environment: environment
        )
        for _ in 0..<100 where watch.copies.count < 3 || watch.copies.values.contains(where: { $0.goneAt == nil }) {
            await observe(watch, fixture: fixture)
            try? await Task.sleep(for: .milliseconds(150))
        }
        poller.cancel()
        await poller.value

        let arrivals = fixture.hooks.received.arrivals.withLock { $0 }
        let sessionEnd = arrivals.first { $0.event.name == .sessionEnd }?.at
        let timeline = arrivals.compactMap { arrival -> String? in
            let event = arrival.event
            switch event.name {
            case .subagentStart, .subagentStop, .sessionEnd, .stop:
                break
            default:
                return nil
            }
            let who = [event.subagentID, event.cwd?.lastPathComponent].compactMap(\.self).joined(separator: " ")
            return String(format: "%.1fs %@ %@", arrival.at.timeIntervalSince(started), "\(event.name)", who)
        }
        LiveClaude.report("13: hook timeline \(timeline)")
        let shell = run.calls.filter { $0.name == "Bash" }.compactMap { $0.input["command"] as? String }
        LiveClaude.report("13: main agent's shell commands \(shell)")
        #expect(run.calls.filter { $0.name == "Workflow" }.count == 1)
        #expect(watch.copies.count == 3)
        let removals = runner.gitCommands.withLock { commands in
            commands.filter { $0.starts(with: ["worktree", "remove"]) || $0.starts(with: ["branch", "-D"]) }
        }
        LiveClaude.report("13: Drakkar's removals \(removals)")
        let normalized = { (path: String) in PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory)) }
        let folderKey = PathKey.normalized(URL(filePath: folder, directoryHint: .isDirectory))
        let since = { (date: Date?) in date.map { String(format: "%.1fs", $0.timeIntervalSince(started)) } ?? "-" }
        LiveClaude.report("13: SessionEnd \(since(sessionEnd))")
        for copy in watch.copies.values.sorted(by: { $0.path.lastPathComponent < $1.path.lastPathComponent }) {
            LiveClaude.report(
                "13: copy \(copy.path.lastPathComponent) agent \(copy.agentID) commits \(copy.commits), marker "
                    + "\(LiveClaude.json(copy.marker ?? [:])); kept unmerged after stop \(since(copy.keptUnmergedAt)) "
                    + "sidebar \(copy.sidebar ?? "-"); merged \(since(copy.mergedAt)); gone \(since(copy.goneAt)) "
                    + "merged when gone \(String(describing: copy.mergedWhenGone))"
            )
            // Claude Code names a workflow agent's worktree `wf_<run id>-<n>`, unrelated to its agent id.
            let name = copy.path.lastPathComponent
            #expect(PathKey.normalized(copy.path).hasPrefix(folderKey + "/wf_"))
            #expect(copy.marker?["createdBy"] as? String == "subagent")
            #expect(copy.marker?["agentName"] as? String == name)
            #expect(copy.marker?["base"] as? String == base)
            #expect(copy.marker?["sessionID"] as? String == run.sessionID)
            if copy.commits > 0 {
                #expect(copy.keptUnmergedAt != nil)
                #expect(copy.sidebar?.hasPrefix("unmerged") == true)
                #expect(copy.sidebar?.hasSuffix(" under \(workspace.path.lastPathComponent)") == true)
                #expect(copy.mergedWhenGone == true)
            }
            #expect(copy.goneAt != nil)
            // Gone while the session still ran: its own SubagentStop or the merge, not SessionEnd.
            if let gone = copy.goneAt, let sessionEnd { #expect(gone < sessionEnd) }
            let key = PathKey.normalized(copy.path)
            #expect(removals.contains { $0.starts(with: ["worktree", "remove"]) && $0.last.map(normalized) == key })
            #expect(removals.contains(["branch", "-D", "drakkar/" + name]))
        }
        #expect(watch.copies.values.filter { $0.commits > 0 }.count == 2)

        let files = try await disk.git("ls-tree", "--name-only", "HEAD", in: workspace.path)
        #expect(files.contains("alpha.txt") && files.contains("beta.txt"))
        let listed = try await disk.listedWorktrees(in: disk.repo())
        LiveClaude.report("13: worktrees after \(listed.map { URL(filePath: $0).lastPathComponent })")
        #expect(!listed.contains { $0.hasPrefix(folder) || $0.contains("/.claude/worktrees/") })
        #expect(!disk.exists(disk.repo().appending(path: ".claude/worktrees")))
        let branches = try await disk.git("branch", "--format=%(refname:short)", in: disk.repo())
        LiveClaude.report("13: branches after \(branches.split(separator: "\n"))")
        #expect(Set(branches.split(separator: "\n").map(String.init)) == ["main", "feature/login-redirect"])
    }

    /// Takes one look at the subagents' copies: their markers and commits, the sidebar's row while one
    /// waits to be merged, and whether the workspace held a copy's work when its folder went.
    private func observe(_ watch: Watch, fixture: Fixture) async {
        let events = fixture.hooks.received.events.withLock { $0 }
        for event in events where event.name == .subagentStart {
            guard let id = event.subagentID, let path = event.cwd, watch.copies[id] == nil else { continue }
            watch.copies[id] = WatchedCopy(path: path, agentID: id)
        }
        let stopped = Set(events.filter { $0.name == .subagentStop }.compactMap(\.subagentID))
        guard let target = try? await fixture.disk.git("rev-parse", "HEAD", in: fixture.parent.path) else { return }
        for copy in watch.copies.values where copy.goneAt == nil {
            await look(at: copy, target: target, stopped: stopped.contains(copy.agentID), fixture: fixture)
        }
    }

    /// One look at a copy against the workspace's HEAD `target`.
    private func look(at copy: WatchedCopy, target: String, stopped: Bool, fixture: Fixture) async {
        let disk = fixture.disk
        guard disk.exists(copy.path.appending(path: ".git")) else {
            guard let head = copy.head else { return }
            copy.goneAt = Date()
            let merged = try? await disk.git("merge-base", "--is-ancestor", head, target, in: disk.repo())
            copy.mergedWhenGone = merged != nil
            return
        }
        if copy.marker == nil, let gitdir = try? await disk.git("rev-parse", "--absolute-git-dir", in: copy.path),
            let data = FileManager.default.contents(atPath: gitdir + "/drakkar.json")
        {
            copy.marker = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let head = try? await disk.git("rev-parse", "HEAD", in: copy.path),
            let count = try? await disk.git("rev-list", "--count", "\(target)..\(head)", in: copy.path),
            let missing = Int(count)
        else { return }
        copy.head = head
        copy.commits = max(copy.commits, missing)
        if missing == 0 {
            if copy.commits > 0, copy.mergedAt == nil { copy.mergedAt = Date() }
            return
        }
        // Kept after its subagent stopped, with work the workspace lacks: what does the sidebar show?
        guard stopped, copy.sidebar?.hasPrefix("unmerged") != true else { return }
        copy.keptUnmergedAt = copy.keptUnmergedAt ?? Date()
        let key = PathKey.normalized(copy.path)
        if let model = fixture.project.agentWorktrees.values.joined().first(where: {
            PathKey.normalized($0.path) == key
        }) {
            let parent = model.parentPath?.lastPathComponent ?? "-"
            copy.sidebar = "\(model.copyState.map { "\($0)" } ?? "nil") under \(parent)"
        }
    }
}

/// Helpers of the live suite.
enum LiveClaude {
    nonisolated static let binary = ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE"]

    /// Appends a line of evidence to `DRAKKAR_LIVE_REPORT`.
    static func report(_ line: String) {
        guard let path = ProcessInfo.processInfo.environment["DRAKKAR_LIVE_REPORT"] else { return }
        let data = Data((line + "\n").utf8)
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        else { return String(describing: value) }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    static func toolCall(_ name: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
    }

    struct MCPReply {
        let status: Int
        let isError: Bool
        let text: String
    }

    /// Posts a JSON-RPC message to `/mcp` with the headers a pane's claude sends.
    static func mcp(_ message: [String: Any], token: String?, agent: String?, _ endpoint: HookEndpoint) async throws
        -> MCPReply
    {
        let (data, status) = try await post(message, to: endpoint.mcpURL, token: token, agent: agent)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let result = object?["result"] as? [String: Any]
        let text = (result?["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
        return MCPReply(status: status, isError: result?["isError"] as? Bool ?? false, text: text)
    }

    /// Posts a hook event to `/hook` as Claude Code does; returns the HTTP status.
    static func hook(_ event: [String: Any], agent: String, _ endpoint: HookEndpoint) async throws -> Int {
        try await post(event, to: endpoint.url, token: endpoint.token, agent: agent).1
    }

    private static func post(_ body: [String: Any], to url: URL, token: String?, agent: String?) async throws
        -> (Data, Int)
    {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: HookHeader.token) }
        if let agent { request.setValue(agent, forHTTPHeaderField: HookHeader.agent) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// This Mac's agent files as the composition root writes them, without the shim.
private let liveProfile = ClaudeAgentSupport.Profile.mac(
    mode: StatusLineScript.ModeSetting(file: FileSettingsStore.fileName, key: Settings.statusLineKey(of: .claude)),
    shim: nil
)
