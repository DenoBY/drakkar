import CoreGraphics
import Testing

@testable import DrakkarUI

/// The left of Review's header gives up room in its order and never runs under the view switch.
struct ReviewHeaderFitTests {
    private typealias Part = ReviewHeaderFit.Part

    /// `● fix-reattach [Uncommitted | vs main ▾] +40 −40 · 40 files 41 commits ahead of main working`,
    /// ranked as the header ranks them.
    private let parts = [
        Part(width: 110, gap: 0, gives: .shortensThenGoes(to: 64), rank: 3),
        Part(width: 190, gap: 10, gives: .shortens(to: 100), rank: 4),
        Part(width: 120, gap: 10, gives: .goes, rank: 1),
        Part(width: 140, gap: 10, gives: .shortensThenGoes(to: 64), rank: 0),
        Part(width: 70, gap: 10, gives: .shortensThenGoes(to: 64), rank: 0),
    ]

    private func plan(_ budget: CGFloat) -> [CGFloat?] {
        ReviewHeaderFit.plan(budget: budget, parts: parts)
    }

    @Test func everythingFitsAsItIs() {
        // 110 + 200 + 130 + 150 + 80 = 670.
        #expect(plan(1000) == [110, 190, 120, 140, 70])
        #expect(plan(670) == [110, 190, 120, 140, 70])
    }

    @Test func theLastLinkShortensThenGoes() {
        #expect(plan(664) == [110, 190, 120, 140, 64])
        #expect(plan(663) == [110, 190, 120, 140, nil])
    }

    @Test func thenTheLinkBeforeIt() {
        // Without the last link: 590.
        #expect(plan(570) == [110, 190, 120, 120, nil])
        #expect(plan(503) == [110, 190, 120, nil, nil])
    }

    @Test func thenTheCountsGoAndALinkTakesTheirRoom() {
        // 310 without the counts and the links leaves 129: the first link back, 119 of it.
        #expect(plan(439) == [110, 190, nil, 119, nil])
        #expect(plan(384) == [110, 190, nil, 64, nil])
        #expect(plan(383) == [110, 190, nil, nil, nil])
    }

    @Test func thenTheNameShortensThenGoesWithItsGap() {
        #expect(plan(300) == [100, 190, nil, nil, nil])
        #expect(plan(264) == [64, 190, nil, nil, nil])
        #expect(plan(263) == [nil, 190, nil, nil, nil])
    }

    @Test func theCompareSwitchShortensLast() {
        #expect(plan(150) == [nil, 150, nil, nil, nil])
        #expect(plan(100) == [nil, 100, nil, nil, nil])
        #expect(plan(90) == [nil, 100, nil, nil, nil])
    }

    @Test func theBranchOfTheSwitchShortensBeforeAnyLinkGoes() {
        var early = parts
        early[1].early = ReviewHeaderFit.Early(minimum: 150, rank: -1)
        // 670 wanted: the switch's branch gives its 40 first, then the last link shortens.
        #expect(ReviewHeaderFit.plan(budget: 650, parts: early) == [110, 170, 120, 140, 70])
        #expect(ReviewHeaderFit.plan(budget: 630, parts: early) == [110, 150, 120, 140, 70])
        #expect(ReviewHeaderFit.plan(budget: 624, parts: early) == [110, 150, 120, 140, 64])
        // Once the links and counts went, what is left comes back to the branch; the name stays whole.
        #expect(ReviewHeaderFit.plan(budget: 300, parts: early) == [110, 180, nil, nil, nil])
    }

    @Test func aLongProjectNameShortensBeforeTheBranchGoesToAnEllipsis() {
        // `● main [▭ radar-reports-2-frontend ▾] [Uncommitted | master vs origin/master ▾] +40 −40 · 3 commits`:
        // the switch's branch stops at a few characters at each end (150), the picker's name shortens next.
        let header = [
            Part(width: 110, gap: 0, gives: .shortensThenGoes(to: 64), rank: 3),
            Part(
                width: 200,
                gap: 10,
                gives: .shortens(to: 60),
                rank: 4,
                early: ReviewHeaderFit.Early(minimum: 110, rank: -1)
            ),
            Part(
                width: 190,
                gap: 10,
                gives: .shortens(to: 120),
                rank: 4,
                early: ReviewHeaderFit.Early(minimum: 150, rank: -1)
            ),
            Part(width: 120, gap: 10, gives: .goes, rank: 1),
            Part(width: 140, gap: 10, gives: .shortensThenGoes(to: 64), rank: 0),
        ]
        // 800 wanted: the branch gives its 40, then the picker's name its 90, then the link.
        #expect(ReviewHeaderFit.plan(budget: 760, parts: header) == [110, 200, 150, 120, 140])
        #expect(ReviewHeaderFit.plan(budget: 720, parts: header) == [110, 160, 150, 120, 140])
        #expect(ReviewHeaderFit.plan(budget: 660, parts: header) == [110, 110, 150, 120, 130])
        // Narrower, the branch keeps its ends while the link and the counts go; what is left goes back to the
        // picker, the last to give.
        #expect(ReviewHeaderFit.plan(budget: 400, parts: header) == [110, 120, 150, nil, nil])
    }

    @Test func neverWiderThanTheRoom() {
        for budget in stride(from: CGFloat(100), through: 1000, by: 7) {
            #expect(ReviewHeaderFit.used(by: parts, plan(budget)) <= budget, "at \(budget)")
        }
    }
}
