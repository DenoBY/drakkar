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
///   flight drain, pings, and goes on at once, since bytes behind the PING do not delay it. A
///   flight that does not drain within `max(2 × minRTT, probeDrainLimit)` lifts the hold, and the
///   old minimum stands for another `rttSpan`: a receiver that confirms slowly must not stop the
///   stream. A sender with little to send is not held at all: it does not keep the path full, and
///   the echo of a typed character would wait a round trip or two.
/// - Until the rate stops growing, the window is `startupGain` times larger, so a long path
///   fills in a few round trips rather than dozens.
///
/// Time is a `Duration` since any fixed origin, so the same code runs on a clock or a simulation.
package struct AdaptiveWindow: Sendable {
    /// The largest window any side may use: a receiver ends a connection whose peer has more unconfirmed.
    package static let largestWindow = 4 * 1024 * 1024

    /// The window's limits and filters.
    package struct Configuration: Sendable {
        package var minimum = 64 * 1024
        /// At most ``AdaptiveWindow/largestWindow``.
        package var maximum = AdaptiveWindow.largestWindow
        /// Added to `minRTT`: the queue the window allows beyond the bandwidth-delay product.
        package var allowance: Duration = .milliseconds(50)
        /// How long a rate sample counts toward the maximum.
        package var rateSpan: Duration = .seconds(2)
        /// How long the minimum round trip stands before it is measured again.
        package var rttSpan: Duration = .seconds(10)
        /// The least time DATA waits for the flight to drain before a probe; twice `minRTT` when longer.
        package var probeDrainLimit: Duration = .seconds(1)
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
    /// When DATA is next held for a probe.
    private var probeDueAt: Duration = .zero
    /// The `probeDueAt` whose probe PING went out.
    private var probedFor: Duration?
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
        let maximum = min(configuration.maximum, Self.largestWindow)
        guard bytes.isFinite else { return maximum }
        return Int(min(max(bytes, Double(configuration.minimum)), Double(maximum)))
    }

    /// Whether the round trip is due to be measured again.
    ///
    /// - Parameter now: The current time.
    /// - Returns: `true` from `rttSpan` after the last clean round trip until it is measured again
    ///   or the flight fails to drain in time.
    package func needsRTTProbe(at now: Duration) -> Bool {
        guard let minRTT else { return false }
        return now > probeDueAt && now <= probeDueAt + drainLimit(minRTT)
    }

    /// Whether a due probe waits for the flight to drain.
    ///
    /// - Parameter now: The current time.
    /// - Returns: `true` until the probe PING goes out: the sender holds a flood of DATA until
    ///   nothing is in flight, then sends the PING and calls ``probeSent()``.
    package func awaitsProbe(at now: Duration) -> Bool {
        needsRTTProbe(at: now) && probedFor != probeDueAt
    }

    /// Records that the probe PING went out with nothing in flight: DATA may follow it at once.
    package mutating func probeSent() {
        probedFor = probeDueAt
    }

    /// Schedules the next probe once a hold has run out without a clean round trip.
    ///
    /// - Parameter now: The current time.
    package mutating func settleProbe(at now: Duration) {
        guard let minRTT, now > probeDueAt + drainLimit(minRTT) else { return }
        probeDueAt = now + configuration.rttSpan
    }

    private func drainLimit(_ minRTT: Duration) -> Duration {
        max(minRTT * 2, configuration.probeDrainLimit)
    }

    /// Whether a DATA payload of `bytes` may go out now.
    ///
    /// - Parameters:
    ///   - bytes: The payload.
    ///   - backlog: Counted bytes the sender has to send, the payload's included; `Int.max` for a flood
    ///     whose queue a drop just emptied.
    ///   - now: The current time.
    /// - Returns: `true` when it fits the window, or when nothing is in flight; while a probe awaits
    ///   the drain, only when the flight and the backlog together fit the minimum window.
    package func allows(_ bytes: Int, backlog: Int, at now: Duration) -> Bool {
        // `inFlight + backlog > minimum`, kept from overflowing by a flood's `Int.max`.
        if awaitsProbe(at: now), backlog > configuration.minimum - inFlight { return false }
        return inFlight == 0 || inFlight + bytes <= size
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
        // A larger round trip replaces the minimum only once the minimum is old: the path changed.
        if let minRTT, rtt > minRTT, now - minRTTAt <= configuration.rttSpan { return }
        minRTT = rtt
        minRTTAt = now
        probeDueAt = now + configuration.rttSpan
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
