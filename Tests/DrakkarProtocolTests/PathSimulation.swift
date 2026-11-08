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
}

/// A terminal flood from a host to a client over a `Path`, stepped in fixed time.
///
/// The host's PTY writes `producerRate` into a terminal stream through `OutboundQueue` and
/// `AdaptiveWindow`; when the stream lags, its owner queues a snapshot of a new epoch. The link
/// serializes at `bandwidth` with an unbounded buffer, as ssh and TCP buffers do. The client's
/// terminal parses at `terminalRate` and confirms each parsed chunk through `CreditReporter`,
/// with the timer flush. The client sends an RPC every 100 ms and Ctrl-C at `ctrlCAt`; Ctrl-C
/// stops the PTY when it reaches the host.
struct Simulation {
    var path: Path
    var window = AdaptiveWindow.Configuration()
    var step: Duration = .microseconds(250)
    var producerRate = 150e6
    var ctrlCAt: Duration = .seconds(3)
    var end: Duration = .seconds(5)
    var snapshotSize = 4096
    var pingInterval: Duration = .seconds(5)
    var creditInterval: Duration = .milliseconds(25)
    /// A terminal stream drops for snapshots; a reliable one keeps its whole backlog.
    var policy = OutboundQueue.StreamPolicy.dropsWhenLagging
    /// When the path's bandwidth changes, and to what.
    var bandwidthChange: (at: Duration, bandwidth: Double)?
    var sampleWindowEvery: Duration = .milliseconds(500)

    // swiftlint:disable:next cyclomatic_complexity
    func run() -> SimulationReport {
        var report = SimulationReport()
        var host = HostSide(window: AdaptiveWindow(configuration: window), policy: policy)
        var client = ClientSide()
        var down = Link(bandwidth: path.bandwidth, delay: path.rtt / 2)
        var up = Link(bandwidth: .infinity, delay: path.rtt / 2)
        var producerDebt = 0.0
        var nextPing = Duration.zero
        var nextCredit = creditInterval
        var nextRPC = Duration.zero
        var nextSample = Duration.zero
        var processedAtWarmup: (at: Duration, total: Int)?
        var now = Duration.zero
        while now <= end {
            if let change = bandwidthChange, now >= change.at { down.bandwidth = change.bandwidth }
            // Host: what arrived from the client.
            for frame in up.arrived(by: now) {
                switch frame {
                case .credit(let credit):
                    precondition(host.window.credited(credit.consumed, at: now))
                case .pong(let pong):
                    let inFlight = host.pings.removeValue(forKey: pong.nonce) ?? .max
                    if inFlight == 0 { host.probing = false }
                    host.window.rttSample(
                        now - .nanoseconds(Int64(pong.sentAtMonotonicNanos)),
                        inFlightAtSend: inFlight,
                        at: now
                    )
                case .rpc(let json):
                    host.queue.enqueue(.rpc(json), at: now)
                case .data:
                    host.childAlive = false
                    report.ctrlCReachedHost = now - ctrlCAt
                case .ping:
                    break
                }
            }
            if host.childAlive {
                producerDebt += producerRate * step.seconds
                while producerDebt >= Double(DataChunk.maximumBytes) {
                    producerDebt -= Double(DataChunk.maximumBytes)
                    host.write(DataChunk.maximumBytes, at: now)
                }
            }
            for _ in host.queue.dropLagging(windowSize: host.window.size, at: now) {
                host.epoch += 1
                host.queue.enqueue(.data(host.chunk(snapshotSize, flags: .snapshot)), at: now)
            }
            if now >= nextPing {
                host.ping(at: now)
                nextPing += pingInterval
            }
            if host.window.needsRTTProbe(at: now), host.window.inFlight == 0, !host.probing {
                host.probing = true
                host.ping(at: now)
            }
            while let frame = host.queue.next(window: &host.window, at: now) {
                down.send(frame, at: now)
            }
            // Client: what arrived from the host, then the terminal.
            for frame in down.arrived(by: now) {
                switch frame {
                case .data(let chunk): client.terminal.append(chunk.bytes.count)
                case .rpc(let json):
                    let sentAt = Duration.nanoseconds(Int64(String(bytes: json, encoding: .utf8) ?? "") ?? 0)
                    if sentAt >= .seconds(1), sentAt < ctrlCAt { report.rpcLatencies.append(now - sentAt) }
                case .ping(let ping): up.send(.pong(ping), at: now)
                case .pong, .credit: break
                }
            }
            for credit in client.parse(budget: path.terminalRate * step.seconds) {
                up.send(.credit(credit), at: now)
            }
            if client.parsedThisStep, now >= ctrlCAt { report.screenStopped = now - ctrlCAt }
            if now >= nextCredit {
                if let credit = client.reporter.flush() { up.send(.credit(credit), at: now) }
                nextCredit += creditInterval
            }
            if now >= nextRPC, now < ctrlCAt {
                up.send(.rpc(Array(String(now.nanosecondsValue).utf8)), at: now)
                nextRPC += .milliseconds(100)
            }
            if now >= ctrlCAt, !client.sentCtrlC {
                client.sentCtrlC = true
                up.send(.data(DataChunk(stream: 1, offset: 0, flags: .input, bytes: [0x03])), at: now)
                report.windowAtCtrlC = host.window.size
                if let warmup = processedAtWarmup {
                    report.throughput = Double(client.parsedTotal - warmup.total) / (now - warmup.at).seconds
                }
            }
            if processedAtWarmup == nil, now >= ctrlCAt - .seconds(1) { processedAtWarmup = (now, client.parsedTotal) }
            if now >= nextSample {
                report.windowSizes[now] = host.window.size
                nextSample += sampleWindowEvery
            }
            now += step
        }
        report.minRTT = host.window.minRTT
        report.inFlightAtEnd = host.window.inFlight
        return report
    }
}

