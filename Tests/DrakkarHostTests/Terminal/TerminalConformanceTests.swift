import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

extension HostKind {
    /// The hosts that run terminals in sessions of their own, the Linux ones.
    static var runningSessions: [HostKind] { allCases.filter { $0 != .inProcess } }
}

extension HostSuites {
    /// What every host's `terminal.*` does: this Mac's hands the surface its command, a server runs a session
    /// that a client attaches to, leaves and comes back to.
    @Suite(.hangGuard)
    struct TerminalConformanceTests {
        static let size = TerminalSize(cols: 100, rows: 30)

        func connectedClient(of host: any HostUnderTest) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "terminal", name: "Terminal"),
                    requiresExactBuild: true
                )
            )
            try await client.connect(over: try await host.connect())
            return client
        }

        func open(_ command: [String], on client: HostClient) async throws -> TerminalSessionID {
            let params = TerminalOpenParams(
                cwd: nil,
                command: command,
                environment: ["LANG": "C.UTF-8"],
                size: Self.size
            )
            guard case .session(let id) = try await client.call(.terminalOpen, params) else {
                throw FixtureError(description: "A server's terminal.open gave no session.")
            }
            return id
        }

        @Test
        func thisMacHandsTheSurfaceItsCommand() async throws {
            let host = try HostKind.inProcess.start()
            let client = try await connectedClient(of: host)
            let params = TerminalOpenParams(
                cwd: "/tmp",
                command: ["zsh", "-l"],
                environment: ["A": "1"],
                size: Self.size
            )
            let launch = try await client.call(.terminalOpen, params)
            #expect(launch == .direct(DirectLaunch(command: ["zsh", "-l"], environment: ["A": "1"], cwd: "/tmp")))
            let attach = TerminalAttachParams(
                sessionId: TerminalSessionID(rawValue: "absent"),
                resume: nil,
                size: Self.size,
                inputStream: 1
            )
            await #expect(throws: HostError.notFound) { try await client.call(.terminalAttach, attach) }
        }

        @Test(arguments: HostKind.runningSessions)
        func attachedClientSeesTheProgramAndTypesIntoIt(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let id = try await open(["sh", "-c", "printf 'ready\\n'; exec cat"], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { screen.text.contains("ready") })
            #expect(screen.snapshots == 1)
            try screen.type("hello\r")
            #expect(await eventually { screen.text.contains("hello") })
            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            #expect(await eventually { screen.ended })
            #expect(
                await eventually {
                    await (try? client.call(.terminalList, Empty()))?.contains { $0.sessionId == id } == false
                }
            )
        }

        @Test(arguments: HostKind.runningSessions)
        func clientThatComesBackInsideTheRingGetsOnlyWhatItMissed(kind: HostKind) async throws {
            let host = try kind.start()
            let first = try await connectedClient(of: host)
            let id = try await open(
                ["sh", "-c", "printf 'one\\n'; read line; printf 'two %s\\n' \"$line\"; exec cat"],
                on: first
            )
            let before = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: first)
            #expect(await eventually { before.text.contains("one") })
            let position = try #require(before.position)
            await first.disconnect()
            // The session runs on without a client, and its output waits in the ring.
            let second = try await connectedClient(of: host)
            let typing = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: second)
            try typing.type("x\r")
            #expect(await eventually { typing.text.contains("two x") })
            let after = try await TerminalScreen.attach(id, resume: position, size: Self.size, on: second)
            #expect(await eventually { after.text.contains("two x") })
            #expect(after.snapshots == 0)
            #expect(after.firstOffset == position.offset)
            #expect(after.epochs == [position.epoch])
            _ = try await second.call(.terminalClose, TerminalCloseParams(sessionId: id))
        }

        @Test(arguments: HostKind.runningSessions)
        func clientFromElsewhereGetsASnapshotOfANewEpoch(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let id = try await open(["sh", "-c", "printf 'ready\\n'; exec cat"], on: client)
            let first = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { first.text.contains("ready") })
            let epoch = try #require(first.epochs.first)
            let stranger = TerminalPosition(epoch: epoch + 1000, offset: 0)
            let second = try await TerminalScreen.attach(id, resume: stranger, size: Self.size, on: client)
            #expect(await eventually { second.text.contains("ready") })
            #expect(second.snapshots == 1)
            #expect(try #require(second.epochs.first) > epoch)
            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
        }

        @Test(arguments: HostKind.runningSessions)
        func programGetsTheSizeOfTheSurface(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let id = try await open(["sh", "-c", "stty size; read line; stty size"], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { screen.text.contains("30 100") })
            let wider = TerminalSize(cols: 120, rows: 40)
            _ = try await client.call(.terminalResize, TerminalResizeParams(sessionId: id, size: wider))
            try screen.type("\r")
            #expect(await eventually { screen.text.contains("40 120") })
            #expect(await eventually { screen.ended })
        }

        @Test(arguments: HostKind.runningSessions)
        func folderThatIsNotAPathIsRefused(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let params = TerminalOpenParams(cwd: "projects", command: ["true"], environment: [:], size: Self.size)
            await #expect(throws: HostError.refused(HostError.RefusalReason(rawValue: "relativeFolder"))) {
                try await client.call(.terminalOpen, params)
            }
        }

        @Test(arguments: HostKind.runningSessions)
        func sessionOfAProgramThatEndsEndsItsStream(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let id = try await open(["sh", "-c", "read line; printf 'bye\\n'"], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            try screen.type("\r")
            #expect(await eventually { screen.ended })
            #expect(screen.text.contains("bye"))
            await #expect(throws: HostError.notFound) {
                try await client.call(.terminalResize, TerminalResizeParams(sessionId: id, size: Self.size))
            }
        }
    }
}

