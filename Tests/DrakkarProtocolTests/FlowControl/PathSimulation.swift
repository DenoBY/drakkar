import DrakkarProtocol

/// A network path between a host and a client: one-way delay is half the round trip each way.
struct Path: Sendable, CustomStringConvertible {
    var name: String
    var rtt: Duration
    /// Host to client, bytes per second.
    var bandwidth: Double
    /// Bytes per second the client's terminal parses.
    var terminalRate = 25e6

    var description: String { name }

    static let lan = Path(name: "LAN", rtt: .microseconds(500), bandwidth: 125e6)
    static let wan = Path(name: "50 ms, 10 Mbit/s", rtt: .milliseconds(50), bandwidth: 1.25e6)
    static let slow = Path(name: "100 ms, 1 Mbit/s", rtt: .milliseconds(100), bandwidth: 125e3)
    static let far = Path(name: "150 ms, 100 Mbit/s", rtt: .milliseconds(150), bandwidth: 12.5e6)
    static let farFast = Path(name: "300 ms, 1 Gbit/s", rtt: .milliseconds(300), bandwidth: 125e6, terminalRate: 1e9)
}

/// What a simulated flood showed.
struct SimulationReport {
    var windowAtCtrlC = 0
    var minRTT: Duration?
    /// Terminal bytes per second over the second before Ctrl-C.
    var throughput = 0.0
    /// Round trips of RPCs sent during the flood, after the first second.
    var rpcLatencies: [Duration] = []
    var ctrlCReachedHost: Duration?
    /// From Ctrl-C on the client to the terminal's last byte.
    var screenStopped: Duration = .zero
    var inFlightAtEnd = 0
    var windowSizes: [Duration: Int] = [:]
    var parsedTotal = 0
    /// Terminal bytes parsed in each whole second of the run.
    var parsedAfter: [Int: Int] = [:]
    /// From the PTY's write of each chunk to its arrival at the client, when the simulation measures them.
    var deliveries: [Duration] = []
}

/// A terminal flood from a host to a client over a `Path`, stepped in fixed time.
///
/// Both sides are `ConnectionCore`, as in `FrameConnection`: the host's PTY writes `producerRate`
/// into a terminal stream, and when the stream lags its owner queues a snapshot of a new epoch.
/// The link serializes at `bandwidth` with an unbounded buffer, as ssh and TCP buffers do. The
/// client's terminal parses at `terminalRate` and confirms each parsed chunk. Each side ticks as
/// `FrameConnection` does: `creditInterval` after a receive, a confirmation or a send leaves it work
/// (`needsTick`), and pings every `pingInterval`. The client sends an RPC every 100 ms,
/// which the host echoes, and Ctrl-C at `ctrlCAt`; Ctrl-C stops the PTY when it reaches the host.
struct Simulation {
    var path: Path
    var window = AdaptiveWindow.Configuration()
    var step: Duration = .microseconds(250)
    var producerRate = 150e6
    /// The bytes of each chunk the PTY writes.
    var chunkSize = DataChunk.maximumBytes
    var ctrlCAt: Duration = .seconds(3)
    var end: Duration = .seconds(5)
    var snapshotSize = 4096
    var pingInterval: Duration = .seconds(5)
    var creditInterval: Duration = .milliseconds(25)
    var clientCreditInterval: Duration?
    var spinsWithoutFloodUntil: Duration = .zero
    /// A terminal stream drops for snapshots; a reliable one keeps its whole backlog.
    var policy = OutboundQueue.StreamPolicy.dropsWhenLagging
    /// When the path's bandwidth changes, and to what.
    var bandwidthChange: (at: Duration, bandwidth: Double)?
    /// When the path's round trip changes, and to what.
    var rttChange: (at: Duration, rtt: Duration)?
    /// Whether the report has the delivery time of each chunk.
    var measuresDeliveries = false
    var sampleWindowEvery: Duration = .milliseconds(500)
    /// The numbers of parsed chunks that are never confirmed, from 1: a consumer that loses credits.
    var unconfirmedChunks: Set<Int> = []

    var configuration: FrameConnection.Configuration {
        var configuration = FrameConnection.Configuration()
        configuration.window = window
        configuration.creditInterval = creditInterval
        configuration.pingInterval = pingInterval
        return configuration
    }

