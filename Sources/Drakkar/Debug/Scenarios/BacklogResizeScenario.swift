#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The card of a task with a description, widened by its edge: the description's page follows the card, and the
/// strip it has not drawn yet shows the card's fill, not the web view's own near-black background as a dark line
/// along the page's right edge.
enum BacklogResizeScenario {
    static let title = "Export the orders as CSV"
    static let body = (1...4).map {
        "Paragraph \($0): the orders screen exports what the filters show, one line per order, with its date and sum."
    }.joined(separator: "\n\n")
    /// How far the drag moves the card's edge to the left.
    static let widening: CGFloat = 120

    static let scenario = Scenario(
        block: .backlog,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Backlog/BacklogTaskView.swift",
            "Sources/DrakkarUI/Backlog/BacklogCard.swift",
            "Sources/DrakkarUI/Backlog/BacklogList.swift",
            "Sources/DrakkarUI/Files/MarkdownPreviewView.swift",
        ),
        summary:
            "Backlog card with a description widened by its edge: the page follows it, the web view draws no "
            + "background of its own (no dark line along the page's right edge), the width stays after the drag"
    ) { s in
        try await run(s)
    }

    private static func run(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make the repository shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let backlog = try s.found(project.rootBacklog, "the backlog of shop")
        try await s.step("Look at the window until shop's backlog is read") {
        } expect: {
            try s.check(backlog.isLoaded, "the backlog read", got: "not yet")
        }
        _ = try await s.prepare("The backlog holds one task with a description of several paragraphs") {
            try backlog.add(title: title, body: body)
        }
        try await s.step("Press ⌘3 (Backlog)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
        }

        var shown: MarkdownPreviewView?
        try await s.step("Look at the description of #1", within: .seconds(30)) {
        } expect: {
            let page = try s.found(
                s.ui.views(in: window).lazy.compactMap { $0 as? MarkdownPreviewView }.first(where: UIProbe.isOnScreen),
                "the description's page"
            )
            try s.check(page.isDrawn, "the description's page drawn", got: "not yet")
            shown = page
        }
        let page = try s.found(shown, "the description's page")
        let card = try s.found(page.superview, "the card")
        let startWidth = card.frame.width
        let pageWidth = page.frame.width
        let edge = card.convert(card.bounds, to: nil)
        let grip = NSPoint(x: edge.minX, y: edge.midY)
        let end = NSPoint(x: grip.x - widening, y: grip.y)

        var handle: NSView?
        try await s.step("Drag the card's edge \(Int(widening)) points to the left and hold") {
            handle = try s.user.hold(at: grip, movingTo: end, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(card.frame.width, startWidth + widening, "the card's width")
            try ScenarioCheckFailure.requireEqual(page.frame.width, pageWidth + widening, "the page's width")
            // Where the page is not drawn yet, as along the edge it has just gained, the card's fill shows.
            let background = page.focusView.layer?.backgroundColor?.alpha ?? 0
            try ScenarioCheckFailure.requireEqual(background, 0, "the opacity of the web view's own background")
        }
        await ScenarioWindowLevels.uncovered(window) {
            await s.shot("card-widened", of: window)
        }

        try await s.step("Let go of the card's edge") {
            try s.user.release(try s.found(handle, "the card's edge"), at: end, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                project.backlogCardWidth,
                Double(startWidth + widening),
                "the card's width kept"
            )
        }
    }
}
#endif
