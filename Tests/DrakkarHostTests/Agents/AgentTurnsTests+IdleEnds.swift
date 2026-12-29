import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

extension AgentTurnsTests {
    @Suite(.hangGuard)
    struct IdleEnds {
        private static let limit: TimeInterval = 600

        private struct Stand {
            let pane = UUID().uuidString.lowercased()
            let session = UUID().uuidString.lowercased()
            let agent: AgentUnderTest
            let clock: HandDateClock
            let terminals: ServerSessionTerminals
            let host: InProcessHost
            let client: HostClient
            let log: AgentNoticeLog

            init(
                role: HostEngine.Role = .userMac,
                agent: AgentUnderTest = .claude,
                clock: HandDateClock = HandDateClock(),
                terminals: ServerSessionTerminals = ServerSessionTerminals(),
                automations: AutomationRunnerParts = .idle(),
                liveSessions: @escaping @Sendable () -> AsyncStream<[AgentPresence]> = { AsyncStream { _ in } }
            ) async throws {
                var timings = AgentTurnTimings()
                timings.now = { clock.now }
                timings.checkInterval = .milliseconds(20)
                (self.agent, self.clock, self.terminals) = (agent, clock, terminals)
                host = InProcessHost(
                    role: role,
                    platform: RecordingPlatform(terminals: role == .server ? terminals : DirectTerminals()),
                    agent: agent,
                    automations: automations,
                    turnTimings: timings,
                    liveSessions: liveSessions
                )
                client = try await Self.connect(to: host)
                log = AgentNoticeLog(client, host: host.identity.hostId)
            }

            static func connect(to host: InProcessHost) async throws -> HostClient {
                let client = HostClient(
                    identity: HostClient.Identity(
                        build: host.identity.build,
                        client: ClientInfo(kind: .mac, id: "idle", name: "Idle"),
                        requiresExactBuild: true
                    )
                )
                _ = try await client.connect(over: await host.connect())
                return client
            }

            func start(endsWhenIdle: Bool? = true, inboxItem: UUID? = nil) async throws {
                let params = AgentStartParams(
                    agent: agent.kind,
                    sessionID: session,
                    cwd: "/p",
                    command: ["/bin/agent"],
                    commandLine: "/bin/agent",
                    environment: [:],
                    size: TerminalSize(cols: 80, rows: 24),
                    placement: AgentPlacement(agentID: pane, workspace: nil, inboxItem: inboxItem),
                    endsWhenIdle: endsWhenIdle
                )
                _ = try await client.call(.agentStart, params)
                await hook(.sessionStarted)
            }

            func hook(_ moment: AgentUnderTest.Moment) async {
                _ = await host.engine.receiveHook(agent.request(moment, session: session, pane: pane))
            }

            func turn() async {
                await hook(.prompt("go on"))
                await hook(.turnEnded("Done."))
            }

            func show(inSight: Bool = false, unsent: Bool = false, by other: HostClient? = nil) async throws {
                let view = AgentViewParams(agentID: pane, isInSight: inSight, hasUnsentText: unsent)
                _ = try await (other ?? client).call(.agentView, view)
                await host.engine.waitForQueued()
            }

            func look() async {
                await host.engine.waitForQueued()
                let pane = pane
                await host.engine.isolated { $0.idleEnds.endIfOverdue(pane, on: $0) }
            }

            func isOver(after seconds: TimeInterval) async -> Bool {
                clock.move(by: seconds)
                await look()
                return await eventually(looks: 5) { !ends.isEmpty }
            }

            var ends: [Bool] {
                log.foundFacts.compactMap { if case .idleLapsed(let isEnded) = $0 { isEnded } else { nil } }
            }
        }

        @Test(
            "On the Mac the host tells the window that an agent is over its time, and again while it is still there",
            arguments: AgentUnderTest.all
        )
        func toldToTheWindow(agent: AgentUnderTest) async throws {
            let stand = try await Stand(agent: agent)
            try await stand.start()
            await stand.turn()
            #expect(await !stand.isOver(after: Self.limit - 1))
            stand.clock.move(by: 1)
            #expect(await eventually { stand.ends == [false] })
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == .done)
            stand.clock.move(by: Self.limit)
            #expect(await eventually { stand.ends == [false, false] })
            await stand.client.disconnect()
        }

