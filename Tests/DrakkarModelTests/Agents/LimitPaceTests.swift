import DrakkarModel
import Foundation
import Testing

@Suite("Pace of a subscription limit")
struct LimitPaceTests {
    private static let utc = TimeZone(identifier: "UTC") ?? .gmt
    private static let hour: TimeInterval = 3600
    private let now = Date(timeIntervalSince1970: 1_791_988_200)

    private func limit(_ percent: Int, resetsIn hours: Double) -> AgentUsage.Limit {
        AgentUsage.Limit(percent: percent, resetsAt: now.addingTimeInterval(hours * Self.hour))
    }

    private func pace(_ window: LimitPace.Window, _ percent: Int, resetsIn hours: Double) throws -> LimitPace {
        try #require(LimitPace(limit(percent, resetsIn: hours), of: window, now: now))
    }

    @Test("The share of the window gone comes from the time left: 2 of 5 hours, 4 of 7 days; never outside the bar")
    func elapsed() throws {
        #expect(try #require(pace(.fiveHour, 12, resetsIn: 3).elapsed).isApproximately(0.4))
        #expect(try #require(pace(.week, 29, resetsIn: 72).elapsed).isApproximately(4.0 / 7))
        #expect(try pace(.fiveHour, 0, resetsIn: 6).elapsed == 0)
    }

    private static let timesLeft: [(Double, String)] = [
        (0.001, "84% · 1m"), (40.0 / 60, "84% · 40m"), (1, "84% · 1h"), (2.9, "84% · 3h"), (24, "84% · 1d"),
        (72, "84% · 3d"),
    ]

    @Test("The row says the share and the time left in minutes, hours or days", arguments: timesLeft)
    func summary(hours: Double, text: String) throws {
        #expect(try pace(.week, 84, resetsIn: hours).summary == text)
    }

    @Test("Under the pace the tooltip tells what may be spent, over it when the limit runs out")
    func toolTips() throws {
        func toolTip(_ window: LimitPace.Window, _ percent: Int, _ hours: Double) throws -> String {
            try pace(window, percent, resetsIn: hours).toolTip(timeZone: Self.utc)
        }
        #expect(
            try toolTip(.week, 29, 72)
                == "Weekly limit: 29% used, 57% of the time gone. About 23% a day lasts until it resets Sat 14:30"
        )
        #expect(
            try toolTip(.fiveHour, 62, 3)
                == "5-hour limit: 62% used, 40% of the time gone. At this pace it runs out at 15:43, resets at 17:30"
        )
        #expect(
            try toolTip(.fiveHour, 80, 0.5)
                == "5-hour limit: 80% used, 90% of the time gone. 20% is left, resets at 15:00"
        )
        #expect(try toolTip(.fiveHour, 100, 3) == "5-hour limit: used up, resets at 17:30")
        #expect(try toolTip(.fiveHour, 0, 6).contains("0% used, 0% of the time gone"))
    }

    @Test("A limit without a reset time shows its share alone, no pace")
    func noReset() throws {
        let pace = try #require(LimitPace(AgentUsage.Limit(percent: 55), of: .week, now: now))
        #expect(pace.elapsed == nil)
        #expect(pace.summary == "55%")
        #expect(pace.level == .warning)
        #expect(pace.toolTip() == "Weekly limit: 55% used")
    }

    @Test("Only the limits that hold are shown: one not told or started over has no row")
    func missingLimits() {
        func windows(_ usage: AgentUsage) -> [LimitPace.Window] { usage.limitPaces(now: now).map(\.window) }
        let both = AgentUsage(fiveHour: limit(1, resetsIn: 1), week: limit(1, resetsIn: 1))
        #expect(windows(both) == [.fiveHour, .week])
        #expect(windows(AgentUsage(week: limit(1, resetsIn: 1))) == [.week])
        #expect(windows(AgentUsage(fiveHour: limit(90, resetsIn: 0), week: limit(1, resetsIn: 1))) == [.week])
        #expect(windows(AgentUsage()).isEmpty)
    }

    @Test("An idle session's old share does not replace a newer one of the window; another window does")
    func updates() {
        let known = AgentUsage(fiveHour: limit(40, resetsIn: 3), week: limit(20, resetsIn: 72))
        let stale = known.limits(updatedBy: AgentUsage(fiveHour: limit(31, resetsIn: 3)), now: now)
        #expect(stale == known)
        let grown = known.limits(updatedBy: AgentUsage(fiveHour: limit(44, resetsIn: 3)), now: now)
        #expect(grown.fiveHour?.percent == 44)
        #expect(grown.week == known.week)
        #expect(known.limits(updatedBy: AgentUsage(fiveHour: limit(99, resetsIn: -1)), now: now) == known)
        let otherAccount = known.limits(updatedBy: AgentUsage(week: limit(3, resetsIn: 30)), now: now)
        #expect(otherAccount.week?.percent == 3)
        let nextWindow = AgentUsage(fiveHour: limit(95, resetsIn: -1))
            .limits(updatedBy: AgentUsage(fiveHour: limit(2, resetsIn: 5)), now: now)
        #expect(nextWindow.fiveHour?.percent == 2)
    }
}

extension Double {
    fileprivate func isApproximately(_ other: Double) -> Bool { abs(self - other) < 0.0001 }
}
