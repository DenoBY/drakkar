#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether a subscription limit lasts until its reset at an even pace: it does while ``percent`` stays under
/// ``elapsed``.
package struct LimitPace: Sendable, Hashable {
    package enum Window: Sendable, Hashable, CaseIterable {
        case fiveHour, week

        package var label: String {
            switch self {
            case .fiveHour: "5h"
            case .week: "week"
            }
        }

        fileprivate var name: String {
            switch self {
            case .fiveHour: "5-hour limit"
            case .week: "Weekly limit"
            }
        }

        fileprivate var length: TimeInterval {
            switch self {
            case .fiveHour: 5 * 3600
            case .week: 7 * 24 * 3600
            }
        }

        fileprivate var allowance: (length: TimeInterval, words: String) {
            switch self {
            case .fiveHour: (3600, "an hour")
            case .week: (24 * 3600, "a day")
            }
        }
    }

    package let window: Window
    package let percent: Int
    package let elapsed: Double?
    private let resetsAt: Date?
    private let now: Date

    package init?(_ limit: AgentUsage.Limit, of window: Window, now: Date) {
        guard !limit.isOver(at: now) else { return nil }
        self.window = window
        self.now = now
        percent = limit.percent
        resetsAt = limit.resetsAt
        elapsed = limit.resetsAt.map { 1 - min(1, $0.timeIntervalSince(now) / window.length) }
    }

    package var level: ContextLevel {
        ContextLevel(percent: percent)
    }

    package var summary: String {
        guard let resetsAt else { return "\(percent)%" }
        return "\(percent)% · \(Self.timeLeft(resetsAt.timeIntervalSince(now)))"
    }

    package func toolTip(timeZone: TimeZone = .current) -> String {
        guard let resetsAt, let elapsed else { return "\(window.name): \(percent)% used" }
        let reset = UsageText.resetPhrase(resetsAt, now: now, timeZone: timeZone)
        guard percent < 100 else { return "\(window.name): used up, \(reset)" }
        let gone = Int((elapsed * 100).rounded())
        let start = "\(window.name): \(percent)% used, \(gone)% of the time gone. "
        if Double(percent) > elapsed * 100 {
            let spent = window.length * elapsed
            let left = spent * Double(100 - percent) / Double(percent)
            let end = UsageText.resetTime(now.addingTimeInterval(left), now: now, timeZone: timeZone)
            return start + "At this pace it runs out \(left < 24 * 3600 ? "at " : "")\(end), \(reset)"
        }
        let stretches = resetsAt.timeIntervalSince(now) / window.allowance.length
        guard stretches > 1 else { return start + "\(100 - percent)% is left, \(reset)" }
        let even = Int(Double(100 - percent) / stretches)
        return start + "About \(even)% \(window.allowance.words) lasts until it \(reset)"
    }

    private static func timeLeft(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = Int((seconds / 3600).rounded())
        guard hours >= 24 else { return "\(hours)h" }
        return "\(Int((seconds / (24 * 3600)).rounded()))d"
    }
}

extension AgentUsage.Limit {
    func isOver(at moment: Date) -> Bool {
        resetsAt.map { $0 <= moment } ?? false
    }

    private func isSameWindow(as other: Self) -> Bool {
        guard let resetsAt, let otherReset = other.resetsAt else { return false }
        return abs(resetsAt.timeIntervalSince(otherReset)) < 60
    }

    // Every session tells the limits of its own last reply, so an idle one repeats an old share: within one window
    // the share only grows. A report of another window wins, such as after a sign-in to another account.
    fileprivate static func latest(_ known: Self?, told: Self?, now: Date) -> Self? {
        guard let told, !told.isOver(at: now) else { return known }
        guard let known, known.isSameWindow(as: told) else { return told }
        return known.percent > told.percent ? known : told
    }
}

extension AgentUsage {
    package func limits(updatedBy report: AgentUsage, now: Date) -> AgentUsage {
        AgentUsage(
            fiveHour: .latest(fiveHour, told: report.fiveHour, now: now),
            week: .latest(week, told: report.week, now: now)
        )
    }

    package func limitPaces(now: Date) -> [LimitPace] {
        [(fiveHour, .fiveHour), (week, .week)].compactMap { (limit: Limit?, window: LimitPace.Window) in
            limit.flatMap { LimitPace($0, of: window, now: now) }
        }
    }
}