private struct HostSide {
    var window: AdaptiveWindow
    var queue = OutboundQueue()
    var epoch: UInt32 = 0
    var offset: UInt64 = 0
    var childAlive = true
    var pings: [UInt64: Int] = [:]
    var nonce: UInt64 = 0
    var probing = false

    init(window: AdaptiveWindow, policy: OutboundQueue.StreamPolicy) {
        self.window = window
        queue.open(1, policy: policy)
    }

    func chunk(_ size: Int, flags: DataFlags = []) -> DataChunk {
        DataChunk(stream: 1, epoch: epoch, offset: offset, flags: flags, bytes: Array(repeating: 0x61, count: size))
    }

    mutating func write(_ size: Int, at now: Duration) {
        queue.enqueue(.data(chunk(size)), at: now)
        offset += UInt64(size)
    }

    mutating func ping(at now: Duration) {
        nonce += 1
        pings[nonce] = window.inFlight
        queue.enqueue(.ping(Ping(nonce: nonce, sentAtMonotonicNanos: UInt64(now.nanosecondsValue))), at: now)
    }
}

private struct ClientSide {
    var terminal: [Int] = []
    var terminalHead = 0
    var parsedOfFirst = 0
    var reporter = CreditReporter()
    var parsedTotal = 0
    var parsedThisStep = false
    var sentCtrlC = false

    /// Parses up to `budget` bytes; a chunk is confirmed once it is parsed whole.
    mutating func parse(budget: Double) -> [Credit] {
        var budget = Int(budget.rounded())
        var credits: [Credit] = []
        parsedThisStep = false
        while budget > 0, terminalHead < terminal.count {
            let size = terminal[terminalHead]
            let take = min(budget, size - parsedOfFirst)
            budget -= take
            parsedOfFirst += take
            parsedTotal += take
            parsedThisStep = true
            guard parsedOfFirst == size else { break }
            terminalHead += 1
            parsedOfFirst = 0
            if let credit = reporter.consume(size) { credits.append(credit) }
        }
        return credits
    }
}

private struct Link {
    var bandwidth: Double
    let delay: Duration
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
