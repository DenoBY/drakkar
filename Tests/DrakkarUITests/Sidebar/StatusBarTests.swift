import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Status bar")
struct StatusBarTests {
    private let root = URL(filePath: "/Users/someone/Projects/drakkar", directoryHint: .isDirectory)

    @Test("A copy inside the project folder is named from the project")
    func insideProject() {
        let path = root.appending(path: ".worktrees/ws-3", directoryHint: .isDirectory)
        #expect(StatusBarView.locationPath(of: path, root: root, name: "drakkar") == "drakkar/.worktrees/ws-3")
        #expect(StatusBarView.locationPath(of: root, root: root, name: "drakkar") == "drakkar")
    }

    @Test("This Mac's main checkout has no location, its folder is the project's tab; any other copy has one")
    func mainCheckoutUnnamed() {
        #expect(!StatusBarView.showsLocation(isMain: true, isRetired: false, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: false, isRetired: false, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: true, isRetired: true, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: true, isRetired: false, onServer: true))
    }

    @Test("A copy outside the project folder shows its path from the home folder")
    func outsideProject() {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        let path = home.appending(path: ".drakkar/worktrees/drakkar-1a2b3c4d/ws-3", directoryHint: .isDirectory)
        let shown = StatusBarView.locationPath(of: path, root: root, name: "drakkar")
        #expect(shown == "~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3")
    }

    @Test("A folder that only starts like the project's is not inside it")
    func siblingFolder() {
        let path = URL(filePath: "/Users/someone/Projects/drakkar2", directoryHint: .isDirectory)
        #expect(StatusBarView.locationPath(of: path, root: root, name: "drakkar") == "/Users/someone/Projects/drakkar2")
    }

    @Test("A long path is cut in the middle and keeps the copy's folder")
    func cutInTheMiddle() {
        let shown = StatusBarFit.shown("~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3", width: 25) { CGFloat($0.count) }
        #expect(shown == "~/…/drakkar-1a2b3c4d/ws-3")
    }

    @Test("A path outside the home folder keeps its leading slash when it is cut")
    func cutKeepsRoot() {
        let forms = StatusBarFit.shortenings(of: "/Volumes/ssd/wt/ws-3")
        #expect(forms == ["/Volumes/…/wt/ws-3", "/Volumes/…/ws-3", "ws-3"])
    }

    @Test("A workspace of several repositories shows its branch and its projects, not a Merge target")
    func groupBranch() {
        let shown = StatusBarView.groupBranch("feature/payments-v2", projects: ["api", "web", "docs"])
        #expect(shown == "feature/payments-v2 · api, web, docs")
        #expect(StatusBarView.groupBranch("feature/payments-v2", projects: []) == "feature/payments-v2")
    }

    @Test("A narrow bar gives way in turn: panes and shell, effort, reset times, window size, style, model")
    func usageGivesWay() {
        let widths: [UsageFold: CGFloat] = [.none: 60, .effort: 54, .reset: 40, .window: 35, .style: 25, .model: 15]
        func fit(_ available: CGFloat) -> UsageBarFit {
            UsageBarFit.fit(available: available, left: 10, panes: 12) { widths[$0] ?? 0 }
        }
        #expect(fit(82) == UsageBarFit(showsPanes: true, fold: .none))
        #expect(fit(81) == UsageBarFit(showsPanes: false, fold: .none))
        #expect(fit(69) == UsageBarFit(showsPanes: false, fold: .effort))
        #expect(fit(63) == UsageBarFit(showsPanes: false, fold: .reset))
        #expect(fit(49) == UsageBarFit(showsPanes: false, fold: .window))
        #expect(fit(44) == UsageBarFit(showsPanes: false, fold: .style))
        #expect(fit(34) == UsageBarFit(showsPanes: false, fold: .model))
        // The shares never go, however narrow.
        #expect(fit(5) == UsageBarFit(showsPanes: false, fold: .model))
    }

    @Test("Folded in a narrow bar, the usage keeps the shares in their colours")
    func usageKeepsShares() throws {
        let now = Date(timeIntervalSince1970: 1_791_988_200)
        let usage = AgentUsage(
            model: "Opus 5.5",
            outputStyle: "Concise",
            effort: "high",
            context: .init(usedTokens: 514_800, windowSize: 1_000_000, percent: 51),
            week: .init(percent: 100, resetsAt: now.addingTimeInterval(3 * 24 * 3600))
        )
        let text: (UsageFold) -> String = { fold in
            UsageText.pieces(usage, parts: StatusBarParts(), fold: fold, now: now).map(\.text).joined()
        }
        let fit = UsageBarFit.fit(available: 42, left: 0, panes: 20) { CGFloat(text($0).count) }
        #expect(fit == UsageBarFit(showsPanes: false, fold: .reset))
        #expect(text(fit.fold) == "Opus 5.5 (Concise) · 51% of 1M · week 100%")
        let shown = UsageText.attributed(
            UsageText.pieces(usage, parts: StatusBarParts(), fold: .model, now: now),
            font: NSFont.systemFont(ofSize: 11)
        )
        #expect(shown.string == "51% · week 100%")
        let colour = shown.attribute(.foregroundColor, at: shown.length - 1, effectiveRange: nil) as? NSColor
        #expect(colour == Theme.Color.statusError.nsColor)
    }
}
