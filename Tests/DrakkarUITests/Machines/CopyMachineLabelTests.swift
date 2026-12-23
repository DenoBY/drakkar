import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

/// A copy on a server names its machine at Review's target chip, between its name and the chevron, as drawn.
@MainActor
struct CopyMachineLabelTests {
    @Test func reviewsTargetChipLabelsACopyOnAServerAndNotOneOfThisMac() throws {
        let chip = ReviewTargetChip()
        chip.frame = NSRect(x: 0, y: 0, width: 260, height: ReviewMetrics.targetChipHeight)
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1", health: .offline(since: "14:02"))

        chip.show(ReviewTargetChip.Look(name: "ring-buffer", dot: .working, word: "working"), machine: dev1)
        chip.layoutSubtreeIfNeeded()
        let label = try #require(chip.subviews.compactMap { $0 as? MachineLabelView }.first)
        #expect(!label.isHidden)
        #expect(label.name == "dev-1")
        #expect(label.tone == .offline)
        let name = try #require(chip.subviews.compactMap { $0 as? TextLabel }.first)
        let chevron = try #require(chip.subviews.compactMap { $0 as? IconView }.last)
        #expect(label.frame.minX >= name.frame.maxX)
        #expect(chevron.frame.minX >= label.frame.maxX)

        chip.show(ReviewTargetChip.Look(name: "fix-reattach", dot: .working, word: "working"))
        #expect(label.isHidden)
    }

    @Test func theChipSaysTheStatusInTooltipAndToVoiceOverAndAnAgentsCopyHasTheForkInPlaceOfTheDot() throws {
        let chip = ReviewTargetChip()
        let dot = try #require(chip.subviews.compactMap { $0 as? StatusDotView }.first)
        let fork = try #require(chip.subviews.compactMap { $0 as? IconView }.first)
        chip.show(ReviewTargetChip.Look(name: "api-tests", dot: .working, word: "working", madeFrom: "in login"))
        #expect(!dot.isHidden && fork.isHidden)
        #expect(dot.toolTip == "working")
        #expect(chip.toolTip == "api-tests in login")
        #expect(chip.accessibilityLabel() == "Review target: api-tests, working")

        chip.show(ReviewTargetChip.Look(name: "agent-a1", dot: .done, word: "done", isAgentCopy: true))
        #expect(dot.isHidden && !fork.isHidden)
        #expect(chip.toolTip == "agent-a1")
    }
}
