import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The platform of the tests with a sleep hold of the test's own.
struct HoldingPlatform: HostPlatform {
    let base: any HostPlatform = InProcessHost.systemPlatform
    let sleepHold: (any SleepHold)?
    var lid: (any LidState)?
    var power: (any PowerSource)?

    var system: HostSystem { base.system }
    var log: DrakkarLog { base.log }
    var processes: any ProcessRunner { base.processes }
    var watcher: (any FolderWatcher)? { base.watcher }

    func trash(_ item: URL) throws {
        try base.trash(item)
    }
}

/// A lid of the test's own, which a test turns.
final class TestLid: LidState {
    private let lid: Mutex<MachineLid?>
    private let stream = AsyncStream.makeStream(of: Void.self)

    init(_ lid: MachineLid?) {
        self.lid = Mutex(lid)
    }

    var current: MachineLid? { lid.withLock { $0 } }

    func changes() -> AsyncStream<Void> { stream.stream }

    /// Turns the lid to `lid` and tells.
    func turn(to lid: MachineLid?) {
        self.lid.withLock { $0 = lid }
        stream.continuation.yield()
    }
}

@Suite("Keeping the Mac awake while its work goes on")
struct AwakeTests {
    let first = "11111111-1111-4111-8111-111111111111"
    let second = "22222222-2222-4222-8222-222222222222"

