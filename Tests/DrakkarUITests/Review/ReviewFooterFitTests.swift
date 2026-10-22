import CoreGraphics
import Testing

@testable import DrakkarUI

/// The left of Review's footer gives up room step by step and never runs under the right side.
struct ReviewFooterFitTests {
    private let widths = ReviewFooterFit.Widths(
        label: 120,
        send: 180,
        shortSend: 60,
        copy: 130,
        clear: 90,
        more: 32
    )
    private let gap: CGFloat = 8

    private func plan(_ budget: CGFloat, notes: Bool = true, send: Bool = true) -> ReviewFooterFit {
        var widths = widths
        if !send { widths.send = nil }
        return ReviewFooterFit.plan(budget: budget, widths: widths, hasNotes: notes, gap: gap)
    }

    @Test func everythingFitsAsItIs() {
        #expect(plan(1000) == ReviewFooterFit(label: 120))
    }

    @Test func theLabelShortensFirst() {
        // 64 + 8 + 180 + 8 + 130 + 8 + 90 = 488.
        #expect(plan(500) == ReviewFooterFit(label: 500 - 416 - 8))
        #expect(plan(488) == ReviewFooterFit(label: 64))
    }

    @Test func copyAndClearFoldIntoMore() {
        #expect(plan(487) == ReviewFooterFit(label: 120, folds: true))
        // 64 + 8 + 180 + 8 + 32 = 292.
        #expect(plan(292) == ReviewFooterFit(label: 64, folds: true))
    }

    @Test func thenTheLabelGoes() {
        #expect(plan(291) == ReviewFooterFit(label: nil, folds: true))
        #expect(plan(220) == ReviewFooterFit(label: nil, folds: true))
    }

    @Test func thenSendShortensAndTheLabelComesBackWhereItFits() {
        // 60 + 8 + 32 + 8 = 108 leaves 111 for the label.
        #expect(plan(219) == ReviewFooterFit(label: 111, folds: true, shortSend: true))
        #expect(plan(172) == ReviewFooterFit(label: 64, folds: true, shortSend: true))
        #expect(plan(150) == ReviewFooterFit(label: nil, folds: true, shortSend: true))
    }

    @Test func withoutSendTheFoldIsTheLastStep() {
        #expect(plan(50, send: false) == ReviewFooterFit(label: nil, folds: true))
    }

    @Test func withoutNotesOnlyTheLabelShortensThenGoes() {
        #expect(plan(1000, notes: false) == ReviewFooterFit(label: 120))
        #expect(plan(100, notes: false) == ReviewFooterFit(label: 100))
        #expect(plan(63, notes: false) == ReviewFooterFit(label: nil))
    }
}
