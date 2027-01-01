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

    /// Wide enough for every word of these tests, as the panel is not.
    private static let roomy: CGFloat = 800

    private static func laidOut(_ label: ReviewCompareLabel, width: CGFloat = roomy) -> ReviewCompareSwitch {
        let control = ReviewCompareSwitch()
        control.show(.sinceBase, label: label)
        control.frame = NSRect(x: 0, y: 0, width: width, height: SegmentedControl.Size.medium.height)
        control.layoutSubtreeIfNeeded()
        for view in control.subviews { view.layoutSubtreeIfNeeded() }
        return control
    }

    @Test("It names both branches; ▾ stands beside them only when it opens the base list")
    func namesBoth() throws {
        func chevron(_ control: ReviewCompareSwitch) throws -> IconView {
            let side = try #require(Self.labels(of: control)["main"]?.superview)
            return try #require(side.subviews.compactMap { $0 as? IconView }.first)
        }
        let opens = Self.laidOut(ReviewCompareLabel(branch: "feature/payments", base: "main", opensBaseList: true))
        let fixed = Self.laidOut(ReviewCompareLabel(branch: "feature/payments", base: "main", opensBaseList: false))
        #expect(opens.baseText == "feature/payments vs main")
        #expect(try !chevron(opens).isHidden)
        #expect(try chevron(fixed).isHidden)
    }

    @Test("Narrower, the branch shortens in the middle first, down to a few characters at each end; then the base")
    func branchShortensFirst() throws {
        let label = ReviewCompareLabel(
            branch: "feature/payments-and-refunds",
            base: "origin/develop",
            opensBaseList: true
        )
        var (shortensBranch, shortensBase) = (false, false)
        for width in stride(from: Self.roomy, through: 280, by: -4) {
            let labels = Self.labels(of: Self.laidOut(label, width: width))
            let branch = try #require(labels["feature/payments-and-refunds"])
            let base = try #require(labels["origin/develop"])
            #expect(branch.lineBreakMode == .byTruncatingMiddle)
            let least = branch.middleShortenedWidth(keeping: 4)
            #expect(branch.frame.width >= least, "at \(width)")
            shortensBranch = shortensBranch || branch.frame.width < branch.fittingWidth
            guard base.frame.width < base.fittingWidth else { continue }
            shortensBase = true
            #expect(branch.frame.width <= max(least, branch.ellipsisWidth), "at \(width)")
        }
        #expect(shortensBranch && shortensBase)
        let branch = try #require(Self.labels(of: Self.laidOut(label))["feature/payments-and-refunds"])
        #expect(branch.middleShortenedWidth(keeping: 4) > branch.ellipsisWidth * 4)
    }

    @Test("A short branch stays whole however narrow the panel")
    func shortBranchStaysWhole() throws {
        let label = ReviewCompareLabel(branch: "master", base: "origin/master", opensBaseList: true)
        for width in stride(from: Self.roomy, through: 200, by: -20) {
            let branch = try #require(Self.labels(of: Self.laidOut(label, width: width))["master"])
            #expect(branch.frame.width >= branch.fittingWidth, "at \(width)")
        }
    }

    @Test("Another copy gets the room of its own words, not of those shown before")
    func showsAnother() throws {
        let control = Self.laidOut(ReviewCompareLabel(branch: "billbee-etsy", base: "dev", opensBaseList: true))
        control.show(.sinceBase, label: ReviewCompareLabel(branch: "dev", base: "origin/dev", opensBaseList: true))
        control.layoutSubtreeIfNeeded()
        let labels = Self.labels(of: control)
        let (branch, base) = (try #require(labels["dev"]), try #require(labels["origin/dev"]))
        #expect(branch.frame.width == branch.fittingWidth && base.frame.width == base.fittingWidth)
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
