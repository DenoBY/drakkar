import DrakkarProtocol
import Testing

/// The credit window on simulated paths, against the bounds of the Ctrl-C latency spike.
struct CreditSimulationTests {
    static let paths: [Path] = [.lan, .wan, .slow, .far, .farFast]
    static let chunk = Double(DataChunk.maximumBytes)

    /// `clamp(rate × (RTT + 50 ms), 64 KiB, 4 MiB)` with the rate the slower of the link and the terminal.
    static func expectedWindow(_ path: Path) -> Double {
        let configuration = AdaptiveWindow.Configuration()
        let rate = min(path.bandwidth, path.terminalRate)
        let bytes = rate * (path.rtt + configuration.allowance).seconds
        return min(max(bytes, Double(configuration.minimum)), Double(configuration.maximum))
    }

    @Test(arguments: paths)
    func windowFollowsTheBandwidthDelayProduct(path: Path) {
        let report = Simulation(path: path).run()
        let expected = Self.expectedWindow(path)
        #expect(
            abs(Double(report.windowAtCtrlC) - expected) <= expected * 0.15,
            "window \(report.windowAtCtrlC), expected \(expected)"
        )
        #expect(report.minRTT.map { $0 <= path.rtt + .milliseconds(1) } == true)
    }

    @Test(arguments: [Path.lan, .wan, .slow, .far])
    func floodUsesThePath(path: Path) {
        let report = Simulation(path: path).run()
        #expect(report.throughput >= 0.9 * min(path.bandwidth, path.terminalRate), "throughput \(report.throughput)")
    }

    @Test(arguments: paths)
    func rpcWaitsOnlyForTheBytesInFlight(path: Path) {
        let report = Simulation(path: path).run()
        let bound = path.rtt + .seconds(Double(report.windowAtCtrlC) / path.bandwidth) + .milliseconds(10)
        #expect(report.rpcLatencies.count >= 15)
        #expect(
            report.rpcLatencies.allSatisfy { $0 <= bound },
            "max \(report.rpcLatencies.max() ?? .zero), bound \(bound)"
        )
    }

    @Test(arguments: paths)
    func ctrlCReachesTheHostInHalfARoundTripAndTheScreenStopsSoon(path: Path) {
        let simulation = Simulation(path: path)
        let report = simulation.run()
        #expect(report.ctrlCReachedHost.map { $0 <= path.rtt / 2 + simulation.step } == true)
        // In flight at most a window, unsent at most a window before it lags, then a snapshot; the
        // unsent part waits a round trip for the credits of what is in flight.
        let tail = 2 * Double(report.windowAtCtrlC) + Self.chunk + Double(simulation.snapshotSize)
        let bound =
            path.rtt / 2 + path.rtt + .seconds(tail / min(path.bandwidth, path.terminalRate)) + .milliseconds(10)
        #expect(report.screenStopped <= bound, "screen stopped after \(report.screenStopped), bound \(bound)")
    }

    @Test(arguments: paths)
    func smallTailIsConfirmedByTheTimer(path: Path) {
        #expect(Simulation(path: path).run().inFlightAtEnd == 0)
    }

    @Test(arguments: [Path.lan, .wan, .slow])
    func smallChunksAreConfirmedWithoutWaitingForAPing(path: Path) {
        var simulation = Simulation(path: path)
        simulation.policy = .reliable
        simulation.chunkSize = 1024
        simulation.producerRate = 20e3
        simulation.pingInterval = .seconds(60)
        simulation.ctrlCAt = .seconds(2)
        // Ctrl-C reaches the PTY half a round trip late; its last chunk takes a round trip and a tick to confirm.
        simulation.end = .seconds(2) + path.rtt * 2 + simulation.creditInterval * 4
        #expect(simulation.run().inFlightAtEnd == 0)
    }

    @Test func slowPathBeatsFixedWindows() {
        let adaptive = Simulation(path: .slow).run()
        var fixed = Simulation(path: .slow)
        fixed.end = .seconds(14)
        fixed.window = Self.fixedWindow(1 << 20)
        let large = fixed.run()
        fixed.window = Self.fixedWindow(256 << 10)
        let small = fixed.run()
        #expect(adaptive.screenStopped * 5 < large.screenStopped)
        #expect(adaptive.screenStopped < small.screenStopped)
        #expect(adaptive.rpcLatencies.percentile(0.5) * 10 < large.rpcLatencies.percentile(0.5))
        #expect(adaptive.rpcLatencies.percentile(0.5) * 2 < small.rpcLatencies.percentile(0.5))
    }

    @Test func longPathBeatsASmallFixedWindow() {
        let adaptive = Simulation(path: .far).run()
        var fixed = Simulation(path: .far)
        fixed.window = Self.fixedWindow(256 << 10)
        #expect(adaptive.throughput > 5 * fixed.run().throughput)
    }

    @Test func longFloodKeepsTheRoundTripClean() {
        var simulation = Simulation(path: .wan)
        simulation.ctrlCAt = .seconds(30)
        simulation.end = .seconds(32)
        let report = simulation.run()
        // PINGs behind DATA measure the queue; only the probes with nothing in flight count.
        #expect(report.minRTT.map { $0 <= Path.wan.rtt + .milliseconds(1) } == true)
        let expected = Self.expectedWindow(.wan)
        #expect(abs(Double(report.windowAtCtrlC) - expected) <= expected * 0.15)
    }

    @Test func windowShrinksWhenThePathSlowsDown() {
        var simulation = Simulation(path: .far)
        simulation.bandwidthChange = (.seconds(3), 125e3)
        simulation.ctrlCAt = .seconds(12)
        simulation.end = .seconds(12)
        let report = simulation.run()
        #expect(report.windowSizes[.seconds(2.5)].map { $0 > 2_000_000 } == true)
        #expect(report.windowSizes[.seconds(12)].map { $0 <= 128 * 1024 } == true)
    }

    @Test func rpcOvertakesAReliableBacklog() {
        var simulation = Simulation(path: .slow)
        simulation.policy = .reliable
        simulation.producerRate = 2e6
        let report = simulation.run()
        let bound = Path.slow.rtt + .seconds(Double(report.windowAtCtrlC) / Path.slow.bandwidth) + .milliseconds(10)
        // Megabytes wait behind the window; the RPC answers do not.
        #expect(report.rpcLatencies.allSatisfy { $0 <= bound })
    }

    @Test func floodGoesOnPastProbesWhenAChunkIsNeverConfirmed() {
        var simulation = Simulation(path: .wan)
        // One lost confirmation keeps the flight from draining for every later probe.
        simulation.unconfirmedChunks = [10]
        simulation.ctrlCAt = .seconds(25)
        simulation.end = .seconds(25)
        let report = simulation.run()
        // Each probe holds DATA for at most a second of the ten: the flood never stops.
        for second in 1..<25 {
            #expect(report.parsedAfter[second] ?? 0 > 0, "nothing parsed in second \(second)")
        }
        let parsed = Double((1..<25).reduce(0) { $0 + (report.parsedAfter[$1] ?? 0) })
        #expect(parsed >= 0.8 * 24 * Path.wan.bandwidth, "parsed \(parsed)")
    }

    @Test(arguments: [Path.wan, .slow])
    func probeHoldsAFloodToMeasureARisingRoundTrip(path: Path) {
        var simulation = Simulation(path: path)
        simulation.rttChange = (.seconds(4), path.rtt * 2)
        simulation.ctrlCAt = .seconds(25)
        simulation.end = .seconds(25)
        let report = simulation.run()
        // Every heartbeat PING of a flood goes behind DATA: only a probe that drained the flight takes the new round trip.
        let measured = report.minRTT.map { $0 >= path.rtt * 2 && $0 <= path.rtt * 2 + .milliseconds(1) }
        #expect(measured == true, "minRTT \(String(describing: report.minRTT))")
    }

    @Test(arguments: [Duration.milliseconds(20), .milliseconds(150)])
    func echoDoesNotWaitForAProbe(every interval: Duration) {
        // The echo of typing and a spinner: at 20 ms apart something is always in flight, at 150 ms the flight drains.
        var simulation = Simulation(path: .wan)
        simulation.chunkSize = 64
        simulation.producerRate = 64 / interval.seconds
        simulation.measuresDeliveries = true
        simulation.ctrlCAt = .seconds(25)
        simulation.end = .seconds(25)
        let report = simulation.run()
        // Probes fall due about 10 and 20 s in; each chunk still takes only the way there.
        let bound = Path.wan.rtt / 2 + .milliseconds(1)
        #expect(report.deliveries.count >= Int(24 / interval.seconds))
        #expect(report.deliveries.allSatisfy { $0 <= bound }, "slowest \(report.deliveries.max() ?? .zero)")
    }

    @Test func roundTripBetweenSparseEchoesIsStillMeasured() {
        var simulation = Simulation(path: .wan)
        simulation.chunkSize = 64
        simulation.producerRate = 64 / 0.15
        simulation.rttChange = (.seconds(4), .milliseconds(80))
        simulation.ctrlCAt = .seconds(25)
        simulation.end = .seconds(25)
        let report = simulation.run()
        let measured = report.minRTT.map { $0 >= .milliseconds(80) && $0 <= .milliseconds(81) }
        #expect(measured == true, "minRTT \(String(describing: report.minRTT))")
    }

    static let phonePaths: [Path] = [.wan, .slow, .far]

    static func ofAPhone(_ path: Path) -> Simulation {
        var simulation = Simulation(path: path)
        simulation.clientCreditInterval = .milliseconds(250)
        return simulation
    }

    @Test(arguments: phonePaths)
    func rareCreditsDoNotSlowAFlood(path: Path) {
        var simulation = Self.ofAPhone(path)
        let pastAProbeOfTheRoundTrip: Duration = .seconds(13)
        simulation.ctrlCAt = pastAProbeOfTheRoundTrip
        simulation.end = pastAProbeOfTheRoundTrip + .seconds(1)
        let report = simulation.run()
        let rate = min(path.bandwidth, path.terminalRate)
        let parsed = Double((9..<13).reduce(0) { $0 + (report.parsedAfter[$1] ?? 0) })
        #expect(parsed >= 0.9 * 4 * rate, "parsed \(parsed / 4 / rate) of the path")
        let expected = Self.expectedWindow(path)
        #expect(abs(Double(report.windowAtCtrlC) - expected) <= expected * 0.15, "window \(report.windowAtCtrlC)")
    }

    @Test(arguments: phonePaths)
    func rareCreditsDoNotHoldASpinner(path: Path) {
        var simulation = Self.ofAPhone(path)
        simulation.spinsWithoutFloodUntil = .seconds(14)
        simulation.measuresDeliveries = true
        simulation.ctrlCAt = .seconds(13)
        simulation.end = .seconds(13)
        let report = simulation.run()
        #expect(report.deliveries.count >= 120)
        let bound = path.rtt / 2 + .milliseconds(1)
        #expect(report.deliveries.allSatisfy { $0 <= bound }, "slowest \(report.deliveries.max() ?? .zero)")
    }

    @Test(arguments: phonePaths)
    func rareCreditsSlowAFloodAfterAQuietTimeForASecondAtMost(path: Path) {
        var rare = Self.ofAPhone(path)
        rare.spinsWithoutFloodUntil = .seconds(12)
        rare.ctrlCAt = .seconds(15)
        rare.end = .seconds(15)
        var usual = rare
        usual.clientCreditInterval = nil
        let (phone, mac) = (rare.run(), usual.run())
        for second in 12..<15 {
            let isFilling = second == 12
            let share = isFilling ? 0.6 : 0.95
            let (parsed, usualParsed) = (phone.parsedAfter[second] ?? 0, mac.parsedAfter[second] ?? 0)
            #expect(Double(parsed) >= share * Double(usualParsed), "second \(second): \(parsed) of \(usualParsed)")
        }
    }

    static func fixedWindow(_ size: Int) -> AdaptiveWindow.Configuration {
        var configuration = AdaptiveWindow.Configuration()
        configuration.minimum = size
        configuration.maximum = size
        return configuration
    }
}

