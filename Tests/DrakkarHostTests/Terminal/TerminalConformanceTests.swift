import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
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
    @Suite(HangGuard.linuxHost)
    struct TerminalConformanceTests {
        static let size = TerminalSize(cols: 100, rows: 30)

        func connectedClient(of host: any HostUnderTest) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "terminal", name: "Terminal"),
                    requiresExactBuild: true
                ),
                configuration: .linuxTests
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

        /// An agent's start as a client asks for it.
        static func agent(_ command: [String]) -> AgentStartParams {
            AgentStartParams(
                agent: .claude,
                sessionID: "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10",
                cwd: "/tmp",
                command: command,
                commandLine: command.map { "'\($0)'" }.joined(separator: " "),
                environment: ["LANG": "C.UTF-8", "DRAKKAR_AGENT_ID": "pane-1"],
                size: size
            )
        }

        @Test
        func thisMacHandsTheSurfaceItsAgentsCommandLine() async throws {
            // Held to the end: the engine in this process goes with its last holder.
            let host = try HostKind.inProcess.start()
            let client = try await connectedClient(of: host)
            let launch = try await client.call(.agentStart, Self.agent(["claude", "--session-id", "x"]))
            #expect(
                launch
                    == .direct(
                        DirectLaunch(
                            command: ["claude", "--session-id", "x"],
                            commandLine: "'claude' '--session-id' 'x'",
                            environment: ["LANG": "C.UTF-8", "DRAKKAR_AGENT_ID": "pane-1"],
                            cwd: "/tmp"
                        )
                    )
            )
        }

        @Test(arguments: HostKind.runningSessions)
        func aServerRunsAnAgentInASessionOfItsOwn(kind: HostKind) async throws {
            let host = try kind.start()
            let client = try await connectedClient(of: host)
            let start = Self.agent(["sh", "-c", "printf 'agent %s\\n' \"$DRAKKAR_AGENT_ID\"; exec cat"])
            guard case .session(let id) = try await client.call(.agentStart, start) else {
                Issue.record("A server's agent.start gave no session.")
                return
            }
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { screen.text.contains("agent pane-1") })
            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            #expect(await eventually { screen.ended })
        }

        @Test(arguments: HostKind.runningSessions)
        func nextDaemonKnowsWhoseTerminalASessionIs(kind: HostKind) async throws {
            guard case .linuxStdio(let name) = kind else { return }
            let home = FreshHome(on: try LinuxMachines.require(name))
            let host = FreshLinuxHost(home: home, hostId: HostID(rawValue: UUID().uuidString.lowercased()))
            do {
                try await host.keepHostId()
                let client = try await connectedClient(of: host)
                var start = Self.agent(["sleep", "600"])
                start.placement = AgentPlacement(agentID: "pane-1", workspace: nil)
                guard case .session(let id) = try await client.call(.agentStart, start) else {
                    throw FixtureError(description: "A server's agent.start gave no session.")
                }
                let daemons = try await home.processes(of: nil, running: "daemon")
                try await home.signal("KILL", to: daemons)
                await client.disconnect()
                let next = try await connectedClient(of: host)
                let left = try await next.snapshot(of: .terminals, as: [AgentTerminalState].self)
                #expect(left.map { [$0.sessionId.rawValue, $0.agentID] } == [[id.rawValue, "pane-1"]])
                _ = try await next.call(.terminalClose, TerminalCloseParams(sessionId: id))
                #expect(
                    await eventually { try await next.snapshot(of: .terminals, as: [AgentTerminalState].self).isEmpty }
                )
                await next.disconnect()
            } catch {
                await home.remove()
                throw error
            }
            await home.remove()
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

        @Test
        func thisMacHasNoSessionToSignalLookIntoOrPasteInto() async throws {
            // Kept: the engine in this process lives as long as its host.
            let host = try HostKind.inProcess.start()
            let client = try await connectedClient(of: host)
            let absent = TerminalSessionID(rawValue: "absent")
            await #expect(throws: HostError.notFound) {
                try await client.call(.terminalSignal, TerminalSignalParams(sessionId: absent, signal: .interrupt))
            }
            await #expect(throws: HostError.notFound) {
                try await client.call(.terminalForeground, TerminalForegroundParams(sessionId: absent))
            }
            await #expect(throws: HostError.notFound) { try await paste(Array("x".utf8), "a.png", absent, on: client) }
        }

        @Test
        func pasteLargerThanTheLimitIsRefused() async throws {
            // Kept: the engine in this process lives as long as its host.
            let host = try HostKind.inProcess.start()
            let client = try await connectedClient(of: host)
            let file = [UInt8](repeating: 1, count: TerminalPaste.limit + 1)
            await #expect(throws: HostError.refused(.tooLarge)) {
                try await paste(file, "big.png", TerminalSessionID(rawValue: "absent"), on: client)
            }
            // The connection goes on: the rest of the upload did not stay in its window.
            #expect(try await client.call(.terminalList, Empty()).isEmpty)
        }

        @Test(arguments: HostKind.runningSessions)
        func foregroundNamesTheProgramTheShellStartedAndASignalStopsIt(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            // Job control puts each command into a group of its own, in front; the shell takes the interrupt.
            let script = "trap 'printf \"sh-int\\n\"' INT; set -m; read go; sleep 600; printf 'back\\n'; read again"
            let id = try await open(["sh", "-c", script], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            let foreground = TerminalForegroundParams(sessionId: id)
            #expect(await eventually { await (try? client.call(.terminalForeground, foreground)) == .prompt })
            try screen.type("\r")
            var running: TerminalForeground?
            // Between its fork and its exec the program in front is still the shell's copy.
            let sleeping = await eventually {
                running = try? await client.call(.terminalForeground, foreground)
                guard case .program(let program) = running else { return false }
                return program.arguments == ["sleep", "600"]
            }
            #expect(sleeping, "\(String(describing: running))")
            let interrupt = TerminalSignalParams(sessionId: id, signal: .interrupt)
            _ = try await client.call(.terminalSignal, interrupt)
            #expect(await eventually { screen.text.contains("back") })
            #expect(await (try? client.call(.terminalForeground, foreground)) == .prompt)
            // The shell took the interrupt and went on; a hangup ends it.
            #expect(!screen.ended)
            _ = try await client.call(.terminalSignal, TerminalSignalParams(sessionId: id, signal: .hangup))
            #expect(await eventually { screen.ended })
        }

        @Test(arguments: HostKind.runningSessions)
        func signalReachesTheSessionsProgram(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let script = "trap 'printf \"got-%s\\n\" term; exit 0' TERM; printf 'ready\\n'; while :; do sleep 1; done"
            let id = try await open(["sh", "-c", script], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { screen.text.contains("ready") })
            _ = try await client.call(.terminalSignal, TerminalSignalParams(sessionId: id, signal: .terminate))
            #expect(await eventually { screen.ended })
            #expect(screen.text.contains("got-term"))
            await #expect(throws: HostError.notFound) {
                try await client.call(.terminalSignal, TerminalSignalParams(sessionId: id, signal: .kill))
            }
        }

        @Test(arguments: HostKind.runningSessions)
        func pastedFileOutlivesTheSession(kind: HostKind) async throws {
            let client = try await connectedClient(of: try kind.start())
            let id = try await open(["sh", "-c", "read path; cat \"$path\"; printf '\\n'; exec cat"], on: client)
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            let first = try await paste(Array("pasted-bytes".utf8), "Screen Shot 1.png", id, on: client)
            let second = try await paste(Array("again".utf8), "Screen Shot 1.png", id, on: client)
            #expect(first != second)
            for path in [first, second] {
                #expect(path.contains("/files/chat_files/") && path.hasSuffix("/Screen_Shot_1.png"))
            }
            try screen.type(first + "\r")
            #expect(await eventually { screen.text.contains("pasted-bytes") })

            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            #expect(
                await eventually {
                    await (try? client.call(.terminalList, Empty()))?.contains { $0.sessionId == id } == false
                }
            )
            let check = try await open(
                ["sh", "-c", "test -e '\(first)' && echo kept || echo gone; exec cat"],
                on: client
            )
            let after = try await TerminalScreen.attach(check, resume: nil, size: Self.size, on: client)
            #expect(await eventually { after.text.contains("gone") || after.text.contains("kept") })
            #expect(after.text.contains("kept"))
            let stream = try await client.open(.agentFileRead, AgentFileReadParams(path: second)).stream
            let read = try await StreamedAnswer.readBytes(from: stream, byteLimit: TerminalPaste.limit)
            #expect(read == Array("again".utf8))
            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: check))
            await #expect(throws: HostError.notFound) { try await paste(Array("x".utf8), "a.png", id, on: client) }
        }

        func paste(_ bytes: [UInt8], _ name: String, _ session: TerminalSessionID, on client: HostClient)
            async throws -> String
        {
            try await client.call(uploading: bytes) { stream in
                (RPCMethod.terminalPasteUpload, TerminalPasteParams(sessionId: session, name: name, upload: stream))
            }
            .path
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
            if case .linuxStdio(let name) = kind {
                // The daemon reaps the sessions it starts: none stays a zombie of its.
                let zombies =
                    "for s in /proc/[0-9]*/status; do grep -q '^State:.Z' \"$s\" 2>/dev/null"
                    + " && grep -q '^Name:.drakkar-host' \"$s\" && echo \"$s\"; done; true"
                let machine = try LinuxMachines.require(name)
                #expect(
                    await eventually(looks: 100, every: .milliseconds(100)) {
                        (try? await machine.run(zombies))?.output.isEmpty == true
                    }
                )
            }
        }

        @Test(arguments: HostKind.runningSessions)
        func slowClientOfAProgramThatFloodsAndEndsSeesItsLastOutput(kind: HostKind) async throws {
            guard case .linuxStdio(let name) = kind else { return }
            // A daemon whose queues drop every chunk they hold (`DRAKKAR_HOST_LAG_AGE_MS=0`): its client is as slow
            // as one gets, and the program's last output, dropped after the program ended, when its session can take
            // no snapshot, reaches the client only as the last screen the daemon holds for it.
            let home = FreshHome(on: try LinuxMachines.require(name))
                .with(environment: ["DRAKKAR_HOST_LAG_AGE_MS": "0"])
            let hostId = HostID(rawValue: UUID().uuidString.lowercased())
            do {
                try await floodAndEnd(on: FreshLinuxHost(home: home, hostId: hostId))
            } catch {
                await home.remove()
                throw error
            }
            await home.remove()
        }

        /// Runs a program that floods and ends on `host`, and checks its client sees the program's last output.
        func floodAndEnd(on host: FreshLinuxHost) async throws {
            try await host.keepHostId()
            let client = try await connectedClient(of: host)
            let id = try await open(
                ["sh", "-c", "read line; seq 1 200000; sleep 0.3; printf 'bye-%s\\n' 42"],
                on: client
            )
            let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
            #expect(await eventually { screen.snapshots == 1 })
            try screen.type("\r")
            #expect(await eventually(looks: 600, every: .milliseconds(100)) { screen.ended })
            #expect(screen.snapshots >= 2, "no snapshot after the drop")
            #expect(screen.text.contains("bye-42"))
            await client.disconnect()
        }
    }
}

