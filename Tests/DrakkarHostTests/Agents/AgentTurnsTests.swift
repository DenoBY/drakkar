import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// What a host tells of its agents, from its snapshot on, as a client follows it.
final class AgentNoticeLog: Sendable {
    private let told = Mutex<[AgentNoticeDelivery]>([])
    private let following = Mutex<Task<Void, Never>?>(nil)

    init(_ client: HostClient, host: HostID) {
        let notices = client.agentNotices(of: host)
        let task = Task { [weak self] in
            for await delivery in notices { self?.told.withLock { $0.append(delivery) } }
        }
        following.withLock { $0 = task }
    }

    deinit {
        following.withLock { $0?.cancel() }
    }

    /// A fact about a pane's turn as the host told it.
    struct TurnFact {
        var agentID: String
        var fact: AgentTurnFact
        /// The connection that told it, `nil` for one the host found.
        var origin: String?
    }

    /// The facts about the agents' turns told so far.
    var turnFacts: [TurnFact] {
        told.withLock { told in
            told.compactMap { delivery in
                guard case .notice(.turn(let agentID, let fact, let origin)) = delivery else { return nil }
                return TurnFact(agentID: agentID, fact: fact, origin: origin)
            }
        }
    }

    /// The facts the host found itself.
    var foundFacts: [AgentTurnFact] {
        turnFacts.filter { $0.origin == nil }.map(\.fact)
    }

    var earlierFacts: [AgentTurnFact] {
        told.withLock { told in
            told.compactMap { delivery in
                guard case .earlier(.turn(_, let fact, nil)) = delivery else { return nil }
                return fact
            }
        }
    }

    /// The events told so far.
    var events: [AgentEvent] {
        told.withLock { told in
            told.compactMap { delivery in
                guard case .notice(.event(let event)) = delivery else { return nil }
                return event
            }
        }
    }
}