/// What a client attached to a session sees: the bytes, the epochs and snapshots, and where its screen is.
final class TerminalScreen: Sendable {
    private let seen: Seen
    private let input: OutboundStream
    private let typed = Mutex<UInt64>(0)
    private let reading: Task<Void, Never>

    private init(stream: InboundStream, input: OutboundStream) {
        let seen = Seen()
        self.seen = seen
        self.input = input
        reading = Task {
            do {
                for try await chunk in stream {
                    seen.take(chunk)
                }
            } catch {}
            seen.finish()
        }
    }

    /// Attaches to a session and reads its stream from then on.
    static func attach(
        _ id: TerminalSessionID,
        resume: TerminalPosition?,
        size: TerminalSize,
        on client: HostClient
    ) async throws -> TerminalScreen {
        let (_, streams) = try await client.open { inputStream in
            (
                RPCMethod.terminalAttach,
                TerminalAttachParams(sessionId: id, resume: resume, size: size, inputStream: inputStream)
            )
        }
        return TerminalScreen(stream: streams.inbound, input: streams.outbound)
    }

    deinit {
        reading.cancel()
    }

    var text: String { seen.state.withLock { String(validating: $0.bytes, as: UTF8.self) ?? "" } }
    var epochs: [UInt32] { seen.state.withLock { $0.epochs } }
    var snapshots: Int { seen.state.withLock { $0.snapshots } }
    var firstOffset: UInt64? { seen.state.withLock { $0.firstOffset } }
    var position: TerminalPosition? { seen.state.withLock { $0.position } }
    var ended: Bool { seen.state.withLock { $0.ended } }
    var gaps: [String] { seen.state.withLock { $0.gaps } }
    /// The bytes of output that came, snapshots included.
    var received: Int { seen.state.withLock { $0.bytes.count } }

    func type(_ text: String) throws {
        let bytes = Array(text.utf8)
        let offset = typed.withLock { offset in
            defer { offset += UInt64(bytes.count) }
            return offset
        }
        try input.send(bytes, at: offset, flags: .input)
    }
}

/// What the screen's reading task saw.
private final class Seen: Sendable {
    struct State {
        var bytes: [UInt8] = []
        var epochs: [UInt32] = []
        var snapshots = 0
        var firstOffset: UInt64?
        var position: TerminalPosition?
        var ended = false
        /// Chunks that did not start where the one before them of the same epoch ended.
        var gaps: [String] = []
    }

    let state = Mutex(State())

    func take(_ chunk: DataChunk) {
        state.withLock { seen in
            if chunk.flags.contains(.end) { seen.ended = true }
            guard !chunk.flags.contains(.end) || !chunk.bytes.isEmpty else { return }
            if seen.epochs.last != chunk.epoch { seen.epochs.append(chunk.epoch) }
            if seen.firstOffset == nil { seen.firstOffset = chunk.offset }
            if !chunk.flags.contains(.snapshot), let position = seen.position, position.epoch == chunk.epoch,
                position.offset != chunk.offset
            {
                seen.gaps.append("epoch \(chunk.epoch): \(position.offset) then \(chunk.offset)")
            }
            if chunk.flags.contains(.snapshot) {
                if seen.position?.epoch != chunk.epoch { seen.snapshots += 1 }
                seen.position = TerminalPosition(epoch: chunk.epoch, offset: chunk.offset)
            } else {
                seen.position = TerminalPosition(epoch: chunk.epoch, offset: chunk.offset + UInt64(chunk.bytes.count))
            }
            seen.bytes += chunk.bytes
        }
    }

    func finish() {
        state.withLock { $0.ended = true }
    }
}
