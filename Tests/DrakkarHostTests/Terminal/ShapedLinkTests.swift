#if os(macOS)
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    extension HostSuites {
        /// A server's terminal over ssh on a slow link (tc netem in its own container): input overtakes a flood,
        /// a call does not wait behind it, and the screen stops soon after Ctrl-C; an echo does not wait for a
        /// probe of the round trip; on a lossy link the output comes whole within each epoch.
        @Suite(HangGuard.linuxHost, .serialized)
        struct ShapedLinkTests {
            static let size = TerminalSize(cols: 100, rows: 30)

            /// The round trip the link adds, both ways together.
            static let roundTrip = Duration.milliseconds(100)
            static let bitsPerSecond = 1_000_000.0
            /// The bounds hold only on an otherwise idle Mac: `check.sh` runs the suite alone and sets this once the
            /// load fell below the cores; amid other work the tests check the behaviour and report the times, and the
            /// simulations of the flow control (`CreditSimulationTests`) check the same bounds on their own clock.
            static let timed = ProcessInfo.processInfo.environment["DRAKKAR_TIMED_TESTS"] == "1"

            @Test
            func ctrlCStopsAFloodOnASlowLink() async throws {
                let link = try await ShapedLink.start(netem: "delay 100ms rate 1mbit")
                defer { Task { await link.remove() } }
                let client = try await link.connectedClient()
                let id = try await open(
                    ["sh", "-c", "trap 'printf stopped-%s 42' INT; yes flood; exec cat"],
                    on: client
                )
                let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
                #expect(await eventually { screen.text.contains("flood\r\nflood") })
                // The flood fills the window and the queues: a quarter MiB is two seconds of the link.
                #expect(await eventually(looks: 12_000) { screen.received > 256 * 1024 })
                let called = ContinuousClock.now
                _ = try await client.call(.terminalList, Empty())
                let call = ContinuousClock.now - called
                let interrupted = ContinuousClock.now
                try screen.type("\u{03}")
                #expect(await eventually(looks: 12_000) { screen.text.contains("stopped-42") })
                let stopped = ContinuousClock.now - interrupted
                // A window of 64 KiB is 0.52 s at 1 Mbit/s; the bounds of protocol.md, with room for ssh and Docker.
                let window = Double(AdaptiveWindow.Configuration().minimum) * 8 / Self.bitsPerSecond
                let callBound = Self.roundTrip + .seconds(window) + .milliseconds(500)
                let snapshot = 8.0 * 1024 * 8 / Self.bitsPerSecond
                let chunk = Double(DataChunk.maximumBytes) * 8 / Self.bitsPerSecond
                let stopBound = Self.roundTrip * 1.5 + .seconds(2 * window + chunk + snapshot) + .milliseconds(500)
                if Self.timed {
                    #expect(call <= callBound, "a call took \(call) during the flood")
                    #expect(stopped <= stopBound, "the screen stopped \(stopped) after Ctrl-C")
                }
                ShapedLinkReport.record("call during the flood \(call), screen stopped \(stopped) after Ctrl-C")
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            }

            @Test
            func echoDoesNotWaitForARoundTripProbe() async throws {
                let link = try await ShapedLink.start(netem: "delay 50ms")
                defer { Task { await link.remove() } }
                let client = try await link.connectedClient()
                // A screen that never confirms what it got keeps the flight from draining, so a probe of the round
                // trip, due ten seconds after the first one, holds what it holds for its whole drain limit: twenty
                // times the link's delay. A spinner keeps output going besides, as Claude's does.
                let stuckID = try await open(["sh", "-c", "printf stuck; exec cat"], on: client)
                var stuck = try await unconfirmedChunks(of: stuckID, on: client)
                var held = 0
                while held == 0, let chunk = try await stuck.next() {
                    held += chunk.bytes.count
                }
                #expect(held > 0, "the stuck screen got no output")
                let id = try await open(["sh", "-c", "while :; do printf .; sleep 0.01; done & exec cat"], on: client)
                let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
                #expect(await eventually { screen.text.contains("...") })
                var echoes: [Duration] = []
                let started = ContinuousClock.now
                while ContinuousClock.now - started < .seconds(13) {
                    let typed = ContinuousClock.now
                    try screen.type("x")
                    let count = echoes.count + 1
                    #expect(
                        await eventually(looks: 60_000, every: .milliseconds(1)) {
                            screen.text.count { $0 == "x" } >= count
                        }
                    )
                    echoes.append(ContinuousClock.now - typed)
                    try await Task.sleep(for: .milliseconds(20))
                }
                withExtendedLifetime(stuck) {}
                let slowest = echoes.max() ?? .zero
                // An echo takes the way back and room for ssh and Docker; one the probe held waits out the hold.
                let hold = AdaptiveWindow.Configuration().probeDrainLimit
                if Self.timed {
                    #expect(slowest < hold / 2, "the slowest of \(echoes.count) echoes took \(slowest)")
                }
                ShapedLinkReport.record("slowest of \(echoes.count) echoes \(slowest)")
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: stuckID))
            }

            @Test
            func outputComesWholeOnALossyLink() async throws {
                let link = try await ShapedLink.start(netem: "delay 50ms loss 2%")
                defer { Task { await link.remove() } }
                let client = try await link.connectedClient()
                let id = try await open(["sh", "-c", "seq 1 20000; printf done-%s 42; exec cat"], on: client)
                let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.size, on: client)
                #expect(await eventually(looks: 12_000) { screen.text.contains("done-42") })
                #expect(screen.gaps.isEmpty, "gaps within an epoch: \(screen.gaps)")
                // Each epoch starts with a snapshot, whose screen shows the last of the output.
                #expect(screen.text.contains("20000"))
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            }

            /// Attaches to a session and reads its chunks without confirming them: the host keeps them in flight.
            func unconfirmedChunks(
                of id: TerminalSessionID,
                on client: HostClient
            ) async throws -> InboundStream.Iterator {
                let (_, streams) = try await client.open { inputStream in
                    (
                        RPCMethod.terminalAttach,
                        TerminalAttachParams(sessionId: id, resume: nil, size: Self.size, inputStream: inputStream)
                    )
                }
                return streams.inbound.confirmedWhenProcessed.makeAsyncIterator()
            }

            func open(_ command: [String], on client: HostClient) async throws -> TerminalSessionID {
                let params = TerminalOpenParams(cwd: nil, command: command, environment: [:], size: Self.size)
                guard case .session(let id) = try await client.call(.terminalOpen, params) else {
                    throw FixtureError(description: "terminal.open gave no session.")
                }
                return id
            }
        }
    }

    /// What the shaped-link tests measured, for the run's log.
    enum ShapedLinkReport {
        static func record(_ line: String) {
            FileHandle.standardError.write(Data("shaped link: \(line)\n".utf8))
        }
    }

    /// A container of the Ubuntu fixture whose network goes through `tc netem`, reached over its sshd so the
    /// shaping is on the protocol's path.
    struct ShapedLink: Sendable {
        let machine: LinuxMachine
        let container: String
        let docker: String

        /// Starts the container and shapes its link.
        ///
        /// - Parameter netem: The netem options, such as `delay 100ms rate 1mbit`.
        /// - Returns: The link, whose container the caller removes.
        /// - Throws: `FixtureError` when the container does not start or tc fails.
        static func start(netem: String) async throws -> ShapedLink {
            let ubuntu = try LinuxMachines.require("ubuntu")
            guard let docker = Docker.program, let image = ubuntu.image, let ssh = ubuntu.ssh else {
                throw FixtureError(description: "The Ubuntu machine is not a container here.")
            }
            let publicKey = try String(contentsOfFile: ssh.key + ".pub", encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let container = try await Docker.check(
                [docker, "run", "-d", "--rm", "--cap-add", "NET_ADMIN"] + Docker.labels + [
                    "-p", "127.0.0.1::22", "-e", "AUTHORIZED_KEY=\(publicKey)",
                    "-e", "HOST_ID=\(LinuxFixture.hostID.rawValue)", image,
                ]
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                let machine = try await LinuxFixture.machine(
                    "shaped",
                    container: container,
                    key: ssh.key,
                    docker: docker
                )
                try await Docker.check(
                    [docker, "exec", "-u", "root", container, "sh", "-c", "tc qdisc add dev eth0 root netem \(netem)"]
                )
                return ShapedLink(machine: machine, container: container, docker: docker)
            } catch {
                _ = try? await runToEnd([docker, "rm", "-f", container], environment: Docker.environment)
                throw error
            }
        }

        /// A client connected over ssh through the shaped link.
        func connectedClient() async throws -> HostClient {
            guard let ssh = machine.ssh else { throw FixtureError(description: "No sshd.") }
            let transport = try ProcessTransport(
                ssh.command("exec '\(machine.hostProgram)' proxy --stdio"),
                environment: Docker.environment
            )
            let client = HostClient(
                identity: HostClient.Identity(
                    build: machine.identity.build,
                    client: ClientInfo(kind: .mac, id: "shaped", name: "Shaped"),
                    requiresExactBuild: true
                )
            )
            try await client.connect(over: transport)
            return client
        }

        func remove() async {
            _ = try? await runToEnd([docker, "rm", "-f", container], environment: Docker.environment)
        }
    }
#endif
