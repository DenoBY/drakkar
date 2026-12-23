#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Changes and Ask share the column on the right.
///
/// Either alone takes the whole of it; both stand one over the other, Changes above, with an edge between them to drag
/// that leaves each its least height. Files takes the column from both. The next launch opens the panels that were open
/// with the edge where it was, and the tabs of diffs, the kept one and the preview.
///
/// In a window too low for both, Ask has the column until it closes; closing it brings Changes back, and so does
/// Changes on the rail, which closes Ask. ⇧⌘A and Ask about file give the column to Ask again, and a taller window
/// shows both.
enum ChangesAndAskScenario {
    static let app = "app.py"
    static let lib = "lib.py"
    /// How far the edge is dragged down.
    static let dragged: CGFloat = 80

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/RightColumnView.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarUI/Window/PanelLimits.swift",
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Ask/AskPanelView.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarState/Project/View/ProjectViewState.swift",
            "Sources/DrakkarState/App/AppPanels.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+Diffs.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+SavedLayout.swift",
            "Sources/DrakkarState/Review/ReviewDiffTab.swift",
            "Sources/DrakkarServices/Persistence/",
        ),
        summary:
            "Changes and Ask each alone at full height, together with an edge that drags, Files in place of both; the "
            + "next launch has the panels, the edge and the tabs of diffs; in a low window Ask takes the column, closing "
            + "it or Changes on the rail brings Changes back, a taller window shows both",
        launches: 2
    ) { s in
        switch s.launch {
        case 1: try await first(s)
        default: try await second(s)
        }
    }

    // MARK: - First launch

    private static func first(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make shop with \(app) and \(lib), then change both, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the files", writing: [app: "a = 1\n", lib: "b = 1\n"], in: repo)
            try s.disk.write("a = 2\n", to: app, in: repo)
            try s.disk.write("b = 2\n", to: lib, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let look = Look(window: window, project: try s.ui.project(at: repo), s: s)
        try await s.step("Choose File › New Shell Tab") {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(look.project.openTabs.count, 1, "the open tabs")
        }
        try await s.step("Click Changes in the right rail") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try look.require(changes: true, ask: false)
            _ = try s.ui.changedFileRow(app, in: window)
            try look.requireWidth(Metrics.changesPanelWidth)
        }
        await s.shot("changes-alone", of: window)
        try await s.step("Click Ask in the right rail: under Changes") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try look.require(changes: true, ask: true)
            try look.requireWidth(Metrics.askPanelWidth)
        }
        await s.shot("changes-and-ask", of: window)
        let height = try await dragEdge(look)

        try await s.step("Click Changes in the right rail: Ask alone") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try look.require(changes: false, ask: true)
            try look.requireWidth(Metrics.askPanelWidth)
        }
        await s.shot("ask-alone", of: window)
        try await s.step("Click Files in the right rail: in place of both") {
            try s.user.press(try s.ui.railButton("Files", in: window))
        } expect: {
            try look.require(changes: false, ask: false)
            try s.check(s.ui.views(in: window).contains { $0 is FilesSidebarView }, "the Files tree", got: "none")
        }
        try await s.step("Click Changes, then Ask: the edge where it was left") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try look.require(changes: true, ask: true)
            try look.requireChangesHeight(height)
            try s.check(!s.ui.views(in: window).contains { $0 is FilesSidebarView }, "no Files", got: "the Files tree")
        }
        try await openDiffs(look)
        try await s.quitForNextLaunch(from: window)
    }

    /// Drags the edge down, then far up, where Changes keeps its least height, and down again.
    ///
    /// - Returns: The height Changes is left at.
    private static func dragEdge(_ look: Look) async throws -> CGFloat {
        let (window, s) = (look.window, look.s)
        let before = try look.changesHeight()
        try await s.step("Drag the edge between them \(Int(dragged)) down") {
            try look.dragEdge(by: dragged)
        } expect: {
            try look.require(changes: true, ask: true)
            try look.requireChangesHeight(before + dragged)
        }
        await s.shot("edge-dragged", of: window)
        try await s.step("Drag it far up: Changes keeps its least height") {
            try look.dragEdge(by: -window.frame.height)
        } expect: {
            try look.require(changes: true, ask: true)
            try look.requireChangesHeight(Metrics.changesPanelMinHeight)
        }
        try await s.step("Drag it far down: Ask keeps its least height") {
            try look.dragEdge(by: window.frame.height)
        } expect: {
            try look.require(changes: true, ask: true)
            let ask = try s.found(look.panels().ask, "Ask").frame.height
            try s.check(
                abs(ask - Metrics.askPanelMinHeight) <= 1,
                "Ask \(Metrics.askPanelMinHeight) tall",
                got: "\(ask)"
            )
        }
        let lowest = try look.changesHeight()
        try await s.step("Drag it \(Int(dragged)) up") {
            try look.dragEdge(by: -dragged)
        } expect: {
            try look.requireChangesHeight(lowest - dragged)
        }
        return try look.changesHeight()
    }

    private static func openDiffs(_ look: Look) async throws {
        let (window, s) = (look.window, look.s)
        try await s.step("Double-click \(app) in CHANGED FILES") {
            let row = try s.ui.changedFileRow(app, in: window)
            try s.user.doubleClick(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            try look.requireDiff(app, isPreview: false)
        }
        try await s.step("Click \(lib)") {
            try s.user.click(at: try UIProbe.spot(of: try s.ui.changedFileRow(lib, in: window)), in: window)
        } expect: {
            try look.requireDiff(lib, isPreview: true)
            try ScenarioCheckFailure.requireEqual(look.project.openTabs.count, 3, "the open tabs")
        }
        try await s.prepare("Remember where the edge is") {
            try s.disk.write("\(try look.changesHeight())", to: "edge.txt", in: s.root.url)
        }
        await s.shot("before-quit", of: window)
    }

    // MARK: - Second launch

    private static func second(_ s: ScenarioContext) async throws {
        let repo = s.disk.repos.appending(path: "shop", directoryHint: .isDirectory)
        let height = try await s.prepare("Where the edge was") {
            try s.found(Double(try s.disk.read("edge.txt", in: s.root.url)), "a height")
        }
        var opened: Look?
        try await s.step("Look at the window Drakkar opens: the panels, the edge and the tabs as they were") {
        } expect: {
            let look = Look(window: try s.ui.projectWindow(of: repo), project: try s.ui.project(at: repo), s: s)
            try look.require(changes: true, ask: true)
            try look.requireChangesHeight(height)
            try look.requireDiff(lib, isPreview: true)
            _ = try s.ui.changedFileRow(app, in: look.window)
            try ScenarioCheckFailure.requireEqual(look.project.openTabs.count, 3, "the open tabs")
            let kept = try s.ui.tab(app, in: look.window)
            try s.check(!s.ui.isPreview(kept), "\(app) kept", got: "a preview")
            opened = look
        }
        let look = try s.found(opened, "the window")
        await s.shot("after-relaunch", of: look.window)
        try await lowWindow(look)
    }

    private static func lowWindow(_ look: Look) async throws {
        let (window, s) = (look.window, look.s)
        let tall = window.frame.height
        try await s.step("Make the window its lowest: Ask has the column") {
            look.resize(to: window.minSize.height)
        } expect: {
            try look.require(changes: false, ask: true)
            try s.check(look.project.viewState.isChangesPanelCovered, "Changes waiting under Ask", got: "closed")
        }
        await s.shot("low-window-ask", of: window)
        try await s.step("Click Ask in the right rail: Changes back") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try look.require(changes: true, ask: false)
        }
        await s.shot("low-window-changes", of: window)
        try await s.step("Press ⇧⌘A: Ask takes the column") {
            try s.user.press("A", .command, in: window)
        } expect: {
            try look.require(changes: false, ask: true)
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            try s.check(panel.inputHasKeyboard, "the keyboard in its field", got: s.ui.focus(in: window))
        }
        try await s.step("Click Changes in the right rail: it takes the column back") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try look.require(changes: true, ask: false)
            try s.check(!look.project.viewState.isAskPanelShown, "Ask closed", got: "open")
        }
        try await s.step("Right-click \(app) in CHANGED FILES") {
            let row = try s.ui.changedFileRow(app, in: window)
            try s.user.rightClick(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            _ = try s.ui.menuItem("Ask about file", in: window)
        }
        try await s.step("Click Ask about file: Ask has the column again") {
            try s.user.press(try s.ui.menuItem("Ask about file", in: window))
        } expect: {
            try look.require(changes: false, ask: true)
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            let chips = UIProbe.subtree(panel).filter { $0 is AskLiveChip && !$0.isHiddenOrHasHiddenAncestor }
            try ScenarioCheckFailure.requireEqual(chips.compactMap { $0.accessibilityLabel() }, [app], "its chip")
        }
        await s.shot("low-window-ask-about-file", of: window)
        try await s.step("Make the window tall again: both") {
            look.resize(to: tall)
        } expect: {
            try look.require(changes: true, ask: true)
        }
    }

    /// The right column of a window, as the user sees it.
    @MainActor
    private struct Look {
        let window: NSWindow
        let project: ProjectStore
        let s: ScenarioContext

        func panels() -> (changes: NSView?, ask: NSView?) {
            let ask = s.ui.views(in: window).first { $0 is AskPanelView }
            return ((try? s.ui.reviewTargetChip(in: window))?.superview?.superview, ask)
        }

        /// Fails unless exactly those panels are on screen: one alone as tall as the column, both filling it with
        /// Changes above.
        func require(changes wantsChanges: Bool, ask wantsAsk: Bool) throws {
            let (changes, ask) = panels()
            try ScenarioCheckFailure.requireEqual(changes != nil, wantsChanges, "Changes on screen")
            try ScenarioCheckFailure.requireEqual(ask != nil, wantsAsk, "Ask on screen")
            for (name, isShown) in [("Changes", wantsChanges), ("Ask", wantsAsk)] {
                let lit = try s.ui.railButton(name, in: window).isAccessibilitySelected()
                if isShown { try s.check(lit, "\(name) lit on the rail", got: "not lit") }
            }
            guard let column = (changes ?? ask)?.superview else { return }
            if let changes, let ask {
                try s.check(changes.frame.minY == 0, "Changes at the top", got: "\(changes.frame.minY)")
                try s.check(
                    abs(ask.frame.minY - changes.frame.maxY - Metrics.borderWidth) <= 0.5
                        && abs(ask.frame.maxY - column.bounds.height) <= 0.5,
                    "Ask under it to the bottom",
                    got: "\(ask.frame) in \(column.bounds)"
                )
            } else if let alone = changes ?? ask {
                try s.check(alone.frame == column.bounds, "the whole column", got: "\(alone.frame) in \(column.bounds)")
            }
        }

        func requireWidth(_ width: CGFloat) throws {
            let (changes, ask) = panels()
            let shown = try s.found((changes ?? ask)?.frame.width, "a panel")
            try s.check(abs(shown - width) <= 0.5, "the column \(width) wide", got: "\(shown)")
        }

        func changesHeight() throws -> CGFloat {
            try s.found(panels().changes, "Changes").frame.height
        }

        func requireChangesHeight(_ height: CGFloat) throws {
            let shown = try changesHeight()
            try s.check(abs(shown - height) <= 1, "Changes \(height) tall", got: "\(shown)")
        }

        /// Drags the edge between the panels by `distance`, down positive.
        func dragEdge(by distance: CGFloat) throws {
            let changes = try s.found(panels().changes, "Changes")
            let edge = NSPoint(x: changes.frame.midX, y: changes.frame.maxY)
            let point = try s.found(changes.superview, "the column").convert(edge, to: nil)
            try s.user.drag(at: point, by: NSSize(width: 0, height: distance), in: window)
        }

        /// Fails unless the diff of `path` is in the tab in front, its name in italics while a preview.
        func requireDiff(_ path: String, isPreview: Bool) throws {
            let shown = try s.found(try s.ui.diffView(in: window).document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, path, "the file in the diff")
            try ScenarioCheckFailure.requireEqual(project.activeTab?.reviewDiff?.path, path, "the tab in front")
            try ScenarioCheckFailure.requireEqual(s.ui.isPreview(try s.ui.tab(path, in: window)), isPreview, "italics")
        }

        /// Makes the window `height` tall, its width and its top as they are.
        func resize(to height: CGFloat) {
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size.height = height
            window.setFrame(frame, display: true)
        }
    }
}
#endif
