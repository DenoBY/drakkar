import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Git log formatting")
struct GitFormatTests {
    @Test("A local branch and its remote twin on one commit share a chip, whatever their order")
    func twinChips() {
        let refs = [
            Ref(name: "origin/ghostty-pin", kind: .remote),
            Ref(name: "ghostty-pin", kind: .local),
            Ref(name: "origin/main", kind: .remote),
            Ref(name: "v1", kind: .tag),
        ]
        #expect(
            RefChip.chips(for: refs, remotes: ["origin"]) == [
                RefChip(name: "ghostty-pin", kind: .twin),
                RefChip(name: "origin/main", kind: .remote),
                RefChip(name: "v1", kind: .tag),
            ]
        )
    }

    @Test("The checked-out branch keeps its own chip, shared with its remote twin; a detached HEAD stays alone")
    func headChip() {
        let refs = [Ref(name: "main", kind: .head), Ref(name: "HEAD", kind: .head)]
        #expect(
            RefChip.chips(for: refs, remotes: ["origin"]) == [
                RefChip(name: "main", kind: .local), RefChip(name: "HEAD", kind: .local),
            ]
        )
        let tracked = [Ref(name: "main", kind: .head), Ref(name: "origin/main", kind: .remote)]
        #expect(RefChip.chips(for: tracked, remotes: ["origin"]) == [RefChip(name: "main", kind: .twin)])
        let detached = [Ref(name: "HEAD", kind: .head), Ref(name: "origin/HEAD", kind: .remote)]
        #expect(
            RefChip.chips(for: detached, remotes: ["origin"]) == [
                RefChip(name: "HEAD", kind: .local), RefChip(name: "origin/HEAD", kind: .remote),
            ]
        )
    }

    @Test("Dates read Today, Yesterday, or the day and time")
    func dates() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 18)))
        let today = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 17, minute: 1))
        )
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let older = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 20, minute: 53))
        )
        #expect(GitFormat.date(today, now: now, calendar: calendar) == "Today 17:01")
        #expect(GitFormat.date(yesterday, now: now, calendar: calendar) == "Yesterday 17:01")
        #expect(GitFormat.date(older, now: now, calendar: calendar) == "11.10.26, 20:53")
    }

    @Test("A typed day reads only when it is one: 31.02 and garbage do not roll over into another day")
    func parsedDays() throws {
        let calendar = Calendar.current
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 11)))
        #expect(GitFormat.parseDay("11.10.26", calendar: calendar) == day)
        #expect(GitFormat.parseDay(" 11.10.2026 ", calendar: calendar) == day)
        #expect(GitFormat.parseDay(GitFormat.day(day, calendar: calendar), calendar: calendar) == day)
        for wrong in ["31.02.26", "00.10.26", "11.13.26", "11.10", "11..26", "a.b.c", "11.10.26.1", ""] {
            #expect(GitFormat.parseDay(wrong, calendar: calendar) == nil, "\(wrong)")
        }
    }

    @Test("Counts leave out a zero side and say binary when git has no counts")
    func counts() {
        let font = DesignTokens.Text.monoSmall.nsFont
        #expect(GitFormat.counts(additions: 86, deletions: 0, font: font).string == "+86")
        #expect(GitFormat.counts(additions: 0, deletions: 4, font: font).string == "−4")
        #expect(GitFormat.counts(additions: 14, deletions: 22, font: font).string == "+14 −22")
        #expect(GitFormat.counts(additions: nil, deletions: nil, font: font).string == "binary")
    }
}
