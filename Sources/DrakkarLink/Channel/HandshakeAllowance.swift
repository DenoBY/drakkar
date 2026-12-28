struct HandshakeAllowance: Sendable {
    static let atOnce = 10
    static let interval: Duration = .seconds(1)

    private var spentUntil: Duration = .zero

    mutating func take(at now: Duration) -> Bool {
        let start = max(spentUntil, now)
        guard start - now <= Self.interval * (Self.atOnce - 1) else { return false }
        spentUntil = start + Self.interval
        return true
    }
}
