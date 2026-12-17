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

        chip.show(name: "ring-buffer", dot: .working, machine: dev1)
        chip.layoutSubtreeIfNeeded()
        let label = try #require(chip.subviews.compactMap { $0 as? MachineLabelView }.first)
        #expect(!label.isHidden)
        #expect(label.name == "dev-1")
        #expect(label.tone == .offline)
        let name = try #require(chip.subviews.compactMap { $0 as? TextLabel }.first)
        let chevron = try #require(chip.subviews.compactMap { $0 as? IconView }.first)
        #expect(label.frame.minX >= name.frame.maxX)
        #expect(chevron.frame.minX >= label.frame.maxX)

        chip.show(name: "fix-reattach", dot: .working)
        #expect(label.isHidden)
    }
}
