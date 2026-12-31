import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct EngineAgentTerminalsTests {
        private let size = TerminalSize(cols: 49, rows: 40)

        // MARK: - The stream

        @Test func eachClientGetsTheOutputWithoutAHoleOrARepeat() async throws {
            let stand = await Stand()
            stand.terminal.print("before anybody looked\r\n")
            let first = try await stand.look()
            let program = Task {
                for number in 0..<2000 {
                    stand.terminal.print("\(number) \u{1B}[1m\u{42F}\u{1B}[0m\r\n")
                    if number.isMultiple(of: 50) { await Task.yield() }
                }
            }
            #expect(await eventually { first.received > 1000 })
            let second = try await stand.look()
            await program.value
            #expect(await eventually { first.isUpToDate && second.isUpToDate })
            #expect(first.faults.isEmpty, "\(first.faults)")
            #expect(second.faults.isEmpty, "\(second.faults)")
            #expect(first.snapshots.count == 1 && second.snapshots.count == 1)
            #expect(stand.terminal.opened == 1)
        }

        @Test func clientThatFellBehindGetsASnapshotAndHoldsUpNobody() async throws {
            let stand = await Stand()
            let slow = try await stand.look()
            #expect(await eventually { slow.snapshots.count == 1 })
            stand.clock.advance(by: .seconds(1))
            let quick = try await stand.look()
            #expect(await eventually { quick.snapshots.count == 1 })
            #expect(slow.snapshots.count == 1)
            slow.reading.close()
            let line = [UInt8](repeating: 0x61, count: 10_000)
            for _ in 0..<300 {
                stand.terminal.print(line)
                #expect(await eventually { quick.isUpToDate })
            }
            #expect(quick.snapshots.count == 1)
            // Nothing is asked for a client that does not read.
            #expect(stand.terminal.copy?.requests == [.screen])
            stand.clock.advance(by: .seconds(1))
            slow.reading.open()
            #expect(await eventually { slow.isUpToDate })
            #expect(slow.snapshots.count == 2)
            #expect(slow.received < TerminalCopyLimits.queuedOutput)
            #expect(slow.faults.isEmpty, "\(slow.faults)")
            stand.terminal.print("on")
            #expect(await eventually { slow.isUpToDate && quick.isUpToDate })
            #expect(quick.faults.isEmpty, "\(quick.faults)")
        }

        @Test func connectionThatDroppedOutputGetsASnapshotOfANewEpoch() async throws {
            let stand = await Stand()
            let screen = try await stand.look()
            stand.terminal.print("one")
            #expect(await eventually { screen.isUpToDate })
            stand.clock.advance(by: .seconds(1))
            await screen.feed.resync()
            #expect(await eventually { screen.snapshots.count == 2 })
            #expect(screen.epochs == [1, 2])
            #expect(stand.terminal.copy?.requests == [.screen])
            #expect(screen.faults.isEmpty, "\(screen.faults)")
        }

        @Test func whatTheTerminalDroppedComesAsAScreenToAllInAnotherPlace() async throws {
            let stand = await Stand()
            let screens = [try await stand.look(), try await stand.look()]
            #expect(await eventually { screens.allSatisfy { $0.snapshots.count == 1 } })
            stand.terminal.print("one")
            #expect(await eventually { screens.allSatisfy(\.isUpToDate) })
            stand.terminal.snapping.close()
            stand.terminal.print("two")
            stand.terminal.dropOutput()
            stand.terminal.print("three")
            stand.terminal.snapping.open()
            #expect(await eventually { screens.allSatisfy(\.isUpToDate) })
            stand.terminal.print("four")
            #expect(await eventually { screens.allSatisfy(\.isUpToDate) })
            for screen in screens {
                #expect(screen.snapshots.count == 2)
                let places = screen.snapshots.map(\.offset)
                #expect(places[1] > places[0] + 3)
                #expect(screen.faults.isEmpty, "\(screen.faults)")
            }
        }

        @Test func snapshotsAreThreeASecond() async throws {
            let stand = await Stand()
            let screen = try await stand.look()
            #expect(await eventually { screen.snapshots.count == 1 })
            for count in 2...3 {
                await screen.feed.requestHistory()
                #expect(await eventually { screen.snapshots.count == count })
            }
            for _ in 0..<5 {
                await screen.feed.requestHistory()
                await screen.feed.resync()
            }
            #expect(await eventually { stand.clock.sleeping == 1 })
            stand.clock.advance(by: .milliseconds(999))
            #expect(stand.terminal.copy?.requests.count == 2)
            stand.clock.advance(by: .milliseconds(1))
            #expect(await eventually { screen.snapshots.count == 4 })
            await screen.leave()
            for _ in 1...2 { await (try await stand.look()).leave() }
            for _ in 0..<5 {
                let attaching = Task { try await stand.look() }
                #expect(await eventually { stand.clock.sleeping == 1 })
                attaching.cancel()
                _ = await attaching.result
                #expect(await eventually { stand.clock.sleeping == 0 })
            }
            async let back = stand.look()
            #expect(await eventually { stand.clock.sleeping == 1 })
            stand.clock.advance(by: .seconds(1))
            #expect(try await back.faults.isEmpty)
            #expect(stand.terminal.opened == 4)
        }

        @Test func newSizeIsToldAndBringsANewScreen() async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            _ = try await stand.takeControl(caller, size)
            let screen = try await stand.look(as: caller)
            #expect(await eventually { screen.snapshots.count == 1 })
            // Attaching asks for no size of its own.
            #expect(stand.terminal.holds == [size])
            #expect(await stand.engine.told.last?.state?.size == size)
            stand.clock.advance(by: .seconds(1))
            let wider = TerminalSize(cols: 90, rows: 40)
            try await stand.resize(caller, wider)
            #expect(await eventually { screen.snapshots.count == 2 })
            #expect(await stand.engine.told.last?.state?.size == wider)
            #expect(screen.faults.isEmpty, "\(screen.faults)")
        }

        // MARK: - The history

        @Test func historyComesInTheSameStreamToTheOneWhoAskedForIt() async throws {
            let stand = await Stand()
            stand.terminal.print([UInt8](repeating: 0x61, count: 700_000))
            let (reader, other) = (try await stand.look(), try await stand.lookAfterASecond())
            stand.clock.advance(by: .seconds(1))
            await reader.feed.requestHistory()
            #expect(await eventually { reader.snapshots.last?.scope == .scrollback })
            stand.terminal.print("on")
            #expect(await eventually { reader.isUpToDate && other.isUpToDate })
            #expect(other.snapshots.map(\.scope) == [.screen])
            for screen in [reader, other] { #expect(screen.faults.isEmpty, "\(screen.faults)") }
        }

        @Test func tailComesUnderTheFirstScreenAndLeavesTheOthersAlone() async throws {
            let stand = await Stand()
            for number in 0..<100 { stand.terminal.print("row \(number)\r\n") }
            let screen = try await stand.look()
            #expect(await eventually { screen.snapshots.count == 1 })
            let printing = Task {
                for number in 0..<500 {
                    stand.terminal.print("more \(number)\r\n")
                    if number.isMultiple(of: 20) { await Task.yield() }
                }
            }
            let tail = try await stand.look(historyRows: 40)
            await printing.value
            #expect(await eventually { tail.isUpToDate && screen.isUpToDate })
            #expect(tail.snapshots.map(\.scope) == [.tail(rows: 40)])
            #expect(screen.snapshots.map(\.scope) == [.screen])
            let whole = try await stand.look(historyRows: 600)
            #expect(await eventually { whole.isUpToDate })
            #expect(whole.snapshots.map(\.scope) == [.scrollback])
            for one in [screen, tail, whole] { #expect(one.faults.isEmpty, "\(one.faults)") }
        }

        @Test func firstClientGetsTheTailToo() async throws {
            let stand = await Stand()
            for number in 0..<100 { stand.terminal.print("row \(number)\r\n") }
            let first = try await stand.look(historyRows: 40)
            #expect(await eventually { first.snapshots.last?.scope == .tail(rows: 40) })
            #expect(first.faults.isEmpty, "\(first.faults)")
        }

        @Test func rowsOfATailHaveLimits() {
            let limit = TerminalLimits.mostRowsOfTail
            #expect(
                [Int.min, 0, 1, limit, limit + 1, .max].map(TerminalLimits.history) == [
                    .tail(rows: 1), .tail(rows: 1), .tail(rows: 1), .tail(rows: limit), .scrollback, .scrollback,
                ]
            )
        }

        enum Later: CaseIterable { case outputPastTheLimit, newSize }

        @Test(arguments: Later.allCases)
        func historyGoesToItsEndBeforeTheScreenAfterIt(later: Later) async throws {
            let stand = await Stand()
            stand.terminal.print([UInt8](repeating: 0x61, count: 700_000))
            let screen = try await stand.look()
            #expect(await eventually { screen.snapshots.count == 1 })
            stand.clock.advance(by: .seconds(1))
            screen.pauseIn(.scrollback)
            await screen.feed.requestHistory()
            #expect(await eventually { screen.snapshots.last?.scope == .scrollback })
            stand.clock.advance(by: .seconds(1))
            switch later {
            case .outputPastTheLimit:
                for _ in 0..<200 { stand.terminal.print([UInt8](repeating: 0x62, count: 10_000)) }
                #expect(await eventually { stand.terminal.copy?.isTaken == true })
            case .newSize:
                stand.terminal.hold(size)
                #expect(await eventually { stand.terminal.copy?.requests == [.scrollback, .screen] })
                #expect(await eventually { screen.feed.wanted == nil })
            }
            screen.reading.open()
            #expect(await eventually { screen.isUpToDate })
            #expect(screen.snapshots.map(\.scope) == [.screen, .scrollback, .screen])
            #expect(screen.faults.isEmpty, "\(screen.faults)")
        }

        @Test func newHistoryReplacesTheOneOnItsWay() async throws {
            let stand = await Stand()
            stand.terminal.print([UInt8](repeating: 0x61, count: 3_000_000))
            let screen = try await stand.look()
            #expect(await eventually { screen.snapshots.count == 1 })
            stand.clock.advance(by: .seconds(1))
            screen.pauseIn(.scrollback)
            await screen.feed.requestHistory()
            #expect(await eventually { screen.snapshots.count == 2 })
            stand.terminal.snapping.close()
            stand.clock.advance(by: .seconds(1))
            await screen.feed.requestHistory()
            await screen.feed.requestHistory()
            #expect(stand.terminal.copy?.requests == [.scrollback, .scrollback])
            stand.terminal.snapping.open()
            #expect(await eventually { screen.feed.wanted == nil })
            screen.reading.open()
            #expect(await eventually { screen.isUpToDate })
            #expect(screen.snapshots.map(\.scope) == [.screen, .scrollback, .scrollback])
            #expect(screen.received < 4_000_000)
            #expect(screen.faults.allSatisfy { $0 == CopyScreen.cutHistory })
            #expect(stand.terminal.copy?.requests == [.scrollback, .scrollback])
        }

        @Test func historyGoesInPartsWithOtherStreamsBetween() async throws {
            let feed = HandedFeed(snapshotOf: 60)
            let (clientEnd, hostEnd) = InMemoryTransport.pair()
            let host = FrameConnection(transport: hostEnd, role: .host, configuration: .inMemory)
            let wire = WatchedTransport.Frames()
            let watched = WatchedTransport(clientEnd, wire)
            let client = FrameConnection(transport: watched, role: .client, configuration: .inMemory)
            await host.start()
            let stream = LiveStream(id: 1, connection: host)
            await stream.dropsWhenLagging()
            let sending = Task { await TerminalService.forward(feed, to: stream) }
            // Nobody confirms anything yet: only the first part is on its way, and the chunk that waits for it to go.
            let part = TerminalLimits.partBytes / DataChunk.maximumBytes
            #expect(await eventually { feed.handed == part + 1 })
            #expect(await !eventually(looks: 20) { feed.handed > part + 1 })
            try host.send(DataChunk(stream: 2, offset: 0, flags: .end, bytes: Array("answer".utf8)))
            let (history, answer) = (await client.inboundStream(1), await client.inboundStream(2))
            await client.start()
            async let read: Void = { for try await _ in answer {} }()
            var received = 0
            for try await chunk in history { received += chunk.bytes.count }
            try await read
            await sending.value
            #expect(received == 60 * DataChunk.maximumBytes)
            let ends = wire.order.filter { if case .ended = $0 { true } else { false } }
            #expect(ends == [.ended(stream: 2), .ended(stream: 1)])
            await host.close()
            await client.close()
        }

        // MARK: - Control

        @Test func inputWithAnOldNumberNeverArrives() async throws {
            let stand = await Stand()
            let (first, second) = (await stand.caller(), await stand.caller())
            let screens = (try await stand.look(as: first), try await stand.lookAfterASecond(as: second))
            try first.type("a", under: 0)
            let old = try await stand.takeControl(first, size)
            try first.type("b", under: old)
            #expect(await eventually { stand.terminal.typed == "b" })
            let new = try await stand.takeControl(second, size)
            #expect(new > old)
            try first.type("c", under: old)
            try first.type("d", under: new)
            try second.type("e", under: new)
            #expect(await eventually { stand.terminal.typed == "be" })
            let again = try await stand.takeControl(first, size)
            try first.type("f", under: old)
            try first.type("g", under: again)
            #expect(await eventually { stand.terminal.typed.hasSuffix("g") })
            #expect(stand.terminal.typed == "beg")
            await #expect(throws: HostError.refused(.notInControl)) { try await stand.resize(second, size, under: new) }
            await #expect(throws: HostError.refused(.notInControl)) { try await stand.resize(first, size, under: old) }
            await #expect(throws: HostError.refused(.notInControl)) { try await stand.resize(first, size, under: nil) }
            withExtendedLifetime(screens) {}
        }

        @Test func onlyWhatReachesTheProgramCountsAsPressed() async throws {
            let stand = await Stand()
            let (first, second) = (await stand.caller(), await stand.caller())
            let screens = (try await stand.look(as: first), try await stand.lookAfterASecond(as: second))
            let old = try await stand.takeControl(first, size)
            try first.type("\u{1B}[200~pasted", under: old)
            #expect(await eventually { stand.terminal.typed.hasSuffix("pasted") })
            let new = try await stand.takeControl(second, size)
            try first.type("\r", under: old)
            try second.type("\r", under: new)
            #expect(await eventually { stand.terminal.typed.hasSuffix("pasted\r") })
            #expect(await eventually { await stand.engine.presses == [.text, .key(.enter)] })
            withExtendedLifetime(screens) {}
        }

        @Test func inputKeepsItsOrderAndStopsWhereControlPasses() async throws {
            let stand = await Stand()
            let (first, second) = (await stand.caller(), await stand.caller())
            let screen = try await stand.look(as: first)
            let old = try await stand.takeControl(first, size)
            let typing = Task {
                for number in 0..<2000 {
                    try first.type("\(number),", under: old)
                    if number.isMultiple(of: 20) { await Task.yield() }
                }
            }
            #expect(await eventually { stand.terminal.typed.count > 100 })
            _ = try await stand.takeControl(second, size)
            let typed = stand.terminal.typed
            try await typing.value
            let last = try await stand.takeControl(first, size)
            try first.type("end", under: last)
            #expect(await eventually { stand.terminal.typed.hasSuffix("end") })
            #expect(stand.terminal.typed == typed + "end")
            let numbers = typed.split(separator: ",").compactMap { Int($0) }
            #expect(numbers == Array(0..<numbers.count))
            withExtendedLifetime(screen) {}
        }

        @Test func sizesComeFourTimesASecondAndTheLastOneAlways() async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            _ = try await stand.takeControl(caller, size)
            for columns in 50...60 { try await stand.resize(caller, TerminalSize(cols: UInt16(columns), rows: 40)) }
            #expect(stand.terminal.holds == [size])
            #expect(await eventually { stand.clock.sleeping == 1 })
            stand.clock.advance(by: .milliseconds(249))
            #expect(stand.clock.sleeping == 1)
            stand.clock.advance(by: .milliseconds(1))
            #expect(await eventually { stand.terminal.holds.count == 2 })
            #expect(stand.terminal.holds.last == TerminalSize(cols: 60, rows: 40))
            stand.clock.advance(by: .milliseconds(250))
            try await stand.resize(caller, TerminalSize(cols: 1, rows: 1))
            #expect(stand.terminal.holds.last == TerminalSize(cols: 20, rows: 5))
            stand.clock.advance(by: .milliseconds(250))
            try await stand.resize(caller, TerminalSize(cols: 999, rows: 999))
            #expect(stand.terminal.holds.last == TerminalSize(cols: 300, rows: 200))
        }

        @Test func sizeThatWaitedIsNotAppliedOnceItsClientIsGone() async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            _ = try await stand.takeControl(caller, size)
            try await stand.resize(caller, TerminalSize(cols: 80, rows: 40))
            #expect(await eventually { stand.clock.sleeping == 1 })
            await stand.leave(caller)
            #expect(stand.terminal.holds == [size, nil])
            stand.clock.advance(by: .seconds(1))
            let next = await stand.caller()
            _ = try await stand.takeControl(next, size)
            #expect(await eventually { stand.terminal.holds.count == 3 })
            #expect(stand.terminal.holds == [size, nil, size])
        }

        @Test func whatIsToldIsTheStateAndNeverTheSameTwice() async throws {
            let stand = await Stand()
            let (first, second) = (await stand.caller(), await stand.caller())
            let screen = try await stand.look(as: first)
            #expect(await eventually { screen.snapshots.count == 1 })
            #expect(await stand.state?.size == FakeTerminal.windowSize)
            let other = try await stand.lookAfterASecond(as: second)
            #expect(await eventually { other.snapshots.count == 1 })
            let control = try await stand.takeControl(second, size)
            #expect(try await stand.takeControl(second, size) == control)
            #expect(await stand.engine.told.last?.state == stand.state)
            await other.leave()
            await screen.leave()
            #expect(await stand.state?.size == nil)
            let told = await stand.engine.told.map(\.state)
            #expect(await told.last == stand.state)
            #expect(zip(told, told.dropFirst()).allSatisfy { $0 != $1 })
        }

        @Test(arguments: [HostEngine.Peer.window, .socket])
        func clientWithTabsGivesTheTerminalBackToItsTabs(peer: HostEngine.Peer) async throws {
            let stand = await Stand()
            let (caller, tabs) = (await stand.caller(), await stand.caller(peer))
            let taken = try await stand.takeControl(caller, size)
            let given = try await stand.takeControl(tabs, TerminalSize(cols: 80, rows: 24))
            #expect(given > taken)
            #expect(await stand.state?.controller == nil)
            #expect(stand.terminal.holds == [size, nil])
        }

        enum Leaving: CaseIterable { case connection, stream, agent, terminal, owner }

        @Test(arguments: Leaving.allCases)
        func whoeverLeavesGivesTheTerminalBack(how: Leaving) async throws {
            let stand = await Stand()
            let (caller, window) = (await stand.caller(.device(Stand.device)), await stand.caller(.window))
            let screen = try await stand.look(as: caller)
            #expect(await eventually { screen.snapshots.count == 1 })
            let control = try await stand.takeControl(caller, size)
            #expect(await stand.state?.controller == TerminalController(device: .iPad))
            switch how {
            case .connection: await stand.leave(caller)
            case .stream: await screen.leave()
            case .agent: await stand.tell(.exited(code: 0))
            case .terminal: stand.terminal.finish()
            case .owner: #expect(try await stand.takeControl(window, size) > control)
            }
            #expect(await eventually { stand.terminal.holds == [size, nil] })
            try caller.type("late", under: control)
            if how == .agent {
                #expect(await stand.state == nil)
                #expect(await stand.engine.told.last?.state == nil)
            } else {
                #expect(await eventually { await stand.state?.controller == nil })
                #expect(try #require(await stand.state).control > control)
                #expect(await eventually { await stand.engine.told.last?.state == stand.state })
            }
            if how != .owner {
                #expect(await eventually { screen.hasEnded })
                #expect(await eventually { stand.terminal.copy?.isClosed == true })
            }
            #expect(stand.terminal.typed.isEmpty)
        }

        @Test func connectionThatIsGoneTakesNothing() async throws {
            let stand = await Stand()
            let (gone, leaving) = (await stand.caller(), await stand.caller())
            await stand.leave(gone)
            await #expect(throws: HostError.notFound) { try await stand.takeControl(gone, size) }
            await #expect(throws: HostError.notFound) { try await stand.look(as: gone) }
            #expect(stand.terminal.opened == 0)
            stand.terminal.opening.close()
            let attaching = Task { try await stand.look(as: leaving) }
            #expect(await eventually { await stand.engine.isFollowing })
            _ = try await stand.takeControl(leaving, size)
            await stand.leave(leaving)
            await #expect(throws: HostError.notFound) { try await attaching.value }
            stand.terminal.opening.open()
            #expect(await eventually { stand.terminal.copy.map(\.isClosed) ?? true })
            #expect(await stand.state?.controller == nil)
            #expect(await eventually { await !stand.engine.isFollowing })
        }

        // MARK: - The agents

        enum End: CaseIterable { case exited, notStarted, notFound, retired, leftItsShell, forgotten }

        @Test(arguments: End.allCases)
        func agentThatEndedClosesItsTerminal(how: End) async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            let screen = try await stand.look(as: caller)
            await stand.take(.sessionEnded(reason: .clear))
            #expect(await stand.state != nil)
            switch how {
            case .exited: await stand.tell(.exited(code: 1))
            case .notStarted: await stand.tell(.launchFailed)
            case .notFound: await stand.tell(.programMissing)
            case .retired: await stand.tell(.retired)
            case .leftItsShell: await stand.take(.sessionEnded(reason: .exit))
            case .forgotten: await stand.engine.isolated { $0.agentTerminals.agentGone(Stand.pane, on: $0) }
            }
            #expect(await stand.state == nil)
            #expect(await eventually { screen.hasEnded })
            #expect(await !stand.engine.isolated { $0.agentTerminals.type([27], toAgent: Stand.pane) })
            await #expect(throws: HostError.notFound) { try await stand.look(as: caller) }
            await #expect(throws: HostError.notFound) { try await stand.takeControl(caller, size) }
        }

        @Test func agentThatStartsAgainTakesNoInputOfItsLastRun() async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            _ = try await stand.look(as: caller)
            let old = try await stand.takeControl(caller, size)
            await stand.start(in: .direct(Stand.launch))
            let again = try await stand.lookAfterASecond(as: caller)
            let new = try await stand.takeControl(caller, size)
            #expect(new > old)
            try caller.type("old", under: old)
            try caller.type("new", under: new)
            #expect(await eventually { stand.terminal.typed == "new" })
            withExtendedLifetime(again) {}
        }

        @Test func agentThatEndedBeforeTheWordOfItsTerminalHasNone() async {
            let stand = await Stand()
            await stand.tell(.exited(code: 1))
            await stand.engine.isolated {
                $0.agentTerminals.runs(in: .direct(Stand.launch), agentID: Stand.pane, on: $0)
            }
            #expect(await stand.state == nil)
        }

        @Test func sessionIsTheOneTheAgentRunsIn() async throws {
            let stand = await Stand()
            #expect(await stand.state?.sessionId.rawValue == Stand.pane)
            let session = TerminalSessionID(rawValue: "of-the-machine")
            await stand.start(in: .session(session))
            #expect(await stand.engine.isolated { $0.agentTerminals.states.map(\.sessionId) } == [session])
        }

        @Test func terminalIsToldWhoseItIsUntilItsAgentEnds() async throws {
            let stand = await Stand()
            await stand.take(.sessionEnded(reason: .clear))
            await stand.take(.sessionEnded(reason: .clear))
            await stand.tell(.exited(code: 0))
            #expect(stand.terminal.owners == [Stand.agent(session: nil), Stand.agent(session: "s"), nil])
        }

        @Test func agentLeftByTheLastRunOfTheHostKeepsItsTerminalForItsOwner() async throws {
            let stand = await Stand(starts: false)
            let left = Stand.agent(session: "s")
            #expect(await stand.resume(left))
            #expect(await !stand.resume(left))
            #expect(await stand.state?.controller == nil)
            let caller = await stand.caller()
            _ = try await stand.takeControl(caller, size)
            let screen = try await stand.look(as: caller)
            #expect(await eventually { screen.snapshots.count == 1 })
            #expect(stand.terminal.owners.isEmpty)
            _ = await stand.engine.isolated { $0.agentTerminals.sessionEnded(stand.session, on: $0) }
            #expect(await stand.state == nil)
            #expect(await eventually { screen.hasEnded })
        }

        @Test func agentThatEndedOrStartedAnewSinceTheLastRunOfTheHostHasNoTerminalLeft() async {
            let ended = await Stand(starts: false)
            await ended.tell(.launched(withPrompt: false, session: "s"))
            await ended.tell(.exited(code: 0))
            #expect(await !ended.resume(Stand.agent(session: "s")))
            #expect(await ended.state == nil)
            let anew = await Stand(starts: false)
            await anew.start(in: .session(TerminalSessionID(rawValue: "new")))
            #expect(await !anew.resume(Stand.agent(session: "s")))
            #expect(await anew.engine.isolated { $0.agentTerminals.states.map(\.sessionId.rawValue) } == ["new"])
        }

        @Test func terminalThatDoesNotRunIsNotFound() async throws {
            let stand = await Stand()
            stand.terminal.finish()
            await #expect(throws: HostError.notFound) { try await stand.look() }
            let shell = TerminalSessionID(rawValue: "shell")
            await #expect(throws: HostError.notFound) { try await stand.look(at: shell) }
        }

        @Test func engineTypesWhoeverIsInControl() async throws {
            let stand = await Stand()
            let caller = await stand.caller()
            let control = try await stand.takeControl(caller, size)
            #expect(await stand.engine.isolated { $0.agentTerminals.type(Array("go".utf8), toAgent: Stand.pane) })
            #expect(stand.terminal.typed == "go")
            #expect(await stand.state?.control == control)
        }

        @Test(arguments: [HostEngine.Peer.window, .socket])
        func clientWithTabsAttachesToTheSessionItself(peer: HostEngine.Peer) async throws {
            let stand = await Stand()
            let window = await stand.caller(peer)
            await #expect(throws: HostError.notFound) { try await stand.look(as: window) }
            try await stand.resize(window, size, under: nil)
            #expect(stand.terminals.attached.withLock { $0 } == [stand.params(for: stand.session, input: 1)])
            #expect(stand.terminals.resized.withLock { $0 } == [size])
            #expect(stand.terminal.acts.isEmpty)
        }
    }

    // MARK: - The stand

    private actor TerminalsEngine: AgentTerminalsEngine {
        struct Told {
            let session: TerminalSessionID
            let state: AgentTerminalState?
        }

        let agentTerminals: EngineAgentTerminals
        nonisolated let terminals: any HostTerminals
        nonisolated let background = TaskBag()
        nonisolated let log = DrakkarLog.silent
        private(set) var told: [Told] = []
        private(set) var presses: [TerminalPress] = []
        var turns = AgentTurns()
        private var open: Set<ObjectIdentifier> = []

        init(terminals: any HostTerminals, clock: HandClock) {
            self.terminals = terminals
            var time = TerminalClock()
            time.now = { clock.now }
            time.sleep = { try await clock.sleep(for: $0) }
            agentTerminals = EngineAgentTerminals(clock: time)
        }

        deinit { background.cancelFollowing() }

        var isFollowing: Bool { !background.isEmpty }

        func opened(_ connection: ObjectIdentifier) { open.insert(connection) }

        func ended(_ connection: ObjectIdentifier) {
            open.remove(connection)
            agentTerminals.connectionGone(connection, on: self)
        }

        func take(_ fact: AgentTurnFact) {
            _ = turns.take(fact, of: Stand.pane, kind: .impliedAgent, now: Date())
            agentTerminals.take(fact, of: Stand.pane, on: self)
        }

        func turnEntry(of agentID: String) -> AgentTurns.Entry? { turns[agentID] }

        func workspace(ofAgent agentID: String) -> AgentWorkspace? { nil }

        func isOpen(_ connection: ObjectIdentifier) -> Bool { open.contains(connection) }

        func deviceKind(of peer: HostEngine.Peer) -> DeviceKind? { peer.device == Stand.device ? .iPad : nil }

        func terminalChanged(_ session: TerminalSessionID, to state: AgentTerminalState?) {
            told.append(Told(session: session, state: state))
        }

        func pressed(_ presses: [TerminalPress], ofAgent agentID: String) { self.presses += presses }
    }

    private struct Stand {
        static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        static let launch = DirectLaunch(command: nil, environment: [:], cwd: nil)
        static let device = HostEngine.DeviceID(rawValue: "tablet")

        let terminals = PlayedAgentTerminals()
        let clock = HandClock()
        let engine: TerminalsEngine
        let session = TerminalSessionID(rawValue: Stand.pane)
        var terminal: FakeTerminal { terminals.terminal }

        init(starts: Bool = true) async {
            engine = TerminalsEngine(terminals: terminals, clock: clock)
            if starts { await start(in: .direct(Self.launch)) }
        }

        static func agent(session: String?) -> TerminalAgent {
            TerminalAgent(agentID: pane, kind: .impliedAgent, sessionID: session, workspace: nil)
        }

        func resume(_ agent: TerminalAgent) async -> Bool {
            let session = session
            return await engine.isolated { $0.agentTerminals.resumes(agent, in: session, on: $0) }
        }

        func start(in launch: TerminalLaunch) async {
            await engine.take(.launched(withPrompt: false, session: nil))
            await engine.isolated { $0.agentTerminals.runs(in: launch, agentID: Self.pane, on: $0) }
        }

        var state: AgentTerminalState? {
            get async {
                let session = session
                return await engine.isolated { $0.agentTerminals.states.first { $0.sessionId == session } }
            }
        }

        func tell(_ fact: AgentTurnFact) async { await engine.take(fact) }

        func take(_ kind: AgentEvent.Kind) async {
            let event = AgentEvent(agent: .impliedAgent, paneID: Self.pane, sessionID: "s", kind: kind)
            await engine.isolated { $0.agentTerminals.take(event, of: Self.pane, on: $0) }
        }

        func caller(_ peer: HostEngine.Peer = .responder) async -> Caller {
            let caller = await Caller(peer)
            await engine.opened(caller.client.connection)
            return caller
        }

        func leave(_ caller: Caller) async { await engine.ended(caller.client.connection) }

        func params(
            for session: TerminalSessionID,
            input: UInt32,
            historyRows: Int? = nil
        ) -> TerminalAttachParams {
            TerminalAttachParams(
                sessionId: session,
                resume: TerminalPosition(epoch: 1, offset: 7),
                size: TerminalSize(cols: 30, rows: 10),
                inputStream: input,
                historyRows: historyRows
            )
        }

        func look(
            as given: Caller? = nil,
            at session: TerminalSessionID? = nil,
            historyRows: Int? = nil
        ) async throws -> CopyScreen {
            let caller = if let given { given } else { await caller() }
            let params = params(for: session ?? self.session, input: caller.nextInput(), historyRows: historyRows)
            let input = await caller.host.inboundStream(params.inputStream)
            let feed = try await engine.attachTerminal(params, input: input, by: caller.client)
            return CopyScreen(try #require(feed as? TerminalCopyFeed), of: terminal, for: caller)
        }

        func lookAfterASecond(as caller: Caller? = nil) async throws -> CopyScreen {
            clock.advance(by: .seconds(1))
            return try await look(as: caller)
        }

        func takeControl(_ caller: Caller, _ size: TerminalSize) async throws -> UInt32 {
            let control = try await engine.takeControl(
                TerminalControlTakeParams(sessionId: session, size: size),
                by: caller.client
            )
            caller.control.withLock { $0 = control }
            return control
        }

        func resize(_ caller: Caller, _ size: TerminalSize) async throws {
            try await resize(caller, size, under: caller.control.withLock { $0 })
        }

        func resize(_ caller: Caller, _ size: TerminalSize, under control: UInt32?) async throws {
            let params = TerminalResizeParams(sessionId: session, size: size, control: control)
            try await engine.resizeTerminal(params, by: caller.client)
        }
    }

    extension FrameConnection.Configuration {
        fileprivate static var inMemory: Self {
            var configuration = Self()
            configuration.pingInterval = nil
            return configuration
        }
    }

    private final class HandedFeed: TerminalFeed {
        private let count: Int
        private let next = Mutex(0)

        init(snapshotOf count: Int) { self.count = count }

        var handed: Int { next.withLock { $0 } }
        var partBytes: Int? { TerminalLimits.partBytes }
        var chunks: AsyncStream<DataChunk> {
            AsyncStream {
                let isLeft = self.next.withLock { next in
                    guard next < self.count else { return false }
                    next += 1
                    return true
                }
                guard isLeft else { return nil }
                let bytes = [UInt8](repeating: 0x61, count: DataChunk.maximumBytes)
                return DataChunk(stream: 0, epoch: 1, offset: 0, flags: .snapshot, bytes: bytes)
            }
        }

        func resync() async {}
        func detach() async {}
    }

    private final class Caller: Sendable {
        let host: FrameConnection
        let client: TerminalClient
        let control = Mutex<UInt32?>(nil)
        private let own: FrameConnection
        private let input = Mutex<UInt32>(0)

        init(_ peer: HostEngine.Peer) async {
            let (clientEnd, hostEnd) = InMemoryTransport.pair()
            host = FrameConnection(transport: hostEnd, role: .host, configuration: .inMemory)
            own = FrameConnection(transport: clientEnd, role: .client, configuration: .inMemory)
            client = TerminalClient(connection: ObjectIdentifier(host), origin: UUID().uuidString, peer: peer)
            await host.start()
            await own.start()
        }

        func nextInput() -> UInt32 {
            input.withLock { input in
                input += 1
                return input
            }
        }

        func type(_ text: String, under control: UInt32) throws {
            let (stream, bytes) = (input.withLock { $0 }, Array(text.utf8))
            try own.send(DataChunk(stream: stream, epoch: control, offset: 0, flags: .input, bytes: bytes))
        }
    }

    private final class CopyScreen: Sendable {
        struct Snapshot {
            let scope: TerminalSnapshotScope
            let epoch: UInt32
            let offset: UInt64
        }

        private struct State {
            var snapshots: [Snapshot] = []
            var faults: [String] = []
            var received = 0
            var position = 0
            var missing = 0
            var offset: UInt64 = 0
            var hasEnded = false
            var pausesIn: TerminalSnapshotScope?
        }

        static let cutHistory = "a history was cut"

        let feed: TerminalCopyFeed
        let reading = Latch(isOpen: true)
        private let state = Mutex(State())
        private let terminal: FakeTerminal
        private let caller: Caller
        private let task = Mutex<Task<Void, Never>?>(nil)

        init(_ feed: TerminalCopyFeed, of terminal: FakeTerminal, for caller: Caller) {
            self.feed = feed
            self.terminal = terminal
            self.caller = caller
            let (chunks, reading) = (feed.chunks, reading)
            task.withLock {
                $0 = Task { [weak self] in
                    for await chunk in chunks {
                        self?.take(chunk)
                        await reading.wait()
                    }
                    self?.state.withLock { $0.hasEnded = true }
                }
            }
        }

        deinit { task.withLock { $0?.cancel() } }

        var snapshots: [Snapshot] { state.withLock { $0.snapshots } }
        var epochs: [UInt32] { snapshots.map(\.epoch) }
        var faults: [String] { state.withLock { $0.faults } }
        var received: Int { state.withLock { $0.received } }
        var hasEnded: Bool { state.withLock { $0.hasEnded } }
        var isUpToDate: Bool {
            let printed = terminal.printed.count
            return state.withLock { !$0.snapshots.isEmpty && $0.missing == 0 && $0.position == printed }
        }

        func pauseIn(_ scope: TerminalSnapshotScope) { state.withLock { $0.pausesIn = scope } }

        func leave() async { await feed.detach() }

        private func take(_ chunk: DataChunk) {
            let printed = terminal.printed
            state.withLock { state in
                state.received += chunk.bytes.count
                if chunk.flags.contains(.snapshot) {
                    if chunk.epoch == state.snapshots.last?.epoch {
                        state.missing -= chunk.bytes.count
                    } else {
                        start(chunk, &state)
                    }
                    return
                }
                if state.missing != 0 { state.faults.append("output inside a snapshot") }
                if chunk.epoch != state.snapshots.last?.epoch { state.faults.append("output of another epoch") }
                if chunk.offset != state.offset { state.faults.append("offset \(chunk.offset), not \(state.offset)") }
                let end = state.position + chunk.bytes.count
                if end > printed.count || Array(printed[state.position..<end]) != chunk.bytes {
                    state.faults.append("other output than after \(state.position)")
                }
                state.position = end
                state.offset += UInt64(chunk.bytes.count)
            }
        }

        private func start(_ chunk: DataChunk, _ state: inout State) {
            if state.missing != 0 { state.faults.append(Self.cutHistory) }
            let head = chunk.bytes.prefix { $0 != UInt8(ascii: ">") }
            let words = (String(validating: head.dropFirst(), as: UTF8.self) ?? "").split(separator: " ")
            let numbers = words.dropFirst().compactMap { Int($0) }
            guard chunk.epoch > state.snapshots.last?.epoch ?? 0, let position = numbers.first else {
                state.faults.append("no start of a snapshot")
                return
            }
            let held: Int
            let scope: TerminalSnapshotScope
            switch words[0] {
            case "screen": (scope, held) = (.screen, 0)
            case "tail": (scope, held) = (.tail(rows: 40), numbers.last ?? 0)
            default: (scope, held) = (.scrollback, position)
            }
            if chunk.flags.contains(.hasEarlier) != (words[0] == "tail") { state.faults.append("a wrong flag") }
            state.snapshots.append(Snapshot(scope: scope, epoch: chunk.epoch, offset: chunk.offset))
            state.position = position
            state.offset = chunk.offset
            state.missing = head.count + 1 + held - chunk.bytes.count
            if state.pausesIn == scope {
                state.pausesIn = nil
                reading.close()
            }
        }
    }
#endif
