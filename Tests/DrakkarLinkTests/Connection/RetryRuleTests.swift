import Testing

@testable import DrakkarLink

struct RetryRuleTests {
    private func delay(_ end: RelayEnd, after rule: RetryRule = RetryRule(), random: Double = 1) -> RetryRule.Answer {
        var rule = rule
        return rule.answer(to: end, lived: .zero, random: random)
    }

    @Test
    func everyWordOfTheRelayHasItsAnswer() {
        let answers: [RelayRefusal: RetryRule.Answer] = [
            .malformed: .after(.seconds(60)), .denied: .after(.seconds(900)), .unknownRoom: .after(.seconds(1)),
            .replaced: .never, .closed: .never, .tooBig: .after(.seconds(60)), .alreadyUsed: .never,
            .updateRequired: .never, .rateLimited: .after(.seconds(60)), .busy: .after(.seconds(10)),
            .slow: .after(.seconds(1)),
        ]
        for refusal in RelayRefusal.allCases { #expect(delay(.refused(refusal)) == answers[refusal]) }
        #expect(
            RelayRefusal.allCases.map(\.rawValue)
                == [4400, 4401, 4404, 4409, 4410, 4413, 4423, 4426, 4429, 4503, 4508]
        )
    }

    @Test
    func otherEndsOfAConnection() {
        #expect(delay(.closedHere) == .never)
        #expect(delay(.lost) == .after(.seconds(1)))
        #expect(delay(.notEntered) == .after(.seconds(1)))
        #expect(delay(.violation) == .after(.seconds(60)))
        #expect(delay(.notUpgraded(status: 429, retryAfter: .seconds(7))) == .after(.seconds(7)))
        #expect(delay(.notUpgraded(status: 429, retryAfter: nil)) == .after(.seconds(60)))
        #expect(delay(.notUpgraded(status: 502, retryAfter: nil)) == .after(.seconds(1)))
    }

    @Test
    func pauseGrowsToAMinuteAndIsSpread() {
        var rule = RetryRule()
        let pauses = (0..<9).map { _ in rule.answer(to: .lost, lived: .zero, random: 1) }
        #expect(pauses == [1, 2, 4, 8, 16, 32, 60, 60, 60].map { .after(.seconds($0)) })
        #expect(delay(.lost, after: rule, random: 0) == .after(.seconds(30)))
    }

    @Test
    func onlyAMinuteOfLifeStartsTheCountAnew() {
        var rule = RetryRule()
        for _ in 0..<3 { _ = rule.answer(to: .lost, lived: .zero, random: 1) }
        #expect(rule.answer(to: .lost, lived: .seconds(59), random: 1) == .after(.seconds(8)))
        #expect(rule.answer(to: .lost, lived: .seconds(60), random: 1) == .after(.seconds(1)))
    }

    @Test
    func endsOfAChannel() {
        for end in [ChannelEnd.closedHere, .replaced, .peerOffline, .connectionEnded] {
            var rule = RetryRule()
            #expect(rule.answer(to: end, lived: .zero, random: 1) == .never)
        }
        for end in [ChannelEnd.closedThere, .broken, .expired, .notAnswered] {
            var rule = RetryRule()
            #expect(rule.answer(to: end, lived: .zero, random: 1) == .after(.seconds(1)))
            #expect(rule.answer(to: end, lived: .zero, random: 1) == .after(.seconds(2)))
        }
    }
}
