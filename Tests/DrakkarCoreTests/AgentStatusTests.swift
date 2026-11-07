import DrakkarCore
import Foundation
import Testing

@Test("Rollup picks error over needs you over working over waiting over the usage limit over done")
func rollupOrder() {
    let limit = AgentStatus.limit(resetsAt: nil)
    #expect(AgentStatus.rollup([.done, .working, .needsYou]) == .needsYou)
    #expect(AgentStatus.rollup([.working, .error, .needsYou]) == .error)
    #expect(AgentStatus.rollup([.done, .idle]) == .done)
    #expect(AgentStatus.rollup([.done, limit, .idle]) == limit)
    #expect(AgentStatus.rollup([limit, .waiting(agents: 1)]) == .waiting(agents: 1))
    #expect(AgentStatus.rollup([limit, .exited(code: 1)]) == .exited(code: 1))
    #expect(AgentStatus.rollup([]) == .idle)
}

@Suite("When the usage limit starts over")
struct UsageLimitResetTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func usage(
        fiveHour: Int?,
        at fiveHourReset: TimeInterval = 3600,
        week: Int?,
        at weekReset: TimeInterval = 86_400
    ) -> AgentUsage {
        AgentUsage(
            fiveHour: fiveHour.map { AgentUsage.Limit(percent: $0, resetsAt: now.addingTimeInterval(fiveHourReset)) },
            week: week.map { AgentUsage.Limit(percent: $0, resetsAt: now.addingTimeInterval(weekReset)) }
        )
    }

    @Test("The limit at 100% tells the time; both at 100%, the later one")
    func usedUp() {
        #expect(usage(fiveHour: 100, week: 40).limitReset(now: now) == now.addingTimeInterval(3600))
        #expect(usage(fiveHour: 70, week: 100).limitReset(now: now) == now.addingTimeInterval(86_400))
        #expect(usage(fiveHour: 100, week: 100).limitReset(now: now) == now.addingTimeInterval(86_400))
        #expect(usage(fiveHour: 100, at: 90_000, week: 100).limitReset(now: now) == now.addingTimeInterval(90_000))
        #expect(usage(fiveHour: 100, week: nil).hasLimits)
    }

    @Test("Neither at 100%, such as a model's own limit, or one that starts over by now tells no time")
    func noTime() {
        #expect(usage(fiveHour: 99, week: 40).limitReset(now: now) == nil)
        #expect(usage(fiveHour: 100, at: -60, week: 30).limitReset(now: now) == nil)
        #expect(usage(fiveHour: 100, at: 0, week: nil).limitReset(now: now) == nil)
        #expect(usage(fiveHour: nil, week: nil).limitReset(now: now) == nil)
        #expect(!usage(fiveHour: nil, week: nil).hasLimits)
        #expect(AgentUsage(fiveHour: AgentUsage.Limit(percent: 100)).limitReset(now: now) == nil)
    }
}

@Test("RGBA renders as #RRGGBB")
func rgbaHex() {
    #expect(RGBA(hex: 0xCC7832).hexString == "#CC7832")
}

@Test("Empty and relative paths do not become file URLs")
func absolutePathOnly() {
    #expect(URL(absolutePath: "", isDirectory: true) == nil)
    #expect(URL(absolutePath: "src/app", isDirectory: true) == nil)
    #expect(URL(absolutePath: "/tmp/x", isDirectory: false)?.path == "/tmp/x")
}