    func engine(
        _ hold: RecordingSleepHold?,
        keepAwake: Bool = true,
        onBattery: Bool = true,
        power: TestPower? = nil,
        delay: Duration = .zero
    ) -> HostEngine {
        HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: HoldingPlatform(sleepHold: hold, power: power),
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            ),
            keepAwake: KeepAwake(enabled: keepAwake, onBattery: onBattery),
            seams: HostEngine.TestSeams(awakeReleaseDelay: delay)
        )
    }

    func hook(_ engine: HostEngine, _ name: String, agent: String, session: String, _ extra: String = "") async {
        _ = await engine.receiveHook(TestHooks.request(name, agent: agent, session: session, extra))
    }

    @Test("An agent at work holds the Mac; its turn's end lets it go")
    func oneAgent() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        #expect(!hold.isHeld)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first, #","prompt":"go""#)
        #expect(hold.reason == "Drakkar: 1 agent working")
        #expect(
            await engine.awakeStatus == AwakeStatus(enabled: true, canHold: true, holding: true, agents: 1, runs: 0)
        )
        await hook(engine, "PreToolUse", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(hold.holds == 1)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(!hold.isHeld)
        #expect(await engine.awakeStatus.agents == 0)
    }

    @Test("An agent whose session is forgotten without its end, as when its pane closed, no longer holds the Mac")
    func forgottenSession() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        await engine.forgetAgentSession(first)
        #expect(!hold.isHeld)
        #expect(await engine.awakeStatus.agents == 0)
    }

    @Test("An agent whose pane a client forgets, as when the pane closed, no longer holds the Mac")
    func forgottenPane() async throws {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        let client = HostClient(
            identity: HostClient.Identity(
                build: engine.identity.build,
                client: ClientInfo(kind: .mac, id: "awake", name: "Awake"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory())
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        _ = try await client.call(.agentForget, AgentForgetParams(agentID: "pane-1"))
        #expect(await eventually { !hold.isHeld })
        #expect(await engine.awakeStatus.agents == 0)
        await client.disconnect()
    }

    @Test(
        "An agent whose process a client tells ended in its turn, its pane still open, no longer holds the Mac",
        arguments: [AgentTurnFact.exited(code: 1), .shellLeft, .retired, .launchFailed, .programMissing]
    )
    func deadProcess(_ fact: AgentTurnFact) async throws {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        let client = HostClient(
            identity: HostClient.Identity(
                build: engine.identity.build,
                client: ClientInfo(kind: .mac, id: "awake", name: "Awake"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory())
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "UserPromptSubmit", agent: "pane-2", session: second)
        #expect(hold.reason == "Drakkar: 2 agents working")
        _ = try await client.call(.agentTurn, AgentTurnParams(agentID: "pane-1", fact: fact))
        #expect(await eventually { hold.reason == "Drakkar: 1 agent working" })
        #expect(await engine.awakeStatus.agents == 1)
        await client.disconnect()
    }

    @Test("Two agents hold the Mac until the last one ends; one waiting for the user does not without a phone")
    func twoAgents() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "UserPromptSubmit", agent: "pane-2", session: second)
        #expect(hold.reason == "Drakkar: 2 agents working")
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(hold.reason == "Drakkar: 1 agent working")
        await hook(engine, "PermissionRequest", agent: "pane-2", session: second, #","tool_name":"Bash""#)
        #expect(!hold.isHeld)
        #expect(hold.holds == 1)
    }

    @Test("An agent that waits for the user holds the Mac of a paired phone until its turn ends after the answer")
    func waitingWithPhone() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await engine.pairedDevicesChanged(true)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "PermissionRequest", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(hold.reason == "Drakkar: 1 agent waiting for you")
        #expect(
            await engine.awakeStatus
                == AwakeStatus(enabled: true, canHold: true, holding: true, agents: 0, runs: 0, waiting: 1)
        )
        await hook(engine, "PostToolUse", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(hold.reason == "Drakkar: 1 agent working")
        #expect(hold.holds == 1)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(!hold.isHeld)
        #expect(await engine.awakeStatus.waiting == nil)
    }

    @Test("A phone paired while an agent waits holds the Mac at once; the last one removed lets it go at once")
    func phoneComesAndGoes() async {
        let hold = RecordingSleepHold()
        // Longer than the test: only what skips the pause lets go here.
        let engine = engine(hold, delay: .seconds(3600))
        await hook(engine, "PermissionRequest", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(!hold.isHeld)
        await engine.pairedDevicesChanged(true)
        #expect(hold.reason == "Drakkar: 1 agent waiting for you")
        await engine.pairedDevicesChanged(false)
        #expect(!hold.isHeld)
        #expect(await !engine.awakeStatus.holding)
        await hook(engine, "UserPromptSubmit", agent: "pane-2", session: second)
        await engine.pairedDevicesChanged(true)
        #expect(hold.reason == "Drakkar: 1 agent working, 1 agent waiting for you")
        await engine.pairedDevicesChanged(false)
        #expect(hold.reason == "Drakkar: 1 agent working")
    }

    @Test("With the setting off an agent that waits does not hold the Mac of a paired phone")
    func waitingWithSettingOff() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, keepAwake: false)
        await engine.pairedDevicesChanged(true)
        await hook(engine, "PermissionRequest", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(!hold.isHeld)
        await engine.keepAwake(KeepAwake(enabled: true))
        #expect(hold.isHeld)
        await engine.keepAwake(KeepAwake(enabled: false))
        #expect(!hold.isHeld)
    }

    @Test("Of two agents one waits and the other ends: the Mac of a paired phone is held for the one that waits")
    func oneWaitsOneEnds() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await engine.pairedDevicesChanged(true)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "PermissionRequest", agent: "pane-2", session: second, #","tool_name":"Bash""#)
        #expect(hold.reason == "Drakkar: 1 agent working, 1 agent waiting for you")
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(hold.reason == "Drakkar: 1 agent waiting for you")
        #expect(hold.holds == 1)
        await engine.forgetAgentSession(second)
        #expect(!hold.isHeld)
    }

    @Test("A subagent's question after its agent's turn holds the Mac of a paired phone until the subagent goes on")
    func subagentWaits() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await engine.pairedDevicesChanged(true)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(!hold.isHeld)
        let subagent = #","tool_name":"Bash","agent_id":"a1""#
        await hook(engine, "PermissionRequest", agent: "pane-1", session: first, subagent)
        #expect(hold.reason == "Drakkar: 1 agent waiting for you")
        await hook(engine, "PostToolUse", agent: "pane-1", session: first, subagent)
        #expect(!hold.isHeld)
    }

    @Test("The question at an agent's start holds the Mac of a paired phone until it is answered")
    func waitingAtStart() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await engine.pairedDevicesChanged(true)
        await engine.take(.launched(withPrompt: false, session: nil))
        await engine.take(.startAsks("Trust this folder?"))
        #expect(hold.reason == "Drakkar: 1 agent waiting for you")
        await engine.take(.startAsks(nil))
        #expect(!hold.isHeld)
    }

    @Test("Background work after the turn holds the Mac until its last piece ends")
    func backgroundWork() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(
            engine,
            "Stop",
            agent: "pane-1",
            session: first,
            #","background_tasks":[{"id":"b1","type":"shell","status":"running","command":"make"}]"#
        )
        #expect(hold.isHeld)
        await hook(engine, "SessionEnd", agent: "pane-1", session: first, #","reason":"exit""#)
        #expect(!hold.isHeld)
    }

    @Test("An automation run holds the Mac from its start to its end")
    func automationRun() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold)
        await engine.automationRun("run-1", running: true)
        #expect(hold.reason == "Drakkar: 1 automation running")
        await engine.automationRun("run-1", running: false)
        #expect(!hold.isHeld)
    }

    @Test("The setting off lets the Mac go at once and keeps it from holding")
    func settingOff() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, keepAwake: false)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(!hold.isHeld)
        #expect(
            await engine.awakeStatus == AwakeStatus(enabled: false, canHold: true, holding: false, agents: 1, runs: 0)
        )
        await engine.keepAwake(KeepAwake(enabled: true))
        #expect(hold.isHeld)
        await engine.keepAwake(KeepAwake(enabled: false))
        #expect(!hold.isHeld)
    }

    @Test(
        "An agent at work and one that waits hold the Mac on battery only when the setting lets them",
        arguments: [
            (true, true, MachinePower.mains, true), (true, true, .battery, true), (true, true, .noBattery, true),
            (true, false, .mains, true), (true, false, .battery, false), (true, false, .noBattery, true),
            (false, true, .mains, false), (false, true, .battery, false),
            (false, false, .mains, false), (false, false, .battery, false),
        ]
    )
    func battery(enabled: Bool, onBattery: Bool, power: MachinePower, holds: Bool) async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, keepAwake: enabled, onBattery: onBattery, power: TestPower(power))
        await engine.pairedDevicesChanged(true)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(hold.isHeld == holds)
        await hook(engine, "PermissionRequest", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(hold.isHeld == holds)
        await engine.automationRun("run-1", running: true)
        #expect(hold.isHeld == holds)
        let status = await engine.awakeStatus
        #expect(status.power == power && status.holding == holds)
        #expect(status.onBattery == (power == .noBattery ? nil : onBattery))
    }

    @Test("Unplugged, the Mac may sleep at once, while an agent works, waits or has just ended; plugged in it is held")
    func chargerComesAndGoes() async {
        let hold = RecordingSleepHold()
        let power = TestPower(.mains)
        // Longer than the test: only what skips the pause lets go here.
        let engine = engine(hold, onBattery: false, power: power, delay: .seconds(3600))
        let following = Task { await engine.followPower() }
        defer { following.cancel() }
        await engine.pairedDevicesChanged(true)
        for (event, reason) in [
            ("UserPromptSubmit", "Drakkar: 1 agent working"), ("PermissionRequest", "Drakkar: 1 agent waiting for you"),
        ] {
            await hook(engine, event, agent: "pane-1", session: first, #","tool_name":"Bash""#)
            #expect(hold.reason == reason)
            power.turn(to: .battery)
            #expect(await eventually { !hold.isHeld })
            power.turn(to: .mains)
            #expect(await eventually { hold.reason == reason })
        }
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        power.turn(to: .battery)
        #expect(await eventually { !hold.isHeld })
    }

    @Test("On battery the setting changed there lets the Mac go at once, and holds it again")
    func settingOnBattery() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, power: TestPower(.battery), delay: .seconds(3600))
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        await engine.keepAwake(KeepAwake(enabled: true, onBattery: false))
        #expect(!hold.isHeld)
        await engine.keepAwake(KeepAwake(enabled: true))
        #expect(hold.isHeld)
    }

    // A delay far longer than the test: under a loaded run a short one runs out between two hooks.
    @Test("The hold stays a while after the work, and work that comes back keeps it")
    func releaseDelay() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, delay: .seconds(3600))
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(hold.isHeld)
        #expect(hold.holds == 1)
    }

    @Test("The hold goes once the delay after the work is over")
    func releaseAfterDelay() async {
        let hold = RecordingSleepHold()
        let engine = engine(hold, delay: .milliseconds(1))
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        await hook(engine, "Stop", agent: "pane-1", session: first)
        #expect(await eventually { !hold.isHeld })
        #expect(await !engine.awakeStatus.holding)
    }

    @Test("A release asked for before the work came back does not let the machine go")
    func staleRelease() throws {
        let hold = RecordingSleepHold()
        let keeper = AwakeKeeper(hold: hold, setting: KeepAwake(enabled: true), releaseDelay: .seconds(30))
        keeper.work.run("run-1", running: true)
        #expect(keeper.settle() == nil)
        keeper.work.run("run-1", running: false)
        let stale = try #require(keeper.settle())
        keeper.work.run("run-1", running: true)
        #expect(keeper.settle() == nil)
        #expect(!keeper.release(stale.ticket))
        #expect(hold.isHeld)
        keeper.work.run("run-1", running: false)
        let due = try #require(keeper.settle())
        #expect(keeper.release(due.ticket))
        #expect(!hold.isHeld)
        #expect(hold.holds == 1)
    }

    @Test("An engine that goes away lets the Mac go")
    func engineGone() async {
        let hold = RecordingSleepHold()
        var engine: HostEngine? = engine(hold)
        if let engine { await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first) }
        #expect(hold.isHeld)
        engine = nil
        #expect(await eventually { !hold.isHeld })
    }

    @Test("A hold the machine refused is not told as held, and is asked for again at the next change")
    func refusedHold() async {
        let hold = RecordingSleepHold()
        hold.refuses.withLock { $0 = true }
        let engine = engine(hold)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(await !engine.awakeStatus.holding)
        hold.refuses.withLock { $0 = false }
        await hook(engine, "PreToolUse", agent: "pane-1", session: first, #","tool_name":"Bash""#)
        #expect(hold.isHeld)
        #expect(await engine.awakeStatus.holding)
    }

    @Test("A machine without a hold tells that it cannot hold")
    func noHold() async {
        let engine = engine(nil)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        #expect(
            await engine.awakeStatus == AwakeStatus(enabled: true, canHold: false, holding: false, agents: 1, runs: 0)
        )
    }

    @Test("A client sees why the Mac is held: power.* and the machine topic")
    func clientSeesTheStatus() async throws {
        let hold = RecordingSleepHold()
        let engine = engine(hold, keepAwake: false)
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "awake", name: "Awake"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        defer { Task { await client.disconnect() } }
        let power = HostPower(client: client)
        var deliveries = await client.events([.machine]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
            Issue.record("No snapshot first")
            return
        }
        let snapshot = try #require(snapshots.first?.payload)
        #expect(snapshot == .object([AwakeStatus.eventKey: try JSONValue(encoding: await power.status())]))
        #expect(try await power.keepAwake(KeepAwake(enabled: true)).enabled)
        guard case .event(let enabled) = try await deliveries.next() else {
            Issue.record("No event of the setting")
            return
        }
        #expect(enabled.key == AwakeStatus.eventKey)
        await hook(engine, "UserPromptSubmit", agent: "pane-1", session: first)
        guard case .event(let working) = try await deliveries.next() else {
            Issue.record("No event of the work")
            return
        }
        #expect(working.body == .awake(AwakeStatus(enabled: true, canHold: true, holding: true, agents: 1, runs: 0)))
        #expect(try await power.status().holding)
    }

    @Test("The status tells what closing the lid does, again as a display or power comes or goes")
    func lid() async throws {
        let lid = TestLid(.sleeps)
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: HoldingPlatform(sleepHold: RecordingSleepHold(), lid: lid),
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            )
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "awake", name: "Awake"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        defer { Task { await client.disconnect() } }
        let following = Task { await engine.followLid() }
        defer { following.cancel() }
        var statuses = HostPower(client: client).statuses().makeAsyncIterator()
        #expect(await statuses.next()?.lid == .sleeps)
        lid.turn(to: .staysAwake)
        #expect(await statuses.next()?.lid == .staysAwake)
        #expect(await engine.awakeStatus.lid == .staysAwake)
        #expect(await self.engine(nil).awakeStatus.lid == nil)
    }

    @Test("A client follows the status: the current one first, then each change")
    func clientFollowsTheStatus() async throws {
        let hold = RecordingSleepHold()
        let engine = engine(hold, keepAwake: false)
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "awake", name: "Awake"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        defer { Task { await client.disconnect() } }
        let power = HostPower(client: client)
        var statuses = power.statuses().makeAsyncIterator()
        #expect(await statuses.next() == AwakeStatus(enabled: false, canHold: true, holding: false, agents: 0, runs: 0))
        _ = try await power.keepAwake(KeepAwake(enabled: true))
        #expect(await statuses.next()?.enabled == true)
        await engine.automationRun("run-1", running: true)
        #expect(await statuses.next() == AwakeStatus(enabled: true, canHold: true, holding: true, agents: 0, runs: 1))
    }
}

