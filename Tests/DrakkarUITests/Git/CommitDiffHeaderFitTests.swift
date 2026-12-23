import CoreGraphics
import Testing

@testable import DrakkarUI

/// The left of the row over a commit's diff gives up room in its order and never runs under the view switch.
struct CommitDiffHeaderFitTests {
    private typealias Part = CommitDiffHeaderFit.Part

    /// Five parts of every kind, the last two of one rank.
    private let parts = [
        Part(width: 110, gap: 0, gives: .shortensThenGoes(to: 64), rank: 3),
        Part(width: 190, gap: 10, gives: .shortens(to: 100), rank: 4),
        Part(width: 120, gap: 10, gives: .goes, rank: 1),
        Part(width: 140, gap: 10, gives: .shortensThenGoes(to: 64), rank: 0),
        Part(width: 70, gap: 10, gives: .shortensThenGoes(to: 64), rank: 0),
    ]

    private func plan(_ budget: CGFloat) -> [CGFloat?] {
        CommitDiffHeaderFit.plan(budget: budget, parts: parts)
    }

    @Test func everythingFitsAsItIs() {
        // 110 + 200 + 130 + 150 + 80 = 670.
        #expect(plan(1000) == [110, 190, 120, 140, 70])
        #expect(plan(670) == [110, 190, 120, 140, 70])
    }

    @Test func amongEqualRanksTheLastShortensThenGoes() {
        #expect(plan(664) == [110, 190, 120, 140, 64])
        #expect(plan(663) == [110, 190, 120, 140, nil])
    }

    @Test func thenTheOneBeforeIt() {
        // Without the last part: 590.
        #expect(plan(570) == [110, 190, 120, 120, nil])
        #expect(plan(503) == [110, 190, 120, nil, nil])
    }

    @Test func thenAPartThatOnlyGoesFreesRoomForOneBeforeIt() {
        // 310 without the last three leaves 129: the first of them to have gone last comes back, 119 of it.
        #expect(plan(439) == [110, 190, nil, 119, nil])
        #expect(plan(384) == [110, 190, nil, 64, nil])
        #expect(plan(383) == [110, 190, nil, nil, nil])
    }

    @Test func thenTheFirstShortensThenGoesWithItsGap() {
        #expect(plan(300) == [100, 190, nil, nil, nil])
        #expect(plan(264) == [64, 190, nil, nil, nil])
        #expect(plan(263) == [nil, 190, nil, nil, nil])
    }

    @Test func theHighestRankShortensLastAndStays() {
        #expect(plan(150) == [nil, 150, nil, nil, nil])
        #expect(plan(100) == [nil, 100, nil, nil, nil])
        #expect(plan(90) == [nil, 100, nil, nil, nil])
    }

    @Test func neverWiderThanTheRoom() {
        for budget in stride(from: CGFloat(100), through: 1000, by: 7) {
            #expect(CommitDiffHeaderFit.used(by: parts, plan(budget)) <= budget, "at \(budget)")
        }
    }
}
