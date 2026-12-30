import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceTerminalTests {
    enum Machine: CaseIterable, Sendable { case mac, server }

    private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
    private static let device = HostEngine.DeviceID(rawValue: "one")
    private let session = TerminalSessionID(rawValue: Self.pane)
    private let shell = TerminalSessionID(rawValue: "0d8f5b9e-3f43-4c57-9d0e-6a1b2c3d4e5f")
    private let absent = TerminalSessionID(rawValue: "absent")
    private let size = TerminalSize(cols: 49, rows: 40)

    private struct Stand {
        let terminals = PlayedAgentTerminals()
        let mac: MacWithDevices
        let paired: MacWithDevices.Paired
        let server: ServerWithDevices?
        let host: InProcessHost
        let window: HostClient
        let connection: PhoneRelayConnection
        let device: HostClient

        init(on machine: Machine) async throws {
            mac = try await MacWithDevices(terminals: terminals)
            paired = try await mac.pair(try mac.phone())
            switch machine {
            case .mac:
                (server, host, window) = (nil, mac.host, mac.window)
                (connection, device) = try await mac.client(of: paired)
            case .server:
                let server = try ServerWithDevices(network: mac.network, terminals: terminals)
                let (known, window) = try await server.given(by: mac)
                (self.server, self.window, host) = (server, window, server.host)
                let paired = paired
                try #require(await eventually { try await server.isIn(paired) })
                connection = try await paired.phone.enter(paired.mac)
                device = try await paired.call(known, on: connection)
            }
        }

        var terminal: FakeTerminal { terminals.terminal }
    }

    private func start(on window: HostClient, of host: InProcessHost) async throws {
        try await window.startAgent(in: Self.pane)
        #expect(await eventually { await host.engine.isolated { !$0.agentTerminals.states.isEmpty } })
    }

    private func attach(_ session: TerminalSessionID, on client: HostClient) async throws -> TerminalScreen {
        try await TerminalScreen.attach(session, resume: nil, size: size, on: client)
    }

    private func take(_ session: TerminalSessionID, by client: HostClient) async throws -> UInt32 {
        try await client.call(.terminalControlTake, TerminalControlTakeParams(sessionId: session, size: size)).control
    }

    private func paste(into session: TerminalSessionID, by client: HostClient) async throws -> String {
        try await client.call(uploading: [1]) { stream in
            (.terminalPasteUpload, TerminalPasteParams(sessionId: session, name: "a.png", upload: stream))
        }.path
    }

    private func state(in news: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator) async throws
        -> AgentTerminalState?
    {
        while let delivery = try await news.next() {
            if case .event(let event) = delivery, case .terminalChanged(let state) = event.body { return state }
        }
        return nil
    }

    private func isNoTerminal(_ id: TerminalSessionID, to device: HostClient) async {
        await #expect(throws: HostError.notFound) { try await attach(id, on: device) }
        await #expect(throws: HostError.notFound) { try await take(id, by: device) }
        await #expect(throws: HostError.notFound) { try await paste(into: id, by: device) }
        for control in [nil, UInt32(1)] {
            await #expect(throws: HostError.notFound) {
                try await device.call(
                    .terminalResize,
                    TerminalResizeParams(sessionId: id, size: size, control: control)
                )
            }
        }
        await #expect(throws: HostError.notFound) {
            try await device.call(.terminalSignal, TerminalSignalParams(sessionId: id, signal: .kill))
        }
        await #expect(throws: HostError.notFound) {
            try await device.call(.terminalSnapshot, TerminalSnapshotParams(sessionId: id, streamId: 1))
        }
    }

    @Test(arguments: Machine.allCases)
    func pairedDeviceRunsTheTerminalOfAnAgentAndSeesNoShell(on machine: Machine) async throws {
        let stand = try await Stand(on: machine)
        let (device, terminal) = (stand.device, stand.terminal)
        let startedAt = Timestamp(Date(timeIntervalSince1970: 7))
        stand.terminals.running.withLock { running in
            running = [shell, session].map { TerminalSessionInfo(sessionId: $0, startedAt: startedAt) }
        }
        var news = await device.events(DeviceRights.topics).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await news.next() else {
            Issue.record("The device got no snapshot.")
            return
        }
        #expect(Set(snapshots.map(\.topic)) == DeviceRights.topics)
        #expect(try await device.call(.terminalList, Empty()).isEmpty)

        try await start(on: stand.window, of: stand.host)
        let started = try #require(try await state(in: &news))
        #expect(started.sessionId == session && started.controller == nil)
        let own = TerminalSessionInfo(sessionId: session, startedAt: startedAt)
        #expect(try await device.call(.terminalList, Empty()) == [own])
        #expect(try await stand.window.call(.terminalList, Empty()).map(\.sessionId) == [shell, session])
        for id in [shell, absent] { await isNoTerminal(id, to: device) }
        #expect(stand.terminals.signals.withLock { $0 }.isEmpty && stand.terminals.pasted.withLock { $0 }.isEmpty)

        terminal.print("long ago")
        let control = try await take(session, by: device)
        let taken = try #require(try await state(in: &news))
        #expect(taken.control == control)
        #expect(taken.controller == TerminalController(device: machine == .mac ? .iPhone : nil))
        let screen = try await attach(session, on: device)
        #expect(await eventually { screen.snapshots == 1 })
        try screen.type("stale", under: control - 1)
        try screen.type("a", under: control)
        #expect(await eventually { terminal.typed == "a" })
        terminal.print("now")
        #expect(await eventually { screen.text.contains("now") })
        #expect(!screen.text.contains("long ago"))
        let history = TerminalSnapshotParams(sessionId: session, streamId: screen.streamId)
        _ = try await device.call(.terminalSnapshot, history)
        #expect(await eventually { screen.text.contains("long ago") })
        let interrupt = TerminalSignalParams(sessionId: session, signal: .interrupt)
        _ = try await device.call(.terminalSignal, interrupt)
        #expect(stand.terminals.signals.withLock { $0 } == [interrupt])
        #expect(try await paste(into: session, by: device) == "/sessions/\(session)/a.png")

        _ = try await device.call(
            .terminalDetach,
            TerminalDetachParams(sessionId: session, streamId: screen.streamId)
        )
        #expect(await eventually { screen.ended })
        #expect(await eventually { terminal.holds == [size, nil] })
        #expect(screen.gaps.isEmpty)
        #expect(try await device.snapshot(of: .terminals, as: [AgentTerminalState].self).map(\.controller) == [nil])
        #expect(terminal.typed == "a")
    }

    @Test(arguments: Machine.allCases)
    func removedDeviceLosesTheTerminalAndItsOwnerGetsItBack(on machine: Machine) async throws {
        let stand = try await Stand(on: machine)
        try await start(on: stand.window, of: stand.host)
        let control = try await take(session, by: stand.device)
        let screen = try await attach(session, on: stand.device)
        try screen.type("a", under: control)
        #expect(await eventually { stand.terminal.typed == "a" })

        try await stand.mac.call(.remove(device: stand.paired.id))
        #expect(await eventually { stand.terminal.holds == [size, nil] })
        #expect(await eventually { stand.terminal.copy?.isClosed == true })
        try? screen.type("b", under: control)
        #expect(await eventually { screen.ended })
        #expect(await eventually { await stand.host.engine.connectedDevices.isEmpty })
        let states = try await stand.window.snapshot(of: .terminals, as: [AgentTerminalState].self)
        #expect(states.map(\.controller) == [nil] && states.map(\.size) == [nil])
        #expect(stand.terminal.typed == "a")
    }

    @Test func inputOfADeviceStopsTheMomentItIsRemoved() async throws {
        let terminals = PlayedAgentTerminals()
        let host = InProcessHost(
            platform: RecordingPlatform(terminals: terminals),
            liveSessions: { AsyncStream { _ in } }
        )
        try await start(on: try await MacWithDevices.client(of: host, as: .window), of: host)
        let device = try await MacWithDevices.client(of: host, as: .device(Self.device))
        _ = try await take(session, by: device)
        let screen = try await attach(session, on: device)
        let left = await host.engine.isolated { engine in
            engine.cut(Self.device)
            return engine.agentTerminals.states.map(\.controller)
        }
        #expect(left == [nil])
        #expect(terminals.terminal.holds == [size, nil])
        #expect(await eventually { screen.ended })
    }

    @Test func deviceLooksAtOnlySoManyTerminalsAtOnce() async throws {
        let terminals = PlayedAgentTerminals()
        let host = InProcessHost(
            platform: RecordingPlatform(terminals: terminals),
            liveSessions: { AsyncStream { _ in } }
        )
        try await start(on: try await MacWithDevices.client(of: host, as: .window), of: host)
        let device = try await MacWithDevices.client(of: host, as: .device(Self.device))
        var screens: [TerminalScreen] = []
        for _ in 0..<DeviceRights.mostTerminals { screens.append(try await attach(session, on: device)) }
        await #expect(throws: HostError.refused(.tooMuchAtOnce)) { try await attach(session, on: device) }
        let other = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "other"))
        screens.append(try await attach(session, on: try await MacWithDevices.client(of: host, as: other)))
        _ = try await device.call(
            .terminalDetach,
            TerminalDetachParams(sessionId: session, streamId: screens[0].streamId)
        )
        #expect(await eventually { screens[0].ended })
        #expect(await eventuallyRead { try? await attach(session, on: device) } != nil)
    }

    @Test func macKeepsTheFilesOfADeviceForItsAgentsAlone() async throws {
        let terminal = FakeTerminal()
        let session = session
        let folder = try TempFolder()
        let pastes = PastedFiles(folder: folder.url)
        let host = InProcessHost(
            platform: RecordingPlatform(
                terminals: DirectTerminals(pastes: pastes) { $0 == session ? terminal : nil }
            ),
            liveSessions: { AsyncStream { _ in } }
        )
        try await start(on: try await MacWithDevices.client(of: host, as: .window), of: host)
        let device = try await MacWithDevices.client(of: host, as: .device(Self.device))
        #expect(try await device.call(.terminalList, Empty()).map(\.sessionId) == [session])
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            try await device.call(.terminalSignal, TerminalSignalParams(sessionId: session, signal: .interrupt))
        }
        let first = try await paste(into: session, by: device)
        let second = try await paste(into: session, by: device)
        #expect(first != second && [first, second].allSatisfy { $0.hasSuffix("/a.png") })
        #expect(FileManager.default.contents(atPath: second) == Data([1]))
        let attributes = try FileManager.default.attributesOfItem(atPath: second)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(terminal.typed.isEmpty)
        #expect(try await read(second, by: device) == [1])
        for path in ["/etc/hosts", "\(second)x", "\(second)/../../../../../etc/hosts"] {
            await #expect(throws: HostError.notFound) { try await read(path, by: device) }
        }
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await device.call(uploading: [UInt8](repeating: 0, count: TerminalPaste.limit + 1)) { stream in
                (.terminalPasteUpload, TerminalPasteParams(sessionId: session, name: "a", upload: stream))
            }
        }
        await isNoTerminal(shell, to: device)
    }

    @Test func aDeviceReadsOnlySoManyFilesAtOnce() async throws {
        let folder = try TempFolder()
        let pastes = PastedFiles(folder: folder.url.appending(path: "files"))
        let bytes = (0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) }
        let path = try pastes.keep(bytes, named: "a")
        let host = InProcessHost(platform: RecordingPlatform(terminals: DirectTerminals(pastes: pastes)))
        let device = try await MacWithDevices.client(of: host, as: .device(Self.device))
        var streams: [InboundStream] = []
        for _ in 0..<DeviceRights.mostFilesOnTheirWay {
            streams.append(try await device.open(.agentFileRead, AgentFileReadParams(path: path)).stream)
        }
        await #expect(throws: HostError.refused(.tooMuchAtOnce)) { try await read(path, by: device) }
        // Together: what one stream has not taken holds the window of the connection.
        try await withThrowingTaskGroup { group in
            for stream in streams {
                group.addTask { try await StreamedAnswer.readBytes(from: stream, byteLimit: TerminalPaste.limit) }
            }
            for try await read in group { #expect(read == bytes) }
        }
        #expect(await eventuallyRead { try? await read(path, by: device) } == bytes)
    }

    private func read(_ path: String, by device: HostClient) async throws -> [UInt8] {
        let stream = try await device.open(.agentFileRead, AgentFileReadParams(path: path)).stream
        return try await StreamedAnswer.readBytes(from: stream, byteLimit: TerminalPaste.limit)
    }
}