extension HostEngine {
    fileprivate func take(_ fact: AgentTurnFact) {
        turns.take(fact, of: "pane-1", kind: .claude, origin: nil, on: self)
    }
}

@Suite("The work of a machine")
struct MachineWorkTests {
    func event(_ kind: AgentEvent.Kind, pane: String = "p", subagent: String? = nil) -> AgentEvent {
        AgentEvent(agent: .claude, paneID: pane, sessionID: "s", subagentID: subagent, kind: kind)
    }

    @Test("A turn works; its end with background work still works until a subagent's event lists none")
    func background() {
        var work = MachineWork()
        work.read(event(.promptSubmitted(by: .user, title: nil)))
        #expect(work.agents == 1)
        work.read(event(.turnEnded(lastMessage: nil, work: BackgroundWork(agents: ["a1"]))))
        #expect(work.agents == 1)
        work.read(event(.subagentEnded(work: BackgroundWork(), maybeInCopy: false), subagent: "a1"))
        #expect(!work.isBusy)
    }

    @Test("Waiting for the user, a failure or the usage limit is no work; a forgotten agent neither")
    func idle() {
        var work = MachineWork()
        for kind: AgentEvent.Kind in [
            .needsUser(activity: nil, ask: nil), .turnFailed(error: nil, details: nil, lastMessage: nil, work: nil),
            .limitReached(lastMessage: nil, work: nil),
        ] {
            work.read(event(.working(activity: nil)))
            work.read(event(kind))
            #expect(!work.isBusy)
        }
        work.read(event(.working(activity: nil)))
        work.forget(agent: "p")
        #expect(!work.isBusy)
    }

