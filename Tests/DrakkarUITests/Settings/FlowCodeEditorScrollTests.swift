import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The Settings file editor keeps wrapped text still as it scrolls")
struct FlowCodeEditorScrollTests {
    private static let text: String = {
        let sentence =
            "Проверь журнал за ночь, выпиши ошибки и предупреждения, сгруппируй их по сервисам и коротко "
            + "объясни, что случилось и почему это важно для дежурного инженера. "
        let shapes = [
            { (index: Int) in "## Раздел \(index)" },
            { _ in "" },
            { _ in String(repeating: sentence, count: 3) },
            { (index: Int) in "- Короткий пункт \(index)" },
            { _ in "- " + String(repeating: sentence, count: 2) },
            { _ in sentence },
            { _ in String(repeating: sentence, count: 5) },
        ]
        return (0..<100).map { shapes[$0 % shapes.count]($0) }.joined(separator: "\n")
    }()

    /// The real editor showing the long text in a window narrow enough to wrap it.
    private struct Rig {
        let window: NSWindow
        let scroll: ChromeScrollView
        let text: CodeTextView
        let scroller: ChromeScroller

        init(split: Bool, size: NSSize = NSSize(width: 520, height: 400)) throws {
            let host = NSHostingView(
                rootView: FlowCodeEditor(
                    text: FlowCodeEditorScrollTests.text,
                    language: SyntaxLanguage.forPath("PROMPT.md"),
                    isEditable: true,
                    placeholder: "",
                    preview: split ? FlowCodePreview(modes: SettingsEditorModes(), defaultMode: .split) : nil,
                    save: { _ in },
                    revert: nil
                )
            )
            window = Bench.window(with: host, size: size)
            Bench.settle(window)
            scroll = try #require(Self.scrollView(in: host))
            text = try #require(scroll.documentView as? CodeTextView)
            scroller = try #require(scroll.verticalScroller as? ChromeScroller)
            Bench.settle(window)
        }

        private static func scrollView(in view: NSView) -> ChromeScrollView? {
            for child in view.subviews {
                if let scroll = (child as? ChromeScrollView) ?? scrollView(in: child) { return scroll }
            }
            return nil
        }

        var top: CGFloat { scroll.contentView.bounds.minY }

        /// How far the text can scroll: the view's height past the visible part, with what the window's corners add.
        var travel: CGFloat {
            let clip = scroll.contentView
            return text.frame.height + clip.contentInsets.bottom - clip.bounds.height
        }

        /// The height of the text as laid out to its end.
        var laidOutHeight: CGFloat {
            guard let layout = text.textLayoutManager else { return 0 }
            layout.ensureLayout(for: layout.documentRange)
            return ceil(layout.usageBoundsForTextContainer.maxY)
        }

        /// Where each laid-out paragraph in sight stands from the top of the visible part, by its text offset.
        var inSight: [Int: CGFloat] {
            guard let layout = text.textLayoutManager, let content = layout.textContentManager,
                let viewport = layout.textViewportLayoutController.viewportRange
            else { return [:] }
            let visible = scroll.contentView.bounds
            var found: [Int: CGFloat] = [:]
            layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
                let frame = fragment.layoutFragmentFrame
                if frame.minY > visible.maxY { return false }
                if frame.maxY >= visible.minY {
                    let start = content.documentRange.location
                    found[content.offset(from: start, to: fragment.rangeInElement.location)] = frame.minY - visible.minY
                }
                return true
            }
            return found
        }

