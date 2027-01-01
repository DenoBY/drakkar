import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The vs side of Review's compare switch")
struct ReviewCompareSwitchTests {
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
        #expect(opens.baseText == "feature/payments ⇄ main")
        #expect(try !chevron(opens).isHidden)
        #expect(try chevron(fixed).isHidden)
    }

    private static func swap(in control: ReviewCompareSwitch) throws -> ChromeButton {
        let side = try #require(labels(of: control)["main"]?.superview)
        return try #require(side.subviews.compactMap { $0 as? ChromeButton }.first)
    }

    @Test("⇄ stands between the names, names its other side and swaps; swapped, it is lit and the base goes first")
    func swapButton() throws {
        let control = Self.laidOut(ReviewCompareLabel(branch: "main", base: "feature/export-csv", opensBaseList: true))
        let swap = try Self.swap(in: control)
        let labels = Self.labels(of: control)
        let (branch, base) = (try #require(labels["main"]), try #require(labels["feature/export-csv"]))
        #expect(branch.frame.maxX < swap.frame.minX && swap.frame.maxX < base.frame.minX)
        #expect(swap.toolTip == "Show the changes of feature/export-csv")
        #expect(swap.textColor == Theme.Color.textBody)
        var (swaps, lists) = (0, 0)
        control.onSwap = { swaps += 1 }
        control.onBase = { _ in lists += 1 }
        #expect(swap.accessibilityPerformPress())
        #expect(swaps == 1 && lists == 0)

        let label = ReviewCompareLabel(branch: "main", base: "feature/export-csv", opensBaseList: true, isSwapped: true)
        control.show(.branch(ReviewedBranch(name: "feature/export-csv")), label: label)
        #expect(control.baseText == "feature/export-csv ⇄ main")
        #expect(swap.toolTip == "Show the changes of main")
        #expect(swap.textColor == Theme.Color.accentText)
    }

    @Test("The projects of several shown together keep the word vs, with nothing to swap")
    func severalKeepTheWord() throws {
        let control = Self.laidOut(ReviewCompareLabel(branch: "payments", base: "main", opensBaseList: false))
        #expect(control.baseText == "payments vs main")
        #expect(try Self.swap(in: control).isHidden)
    }

    @Test("Narrower, the longer name shortens in the middle, whichever side it is on; the short one stays whole")
    func longerShortens() throws {
        for isSwapped in [false, true] {
            let label = ReviewCompareLabel(
                branch: "main",
                base: "feature/export-csv",
                opensBaseList: true,
                isSwapped: isSwapped
            )
            let labels = Self.labels(of: Self.laidOut(label, width: 300))
            let (short, long) = (try #require(labels["main"]), try #require(labels["feature/export-csv"]))
            #expect(short.frame.width == short.fittingWidth)
            #expect(long.lineBreakMode == .byTruncatingMiddle)
            #expect(long.frame.width < long.fittingWidth)
            #expect(long.frame.width >= long.middleShortenedWidth(keeping: 4))
        }
    }

    @Test("Two long names shorten alike")
    func bothShorten() throws {
        let label = ReviewCompareLabel(
            branch: "feature/payments-and-refunds",
            base: "feature/receipts-by-email",
            opensBaseList: true
        )
        let labels = Self.labels(of: Self.laidOut(label, width: 320))
        let branch = try #require(labels["feature/payments-and-refunds"])
        let base = try #require(labels["feature/receipts-by-email"])
        #expect(abs(branch.frame.width - base.frame.width) < 1)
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
