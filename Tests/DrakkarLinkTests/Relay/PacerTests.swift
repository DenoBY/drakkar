import Testing

@testable import DrakkarLink

struct PacerTests {
    /// `Meter` in the relay's `limits.ts`.
    private struct RelayMeter {
        var bytes = 8_388_608.0
        var messages = 1600.0
        var updated: Duration = .zero

        mutating func take(_ count: Int, at now: Duration) -> Bool {
            let seconds = (now - updated) / .seconds(1)
            updated = now
            bytes = min(8_388_608, bytes + seconds * 1_048_576) - Double(count)
            messages = min(1600, messages + seconds * 200) - 1
            return bytes >= 0 && messages >= 0
        }
    }

    private func departures(size: Int, for duration: Duration) -> [Duration] {
        var pacer = Pacer(usualLimits, at: .zero)
        var now: Duration = .zero
        var departures: [Duration] = []
        while now < duration {
            let wait = pacer.wait(at: now)
            if wait == .zero {
                pacer.sent(size, at: now)
                departures.append(now)
            } else {
                now += wait
            }
        }
        return departures
    }

    @Test(arguments: [30, 1000, 65536])
    func messagesHeldUpAndDeliveredAtOnceStayWithinTheRelaysLimits(size: Int) {
        let departures = departures(size: size, for: .seconds(60))
        let holds: [Range<Duration>] = [
            .zero..<(.zero), .zero..<(.seconds(1)), .zero..<(.seconds(4)), .seconds(30)..<(.seconds(34)),
        ]
        for hold in holds {
            var meter = RelayMeter()
            for departure in departures {
                let isTaken = meter.take(size, at: hold.contains(departure) ? hold.upperBound : departure)
                #expect(isTaken)
            }
        }
    }

    @Test
    func longRunKeepsNineTenthsOfTheRate() {
        let large = departures(size: 65536, for: .seconds(100)).count * 65536
        #expect((94_000_000...100_000_000).contains(large))
        let small = departures(size: 30, for: .seconds(100)).count
        #expect((18_700...18_900).contains(small))
    }
}