    private var clientConfiguration: FrameConnection.Configuration {
        var configuration = configuration
        configuration.creditInterval = clientCreditInterval ?? creditInterval
        return configuration
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func run() -> SimulationReport {
        var report = SimulationReport()
        var host = HostSide(core: ConnectionCore(role: .host, configuration: configuration), policy: policy)
        var client = ClientSide(core: ConnectionCore(role: .client, configuration: clientConfiguration))
        client.unconfirmedChunks = unconfirmedChunks
        var down = Link(bandwidth: path.bandwidth, delay: path.rtt / 2)
        var up = Link(bandwidth: .infinity, delay: path.rtt / 2)
        var producerDebt = 0.0
        var nextPing = Duration.zero
        var nextRPC = Duration.zero
        var nextSample = Duration.zero
        var nextSpin = Duration.zero
        let clientCreditInterval = clientConfiguration.creditInterval
        var processedAtWarmup: (at: Duration, total: Int)?
        var now = Duration.zero
        while now <= end {
            if let change = bandwidthChange, now >= change.at { down.bandwidth = change.bandwidth }
            if let change = rttChange, now >= change.at {
                down.delay = change.rtt / 2
                up.delay = change.rtt / 2
            }
            for frame in up.arrived(by: now) {
                switch try? host.core.receive(frame, at: now) {
                case .rpc(let json):
                    host.core.enqueue(.rpc(json), at: now)
                case .chunk:
                    host.childAlive = false
                    report.ctrlCReachedHost = now - ctrlCAt
                case .roundTrip, nil:
                    break
                }
            }
            if host.childAlive, now < spinsWithoutFloodUntil {
                if now >= nextSpin {
                    host.write(64, at: now, recording: measuresDeliveries)
                    nextSpin += .milliseconds(100)
                }
            } else if host.childAlive {
                producerDebt += producerRate * step.seconds
                while producerDebt >= Double(chunkSize) {
                    producerDebt -= Double(chunkSize)
                    host.write(chunkSize, at: now, recording: measuresDeliveries)
                }
            }
            if now >= nextPing {
                _ = host.core.heartbeat(at: now)
                _ = client.core.heartbeat(at: now)
                nextPing += pingInterval
            }
            host.timer.fire(&host.core, at: now, interval: creditInterval)
            client.timer.fire(&client.core, at: now, interval: clientCreditInterval)
            for _ in host.core.prepare(at: now) {
                host.epoch += 1
                host.core.enqueue(.data(host.chunk(snapshotSize, flags: .snapshot)), at: now)
            }
            while let frame = host.core.next(at: now) {
                down.send(frame, at: now)
            }
            host.timer.schedule(host.core, at: now, interval: creditInterval)
            for frame in down.arrived(by: now) {
                switch try? client.core.receive(frame, at: now) {
                case .chunk(let chunk, _):
                    client.terminal.append(chunk)
                    if !chunk.flags.contains(.snapshot), let writtenAt = host.writtenAt[chunk.offset] {
                        report.deliveries.append(now - writtenAt)
                    }
                case .rpc(let json):
                    let sentAt = Duration.nanoseconds(Int64(String(bytes: json, encoding: .utf8) ?? "") ?? 0)
                    if sentAt >= .seconds(1), sentAt < ctrlCAt { report.rpcLatencies.append(now - sentAt) }
                case .roundTrip, nil:
                    break
                }
            }
            client.parse(budget: path.terminalRate * step.seconds, at: now)
            client.timer.schedule(client.core, at: now, interval: clientCreditInterval)
            if client.parsedThisStep, now >= ctrlCAt { report.screenStopped = now - ctrlCAt }
            if now >= nextRPC, now < ctrlCAt {
                client.core.enqueue(.rpc(Array(String(now.nanosecondsValue).utf8)), at: now)
                nextRPC += .milliseconds(100)
            }
            if now >= ctrlCAt, !client.sentCtrlC {
                client.sentCtrlC = true
                client.core.enqueue(.data(DataChunk(stream: 1, offset: 0, flags: .input, bytes: [0x03])), at: now)
                report.windowAtCtrlC = host.core.window.size
                if let warmup = processedAtWarmup {
                    report.throughput = Double(client.parsedTotal - warmup.total) / (now - warmup.at).seconds
                }
            }
            _ = client.core.prepare(at: now)
            while let frame = client.core.next(at: now) {
                up.send(frame, at: now)
            }
            client.timer.schedule(client.core, at: now, interval: clientCreditInterval)
            if processedAtWarmup == nil, now >= ctrlCAt - .seconds(1) { processedAtWarmup = (now, client.parsedTotal) }
            if now >= nextSample {
                report.windowSizes[now] = host.core.window.size
                nextSample += sampleWindowEvery
            }
            now += step
        }
        report.minRTT = host.core.window.minRTT
        report.inFlightAtEnd = host.core.window.inFlight
        report.parsedTotal = client.parsedTotal
        report.parsedAfter = client.parsedAfter
        return report
    }
}

/// The tick of one side, scheduled as `FrameConnection.scheduleTickIfNeeded` schedules it.
private struct TickTimer {
    var dueAt: Duration?