    @Test("An agent that waits counts only with a phone, and not beside its own background work")
    func waiting() {
        var work = MachineWork()
        work.read(event(.needsUser(activity: nil, ask: nil)))
        #expect(!work.isBusy)
        work.hasDevice = true
        #expect(work.isBusy && work.waiting == 1 && work.agents == 0)
        work.read(event(.subagentEnded(work: BackgroundWork(agents: ["a2"]), maybeInCopy: false), subagent: "a1"))
        #expect(work.waiting == 0 && work.agents == 1)
        work.read(event(.subagentEnded(work: BackgroundWork(), maybeInCopy: false), subagent: "a2"))
        #expect(work.waiting == 1 && work.agents == 0)
        for ended: AgentStatus in [.idle, .done, .error, .limit(resetsAt: nil)] {
            work.follow(.needsYou, of: "p")
            #expect(work.waiting == 1)
            work.follow(ended, of: "p")
            #expect(!work.isBusy)
        }
    }

    @Test("A turn's status changed without an event: working and background work count, the rest does not")
    func followsTheTurn() {
        var work = MachineWork()
        work.read(event(.working(activity: nil)))
        work.follow(.idle, of: "p")
        #expect(!work.isBusy)
        work.follow(.working, of: "p")
        #expect(work.agents == 1)
        work.follow(.waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)), of: "p")
        #expect(work.agents == 1)
        // Only the workspaces it created: their agents count, not this one.
        work.follow(.waiting(agents: 0, workspaces: 2), of: "p")
        #expect(!work.isBusy)
        work.follow(.working, of: "p")
        work.follow(.exited(code: 1), of: "p")
        #expect(!work.isBusy)
    }
}
