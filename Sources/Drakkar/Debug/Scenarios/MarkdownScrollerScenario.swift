#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The rendered page of a long Markdown file: its scroller is the app's, over the page and taking no width,
/// hidden at rest, shown by the wheel, and a click on its track moves the page.
enum MarkdownScrollerScenario {
    static let file = "README.md"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MarkdownPreviewView.swift",
            "Sources/DrakkarUI/Files/GraphicsProcessWatch.swift",
            "Sources/DrakkarUI/Files/MarkdownPreviewScript.swift",
            "Sources/DrakkarCore/Markdown/MarkdownStylesheet.swift",
        ),
        summary: "A long Markdown page: the app's scroller over it, no width taken, shown by the wheel, track moves it"
    ) { s in
        let repo = try await s.prepare("Make shop with a long \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            let text = (1...300).map { "Paragraph \($0) of the page.\n" }.joined(separator: "\n")
            try await s.disk.commit("Add \(file)", writing: [file: text], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            _ = try s.ui.editorText(in: window)
        }
        try await s.step("Press Return to go to the code") {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the code focused", got: s.ui.focus(in: window))
        }
        for mode in ["Split", "Preview"] {
            try await s.step("Press ⌥⌘P for \(mode)") {
                try s.user.press("p", [.command, .option], in: window)
            } expect: {
                _ = try s.found(preview(in: window, s: s), "the rendered page")
            }
        }

        var page: MarkdownPreviewView?
        try await s.step("Look at the page", within: .seconds(30)) {
        } expect: {
            let shown = try s.found(preview(in: window, s: s), "the rendered page")
            try s.check(shown.isLoaded, "the page loaded", got: "not yet")
            let scroller = try s.found(scroller(of: shown), "the page's scroller")
            try s.check(scroller.isScrollable, "a page too long for the view", got: "it fits")
            try s.check(!scroller.isShown, "the scroller hidden at rest", got: "shown")
            page = shown
        }
        let shown = try s.found(page, "the rendered page")
        let widths = await shown.evaluate(
            "return `${document.documentElement.clientWidth} ${window.innerWidth}`",
            [:]
        )
        let sides = (widths as? String)?.split(separator: " ").map(String.init) ?? []
        try s.check(
            sides.count == 2 && sides[0] == sides[1],
            "the page drawing no scroller of its own, clientWidth equal to innerWidth",
            got: "\(String(describing: widths))"
        )
        await s.shot("rest", of: window)

        let middle = shown.convert(NSPoint(x: shown.bounds.midX, y: shown.bounds.midY), to: nil)
        var lastWheel = ContinuousClock.now
        try await s.step("Scroll the page with the wheel") {
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 300), in: window)
        } expect: {
            let scroller = try s.found(scroller(of: shown), "the page's scroller")
            // WebKit can drop a wheel that comes soon after the load; the next one scrolls.
            if scroller.doubleValue == 0, ContinuousClock.now - lastWheel > .seconds(1) {
                try s.user.scroll(at: middle, by: NSSize(width: 0, height: 300), in: window)
                lastWheel = .now
            }
            try s.check(scroller.isShown, "the scroller shown by the wheel", got: "hidden")
            try s.check(scroller.doubleValue > 0, "the page moved", got: "\(scroller.doubleValue)")
        }
        await s.shot("wheel", of: window)

        try await s.step("Click the track three quarters down") {
            let scroller = try s.found(scroller(of: shown), "the page's scroller")
            let point = scroller.convert(NSPoint(x: scroller.bounds.midX, y: scroller.bounds.height * 0.75), to: nil)
            try s.user.click(at: point, in: window)
        } expect: {
            let scroller = try s.found(scroller(of: shown), "the page's scroller")
            let middle = scroller.knobFrame.midY
            let wanted = scroller.bounds.height * 0.75
            try s.check(abs(middle - wanted) <= 4, "the knob centred on the click, \(wanted)", got: "\(middle)")
        }
    }

    private static func preview(in window: NSWindow, s: ScenarioContext) -> MarkdownPreviewView? {
        s.ui.views(in: window).lazy.compactMap { $0 as? MarkdownPreviewView }.first { !$0.isHiddenOrHasHiddenAncestor }
    }

    private static func scroller(of page: MarkdownPreviewView) -> ChromeScroller? {
        UIProbe.subtree(page).lazy.compactMap { $0 as? ChromeScroller }.first
    }
}
#endif