    /// Schedules a tick `interval` from now when none is due and the core has work for one.
    mutating func schedule(_ core: ConnectionCore, at now: Duration, interval: Duration) {
        guard dueAt == nil, core.needsTick(at: now) else { return }
        dueAt = now + interval
    }

    /// Ticks when the tick is due, then schedules the next one if there is work left.
    mutating func fire(_ core: inout ConnectionCore, at now: Duration, interval: Duration) {
        guard let dueAt, now >= dueAt else { return }
        self.dueAt = nil
        core.tick(at: now)
        schedule(core, at: now, interval: interval)
    }
}

private struct HostSide {
    var core: ConnectionCore
    var timer = TickTimer()
    var epoch: UInt32 = 0
    var offset: UInt64 = 0
    var childAlive = true
    /// When the PTY wrote the chunk at each offset, if recorded.
    var writtenAt: [UInt64: Duration] = [:]

    init(core: ConnectionCore, policy: OutboundQueue.StreamPolicy) {
        self.core = core
        self.core.open(1, policy: policy)
        // Terminal input comes on the client's stream 1.
        _ = self.core.openInbound(1, at: .zero)
    }

    func chunk(_ size: Int, flags: DataFlags = []) -> DataChunk {
        DataChunk(stream: 1, epoch: epoch, offset: offset, flags: flags, bytes: Array(repeating: 0x61, count: size))
    }

    mutating func write(_ size: Int, at now: Duration, recording: Bool) {
        core.enqueue(.data(chunk(size)), at: now)
        if recording { writtenAt[offset] = now }
        offset += UInt64(size)
    }
}

private struct ClientSide {
    var core: ConnectionCore
    var timer = TickTimer()
    let lease: UInt64
    var terminal: [DataChunk] = []
    var terminalHead = 0
    var parsedOfFirst = 0
    var parsedTotal = 0
    var parsedThisStep = false
    var sentCtrlC = false
    var unconfirmedChunks: Set<Int> = []
    var parsedChunks = 0
    /// Bytes parsed per second of simulated time, by the second.
    var parsedAfter: [Int: Int] = [:]

    init(core: ConnectionCore) {
        self.core = core
        lease = self.core.openInbound(1, at: .zero).lease
    }

    /// Parses up to `budget` bytes; a chunk is confirmed once it is parsed whole.
    mutating func parse(budget: Double, at now: Duration) {
        var budget = Int(budget.rounded())
        parsedThisStep = false
        while budget > 0, terminalHead < terminal.count {
            let chunk = terminal[terminalHead]
            let take = min(budget, chunk.bytes.count - parsedOfFirst)
            budget -= take
            parsedOfFirst += take
            parsedTotal += take
            parsedAfter[Int(now.seconds), default: 0] += take
            parsedThisStep = true
            guard parsedOfFirst == chunk.bytes.count else { break }
            terminalHead += 1
            parsedOfFirst = 0
            parsedChunks += 1
            if terminalHead >= 1024 {
                terminal.removeFirst(terminalHead)
                terminalHead = 0
            }
            if unconfirmedChunks.contains(parsedChunks) { continue }
            core.processed(chunk, lease: lease, at: now)
        }
    }
}

private struct Link {
    var bandwidth: Double
    var delay: Duration
    var freeAt = Duration.zero
    var transit: [(arrival: Duration, frame: Frame)] = []
    var head = 0

    mutating func send(_ frame: Frame, at now: Duration) {
        let start = max(now, freeAt)
        freeAt = start + .seconds(Double(frame.wireSize) / bandwidth)
        transit.append((freeAt + delay, frame))
    }

    mutating func arrived(by now: Duration) -> [Frame] {
        var frames: [Frame] = []
        while head < transit.count, transit[head].arrival <= now {
            frames.append(transit[head].frame)
            head += 1
        }
        return frames
    }
}

extension Frame {
    var wireSize: Int {
        switch self {
        case .rpc(let json): 5 + json.count
        case .data(let chunk): 5 + DataChunk.headerSize + chunk.bytes.count
        case .credit: 5 + 12
        case .ping, .pong: 5 + 16
        }
    }
}

extension Duration {
    var nanosecondsValue: Int64 {
        let (seconds, attoseconds) = components
        return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    }
}

extension [Duration] {
    func percentile(_ fraction: Double) -> Duration {
        let sorted = self.sorted()
        guard !sorted.isEmpty else { return .zero }
        return sorted[Swift.min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
    }
}
