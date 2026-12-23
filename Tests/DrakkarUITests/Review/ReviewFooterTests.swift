import AppKit
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The last line of the Changes panel in its width")
struct ReviewFooterTests {
    private func footer(
        _ line: ReviewFinishLine,
        title: String = "Merge into develop…",
        beside: String? = nil,
        width: CGFloat
    ) -> ReviewFooter {
        let footer = ReviewFooter()
        footer.menuEntries = { groups in
            groups.flatMap(\.self).map { MenuEntry.item(MenuItem("\($0)")) }
        }
        footer.show(
            line,
            look: ReviewFooter.Look(title: title),
            besideLook: beside.map { ReviewFooter.Look(title: $0) }
        )
        resize(footer, to: width)
        return footer
    }

    private func resize(_ footer: ReviewFooter, to width: CGFloat) {
        footer.frame = NSRect(x: 0, y: 0, width: width, height: ReviewMetrics.footerHeight)
        footer.needsLayout = true
        footer.layoutSubtreeIfNeeded()
    }

    /// The words on the left; `nil` while they are hidden.
    private func text(of footer: ReviewFooter) -> String? {
        footer.subviews.compactMap { $0 as? TextLabel }.first { !$0.isHidden && $0.stringValue != "●" }?.stringValue
    }

    /// Whether the dot of the line's state shows, the notes' or the operation's.
    private func hasMark(_ footer: ReviewFooter) -> Bool {
        footer.subviews.contains { view in
            guard !view.isHidden else { return false }
            return view is StatusDotView || (view as? TextLabel)?.stringValue == "●"
        }
    }

    private let empty = ReviewFinishLine(
        mark: .notes,
        text: "No notes yet",
        goesWhenTight: true,
        main: .merge,
        menu: [[.push]]
    )
    private let stopped = ReviewFinishLine(
        mark: .stopped,
        text: "Merging · 2 conflicts",
        notes: 3,
        main: .resolveStop,
        menu: [[.abortStop]]
    )

    @Test("The count of notes goes first, then the text shortens and never runs under the button")
    func notesGoFirst() {
        let footer = footer(stopped, title: "Resolve…", width: 600)
        #expect(text(of: footer) == "Merging · 2 conflicts · 3 notes")
        let whole = footer.button.frame.width
        resize(footer, to: 280)
        #expect(text(of: footer) == "Merging · 2 conflicts")
        #expect(footer.button.frame.width == whole)
        resize(footer, to: 200)
        let label = footer.subviews.first { ($0 as? TextLabel)?.stringValue == "Merging · 2 conflicts" }
        #expect(label.map { $0.frame.maxX <= footer.button.frame.minX } == true)
    }

    @Test("A text that says there is nothing yet goes whole when it does not fit, its dot with it, and comes back")
    func emptyTextGoes() {
        let footer = footer(empty, width: 600)
        #expect(text(of: footer) == "No notes yet")
        #expect(hasMark(footer))
        resize(footer, to: 210)
        #expect(text(of: footer) == nil)
        #expect(!hasMark(footer))
        resize(footer, to: 600)
        #expect(text(of: footer) == "No notes yet")
        #expect(hasMark(footer))
    }

    @Test("Delete beside the button goes when both do not fit, and the button gets a menu to hold it")
    func besideFolds() {
        let line = ReviewFinishLine(mark: .notes, text: "No notes yet", main: .openTerminal, beside: .delete)
        let footer = footer(line, title: "Open in terminal", beside: "Delete…", width: 600)
        #expect(!footer.beside.isHidden)
        #expect(!footer.button.hasMenu)
        #expect(footer.beside.frame.minX >= footer.button.frame.maxX)
        resize(footer, to: 160)
        #expect(footer.beside.isHidden)
        #expect(footer.button.hasMenu)
    }
}
