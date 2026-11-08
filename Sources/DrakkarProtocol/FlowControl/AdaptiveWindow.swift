/// The credit window of one connection's sender: how many counted DATA bytes may be unconfirmed.
///
/// The window follows the path's bandwidth-delay product:
/// `clamp(deliveryRate × (minRTT + allowance), minimum, maximum)`. A fixed window fits no path
/// at once: 1 MiB is seconds of screen tail after Ctrl-C at 1 Mbit/s, 256 KiB starves a link with
/// 150 ms of round trip. The tail after Ctrl-C and the wait of an RPC behind DATA stay near
/// `minRTT + allowance` on a fast path and near `minimum / rate` on a slow one.
///
/// - `deliveryRate` is measured from CREDIT frames, the receiver's processed bytes, so a slow
///   terminal counts as a slow path. Each sample spans from the send of the newest confirmed
///   bytes back to the confirmations known then, and the rate is the largest recent sample.
///   Samples taken while the sender had nothing to send only raise it.
/// - `minRTT` is the smallest PING round trip sent with nothing in flight: a PING behind DATA
///   measures the queue, and taking such samples would grow the window without end. When the
///   minimum gets old during a long flood, the window asks for a probe: the sender lets the
///   flight drain and pings.
/// - Until the rate stops growing, the window is `startupGain` times larger, so a long path
///   fills in a few round trips rather than dozens.
///
/// Time is a `Duration` since any fixed origin, so the same code runs on a clock or a simulation.
package struct AdaptiveWindow: Sendable {
    /// The window's limits and filters.
    package struct Configuration: Sendable {
        package var minimum = 64 * 1024
        package var maximum = 4 * 1024 * 1024
        /// Added to `minRTT`: the queue the window allows beyond the bandwidth-delay product.
        package var allowance: Duration = .milliseconds(50)
        /// How long a rate sample counts toward the maximum.
        package var rateSpan: Duration = .seconds(2)
        /// How long the minimum round trip stands before it is measured again.
        package var rttSpan: Duration = .seconds(10)
        package var startupGain = 2.0
        /// Round trips without 25 % rate growth that end startup.
        package var startupRounds = 3

        package init() {}
    }

    package let configuration: Configuration
    /// Counted bytes sent so far.
    package private(set) var sent: UInt64 = 0
    /// Counted bytes the receiver confirmed so far.
    package private(set) var consumed: UInt64 = 0
    /// The smallest clean round trip.
    package private(set) var minRTT: Duration?
    private var minRTTAt: Duration = .zero
    private var records = Fifo<SendRecord>()
    private var consumedAt: Duration = .zero
    private var firstSentAt: Duration = .zero
    private var appLimitedUntil: UInt64 = 0
    private var rates = MaxFilter()
    private var startup = Startup()

    package init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Counted bytes sent and not yet confirmed.
    package var inFlight: Int { Int(sent - consumed) }

    /// Bytes per second the receiver processes, `nil` before the first sample.
    package var deliveryRate: Double? { rates.maximum }

    /// Whether the window has stopped growing faster than its formula.
    package var isPipeFull: Bool { startup.isOver }

    /// The window in bytes.
    package var size: Int {
        guard let rate = rates.maximum, let minRTT else { return configuration.minimum }
        let gain = startup.isOver ? 1 : configuration.startupGain
        let bytes = rate * (minRTT + configuration.allowance).seconds * gain
        guard bytes.isFinite else { return configuration.maximum }
        return Int(min(max(bytes, Double(configuration.minimum)), Double(configuration.maximum)))
    }

    /// Whether the round trip must be measured again before more DATA goes out.
    ///
    /// - Parameter now: The current time.
    /// - Returns: `true` while the minimum is older than `rttSpan`; the sender then holds DATA
    ///   until nothing is in flight and sends a PING.
    package func needsRTTProbe(at now: Duration) -> Bool {
        minRTT != nil && now - minRTTAt > configuration.rttSpan
    }

    /// Whether a DATA payload of `bytes` may go out now.
    ///
    /// - Parameters:
    ///   - bytes: The payload.
    ///   - now: The current time.
    /// - Returns: `true` when it fits the window, or when nothing is in flight.
    package func allows(_ bytes: Int, at now: Duration) -> Bool {
        !needsRTTProbe(at: now) && (inFlight == 0 || inFlight + bytes <= size)
    }

    /// Records counted bytes handed to the transport.
    ///
    /// - Parameters:
    ///   - bytes: The payload of the DATA frame.
    ///   - now: When it was sent.
    package mutating func sent(_ bytes: Int, at now: Duration) {
        if inFlight == 0 {
            // A send after idle starts a new sample interval rather than spanning the idle time.
            firstSentAt = now
            consumedAt = now
        }
        sent += UInt64(bytes)
        records.append(
            SendRecord(
                end: sent,
                sentAt: now,
                consumedAtSend: consumed,
                consumedTimeAtSend: consumedAt,
                firstSentAt: firstSentAt
            )
        )
    }

    /// Records that the sender ran out of DATA; with room for a whole chunk more, rate samples of
    /// the bytes sent so far show the sender, not the path.
    ///
    /// Without that room the window is what holds the sender back: a terminal stream whose DATA
    /// was just dropped for a snapshot has nothing queued, yet the window is full.
    package mutating func markAppLimited() {
        guard inFlight + DataChunk.maximumBytes <= size else { return }
        appLimitedUntil = max(sent, 1)
    }

    /// Takes a connection CREDIT.
    ///
    /// - Parameters:
    ///   - total: The receiver's processed counted bytes.
    ///   - now: When the CREDIT arrived.
    /// - Returns: `false` when the receiver confirms more than was sent: a broken peer.
    package mutating func credited(_ total: UInt64, at now: Duration) -> Bool {
        guard total <= sent else { return false }
        guard total > consumed else { return true }
        var newest: SendRecord?
        while let record = records.first, record.end <= total {
            newest = records.removeFirst()
        }
        consumed = total
        consumedAt = now
        guard let newest else { return true }
        firstSentAt = newest.sentAt
        let interval = max(newest.sentAt - newest.firstSentAt, now - newest.consumedTimeAtSend)
        guard interval > .zero else { return true }
        let rate = Double(total - newest.consumedAtSend) / interval.seconds
        let appLimited = newest.end <= appLimitedUntil
        if appLimited, rate <= rates.maximum ?? 0 { return true }
        rates.add(rate, at: now, span: configuration.rateSpan)
        if !appLimited {
            startup.sampled(
                rate: rates.maximum ?? rate,
                end: sent,
                confirmed: newest.end,
                rounds: configuration.startupRounds
            )
        }
        return true
    }

    /// Takes a PING round trip.
    ///
    /// - Parameters:
    ///   - rtt: The round trip.
    ///   - inFlightAtSend: `inFlight` when the PING left; only a PING with nothing ahead of it measures the path.
    ///   - now: When the PONG arrived.
    package mutating func rttSample(_ rtt: Duration, inFlightAtSend: Int, at now: Duration) {
        guard inFlightAtSend == 0 else { return }
        if let minRTT, rtt > minRTT, !needsRTTProbe(at: now) { return }
        minRTT = rtt
        minRTTAt = now
    }
}