struct AdaptiveWindowTests {
    @Test func startsAtTheMinimum() {
        let window = AdaptiveWindow()
        #expect(window.size == 64 * 1024)
        #expect(window.allows(64 * 1024, backlog: 64 * 1024, at: .zero))
    }

    @Test func creditBeyondWhatWasSentIsRefused() {
        var window = AdaptiveWindow()
        window.sent(100, at: .zero)
        let tooMuch = window.credited(101, at: .milliseconds(1))
        let all = window.credited(100, at: .milliseconds(1))
        #expect(!tooMuch)
        #expect(all)
        #expect(window.inFlight == 0)
    }

    @Test func repeatedOrOlderCreditChangesNothing() {
        var window = AdaptiveWindow()
        window.sent(100, at: .zero)
        let first = window.credited(60, at: .milliseconds(1))
        let older = window.credited(40, at: .milliseconds(2))
        #expect(first && older)
        #expect(window.inFlight == 40)
    }

    @Test func pingBehindDataIsNotARoundTrip() {
        var window = AdaptiveWindow()
        window.rttSample(.milliseconds(50), inFlightAtSend: 0, at: .zero)
        window.rttSample(.milliseconds(30), inFlightAtSend: 4096, at: .seconds(1))
        #expect(window.minRTT == .milliseconds(50))
        window.rttSample(.milliseconds(40), inFlightAtSend: 0, at: .seconds(2))
        #expect(window.minRTT == .milliseconds(40))
    }

