package struct RetryRule: Sendable, Hashable {
    package enum Answer: Sendable, Hashable {
        case after(Duration)
        case never
    }

    private static let first: Duration = .seconds(1)
    private static let longest: Duration = .seconds(60)
    /// Being let in is not enough: a connection cut right after it would be tried again without a pause.
    private static let goodLife: Duration = .seconds(60)

    private var failures = 0

    package init() {}

    package mutating func answer(to end: RelayEnd, lived: Duration, random: Double) -> Answer {
        if lived >= Self.goodLife { failures = 0 }
        switch end {
        case .closedHere: return .never
        case .lost, .notEntered, .overloaded: return grown(random)
        case .violation: return longest(random)
        case .refused(let refusal): return answer(to: refusal, random)
        case .notUpgraded(429, let retryAfter): return .after(max(retryAfter ?? Self.longest, nextPause(random)))
        case .notUpgraded: return grown(random)
        }
    }

    package mutating func answer(to end: ChannelEnd, lived: Duration, random: Double) -> Answer {
        if lived >= Self.goodLife { failures = 0 }
        switch end {
        case .closedHere, .replaced, .peerOffline, .connectionEnded: return .never
        case .closedThere, .broken, .expired, .notAnswered, .overloaded: return grown(random)
        }
    }

    private mutating func answer(to refusal: RelayRefusal, _ random: Double) -> Answer {
        switch refusal {
        case .replaced, .closed, .alreadyUsed, .updateRequired: return .never
        case .malformed, .tooBig: return longest(random)
        case .denied: return .after(.seconds(15 * 60))
        case .rateLimited: return .after(.seconds(60))
        case .busy: return .after(.seconds(10))
        case .unknownRoom, .slow: return grown(random)
        }
    }

    private mutating func grown(_ random: Double) -> Answer {
        .after(nextPause(random))
    }

    private mutating func nextPause(_ random: Double) -> Duration {
        let full = min(Self.longest, Self.first * (1 << min(failures, 10)))
        failures += 1
        return max(Self.first, full * (0.5 + 0.5 * random))
    }

    private mutating func longest(_ random: Double) -> Answer {
        failures = max(failures, 6)
        return grown(random)
    }
}
