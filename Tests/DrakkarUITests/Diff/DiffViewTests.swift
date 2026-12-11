import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

private let text = [
    "diff --git a/app.py b/app.py",
    "--- a/app.py",
    "+++ b/app.py",
    "@@ -50,3 +50,3 @@ def run():",
    "     start()",
    "-    stop(now=True)",
    "+    stop(now=False)",
    "     done()",
].joined(separator: "\n")

private func makeView(mode: DiffMode = .changes) -> DiffView {
    var lines = (1...100).map { "    step(\($0))" }
    lines[48] = "def run():"
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    let view = DiffView()
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.mode = mode
    view.document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: lines)
    view.layoutSubtreeIfNeeded()
    return view
}

private final class ModeRecorder: DiffViewDelegate {
    var modes: [DiffMode] = []

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        modes.append(mode)
    }
}

@Test("Opening a fold reveals lines and the fold shrinks")
func expandFold() {
    let view = makeView()
    #expect(view.rows.count == 6)
    view.expandFold(gap: 0)
    guard case .fold(let fold) = view.rows[0] else {
        Issue.record("expected the rest of the gap folded above the opened lines")
        return
    }
    #expect(fold.hiddenCount == 9)
    #expect(view.rows[1...40].allSatisfy { $0.line != nil })
}

@Test("A press on a strip opens by where it lands: the label the whole fold, each side a step there")
func foldOpeningByPlace() {
    let metrics = DiffMetrics()
    let strip = DiffFoldStrip(dashFont: metrics.codeFont, labelFont: metrics.foldFont, inset: metrics.bannerInset)
    let visible = NSRect(x: 0, y: 0, width: 800, height: 24)
    let middle = DiffFold(gap: 1, hiddenCount: 78, canExpand: true)
    #expect(strip.opening(of: middle, atX: 400, visible: visible) == .whole)
    #expect(strip.opening(of: middle, atX: 100, visible: visible) == .step(.above))
    #expect(strip.opening(of: middle, atX: 700, visible: visible) == .step(.below))
    let first = DiffFold(gap: 0, hiddenCount: 78, canExpand: true, sides: [.below])
    #expect(strip.opening(of: first, atX: 100, visible: visible) == .step(.below))
    let short = DiffFold(gap: 1, hiddenCount: 8, canExpand: true)
    #expect(strip.opening(of: short, atX: 100, visible: visible) == .whole)
}

@Test("Another file closes the folds opened in the previous one")
func newDocumentResetsFolds() {
    let view = makeView()
    view.expandFold(gap: 0)
    view.document = DiffDocument(
        diff: GitParser.unifiedDiff(text.replacingOccurrences(of: "app.py", with: "b.py"))[0],
        newFileLines: view.document?.newFileLines
    )
    #expect(view.rows.count == 6)
}

@Test("Find returns every hit of the rows on screen with UTF-16 ranges")
func find() {
    let view = makeView()
    let matches = view.matches(of: TextQuery("STOP"))
    #expect(matches == [DiffTextMatch(line: .old(51), range: 4..<8), DiffTextMatch(line: .new(51), range: 4..<8)])
    #expect(view.matches(of: TextQuery("step")).isEmpty)
    #expect(makeView(mode: .wholeFile).matches(of: TextQuery("step")).count == 96)
}

@Test("Find searches what each view shows: Changes and Whole file the removed line too, Final only the new text")
func findByView() {
    let removed = DiffTextMatch(line: .old(51), range: 13..<17)
    let added = DiffTextMatch(line: .new(51), range: 13..<18)
    #expect(makeView().matches(of: TextQuery("now=T")).map(\.line) == [.old(51)])
    #expect(makeView().matches(of: TextQuery("True|False", isRegex: true)) == [removed, added])
    #expect(makeView(mode: .wholeFile).matches(of: TextQuery("True|False", isRegex: true)) == [removed, added])
    #expect(makeView(mode: .final).matches(of: TextQuery("True|False", isRegex: true)) == [added])
    #expect(!makeView(mode: .final).matches(of: TextQuery("step(10)")).isEmpty)
    #expect(makeView().matches(of: TextQuery("step(10)")).isEmpty)
}

@Test("Find searches a fold once it is opened")
func findInOpenedFold() {
    let view = makeView()
    #expect(view.matches(of: TextQuery("step(45)")).isEmpty)
    view.expandFold(gap: 0)
    #expect(view.matches(of: TextQuery("step(45)")).map(\.line) == [.new(45)])
}