    @Test func oldMinimumAsksForAProbeThatHoldsABacklog() {
        var window = AdaptiveWindow()
        window.rttSample(.milliseconds(50), inFlightAtSend: 0, at: .zero)
        window.sent(48 * 1024, at: .zero)
        #expect(!window.needsRTTProbe(at: .seconds(10)))
        #expect(window.awaitsProbe(at: .seconds(11)))
        // A flood waits for the flight to drain; the echo of a typed character does not.
        #expect(!window.allows(32 * 1024, backlog: 256 * 1024, at: .seconds(11)))
        #expect(window.allows(1, backlog: 1, at: .seconds(11)))
        _ = window.credited(48 * 1024, at: .seconds(11))
        window.probeSent()
        // The flood goes on behind the probe's PING, which it cannot delay.
        #expect(window.needsRTTProbe(at: .seconds(11)))
        #expect(!window.awaitsProbe(at: .seconds(11)))
        #expect(window.allows(32 * 1024, backlog: 256 * 1024, at: .seconds(11)))
        window.rttSample(.milliseconds(70), inFlightAtSend: 0, at: .seconds(11.07))
        #expect(window.minRTT == .milliseconds(70))
        #expect(!window.needsRTTProbe(at: .seconds(11.07)))
        #expect(window.awaitsProbe(at: .seconds(21.1)))
    }