/// The hooks of an agent that starts a background shell in its turn, whose end the turn's last list no longer has:
/// it waits to wake with the shell's result.
private let shellEndedInTurn: [(name: String, extra: String)] = [
    ("UserPromptSubmit", #","prompt":"build it""#),
    ("PostToolUse", #","tool_name":"Bash","tool_response":{"backgroundTaskId":"b1"}"#),
    ("Stop", #","last_assistant_message":"Started.","background_tasks":[]"#),
]

@Suite("The turns of a host's agents as the engine follows them")
struct AgentTurnsTests {
    private static let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

    private func client(of host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "turns", name: "Turns"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        return client
    }

    private func hook(_ name: String, _ extra: String = "", on host: InProcessHost) async {
        _ = await host.engine.receiveHook(TestHooks.request(name, agent: "pane-1", session: Self.session, extra))
    }

    private func hook(_ moment: AgentUnderTest.Moment, of agent: AgentUnderTest, on host: InProcessHost) async {
        _ = await host.engine.receiveHook(agent.request(moment, session: Self.session, pane: "pane-1"))
    }

    /// The status the host's snapshot of `agents` gives the agent of `pane-1`.
    private func snapshotStatus(of host: InProcessHost) async throws -> AgentStatus? {
        try await snapshotRecord(of: host)?.status
    }

    /// The record the host's snapshot of `agents` gives the agent of `pane-1`.
    private func snapshotRecord(of host: InProcessHost) async throws -> AgentRecord? {
        let client = try await client(of: host)
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        let first = try await deliveries.next()
        await client.disconnect()
        guard case .snapshot(_, let snapshots) = first else { return nil }
        let records = try #require(snapshots.first?.payload).decode([AgentRecord].self)
        return records.first { $0.agentID == "pane-1" }
    }

    @Test(
        "The snapshot tells an agent's own status and its hold apart: a client's own hold may be let go since",
        arguments: AgentUnderTest.all
    )
    func snapshotHoldApart(agent: AgentUnderTest) async throws {
        let host = InProcessHost(agent: agent)
        await hook(.prompt("split it"), of: agent, on: host)
        await hook(.turnEnded("Created."), of: agent, on: host)
        await host.engine.waitForQueued()
        // The engine's own count, which finds no such workspace, waits until the snapshot is read.
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        defer { open.finish() }
        _ = host.engine.hooks.order.enqueue { for await _ in gate {} }
        let children = ChildHolds(workspaces: 1, names: ["ws-1"], holding: ["ws-1"])
        await host.engine.isolated { _ = $0.turns.take(.children(children), of: "pane-1", origin: nil, on: $0) }
        #expect(await host.engine.turn(ofAgent: "pane-1")?.displayStatus == .waiting(agents: 0, workspaces: 1))
        let record = try #require(try await snapshotRecord(of: host))
        #expect(record.status == .done)
        #expect(record.hold?.workspaces == 1)
        #expect(record.hold?.names == ["ws-1"])
    }

    @Test("The snapshot tells the background work of an agent that works, and an event tells of its end")
    func snapshotTellsBackgroundWork() async throws {
        let host = InProcessHost()
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        let shell = #"{"id":"b1","type":"shell","status":"running","command":"make"}"#
        let helper = #"{"id":"a1","type":"subagent","status":"running"}"#
        await hook("UserPromptSubmit", #","prompt":"build it""#, on: host)
        await hook("SubagentStart", #","agent_id":"a1""#, on: host)
        await hook("Stop", #","background_tasks":[\#(helper),\#(shell)]"#, on: host)
        await hook("UserPromptSubmit", #","prompt":"go on""#, on: host)
        let working = try #require(try await snapshotRecord(of: host))
        #expect(working.status == .working)
        #expect(working.background?.agents == ["a1"])
        #expect(working.background?.tasks == ["b1": RunningTask(kind: .shell)])

        await hook("SubagentStop", #","agent_id":"a1","background_tasks":[\#(shell)]"#, on: host)
        #expect(try await snapshotRecord(of: host)?.background?.agents == [])
        #expect(await eventually { log.events.contains { $0.subagentID == "a1" && $0.work?.agents == [] } })
        await client.disconnect()
    }

    @Test("An agent that does not wake once its background work ended is done, and the host tells why")
    func wakeLapses() async throws {
        let host = InProcessHost(turnTimings: AgentTurnTimings(wakeGrace: .milliseconds(50)))
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        for hook in shellEndedInTurn { await self.hook(hook.name, hook.extra, on: host) }
        #expect(await eventually { !log.foundFacts.isEmpty })
        guard case .wakeLapsed? = log.foundFacts.first else {
            Issue.record("Not the wake's end: \(log.turnFacts)")
            return
        }
        #expect(try await snapshotStatus(of: host) == .done)
        await client.disconnect()
    }

    @Test(
        "Facts a client tells are taken in order with the hooks and told on with their origin",
        arguments: AgentUnderTest.all
    )
    func toldFacts(agent: AgentUnderTest) async throws {
        let host = InProcessHost(agent: agent, turnTimings: AgentTurnTimings(promptGrace: .milliseconds(50)))
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        let launched = AgentTurnFact.launched(withPrompt: true, session: Self.session)
        // The answer comes once the fact is queued: the program's first hook is read after it.
        _ = try await client.call(.agentTurn, AgentTurnParams(agentID: "pane-1", fact: launched))
        await hook(.sessionStarted, of: agent, on: host)
        #expect(await eventually { !log.foundFacts.isEmpty })
        #expect(log.foundFacts == [.promptLapsed])
        #expect(log.turnFacts.first?.fact == launched)
        #expect(log.turnFacts.first?.origin != nil)
        #expect(try await snapshotStatus(of: host) == .idle)
        _ = try await client.call(.agentTurn, AgentTurnParams(agentID: "pane-1", fact: .exited(code: 2)))
        #expect(await eventually { log.turnFacts.last?.fact == .exited(code: 2) })
        #expect(try await snapshotStatus(of: host) == .exited(code: 2))
        // A hook of the gone process does not bring the agent back.
        await hook(.prompt("late"), of: agent, on: host)
        #expect(try await snapshotStatus(of: host) == .exited(code: 2))
        #expect(await eventually { log.turnFacts.map(\.fact) == [launched, .promptLapsed, .exited(code: 2)] })
        await client.disconnect()
    }

    @Test("Tasks past their deadlines end one after another; the agent then waits for its wake and is done")
    func deadlinesOneAfterAnother() async throws {
        // The deadlines go by the engine's clock, which the test moves: by the wall clock, a loaded run may check the
        // first deadline only after the second passed too, and end both tasks at once.
        let start = Date()
        let clock = TurnClock(start)
        var timings = AgentTurnTimings(wakeGrace: .milliseconds(50))
        timings.now = { clock.date }
        timings.checkInterval = .milliseconds(20)
        let host = InProcessHost(turnTimings: timings)
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        await hook("UserPromptSubmit", #","prompt":"watch""#, on: host)
        for (task, limit) in [("m1", 1), ("m2", 1500)] {
            await hook(
                "PostToolUse",
                #","tool_name":"Monitor","tool_input":{"timeout_ms":\#(limit)},"#
                    + #""tool_response":{"taskId":"\#(task)","timeoutMs":\#(limit),"persistent":false}"#,
                on: host
            )
        }
        let tasks = ["m1", "m2"].map { #"{"id":"\#($0)","type":"shell","status":"running","command":"tail"}"# }
        await hook("Stop", #","background_tasks":[\#(tasks.joined(separator: ","))]"#, on: host)
        // Each monitor's deadline is a margin past its limit: the second comes 1.5 s after the first.
        let expired = { log.foundFacts.filter { if case .tasksExpired = $0 { true } else { false } }.count }
        let margin = ClaudeHookTranslator.deadlineMargin.timeInterval
        clock.date = start.addingTimeInterval(margin + 0.5)
        #expect(await eventually { expired() == 1 })
        #expect(try await snapshotStatus(of: host) != .done)
        clock.date = start.addingTimeInterval(margin + 2)
        #expect(await eventually { expired() == 2 })
        #expect(await eventually { (try? await snapshotStatus(of: host)) == .done })
        await client.disconnect()
    }

    @Test(
        "A hook read after its usage limit started over is read as of when it came: the limit has its time and ends",
        arguments: AgentUnderTest.all
    )
    func limitReadLate(agent: AgentUnderTest) async throws {
        // An hour back: the real clock at the read is past the limit too, so the hook is read as of the engine's.
        let came = Date().addingTimeInterval(-3600)
        let clock = TurnClock(came)
        var timings = AgentTurnTimings()
        timings.now = { clock.date }
        let host = InProcessHost(agent: agent, turnTimings: timings)
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        await hook(.prompt("go on"), of: agent, on: host)
        let resetsAt = came.addingTimeInterval(0.3)
        let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: resetsAt))
        host.engine.queuePlayed(.usage(agentID: "pane-1", agent: agent.kind, usage))
        // The engine reads the hook only after the limit started over, as a loaded machine may.
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        _ = host.engine.hooks.order.enqueue { for await _ in gate {} }
        let read = host.engine.queueRead(agent.request(.hitLimit, session: Self.session, pane: "pane-1"))
        clock.date = resetsAt.addingTimeInterval(1)
        open.finish()
        _ = await read.value(or: HookReceipt(answer: .empty))
        #expect(await eventually { log.foundFacts.contains { if case .limitEnded = $0 { true } else { false } } })
        #expect(try await snapshotStatus(of: host) == .idle)
        await client.disconnect()
    }

    @Test(
        "An idle session that repeats its old share does not hide the account's used up limit",
        arguments: AgentUnderTest.all
    )
    func idleSessionRepeatsOldShare(agent: AgentUnderTest) async throws {
        let host = InProcessHost(agent: agent)
        let resetsAt = Date().addingTimeInterval(3600)
        for (pane, percent) in [("pane-2", 100), ("pane-3", 60)] {
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: percent, resetsAt: resetsAt))
            _ = await host.engine.receiveHook(agent.request(usage, pane: pane))
        }
        await hook(.prompt("go on"), of: agent, on: host)
        await hook(.hitLimit, of: agent, on: host)
        guard case .limit(let known?) = await host.engine.turn(ofAgent: "pane-1")?.status else {
            Issue.record("The window shows this time; the host tells none")
            return
        }
        #expect(abs(known.timeIntervalSince(resetsAt)) < 1)
    }

    #if DEBUG
        @Test("An agent's own source names its session before its first hook, and tells of its own panes alone")
        func liveSource() async throws {
            let (news, tell) = AsyncStream.makeStream(of: AgentLiveNews.self)
            let host = InProcessHost(agent: .fake(live: news))
            let client = try await client(of: host)
            let log = AgentNoticeLog(client, host: host.identity.hostId)
            for (pane, kind) in [("pane-1", AgentKind.fake), ("pane-2", .claude)] {
                await host.engine.isolated {
                    _ = $0.turns.kept.take(
                        .launched(withPrompt: false, session: nil),
                        of: pane,
                        kind: kind,
                        now: Date()
                    )
                }
            }
            _ = await host.engine.receiveHook(
                AgentUnderTest.claude.request(.prompt("hi"), session: Self.session, pane: "pane-2")
            )
            tell.yield(
                .notice(
                    .event(
                        AgentEvent(
                            agent: .fake,
                            paneID: "pane-1",
                            sessionID: "s1",
                            receivedAt: Date(),
                            kind: .sessionStarted(reason: .startup, title: nil)
                        )
                    )
                )
            )
            #expect(await eventually { await host.engine.turn(ofAgent: "pane-1")?.sessionID == "s1" })
            #expect(await eventually { log.events.contains { $0.sessionID == "s1" } })
            tell.yield(
                .running([AgentPresence(pid: 7, sessionID: "s1"), AgentPresence(pid: 8, sessionID: Self.session)])
            )
            #expect(await eventually { await host.engine.isolated { $0.turns["pane-1"]?.processID } == 7 })
            #expect(await host.engine.turn(ofAgent: "pane-2")?.sessionID == Self.session)
            #expect(await host.engine.isolated { $0.turns["pane-2"]?.processID } == nil)
            await client.disconnect()
        }

        @Test("An agent typed in a shell is followed from its first hook, and again once its source ended")
        func liveSourceOfTypedAgent() async throws {
            let followed = Mutex<[AsyncStream<AgentLiveNews>.Continuation]>([])
            let host = InProcessHost(
                agent: .fake(
                    liveStart: { address, _ in
                        guard address == "/typed.sock" else { return nil }
                        let (news, tell) = AsyncStream.makeStream(of: AgentLiveNews.self)
                        followed.withLock { $0.append(tell) }
                        return news
                    },
                    typedAddress: { _ in "/typed.sock" }
                )
            )
            let fake = AgentUnderTest.fake
            _ = await host.engine.receiveHook(fake.request(.prompt("hi"), session: "s1", pane: "pane-1"))
            #expect(await eventually { followed.withLock { $0.count } == 1 })
            _ = await host.engine.receiveHook(fake.request(.prompt("more"), session: "s1", pane: "pane-1"))
            #expect(await host.engine.turn(ofAgent: "pane-1")?.status == .working)

            let idle = AgentPresence(
                pid: 7,
                sessionID: "s1",
                status: .idle,
                statusUpdatedAt: Date().addingTimeInterval(1)
            )
            followed.withLock { $0[0] }.yield(.running([idle]))
            #expect(await eventually { await host.engine.turn(ofAgent: "pane-1")?.status == .idle })

            followed.withLock { $0[0] }.finish()
            #expect(await eventually { await host.engine.isolated { $0.turns.waits.paneSources.isEmpty } })
            _ = await host.engine.receiveHook(fake.request(.prompt("again"), session: "s1", pane: "pane-1"))
            #expect(await eventually { followed.withLock { $0.count } == 2 })
        }

        @Test("A start that names its own source is followed there until the pane starts again or is forgotten")
        func liveSourceOfOneStart() async throws {
            let followed = Mutex<[String: AsyncStream<AgentLiveNews>.Continuation]>([:])
            let ended = Mutex<Set<String>>([])
            let host = InProcessHost(
                agent: .fake(liveStart: { address, pane in
                    let (notices, tell) = AsyncStream.makeStream(of: AgentLiveNews.self)
                    tell.onTermination = { _ in _ = ended.withLock { $0.insert(address) } }
                    followed.withLock { $0["\(pane) \(address)"] = tell }
                    return notices
                })
            )
            let client = try await client(of: host)
            func start(at address: String?) async throws {
                _ = try await client.call(
                    .agentStart,
                    AgentStartParams(
                        agent: .fake,
                        sessionID: nil,
                        cwd: "/p",
                        command: ["/bin/fake"],
                        commandLine: "/bin/fake",
                        environment: [:],
                        size: TerminalSize(cols: 80, rows: 24),
                        placement: AgentPlacement(agentID: "pane-1", workspace: nil),
                        liveSourceAddress: address
                    )
                )
            }

            try await start(at: "/one.sock")
            let event = AgentEvent(
                agent: .fake,
                paneID: "pane-1",
                sessionID: "s1",
                receivedAt: Date(),
                kind: .sessionStarted(reason: .startup, title: nil)
            )
            try #require(followed.withLock { $0["pane-1 /one.sock"] }).yield(.notice(.event(event)))
            #expect(await eventually { await host.engine.turn(ofAgent: "pane-1")?.sessionID == "s1" })

            try await start(at: "/two.sock")
            #expect(await eventually { ended.withLock { $0 } == ["/one.sock"] })
            _ = try await client.call(.agentForget, AgentForgetParams(agentID: "pane-1"))
            #expect(await eventually { ended.withLock { $0 } == ["/one.sock", "/two.sock"] })
            await client.disconnect()
        }

        @Test("The limits of one agent's account say nothing of another's")
        func limitsOfEachAgent() async {
            let host = InProcessHost(agent: .fake)
            let resetsAt = Date().addingTimeInterval(3600)
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: resetsAt))
            _ = await host.engine.receiveHook(AgentUnderTest.claude.request(usage, pane: "pane-2"))
            await hook(.prompt("go on"), of: .fake, on: host)
            await hook(.hitLimit, of: .fake, on: host)
            #expect(await host.engine.turn(ofAgent: "pane-1")?.status == .limit(resetsAt: nil))

            _ = await host.engine.receiveHook(AgentUnderTest.fake.request(usage, pane: "pane-3"))
            await hook(.prompt("go on"), of: .fake, on: host)
            await hook(.hitLimit, of: .fake, on: host)
            guard case .limit(let known?) = await host.engine.turn(ofAgent: "pane-1")?.status else {
                Issue.record("The agent's own account has a time")
                return
            }
            #expect(abs(known.timeIntervalSince(resetsAt)) < 1)
        }
    #endif

    @Test("The registry's first word of an agent's process is told though the turn takes nothing of it; again, not")
    func processTold() async throws {
        let (registry, list) = AsyncStream.makeStream(of: [AgentPresence].self)
        let host = InProcessHost(liveSessions: { registry })
        let client = try await client(of: host)
        let log = AgentNoticeLog(client, host: host.identity.hostId)
        await hook("UserPromptSubmit", #","prompt":"hi""#, on: host)
        let process = AgentPresence(pid: 4242, sessionID: Self.session)
        list.yield([process])
        list.yield([process])
        // The idle of the registry is told as it changes the turn: what came before it is told by then.
        let idle = AgentPresence(pid: 4242, sessionID: Self.session, status: .idle, statusUpdatedAt: .distantFuture)
        list.yield([idle])
        let told = { log.foundFacts.compactMap { if case .registry(let live, _) = $0 { live } else { nil } } }
        #expect(await eventually { told().count == 2 })
        #expect(told() == [process, idle])
        await client.disconnect()
    }

    @Test("A launch told after the agent's first hook leaves its pane starting; the registry it missed then is taken")
    func registryReadWhileStartingIsTakenOnceStarted() async throws {
        let (registry, list) = AsyncStream.makeStream(of: [AgentPresence].self)
        let host = InProcessHost(liveSessions: { registry })
        await hook("SessionStart", #","source":"startup""#, on: host)
        // The window's launch came late, by its own queue: the pane starts again until its next event.
        await host.engine.isolated {
            _ = $0.turns.take(.launched(withPrompt: false, session: Self.session), of: "pane-1", origin: nil, on: $0)
        }
        #expect(await host.engine.turn(ofAgent: "pane-1")?.isStarting == true)
        list.yield([AgentPresence(pid: 4242, sessionID: Self.session)])
        await host.engine.waitForQueued()
        #expect(await eventually { await host.engine.isolated { $0.turns.waits.live[.claude] != nil } })
        #expect(await host.engine.isolated { $0.turns["pane-1"]?.processID } == nil)
        await hook("UserPromptSubmit", #","prompt":"hi""#, on: host)
        #expect(await host.engine.isolated { $0.turns["pane-1"]?.processID } == 4242)
    }

    @Test("A pane's turn takes only its own session's events; a closed pane's turn is gone")
    func ownSessionOnly() async throws {
        let host = InProcessHost()
        await hook("UserPromptSubmit", #","prompt":"hi""#, on: host)
        _ = await host.engine.receiveHook(
            TestHooks.request("Stop", agent: "pane-1", session: "66666666-6666-4666-8666-666666666666")
        )
        #expect(await host.engine.turn(ofAgent: "pane-1")?.status == .working)
        await host.engine.agentGone("pane-1")
        #expect(await host.engine.turn(ofAgent: "pane-1") == nil)
    }
}

/// The turn of an agent the engine follows: every host makes the same of the same hooks, with no client.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func agentThatDoesNotWakeIsDone(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let watcher = client(of: host)
            try await watcher.connect(over: try await host.connect())
            let log = AgentNoticeLog(watcher, host: host.identity.hostId)
            for hook in shellEndedInTurn {
                try await postHook(hook.name, agent: "pane-turn", session: Self.firstSession, hook.extra, to: host)
            }
            #expect(await eventually { lapsed(in: log) })
            await watcher.disconnect()
            // A client that comes after finds the agent done in the host's snapshot.
            let late = client(of: host)
            try await late.connect(over: try await host.connect())
            var deliveries = await late.events([.agents]).makeAsyncIterator()
            guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
                Issue.record("No snapshot")
                return
            }
            let records = try #require(snapshots.first?.payload).decode([AgentRecord].self)
            #expect(records.first { $0.agentID == "pane-turn" }?.status == .done, "\(records)")
            await late.disconnect()
        }
    }

    /// True when the host told that the agent of `pane-turn` did not wake.
    private func lapsed(in log: AgentNoticeLog) -> Bool {
        log.turnFacts.contains { told in
            guard told.agentID == "pane-turn", case .wakeLapsed = told.fact else { return false }
            return true
        }
    }
}

/// The time a test's engine goes by, which the test moves.
private final class TurnClock: Sendable {
    private let pinned: Mutex<Date>

    init(_ date: Date) {
        pinned = Mutex(date)
    }

    var date: Date {
        get { pinned.withLock { $0 } }
        set { pinned.withLock { $0 = newValue } }
    }
}