        /// The first character of the top row in sight.
        var topCharacter: Int {
            get throws { try #require(text.rowStart(at: top)) }
        }

        /// How far the view's top is below the top of the row of the character at `offset`.
        func depth(of offset: Int) throws -> CGFloat {
            top - (try #require(text.rects(for: NSRange(location: offset, length: 1)).first)).minY
        }

        func resize(by delta: CGFloat) async throws {
            let host = try #require(window.contentView)
            host.setFrameSize(NSSize(width: host.frame.width + delta, height: host.frame.height))
            await settle()
        }

        /// Lays out and draws what changed, after letting other work waiting for the main actor run.
        ///
        /// The tests take hundreds of steps; without a suspension between them they hold the main
        /// actor throughout, and other tests of a parallel run wait for it all that time.
        func settle() async {
            await Task.yield()
            settleNow()
        }

        // Synchronous: a run loop cannot be run from an async context.
        private func settleNow() {
            Bench.settle(window)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            Bench.settle(window)
        }

        /// Moves the text by `delta` as a wheel does, as far as it goes.
        func scroll(by delta: CGFloat) async {
            let clip = scroll.contentView
            let moved = NSRect(origin: NSPoint(x: clip.bounds.minX, y: top + delta), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(moved).origin)
            scroll.reflectScrolledClipView(clip)
            await settle()
        }

        /// Scrolls by `delta` a number of times and expects the text in sight to follow by exactly that.
        func expectStillText(scrolling delta: CGFloat, times: Int) async {
            for _ in 0..<times {
                let before = inSight
                let wasAt = top
                await scroll(by: delta)
                #expect(abs(top - wasAt - delta) < 0.5, "the view scrolled by \(top - wasAt), not \(delta)")
                for (offset, y) in inSight {
                    guard let was = before[offset] else { continue }
                    #expect(abs(y - (was - delta)) < 0.5, "the paragraph at \(offset) moved past the scroll")
                }
            }
        }
    }

    @Test("From the first layout the view is as tall as its wrapped lines", arguments: [false, true])
    func realHeightAtOnce(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        let height = rig.text.frame.height
        #expect(height == rig.laidOutHeight)
        rig.scroller.move(to: 1)
        await rig.settle()
        #expect(rig.text.frame.height == height)
        #expect(rig.top == rig.travel)
    }

    @Test(
        "A tile of the scroll view, as the scroller's showing brings, leaves the laid-out text alone",
        arguments: [false, true]
    )
    func tileKeepsLayout(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        await rig.scroll(by: 2000)
        let size = rig.text.frame.size
        let inSight = rig.inSight
        rig.scroll.needsLayout = true
        rig.scroll.tile()
        await rig.settle()
        #expect(rig.text.frame.size == size)
        #expect(rig.top == 2000)
        #expect(rig.inSight == inSight)
        #expect(rig.text.textLayoutManager?.usageBoundsForTextContainer.maxY == size.height)
        await rig.expectStillText(scrolling: 40, times: 40)
    }

    @Test("A new line at the end stays in sight as the text grows past the view", arguments: [false, true])
    func typingAtTheEnd(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        rig.scroller.move(to: 1)
        await rig.settle()
        for line in 0..<30 {
            let end = (rig.text.string as NSString).length
            rig.text.setSelectedRange(NSRange(location: end, length: 0))
            let typed = line % 3 == 0 ? "\n" : "\nновая строка \(line)"
            rig.text.insertText(typed, replacementRange: NSRange(location: end, length: 0))
            await rig.settle()
            #expect(rig.text.frame.height == rig.laidOutHeight)
            let caret = try #require(rig.text.caretRect)
            let visible = rig.scroll.contentView.documentVisibleRect
            #expect(caret.minY >= visible.minY && caret.maxY <= visible.maxY, "line \(line): \(caret) past \(visible)")
        }
    }

    @Test("Dragging the scroller moves the text steadily to its end", arguments: [false, true])
    func scrollerDrag(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        let steps = 200
        let share = rig.travel / CGFloat(steps)
        var last = rig.top
        for step in 1...steps {
            rig.scroller.move(to: Double(step) / Double(steps))
            await rig.settle()
            #expect(rig.top >= last, "at step \(step) the text went back from \(last) to \(rig.top)")
            #expect(rig.top - last < share * 2, "at step \(step) the text leapt from \(last) to \(rig.top)")
            last = rig.top
        }
        #expect(last == rig.travel)
    }

    @Test("After a far move each small scroll moves the text by just that", arguments: [false, true])
    func smallScrollsAfterFarMove(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        rig.scroller.move(to: 0.5)
        await rig.settle()
        await rig.expectStillText(scrolling: -30, times: 120)
    }

    @Test("A new width lays the text out again, and it keeps still after that", arguments: [false, true])
    func newWidth(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        await rig.scroll(by: 4000)
        let host = try #require(rig.window.contentView)
        host.setFrameSize(NSSize(width: host.frame.width - 40, height: host.frame.height))
        await rig.settle()
        #expect(rig.text.frame.height == rig.laidOutHeight)
        await rig.expectStillText(scrolling: -30, times: 60)
    }

    @Test("A new width keeps the text at the top of the view in place", arguments: [false, true])
    func newWidthKeepsTopText(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        await rig.scroll(by: 4010)
        let top = try rig.topCharacter
        let depth = try rig.depth(of: top)
        #expect((0..<FilesMetrics.codeLineHeight).contains(depth))
        try await rig.resize(by: -40)
        #expect(abs(try rig.depth(of: top) - depth) < 0.5)
    }

    @Test("A resize in small steps and back brings the same text to the same place", arguments: [false, true])
    func resizeAndBack(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        await rig.scroll(by: 4000)
        let top = try rig.topCharacter
        let depth = try rig.depth(of: top)
        for _ in 0..<10 {
            try await rig.resize(by: -4)
            #expect(abs(try rig.depth(of: top) - depth) < 0.5)
        }
        for _ in 0..<10 { try await rig.resize(by: 4) }
        #expect(rig.top == 4000)
        #expect(try rig.topCharacter == top)
    }

    @Test("A new width leaves the text at its start, and at its end when it gets shorter", arguments: [false, true])
    func newWidthAtTheEnds(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        try await rig.resize(by: -40)
        #expect(rig.top == 0)
        rig.scroller.move(to: 1)
        await rig.settle()
        try await rig.resize(by: 40)
        #expect(rig.top == rig.travel)
    }

    @Test("Typing and Undo keep the view at the text's height, and the text still", arguments: [false, true])
    func typingAndUndo(split: Bool) async throws {
        let rig = try Rig(split: split)
        defer { rig.window.close() }
        let paste = String(repeating: "новая строка ", count: 60)
        await rig.scroll(by: 2000)
        rig.text.insertText(paste, replacementRange: NSRange(location: 3000, length: 0))
        await rig.settle()
        #expect(rig.text.frame.height == rig.laidOutHeight)
        await rig.expectStillText(scrolling: 40, times: 60)
        let undo = try #require(rig.text.undoManager)
        rig.text.breakUndoCoalescing()
        undo.undo()
        await rig.settle()
        #expect((rig.text.string as NSString).length == (Self.text as NSString).length)
        #expect(rig.text.frame.height == rig.laidOutHeight)
        await rig.expectStillText(scrolling: -30, times: 30)
    }
}