        @Test(arguments: [HostEngine.Role.userMac, .server])
        func archivedItemEndsItsSessionAtRestAndIsRefusedWhileItWorks(role: HostEngine.Role) async throws {
            let automations = AutomationRunnerParts.idle()
            let stand = try await Stand(role: role, automations: automations)
            let item = InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Night logs",
                createdAt: Date(timeIntervalSince1970: 0),
                title: "3 errors",
                kind: .question(options: [], answer: nil)
            )
            let inbox = InboxFolder(places: automations.places)
            try inbox.write(item)
            func archive() async throws(HostError) {
                let call = InboxCall.archive(id: item.id, isArchived: true)
                let _: Empty = try await stand.client.call(RPCMethod(call.method, changesState: true), call)
            }
            let paneOfAMacThatLeft = AgentPlacement(agentID: "left", workspace: nil, inboxItem: item.id)
            _ = try await stand.client.call(.agentPlace, paneOfAMacThatLeft)
            try await stand.start(inboxItem: item.id)
            for moment in [AgentUnderTest.Moment.prompt("go on"), .asksUser] {
                await stand.hook(moment)
                await #expect(throws: HostError.busy(.agentRunning)) { try await archive() }
            }
            #expect(inbox.item(item.id)?.archivedAt == nil && stand.ends.isEmpty)
            await stand.turn()
            try await archive()
            #expect(inbox.item(item.id)?.archivedAt != nil)
            #expect(await eventually { stand.ends == [role == .server] })
            await stand.client.disconnect()
        }

        @Test func archivedItemLeavesItsSessionToAUserWhoLooksAtIt() async throws {
            let automations = AutomationRunnerParts.idle()
            let stand = try await Stand(automations: automations)
            let item = UUID()
            try await stand.start(inboxItem: item)
            await stand.turn()
            try await stand.show(inSight: true)
            try await stand.host.engine.leaveInboxSession(of: item)
            #expect(await !stand.isOver(after: Self.limit))
            try await stand.show()
            #expect(await !stand.isOver(after: Self.limit - 1))
            #expect(await stand.isOver(after: 1))
            await stand.client.disconnect()
        }

        enum Keeping: CaseIterable, Sendable {
            case work, backgroundWork, question, sight, unsentText, textTypedAway
        }

        @Test(
            "What an agent does, asks or shows keeps it however long; once that is over it ends",
            arguments: Keeping.allCases
        )
        func kept(by keeping: Keeping) async throws {
            let stand = try await Stand()
            try await stand.start()
            await stand.turn()
            switch keeping {
            case .work: await stand.hook(.prompt("more"))
            case .question: await stand.hook(.asksUser)
            case .sight: try await stand.show(inSight: true)
            case .unsentText: try await stand.show(unsent: true)
            case .textTypedAway:
                let pane = stand.pane
                await stand.host.engine.isolated { $0.pressed([.text], ofAgent: pane) }
                try await stand.show(inSight: true)
                try await stand.show()
            case .backgroundWork:
                await stand.hook(.prompt("build it"))
                let shell = #"{"id":"b1","type":"shell","status":"running","command":"make"}"#
                _ = await stand.host.engine.receiveHook(
                    TestHooks.request(
                        "Stop",
                        agent: stand.pane,
                        session: stand.session,
                        #","background_tasks":[\#(shell)]"#
                    )
                )
                #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status.isWaiting == true)
            }
            #expect(await !stand.isOver(after: 24 * 3600))
            switch keeping {
            case .sight: try await stand.show()
            case .work, .question, .backgroundWork, .unsentText, .textTypedAway: await stand.turn()
            }
            #expect(await !stand.isOver(after: Self.limit - 1))
            #expect(await stand.isOver(after: 1))
            await stand.client.disconnect()
        }

        @Test("A new question starts the time over")
        func newQuestion() async throws {
            let stand = try await Stand()
            try await stand.start()
            await stand.turn()
            #expect(await !stand.isOver(after: Self.limit - 1))
            await stand.turn()
            #expect(await !stand.isOver(after: Self.limit - 1))
            #expect(await stand.isOver(after: 1))
            await stand.client.disconnect()
        }

        @Test("An agent opened and asked nothing has its time from when it left the user's sight")
        func askedNothing() async throws {
            let stand = try await Stand()
            try await stand.start()
            try await stand.show(inSight: true)
            stand.clock.move(by: 3600)
            try await stand.show()
            #expect(await !stand.isOver(after: Self.limit - 1))
            #expect(await stand.isOver(after: 1))
            await stand.client.disconnect()
        }

        @Test("A prompt read before the look keeps an agent whose time passed while the Mac slept")
        func promptAfterSleep() async throws {
            let stand = try await Stand()
            try await stand.start()
            try await stand.show(inSight: true)
            await stand.turn()
            stand.clock.move(by: 8 * 3600)
            await stand.hook(.prompt("good morning"))
            try await stand.show()
            #expect(await !stand.isOver(after: Self.limit))
            await stand.hook(.turnEnded("Done."))
            stand.clock.move(by: 8 * 3600)
            #expect(await eventually { stand.ends == [false] })
            await stand.client.disconnect()
        }

        @Test("A client that goes no longer has the pane in sight, and its text not sent stays; another's sight counts")
        func clientGone() async throws {
            let stand = try await Stand()
            try await stand.start()
            await stand.turn()
            let other = try await Stand.connect(to: stand.host)
            let typed = try await Stand.connect(to: stand.host)
            try await stand.show(inSight: true, by: other)
            try await stand.show(inSight: true, unsent: true, by: typed)
            await typed.disconnect()
            await other.disconnect()
            #expect(await eventually { await stand.host.engine.connectionCount == 1 })
            #expect(await !stand.isOver(after: Self.limit))
            try await stand.show(inSight: true)
            let third = try await Stand.connect(to: stand.host)
            try await stand.show(inSight: true, by: third)
            await third.disconnect()
            #expect(await eventually { await stand.host.engine.connectionCount == 1 })
            #expect(await !stand.isOver(after: Self.limit))
            try await stand.show()
            #expect(await stand.isOver(after: Self.limit))
            await stand.client.disconnect()
        }

        @Test("An agent of a tab, a workspace or Scratch, started without the sign, never ends")
        func othersStay() async throws {
            for role in [HostEngine.Role.userMac, .server] {
                let stand = try await Stand(role: role)
                try await stand.start(endsWhenIdle: nil)
                await stand.turn()
                #expect(await !stand.isOver(after: 24 * 3600))
                #expect(stand.terminals.closed.withLock { $0.isEmpty })
                await stand.client.disconnect()
            }
        }

        @Test("A server alone ends the agent itself, and tells the client that comes back, until that one forgets it")
        func serverAlone() async throws {
            let stand = try await Stand(role: .server)
            try await stand.start()
            try await stand.show(inSight: true)
            await stand.turn()
            await stand.client.disconnect()
            let pane = stand.pane
            #expect(
                await eventually { await stand.host.engine.isolated { !$0.idleEnds.views.isInSight(pane) } }
            )
            stand.clock.move(by: Self.limit - 1)
            await stand.look()
            #expect(stand.terminals.closed.withLock { $0.isEmpty })
            stand.clock.move(by: 1)
            #expect(await eventually { stand.terminals.closed.withLock { $0.map(\.rawValue) } == ["session-1"] })
            #expect(await stand.host.engine.turn(ofAgent: stand.pane) == nil)

            let back = try await Stand.connect(to: stand.host)
            let log = AgentNoticeLog(back, host: stand.host.identity.hostId)
            #expect(await eventually { log.earlierFacts.contains(.idleLapsed(isEnded: true)) })
            let asked = AgentIdleEndParams(agentID: stand.pane)
            #expect(try await back.call(.agentIdleEnd, asked).isIdleEnd)
            _ = try await back.call(.agentForget, AgentForgetParams(agentID: stand.pane))
            #expect(await eventually { (try? await back.call(.agentIdleEnd, asked).isIdleEnd) == false })
            await back.disconnect()
        }

        @Test("An agent that ended by itself is no idle end")
        func endedByItself() async throws {
            let stand = try await Stand(role: .server)
            try await stand.start()
            await stand.turn()
            await stand.hook(.sessionEnded)
            #expect(await !stand.isOver(after: 24 * 3600))
            let asked = AgentIdleEndParams(agentID: stand.pane)
            #expect(try await stand.client.call(.agentIdleEnd, asked).isIdleEnd == false)
            await stand.client.disconnect()
        }

        // MARK: - The daemon's restart

        private struct Machine {
            let temp: TempFolder
            let folder: URL
            let clock = HandDateClock()
            let terminals = ServerSessionTerminals()

            init() throws {
                temp = try TempFolder()
                folder = try temp.folder("support")
            }

            func daemon(registry: [AgentPresence]? = nil) async throws -> Stand {
                try await Stand(
                    role: .server,
                    clock: clock,
                    terminals: terminals,
                    automations: .idle(in: folder),
                    liveSessions: { AsyncStream { told in if let registry { told.yield(registry) } } }
                )
            }

            func files(of stand: Stand) -> URL {
                folder.appending(path: "automation-sessions/\(stand.pane)", directoryHint: .isDirectory)
            }

            func start(_ stand: Stand) async throws {
                let files = files(of: stand)
                try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
                try Data("secret".utf8).write(to: files.appending(path: "mcp.json"))
                try await stand.start()
                await stand.turn()
                await stand.host.engine.waitForQueued()
            }

            func names(in folder: URL) -> [String] {
                (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            }
        }

        @Test("A daemon that restarts gives the agent its time anew, ends it, drops its secrets and remembers the end")
        func restart() async throws {
            let machine = try Machine()
            let first = try await machine.daemon()
            try await machine.start(first)
            machine.clock.move(by: Self.limit - 1)
            await first.host.engine.stop()

            let second = try await machine.daemon()
            #expect(await eventually { await second.host.engine.isolated { $0.idleEnds.kept } == [first.pane] })
            machine.clock.move(by: Self.limit - 1)
            let pane = first.pane
            await second.host.engine.isolated { $0.idleEnds.endIfOverdue(pane, on: $0) }
            #expect(machine.terminals.closed.withLock { $0.isEmpty })
            machine.clock.move(by: 1)
            #expect(await eventually { machine.terminals.closed.withLock { $0.count } == 1 })
            #expect(machine.names(in: machine.files(of: first)) == [AutomationSessions.idleEndFile])
            await second.host.engine.stop()

            let third = try await machine.daemon()
            #expect(
                await eventually {
                    let answer = try? await third.client.call(.agentIdleEnd, AgentIdleEndParams(agentID: pane))
                    return answer?.isIdleEnd == true
                }
            )
            await third.host.engine.stop()
        }

        enum Left: CaseIterable, Sendable {
            case atWork, withUnsentText, atWorkByTheRegistry
        }

        @Test("An agent left at work or with text not sent is not ended by the next daemon", arguments: Left.allCases)
        func restartKeeps(_ left: Left) async throws {
            let machine = try Machine()
            let first = try await machine.daemon()
            try await machine.start(first)
            switch left {
            case .atWork: await first.hook(.prompt("more"))
            case .withUnsentText: try await first.show(unsent: true)
            case .atWorkByTheRegistry: break
            }
            await first.host.engine.stop()
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -2 * AutomationSessions.filesLifetime)],
                ofItemAtPath: machine.files(of: first).path(percentEncoded: false)
            )

            let busy = AgentPresence(pid: 42, sessionID: first.session, status: .busy, statusUpdatedAt: Date())
            let second = try await machine.daemon(registry: left == .atWorkByTheRegistry ? [busy] : nil)
            #expect(await eventually { await second.host.engine.isolated { $0.idleEnds.kept } == [first.pane] })
            if left == .atWorkByTheRegistry {
                #expect(await eventually { await second.host.engine.isolated { $0.turns.waits.live[.claude] != nil } })
            }
            machine.clock.move(by: 24 * 3600)
            let pane = first.pane
            for _ in 0..<3 { await second.host.engine.isolated { $0.idleEnds.endIfOverdue(pane, on: $0) } }
            #expect(machine.terminals.closed.withLock { $0.isEmpty })
            #expect(machine.names(in: machine.files(of: first)).contains(AutomationSessions.idleEndFile))
            await second.host.engine.stop()
        }
    }
}
