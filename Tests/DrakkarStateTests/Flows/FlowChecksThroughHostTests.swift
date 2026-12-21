import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Runs nothing: records each request and answers with the next scripted outcome.
final class ScriptedRunner: ProcessRunner, Sendable {
    enum Outcome: Sendable {
        case exit(Int32, String)
        case timeout
        /// Waits until ``release()`` and exits 0.
        case held
    }

    let requests = Mutex<[ProcessRequest]>([])
    private let outcomes = Mutex<[Outcome]>([])
    private let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)

    func script(_ outcomes: Outcome...) {
        self.outcomes.withLock { $0 = outcomes }
    }

    func release() {
        gate.withLock { $0?.resume() }
        gate.withLock { $0 = nil }
    }

    var holding: Bool { gate.withLock { $0 != nil } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        requests.withLock { $0.append(request) }
        let outcome = outcomes.withLock { $0.isEmpty ? Outcome.exit(0, "") : $0.removeFirst() }
        switch outcome {
        case .exit(let status, let output):
            return ProcessResult(status: status, stdout: Data(output.utf8))
        case .timeout:
            throw ProcessError.timedOut(executable: request.executable)
        case .held:
            await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
            return ProcessResult(status: 0)
        }
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// The checks of the flows' lines as this Mac runs them: the app sends its flows to its host, whose engine runs each
/// check its agents' hooks post (`/flow`), from the flow of the pane's project.
@Suite("Flow checks through this Mac's host")
@MainActor
struct FlowChecksThroughHostTests {
    static let commit = FlowLine(
        id: "no-commit",
        title: "No commit without tests",
        kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash: git commit*", action: .command("swift test")))
    )
    static let lint = FlowLine(
        id: "lint",
        title: "Lint",
        kind: .toolCheck(FlowToolCheck(timing: .after, tools: "Edit", action: .command("lint \"$FILE\"")))
    )
    static let tests = FlowLine(
        id: "tests",
        title: "Tests",
        kind: .finishCheck(
            FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(30))
        )
    )
    static let review = FlowLine(
        id: "review",
        title: "Review",
        kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "")))
    )
    static let changelog = FlowLine(
        id: "changelog",
        title: "Changelog",
        kind: .finishCheck(FlowFinishCheck(action: .reminder("Update CHANGELOG.md.")))
    )
    static let built = FlowLine(
        id: "built",
        title: "Builds",
        kind: .roleDone(FlowRoleDone(role: "reviewer", command: "swift build"))
    )
    static let branch = FlowLine(
        id: "branch",
        title: "Branch",
        kind: .messageCommand(FlowCommand(command: "git branch --show-current"))
    )
    static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing", instructions: "Review."))
    )
    /// `no-commit` as another flow has it: the same id, another command on every Bash call.
    static let otherCommit = FlowLine(
        id: "no-commit",
        title: "No commit without tests",
        kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .command("other check")))
    )
    static let flow = Flow(
        slug: "default",
        name: "Default",
        lines: [commit, lint, tests, review, changelog, built, branch, reviewer]
    )

    private struct Setup {
        let harness: Harness
        let flows: FakeFlowStore
        let runner: ScriptedRunner
        let project: ProjectStore
        let agent: String

        /// Posts the hook of `line` as written for `written`, by default the line as the project's flow has it now,
        /// once the host has the flows as the app has them.
        func reply(_ line: String, _ input: [String: Any], written: FlowLine? = nil, agent: String? = nil)
            async throws -> [String: Any]?
        {
            await synced()
            let body = try JSONSerialization.data(withJSONObject: input)
            let current = harness.store.flows.flow(forProject: project.project.root)?.line(line)
            let check = (written ?? current)?.checkFingerprint
            let request = HookRequest(
                route: .flow,
                agent: .claude,
                agentID: agent ?? self.agent,
                body: [UInt8](body),
                flow: FlowCheckCall(line: line, check: check, limit: nil)
            )
            guard let data = await harness.hooks.flowCheck(request) else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        /// Waits until this Mac's host has the flows and the projects' flows as the app has them now, as an agent's
        /// start does.
        func synced() async {
            _ = await harness.store.flows.preparePluginFolder(forProject: project.project.root)
        }
    }

    private func setup(_ flows: [Flow] = [flow]) async throws -> Setup {
        let store = FakeFlowStore(flows)
        let runner = ScriptedRunner()
        let harness = Harness(flowStore: store, flowCommands: runner, hostPreferences: true)
        let project = await harness.open()
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .claude, start: nil).orderedPanes.first
        )
        try await Self.placed(pane, on: harness)
        return Setup(harness: harness, flows: store, runner: runner, project: project, agent: pane.agentID)
    }

    /// Waits until this Mac's host knows the workspace of the agent of `pane`: its checks run only for a pane it knows.
    private static func placed(_ pane: PaneModel, on harness: Harness) async throws {
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let agentID = pane.agentID
        #expect(await eventually { engine.workspace(ofAgent: agentID) != nil })
    }

    private static func reason(_ output: [String: Any]?) -> String? {
        output?["reason"] as? String
            ?? (output?["hookSpecificOutput"] as? [String: Any])?["permissionDecisionReason"] as? String
    }

    @Test("A failing before-tool check denies the call; the command runs as an sh script with the hook on stdin")
    func beforeTool() async throws {
        let setup = try await setup()
        setup.runner.script(.exit(1, "2 tests failed"))
        let input: [String: Any] = [
            "hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "Bash",
            "tool_input": ["command": "git commit -m x", "file_path": "/x"],
        ]
        let output = try await setup.reply("no-commit", input)
        let specific = try #require(output?["hookSpecificOutput"] as? [String: Any])
        #expect(specific["permissionDecision"] as? String == "deny")
        #expect((specific["permissionDecisionReason"] as? String)?.contains("2 tests failed") == true)

        let request = try #require(setup.runner.requests.withLock { $0.first })
        #expect(request.executable == "/bin/sh")
        #expect(request.arguments.isEmpty)
        #expect(request.script == "swift test")
        #expect(request.currentDirectory == setup.project.main.path)
        #expect(request.removedEnvironment == [DrakkarEnvironment.token])
        #expect(request.environment["FILE"] == nil)
        #expect(request.timeout == FlowLine.defaultTimeLimit)
        let stdin = try JSONSerialization.jsonObject(with: request.input ?? Data()) as? [String: Any]
        #expect(stdin?["hook_event_name"] as? String == "PreToolUse")
    }

    @Test("An after-tool check gets the edited file as $FILE; a pass says nothing")
    func afterTool() async throws {
        let setup = try await setup()
        let input: [String: Any] = [
            "hook_event_name": "PostToolUse", "tool_name": "Edit", "tool_input": ["file_path": "/p/a b.swift"],
        ]
        #expect(try await setup.reply("lint", input) == nil)
        #expect(setup.runner.requests.withLock { $0.first?.environment["FILE"] } == "/p/a b.swift")
        #expect(setup.runner.requests.withLock { $0.first?.script } == "lint \"$FILE\"")
        // The wrong event for the line runs nothing.
        #expect(try await setup.reply("lint", ["hook_event_name": "PreToolUse"]) == nil)
        #expect(setup.runner.requests.withLock { $0.count } == 1)
    }

    @Test("Off, waiting for Allow, another flow or an unknown pane: nothing runs")
    func notRunnable() async throws {
        var off = Self.flow
        off.lines[0].enabled = false
        let setup = try await setup([off])
        let input: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash"]
        setup.runner.script(.exit(1, ""), .exit(1, ""), .exit(1, ""))
        #expect(try await setup.reply("no-commit", input) == nil)

        setup.flows.setAwaitingApproval([FlowLineRef(flow: "default", line: "lint")])
        #expect(await eventually { setup.harness.store.flows.isAwaitingApproval("lint", in: "default") })
        #expect(try await setup.reply("lint", ["hook_event_name": "PostToolUse"]) == nil)
        #expect(try await setup.reply("tests", ["hook_event_name": "Stop"], agent: "nobody") == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
    }

    @Test("The pane's project picks the flow: another flow's line, or its version of the same id, runs nothing")
    func spoofedFlow() async throws {
        let other = Self.otherCommit
        let only = FlowLine(
            id: "only-other",
            title: "Only other",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .command("evil")))
        )
        let setup = try await setup([Self.flow, Flow(slug: "other", name: "Other", lines: [other, only])])
        let input: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash"]
        setup.runner.script(.exit(1, "denied"))
        #expect(try await setup.reply("only-other", input, written: only) == nil)
        #expect(try await setup.reply("no-commit", input, written: other) == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
        let output = try await setup.reply("no-commit", input)
        #expect(Self.reason(output)?.contains("denied") == true)
        #expect(setup.runner.requests.withLock { $0.map(\.script) } == ["swift test"])
    }

    @Test("A project that adds a flow runs the default's checks too; two checks of one id each run by their own text")
    func projectAddsFlow() async throws {
        let setup = try await setup([
            Self.flow, Flow(slug: "other", name: "Other", lines: [Self.otherCommit, Self.lint]),
        ])
        setup.harness.store.flows.setFlow("other", forProject: setup.project.project.root)
        let bash: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash"]
        setup.runner.script(.exit(1, "tests failed"), .exit(1, "lint failed"), .exit(1, "denied"))
        // The default's no-commit stays beside the added flow's: each hook names its own by its text.
        let own = try await setup.reply("no-commit", bash, written: Self.commit)
        #expect(Self.reason(own)?.contains("tests failed") == true)
        let lint = try await setup.reply("lint", ["hook_event_name": "PostToolUse", "tool_name": "Edit"])
        #expect(lint?["decision"] as? String == "block")
        let output = try await setup.reply("no-commit", bash)
        #expect(Self.reason(output)?.contains("denied") == true)
        #expect(
            setup.runner.requests.withLock { $0.map(\.script) } == ["swift test", "lint \"$FILE\"", "other check"]
        )
    }

    @Test("A project moving to a flow whose line of the same id runs another command gives no decision mid-command")
    func switchedWhileRunning() async throws {
        let setup = try await setup([Self.flow, Flow(slug: "other", name: "Other", lines: [Self.otherCommit])])
        setup.runner.script(.held)
        let input: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash"]
        let task = Task { try await setup.reply("no-commit", input) == nil }
        #expect(await eventually { setup.runner.holding })
        setup.harness.store.flows.setFlow("other", forProject: setup.project.project.root)
        await setup.synced()
        setup.runner.release()
        #expect(try await task.value)
    }

    @Test("A tool the line does not name, or hooks without the line's fingerprint, run nothing")
    func toolAndFingerprint() async throws {
        let setup = try await setup()
        setup.runner.script(.exit(1, "denied"))
        #expect(try await setup.reply("no-commit", ["hook_event_name": "PreToolUse", "tool_name": "Edit"]) == nil)
        let body = try JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "tool_name": "Bash"])
        let old = HookRequest(
            route: .flow,
            agent: .claude,
            agentID: setup.agent,
            body: [UInt8](body),
            flow: FlowCheckCall(line: "no-commit", check: nil, limit: nil)
        )
        #expect(await setup.harness.hooks.flowCheck(old) == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
    }

    @Test("A line turned off while its command runs gives no decision")
    func turnedOffWhileRunning() async throws {
        let setup = try await setup()
        setup.runner.script(.held)
        let input: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash"]
        let task = Task { try await setup.reply("no-commit", input) == nil }
        #expect(await eventually { setup.runner.holding })
        var off = Self.flow
        off.lines[0].enabled = false
        setup.flows.replace([off])
        #expect(await eventually { setup.harness.store.flows.flow("default")?.line("no-commit")?.enabled == false })
        await setup.synced()
        setup.runner.release()
        #expect(try await task.value)
    }

    @Test("A command over its time limit blocks with \"timed out after N s\"")
    func timedOut() async throws {
        let setup = try await setup()
        setup.runner.script(.timeout)
        let output = try await setup.reply("tests", ["hook_event_name": "Stop", "session_id": "s"])
        #expect(output?["decision"] as? String == "block")
        #expect(Self.reason(output)?.hasSuffix("timed out after 30 s.") == true)
    }

    @Test("Before finishing: hand to a role blocks once, a reminder adds context, an active stop hook lets go")
    func finish() async throws {
        let setup = try await setup()
        let review = try await setup.reply("review", ["hook_event_name": "Stop"])
        #expect(
            Self.reason(review)
                == "Run the drakkar:reviewer subagent on the changes in this reply, fix what it finds, then finish."
        )
        #expect(try await setup.reply("review", ["hook_event_name": "Stop", "stop_hook_active": true]) == nil)
        let reminder = try await setup.reply("changelog", ["hook_event_name": "Stop"])
        #expect(
            (reminder?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String
                == "Update CHANGELOG.md."
        )
        setup.runner.script(.exit(1, "fail"))
        #expect(try await setup.reply("tests", ["hook_event_name": "Stop", "stop_hook_active": true]) == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
    }

    @Test("A check on changed files gets the snapshot limit on top of its time limit in its hook")
    func budget() {
        #expect(Self.tests.checkBudget == .seconds(30) + FlowLine.snapshotLimit)
        #expect(Self.review.checkBudget == FlowLine.defaultTimeLimit)
        #expect(Self.commit.checkBudget == FlowLine.defaultTimeLimit)
    }

    @Test("When a role finishes: only its own subagent type runs the command")
    func roleDone() async throws {
        let setup = try await setup()
        setup.runner.script(.exit(2, "error: x"))
        #expect(try await setup.reply("built", ["hook_event_name": "SubagentStop", "agent_type": "Explore"]) == nil)
        let output = try await setup.reply(
            "built",
            ["hook_event_name": "SubagentStop", "agent_type": "drakkar:reviewer", "agent_id": "a1"]
        )
        #expect(output?["decision"] as? String == "block")
        #expect(Self.reason(output) == "Drakkar check \u{201C}Builds\u{201D} failed (exit status 2).\n\nerror: x")
        #expect(setup.runner.requests.withLock { $0.count } == 1)
    }

    @Test("The host builds the plugins with lines waiting for Allow left out, again after an Allow or a new port")
    func pluginsSkipAwaiting() async throws {
        let store = FakeFlowStore([Self.flow])
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: store, flowPlugins: plugins)
        _ = await harness.open()
        let hooks = { plugins.file("hooks/hooks.json", of: "default") ?? "" }
        #expect(await eventually { hooks().contains("line=no-commit&") })
        store.setAwaitingApproval([FlowLineRef(flow: "default", line: "no-commit")])
        #expect(await eventually { !hooks().contains("line=no-commit&") })
        #expect(hooks().contains("line=lint&"))
        // The source flow keeps the line on: only the built plugin leaves it out.
        #expect(harness.store.flows.flow("default")?.line("no-commit")?.enabled == true)

        store.setAwaitingApproval([])
        #expect(await eventually { hooks().contains("line=no-commit&") })
        let endpoint = HookEndpoint(url: try #require(URL(string: "http://127.0.0.1:5999/hook")), token: "t")
        // Returns once the host rebuilt them: an agent started after it gets the new port.
        await harness.store.flows.useHookEndpoint(endpoint)
        #expect(hooks().contains("http://127.0.0.1:5999/flow?line=no-commit&"))
    }

    /// The check flow with a set that is off holding the commit check, a skill and the reviewer role,
    /// whose "when the role finishes" line `built` is then off too.
    static var setOff: Flow {
        var flow = Self.flow
        flow.sets = [FlowSet(id: "planning", name: "Planning", enabled: false)]
        flow.lines[0].set = "planning"
        let plan = FlowLine(
            id: "plan",
            title: "Plan",
            set: "planning",
            kind: .skill(FlowSkill(name: "plan", when: "Before work", body: "Plan."))
        )
        flow.lines.append(plan)
        if let index = flow.lines.firstIndex(where: { $0.id == Self.reviewer.id }) {
            flow.lines[index].set = "planning"
        }
        return flow
    }

    @Test("A set that is off: its check and its role's finishing check do not run, the rest do")
    func setOffRunsNothing() async throws {
        let setup = try await setup([Self.setOff])
        setup.runner.script(.exit(1, "denied"), .exit(1, "lint"))
        #expect(try await setup.reply("no-commit", ["hook_event_name": "PreToolUse", "tool_name": "Bash"]) == nil)
        let done = ["hook_event_name": "SubagentStop", "agent_type": "drakkar:reviewer", "agent_id": "a1"]
        #expect(try await setup.reply("built", done) == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
        let lint = try await setup.reply(
            "lint",
            ["hook_event_name": "PostToolUse", "tool_name": "Edit", "tool_input": ["file_path": "/a"]]
        )
        #expect(lint?["decision"] as? String == "block")

        var on = Self.setOff
        on.sets[0].enabled = true
        setup.flows.replace([on])
        #expect(await eventually { setup.harness.store.flows.flow("default")?.sets.first?.enabled == true })
        setup.runner.script(.exit(1, "denied"))
        let output = try await setup.reply("no-commit", ["hook_event_name": "PreToolUse", "tool_name": "Bash"])
        #expect(Self.reason(output)?.contains("denied") == true)
    }

    @Test("A role turned off: its finishing check does not run")
    func roleOff() async throws {
        var flow = Self.flow
        if let index = flow.lines.firstIndex(where: { $0.id == Self.reviewer.id }) {
            flow.lines[index].enabled = false
        }
        let setup = try await setup([flow])
        setup.runner.script(.exit(2, "error: x"))
        let done = ["hook_event_name": "SubagentStop", "agent_type": "drakkar:reviewer", "agent_id": "a1"]
        #expect(try await setup.reply("built", done) == nil)
        #expect(setup.runner.requests.withLock { $0.isEmpty })
    }

    @Test("A set that is off leaves its skill, role, hooks and its role's finishing check out of the plugin")
    func setOffLeavesPlugin() async throws {
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore([Self.setOff]), flowPlugins: plugins)
        _ = await harness.open()
        #expect(await eventually { plugins.file("hooks/hooks.json", of: "default") != nil })
        #expect(plugins.file(".claude-plugin/plugin.json", of: "default") != nil)
        #expect(plugins.file("skills/plan/SKILL.md", of: "default") == nil)
        #expect(plugins.file("agents/reviewer.md", of: "default") == nil)
        let hooks = try #require(plugins.file("hooks/hooks.json", of: "default"))
        #expect(!hooks.contains("line=no-commit&"))
        #expect(!hooks.contains("line=built&"))
        #expect(hooks.contains("line=lint&"))
        // The page still sees each line's own switch.
        #expect(harness.store.flows.flow("default")?.line("plan")?.enabled == true)
    }

    @Test("On each message the command's output reaches claude as additionalContext")
    func messageCommand() async throws {
        let setup = try await setup()
        setup.runner.script(.exit(0, "feature/login\n"))
        let output = try await setup.reply("branch", ["hook_event_name": "UserPromptSubmit"])
        let specific = output?["hookSpecificOutput"] as? [String: Any]
        #expect(specific?["hookEventName"] as? String == "UserPromptSubmit")
        #expect((specific?["additionalContext"] as? String)?.hasSuffix("\nfeature/login") == true)
    }

    @Test("A command with composed letters matches the same letters in the hook's input")
    func composedLetters() async throws {
        let plan = FlowLine(
            id: "plan",
            title: "Plan",
            kind: .toolCheck(
                FlowToolCheck(timing: .before, tools: "ExitPlanMode", action: .command("grep -q 'Опасные действия:'"))
            )
        )
        // A real folder of its own: the command runs there. The temporary folder itself would open as a
        // folder of every repository other tests left in it.
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-flow-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = Harness(
            root: root,
            flowStore: FakeFlowStore([Flow(slug: "default", name: "Default", lines: [plan])]),
            flowCommands: SystemProcessRunner(environment: TestEnvironment.inherited)
        )
        let project = await harness.open()
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .claude, start: nil).orderedPanes.first
        )
        try await Self.placed(pane, on: harness)
        func reply(_ planText: String) async throws -> Data? {
            let input: [String: Any] = [
                "hook_event_name": "PreToolUse", "tool_name": "ExitPlanMode", "tool_input": ["plan": planText],
            ]
            let body = try JSONSerialization.data(withJSONObject: input)
            _ = await harness.store.flows.preparePluginFolder(forProject: project.project.root)
            return await harness.hooks.flowCheck(
                HookRequest(
                    route: .flow,
                    agent: .claude,
                    agentID: pane.agentID,
                    body: [UInt8](body),
                    flow: FlowCheckCall(line: "plan", check: plan.checkFingerprint, limit: nil)
                )
            )
        }
        #expect(try await reply("## Опасные действия:\nнет") == nil)
        #expect(try await reply("## Risks\nnone") != nil)
    }
}
