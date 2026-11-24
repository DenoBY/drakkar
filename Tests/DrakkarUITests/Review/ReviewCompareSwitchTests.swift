import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The vs side of Review's compare switch")
struct ReviewCompareSwitchTests {
    /// The labels of the "vs" side by their text: the branch, ` vs ` and the base.
    private static func labels(of control: ReviewCompareSwitch) -> [String: TextLabel] {
        var found: [String: TextLabel] = [:]
        func walk(_ view: NSView) {
            if let label = view as? TextLabel, !label.stringValue.isEmpty { found[label.stringValue] = label }
            view.subviews.forEach(walk)
        }
        walk(control)
        return found
    }

    private static func laidOut(_ label: ReviewCompareLabel, width: CGFloat? = nil) -> ReviewCompareSwitch {
        let control = ReviewCompareSwitch()
        control.show(.sinceBase, label: label)
        let size = control.fittingSize
        control.frame = NSRect(x: 0, y: 0, width: width ?? size.width, height: size.height)
        control.layoutSubtreeIfNeeded()
        for view in control.subviews { view.layoutSubtreeIfNeeded() }
        return control
    }

    @Test("It names both branches; without ▾ it is narrower by the chevron")
    func namesBoth() {
        let opens = Self.laidOut(ReviewCompareLabel(branch: "feature/payments", base: "main", opensBaseList: true))
        let fixed = Self.laidOut(ReviewCompareLabel(branch: "feature/payments", base: "main", opensBaseList: false))
        #expect(opens.baseText == "feature/payments vs main")
        #expect(fixed.fittingSize.width < opens.fittingSize.width)
    }

    @Test("Narrower, the branch shortens in the middle first and the base stays whole")
    func branchShortensFirst() throws {
        let label = ReviewCompareLabel(branch: "feature/payments-and-refunds", base: "develop", opensBaseList: true)
        let whole = Self.laidOut(label)
        let narrow = Self.laidOut(label, width: whole.fittingSize.width - 60)
        let labels = Self.labels(of: narrow)
        let branch = try #require(labels["feature/payments-and-refunds"])
        let base = try #require(labels["develop"])
        #expect(branch.lineBreakMode == .byTruncatingMiddle)
        #expect(branch.frame.width < branch.fittingWidth)
        #expect(base.frame.width >= base.fittingWidth)
        #expect(narrow.minimumWidth < narrow.frame.width)
    }

    @Test("However narrow, the branch keeps a few characters at each end; a short one stays whole")
    func branchKeepsItsEnds() throws {
        let long = ReviewCompareLabel(
            branch: "feature/payments-and-refunds",
            base: "origin/develop",
            opensBaseList: true
        )
        let shortened = Self.laidOut(long, width: Self.laidOut(long).branchShortenedWidth)
        let branch = try #require(Self.labels(of: shortened)["feature/payments-and-refunds"])
        #expect(branch.frame.width < branch.fittingWidth)
        #expect(branch.frame.width >= branch.middleShortenedWidth(keeping: 4))
        #expect(branch.middleShortenedWidth(keeping: 4) > branch.ellipsisWidth * 4)
        let narrowest = Self.laidOut(long, width: Self.laidOut(long).minimumWidth)
        let least = try #require(Self.labels(of: narrowest)["feature/payments-and-refunds"])
        #expect(least.frame.width >= least.middleShortenedWidth(keeping: 4))

        let shortName = ReviewCompareLabel(branch: "master", base: "origin/master", opensBaseList: true)
        let short = Self.laidOut(shortName, width: Self.laidOut(shortName).minimumWidth)
        let whole = try #require(Self.labels(of: short)["master"])
        #expect(whole.frame.width >= whole.fittingWidth)
    }

    @Test("The hint of projects with different bases is the tooltip of the vs side")
    func hint() throws {
        let control = Self.laidOut(
            ReviewCompareLabel(
                branch: "feature/payments",
                base: "base",
                opensBaseList: false,
                hint: "api vs main · web vs develop"
            )
        )
        #expect(control.baseText == "feature/payments vs base")
        let side = try #require(Self.labels(of: control)["base"]?.superview)
        #expect(side.toolTip == "api vs main · web vs develop")
    }
}