@Test("A hit of the joined rows goes back to its row; one over a line break keeps its part in the first row")
func findTextBackToRows() {
    let rows = [
        DiffRowLine(kind: .context, text: "abc", oldNumber: 1, newNumber: 1),
        DiffRowLine(kind: .removed, text: "", oldNumber: 2, newNumber: nil),
        DiffRowLine(kind: .added, text: "xabc", oldNumber: nil, newNumber: 2),
    ]
    let text = DiffFindText(rows)
    #expect(text.text == "abc\n\nxabc")
    #expect(
        text.matches(TextQuery("abc").matches(in: text.text)) == [
            DiffTextMatch(line: .new(1), range: 0..<3), DiffTextMatch(line: .new(2), range: 1..<4),
        ]
    )
    #expect(
        text.matches(TextQuery("c\\n+x", isRegex: true).matches(in: text.text)) == [
            DiffTextMatch(line: .new(1), range: 2..<3)
        ]
    )
    #expect(text.matches(TextQuery("\\n", isRegex: true).matches(in: text.text)).isEmpty)
}

@Test("Scrolling to a folded line reports that it is not on screen")
func scrollToFolded() {
    let view = makeView()
    #expect(!view.scroll(to: .new(10)))
    #expect(view.scroll(to: .new(51)))
}

@Test("Revealing a folded line opens its fold down to it; Final cannot show a removed line")
func revealFolded() {
    let view = makeView()
    let note = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 30))
    view.setAccessory(note, below: .new(70))
    #expect(note.isHidden)
    #expect(view.reveal(.new(70)))
    #expect(!note.isHidden)
    #expect(view.scroll(to: .new(70)))
    #expect(view.reveal(.new(10)))
    #expect(view.reveal(.old(51)))
    #expect(!view.reveal(.new(101)))
    view.mode = .final
    #expect(!view.reveal(.old(51)))
    #expect(view.reveal(.new(51)))
}

@Test("Keys w, c and f switch modes and tell the delegate")
func modeKeys() throws {
    let view = makeView()
    let recorder = ModeRecorder()
    view.delegate = recorder
    for key in ["w", "c", "f", "f"] {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: 0
            )
        )
        view.keyDown(with: event)
    }
    #expect(recorder.modes == [.wholeFile, .changes, .final, .changes])
    #expect(view.mode == .changes)
}

@Test("An accessory below a line takes its place in the layout and hides when its line is gone")
func accessory() {
    let view = makeView()
    let note = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 30))
    view.setAccessory(note, below: .old(51))
    #expect(!note.isHidden)
    view.mode = .final
    #expect(note.isHidden)
}

@Test("Scrolls sideways only when a line does not clear the scroller's strip; the view keeps its whole width")
func horizontalScrolling() throws {
    let view = DiffView()
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    let scrollView = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
    view.layoutSubtreeIfNeeded()
    view.mode = .wholeFile
    var lines = (1...100).map { "\tstep(\($0))" }
    view.document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: lines)
    let clip = scrollView.contentView
    #expect(clip.bounds.width == scrollView.frame.width)
    #expect(scrollView.documentView?.frame.width == clip.bounds.width)

    lines[10] = String(repeating: "x", count: 200)
    view.document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: lines)
    #expect((scrollView.documentView?.frame.width ?? 0) > clip.bounds.width)
}

@Test("The change map shows only in Whole file and Final; in Changes its width goes to the code")
func changeMapOnlyOutsideChanges() throws {
    let view = makeView()
    let scrollView = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
    #expect(view.changeMapWidth == 0)
    #expect(scrollView.frame.width == 800)
    for mode in [DiffMode.wholeFile, .final] {
        view.mode = mode
        view.layoutSubtreeIfNeeded()
        #expect(view.changeMapWidth > 0)
        #expect(scrollView.frame.width == 800)
        let map = try #require(scrollView.subviews.first { String(describing: type(of: $0)) == "DiffChangeMapView" })
        #expect(!map.isHidden)
        #expect(map.frame.maxX == 800 - CGFloat(DesignTokens.Space.s12))
    }
    view.mode = .changes
    #expect(scrollView.frame.width == 800)

    let commit = DiffView(options: DiffView.Options(showsChangeMap: false))
    commit.mode = .wholeFile
    #expect(commit.changeMapWidth == 0)
}