extension HostClient {
    func snapshot<Value: Decodable & Sendable>(of topic: EventTopic, as type: Value.Type) async throws -> Value {
        var deliveries = events([topic]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else { throw HostError.internal }
        return try #require(snapshots.first?.payload).decode(type)
    }
}

/// What a client attached to a session sees: the bytes, the epochs and snapshots, and where its screen is.
final class TerminalScreen: Sendable {
    let streamId: UInt32
    private let seen: Seen
    private let input: OutboundStream
    private let typed = Mutex<UInt64>(0)
    private let reading: Task<Void, Never>

    private init(stream: InboundStream, input: OutboundStream, streamId: UInt32) {
        self.streamId = streamId
        let seen = Seen()
        self.seen = seen
        self.input = input
        reading = Task {
            do {
                for try await chunk in stream.confirmedWhenProcessed {
                    seen.take(chunk)
                    await stream.processed(chunk)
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
        let (attachment, streams) = try await client.open { inputStream in
            (
                RPCMethod.terminalAttach,
                TerminalAttachParams(sessionId: id, resume: resume, size: size, inputStream: inputStream)
            )
        }
        return TerminalScreen(stream: streams.inbound, input: streams.outbound, streamId: attachment.streamId)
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

    func type(_ text: String, under control: UInt32? = nil) throws {
        let bytes = Array(text.utf8)
        let offset = typed.withLock { offset in
            defer { offset += UInt64(bytes.count) }
            return offset
        }
        guard let control else { return try input.send(bytes, at: offset, flags: .input) }
        try input.type(bytes, at: offset, under: control)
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
