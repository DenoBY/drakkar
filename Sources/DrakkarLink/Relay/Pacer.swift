/// Half the burst and nine tenths of the rate: the network may hold messages up and deliver them all at once, and the
/// relay's own allowance, full while nothing came, does not grow meanwhile.
struct Pacer: Sendable {
    private static let messageBytes = Double(Envelope.maximumBytes)

    private var bytes: Allowance
    private var messages: Allowance

    init(_ limits: RelayLimits, at now: Duration) {
        bytes = Allowance(
            perSecond: limits.bytesPerSecond,
            burst: limits.burstBytes,
            atLeast: Self.messageBytes,
            at: now
        )
        messages = Allowance(perSecond: limits.messagesPerSecond, burst: limits.burstMessages, atLeast: 1, at: now)
    }

    func wait(at now: Duration) -> Duration {
        max(bytes.wait(for: Self.messageBytes, at: now), messages.wait(for: 1, at: now))
    }

    mutating func sent(_ byteCount: Int, at now: Duration) {
        bytes.take(Double(byteCount), at: now)
        messages.take(1, at: now)
    }

    private struct Allowance: Sendable {
        private let perSecond: Double
        private let most: Double
        private var level: Double
        private var updated: Duration

        init(perSecond: Int, burst: Int, atLeast least: Double, at now: Duration) {
            self.perSecond = Double(perSecond) * 0.9
            most = max(Double(burst) / 2, least)
            level = most
            updated = now
        }

        func wait(for amount: Double, at now: Duration) -> Duration {
            let missing = amount - level(at: now)
            // A level that grew for exactly this wait may miss a hair to rounding.
            return missing < 0.001 ? .zero : .seconds(missing / perSecond)
        }

        mutating func take(_ amount: Double, at now: Duration) {
            level = level(at: now) - amount
            updated = now
        }

        private func level(at now: Duration) -> Double {
            min(most, level + (now - updated) / .seconds(1) * perSecond)
        }
    }
}