    @Test func probeHoldEndsWhenTheFlightDoesNotDrain() {
        var window = AdaptiveWindow()
        window.rttSample(.milliseconds(50), inFlightAtSend: 0, at: .zero)
        window.sent(1000, at: .zero)
        #expect(window.needsRTTProbe(at: .seconds(10.5)))
        #expect(!window.allows(1000, backlog: 1 << 20, at: .seconds(10.5)))
        // The hold lasts max(2 × minRTT, 1 s) past the span.
        #expect(!window.needsRTTProbe(at: .seconds(11.1)))
        #expect(window.allows(1000, backlog: 1 << 20, at: .seconds(11.1)))
        window.settleProbe(at: .seconds(11.1))
        #expect(window.minRTT == .milliseconds(50))
        #expect(!window.needsRTTProbe(at: .seconds(21)))
        #expect(window.awaitsProbe(at: .seconds(21.2)))
    }

    @Test func probeHoldOfALongPathIsTwiceItsRoundTrip() {
        var window = AdaptiveWindow()
        window.rttSample(.milliseconds(800), inFlightAtSend: 0, at: .zero)
        #expect(window.needsRTTProbe(at: .seconds(11.5)))
        #expect(!window.needsRTTProbe(at: .seconds(11.7)))
    }

    @Test func windowStaysWithinItsBounds() {
        var window = AdaptiveWindow()
        window.rttSample(.seconds(1), inFlightAtSend: 0, at: .zero)
        window.sent(1 << 20, at: .zero)
        _ = window.credited(1 << 20, at: .milliseconds(1))
        #expect(window.size == 4 * 1024 * 1024)
    }
}

struct CreditReporterTests {
    @Test func creditsOnceTheThresholdWaits() {
        var reporter = CreditReporter(threshold: 16 * 1024, interval: .milliseconds(25))
        _ = reporter.consume(1024, at: .zero)
        let early = reporter.consume(10 * 1024, at: .milliseconds(1))
        let due = reporter.consume(6 * 1024, at: .milliseconds(2))
        #expect(early == nil)
        #expect(due == Credit(consumed: 17 * 1024))
        #expect(!reporter.hasUnreported)
    }

    @Test func flushConfirmsTheTail() {
        var reporter = CreditReporter()
        _ = reporter.consume(100, at: .zero)
        _ = reporter.consume(100, at: .milliseconds(1))
        #expect(reporter.hasUnreported)
        let tail = reporter.flush(at: .milliseconds(25))
        let nothing = reporter.flush(at: .milliseconds(50))
        #expect(tail == Credit(consumed: 200))
        #expect(nothing == nil)
    }

    @Test func smallChunkAfterAQuietIntervalIsCreditedAtOnce() {
        var reporter = CreditReporter(interval: .milliseconds(25))
        let first = reporter.consume(3, at: .seconds(1))
        let soon = reporter.consume(3, at: .seconds(1.01))
        let onTimer = reporter.flush(at: .seconds(1.035))
        let early = reporter.consume(3, at: .seconds(1.05))
        let quiet = reporter.consume(3, at: .seconds(1.06))
        #expect(first == Credit(consumed: 3))
        #expect(soon == nil)
        #expect(onTimer == Credit(consumed: 6))
        #expect(early == nil)
        #expect(quiet == Credit(consumed: 12))
    }

    @Test func defaultThresholdIsAQuarterOfTheSmallestWindow() {
        #expect(CreditReporter.defaultThreshold * 4 <= AdaptiveWindow.Configuration().minimum)
    }
}