private struct SendRecord: Sendable {
    var end: UInt64
    var sentAt: Duration
    var consumedAtSend: UInt64
    var consumedTimeAtSend: Duration
    var firstSentAt: Duration
}

/// The largest sample of the last `span`.
private struct MaxFilter: Sendable {
    private var samples = Fifo<(at: Duration, rate: Double)>()

    var maximum: Double? { samples.first?.rate }

    mutating func add(_ rate: Double, at now: Duration, span: Duration) {
        while let first = samples.first, now - first.at > span {
            _ = samples.removeFirst()
        }
        samples.removeLast(while: { $0.rate <= rate })
        samples.append((now, rate))
    }
}

/// Startup ends when the rate has not grown by 25 % for a few round trips.
private struct Startup: Sendable {
    private(set) var isOver = false
    private var roundEnd: UInt64 = 0
    private var bestRate = 0.0
    private var flatRounds = 0

    mutating func sampled(rate: Double, end: UInt64, confirmed: UInt64, rounds: Int) {
        guard !isOver, confirmed >= roundEnd else { return }
        roundEnd = end
        if rate >= bestRate * 1.25 {
            bestRate = rate
            flatRounds = 0
        } else {
            flatRounds += 1
            isOver = flatRounds >= rounds
        }
    }
}

extension Duration {
    /// The duration in seconds.
    package var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
