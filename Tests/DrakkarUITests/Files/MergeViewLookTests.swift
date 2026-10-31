import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Compare with disk: waiting differences, chosen sides, outlines and the ✓")
struct MergeViewLookTests {
    private typealias Dims = MergeEditorMetrics

    private static let base = (0..<16).map { "let v\($0) = \($0)" }

    /// Six differences: both changed line 1; only the agent changed line 3, put a line in after line 5; you deleted
    /// line 8 the agent changed; only you deleted line 11 and changed line 13.
    private static let versions: (mine: [String], theirs: [String]) = {
        var mine: [String] = []
        var theirs: [String] = []
        for (index, line) in base.enumerated() {
            switch index {
            case 1:
                mine.append("let v1 = 10")
                theirs.append("let v1 = 100")
            case 3:
                mine.append(line)
                theirs.append("let v3 = 300")
            case 5:
                mine.append(line)
                theirs += [line, "let w = 0"]
            case 8:
                theirs.append("let v8 = 800")
            case 11:
                theirs.append(line)
            case 13:
                mine.append("let v13 = 1300")
                theirs.append(line)
            default:
                mine.append(line)
                theirs.append(line)
            }
        }
        return (mine, theirs)
    }()

    private static func session(agent: AgentKind? = .claude) -> MergeSession {
        FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: versions.mine.joined(separator: "\n"),
            disk: versions.theirs.joined(separator: "\n"),
            agent: agent
        )
    }

    /// The open comparison: its view in a window, the canvas, where its rows and parts lie.
    private struct Shown {
        var files: FilesStore
        var document: EditorDocument
        var view: MergeView
        var window: NSWindow
        var canvas: CompareCanvas

        var layout: CompareLayout { canvas.rows }
        var columns: CompareColumns { canvas.columns }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func show(_ session: MergeSession, in project: BenchProject) throws -> Shown {
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: SystemProjectFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard()
                    )
                }
            )
        )
        let document = EditorDocument(copy: project.root, path: "values.swift")
        document.merge = session
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 1000, height: 700))
        Bench.settle(window)
        let scroll = try #require(descendants(of: view).compactMap { $0 as? NSScrollView }.first)
        let canvas = try #require(scroll.documentView as? CompareCanvas)
        return Shown(files: files, document: document, view: view, window: window, canvas: canvas)
    }

    private func color(of view: NSView, at point: NSPoint) throws -> NSColor {
        let rect = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    }

    /// The pixels drawn in `rect` of `view`, in sRGB.
    private func pixels(of view: NSView, in rect: NSRect) throws -> [NSColor] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return (0..<rep.pixelsHigh).flatMap { y in
            (0..<rep.pixelsWide).compactMap { x in rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
        }
    }

    private func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        let tolerance = 1.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    private func isRed(_ color: NSColor) -> Bool {
        color.redComponent - color.greenComponent > 0.05 && abs(color.greenComponent - color.blueComponent) < 0.03
    }

    private func brightness(_ color: NSColor) -> CGFloat {
        (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    private func span(_ index: Int, _ column: CompareLayout.Column, in shown: Shown) throws -> Range<CGFloat> {
        try #require(shown.layout.span(ofDifference: index, in: column))
    }

    /// The first of the canvas's x at or right of `x` that a dot of a dotted line takes: one in three.
    private func dotX(from x: CGFloat) -> CGFloat {
        (x / Dims.dotStep).rounded(.up) * Dims.dotStep
    }

    /// The ✓ of each side of each difference, by the difference's index, top to bottom in its column.
    private func ticks(in shown: Shown) -> [(mine: IconButton, theirs: IconButton)] {
        let buttons = descendants(of: shown.canvas).compactMap { $0 as? IconButton }
        func column(_ label: String) -> [IconButton] {
            buttons.filter { $0.accessibilityLabel() == label }
                .sorted { $0.convert($0.bounds, to: shown.canvas).minY < $1.convert($1.bounds, to: shown.canvas).minY }
        }
        return Array(zip(column("Use mine"), column("Use claude's")))
    }

    @Test("A difference waiting for a side is red across both columns, into the gutter and through the bend")
    func waiting() throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        #expect(shown.document.merge?.choices == [nil, .theirs, .theirs, nil, .mine, .mine])
        let canvas = shown.canvas
        let gutter = shown.columns.gutter
        let row = try span(0, .mine, in: shown).lowerBound + Dims.row / 2
        for x in [
            3, shown.columns.codeX(.theirs) + 3, gutter.span.lowerBound + 1.5, gutter.span.upperBound - 1.5,
            (gutter.bend.lowerBound + gutter.bend.upperBound) / 2,
        ] {
            #expect(isRed(try color(of: canvas, at: NSPoint(x: x, y: row))))
        }
        // Where your side of a waiting difference has no line, a strip on the border; the rows round it are bare.
        let border = try span(3, .mine, in: shown).lowerBound
        let bare = try color(of: canvas, at: NSPoint(x: 3, y: border + 3))
        #expect(isRed(try color(of: canvas, at: NSPoint(x: 3, y: border - 0.5))))
        #expect(isRed(try color(of: canvas, at: NSPoint(x: 3, y: border + 0.5))))
        #expect(!isRed(bare))
        #expect(isSame(bare, try color(of: canvas, at: NSPoint(x: 3, y: Dims.bodyPadding + 3))))
        let theirs = try span(3, .theirs, in: shown).lowerBound + Dims.row / 2
        #expect(isRed(try color(of: canvas, at: NSPoint(x: shown.columns.codeX(.theirs) + 3, y: theirs))))
    }

    @Test("Choosing a side puts it on the faint green into the gutter and strikes the other through, muted")
    func chosen() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let canvas = shown.canvas
        let theirsX = shown.columns.codeX(.theirs)
        let top = try span(0, .mine, in: shown).lowerBound
        let background = try color(of: canvas, at: NSPoint(x: theirsX + 3, y: Dims.bodyPadding + 3))
        #expect(ticks(in: shown)[0].mine.accessibilityPerformPress())
        await Bench.drain()
        Bench.settle(shown.window)
        #expect(shown.document.merge?.choices.first == .mine)
        let gutter = shown.columns.gutter
        // Greener than the bare rows of the code and of the gutter beside it.
        for x in [3, gutter.span.lowerBound + 1.5] {
            let kept = try color(of: canvas, at: NSPoint(x: x, y: top + Dims.row / 2))
            let bare = try color(of: canvas, at: NSPoint(x: x, y: Dims.bodyPadding + Dims.row / 2))
            #expect(kept.greenComponent - kept.redComponent > bare.greenComponent - bare.redComponent + 0.01)
            #expect(kept.greenComponent - kept.blueComponent > bare.greenComponent - bare.blueComponent + 0.01)
        }
        #expect(isSame(try color(of: canvas, at: NSPoint(x: theirsX + 3, y: top + Dims.row / 2)), background))
        // The line through `let v1 = 100`, over the space after `let`, and nothing above it there.
        let space = theirsX + CompareMetrics.codePadding + 3.5 * CodeTextView.columnWidth
        let strike = try color(of: canvas, at: NSPoint(x: space, y: top + CodeTextView.strikeOffset + 0.5))
        #expect(brightness(strike) > brightness(background) + 0.2)
        #expect(isSame(try color(of: canvas, at: NSPoint(x: space, y: top + 2.5)), background))
    }

    @Test("A decided difference's dotted outline is red where both changed it, in the change's tone where it was taken")
    func outlines() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let canvas = shown.canvas
        let theirsX = shown.columns.codeX(.theirs)
        let background = try color(of: canvas, at: NSPoint(x: 31.5, y: Dims.bodyPadding + 3))
        #expect(ticks(in: shown)[0].theirs.accessibilityPerformPress())
        await Bench.drain()
        Bench.settle(shown.window)
        // The dots lie in the point above a border, one in three of the canvas's x.
        let red = try span(0, .mine, in: shown).lowerBound - 0.5
        let dot = try color(of: canvas, at: NSPoint(x: 30.5, y: red))
        #expect(dot.redComponent - dot.greenComponent > 0.1)
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 31.5, y: red)), background))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 32.5, y: red)), background))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 33.5, y: red)), dot))
        let flat = dotX(from: shown.columns.gutter.span.lowerBound + 2) + 0.5
        #expect(isSame(try color(of: canvas, at: NSPoint(x: flat, y: red)), dot))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: dotX(from: theirsX + 20) + 0.5, y: red)), dot))
        // Only the agent changed line 3: taken by itself, outlined blue in both columns.
        let blue = try span(1, .mine, in: shown).lowerBound - 0.5
        for x in [30.5, dotX(from: theirsX + 20) + 0.5] {
            let tone = try color(of: canvas, at: NSPoint(x: x, y: blue))
            #expect(tone.blueComponent - tone.redComponent > 0.1)
        }
    }

    @Test("Where the side going into the file has no line, a green line runs on its border into the gutter")
    func emptyKeptSide() throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let canvas = shown.canvas
        let gutter = shown.columns.gutter
        let theirsX = shown.columns.codeX(.theirs)
        let background = try color(of: canvas, at: NSPoint(x: 31.5, y: Dims.bodyPadding + 3))
        // You deleted line 11: kept, nothing goes into the file there. The line is solid, not dotted.
        let border = try span(4, .mine, in: shown).lowerBound
        for x in [30.5, 31.5, 32.5, gutter.span.lowerBound + 1.5, gutter.span.lowerBound + 2.5] {
            let line = try color(of: canvas, at: NSPoint(x: x, y: border - 0.5))
            #expect(line.greenComponent - line.blueComponent > 0.08)
            #expect(line.greenComponent > line.redComponent)
        }
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 31.5, y: border + 0.5)), background))
        // The agent's line leaves the file: dotted in the grey of a deletion on its borders.
        let theirs = try span(4, .theirs, in: shown)
        let dot = try color(of: canvas, at: NSPoint(x: dotX(from: theirsX + 20) + 0.5, y: theirs.lowerBound - 0.5))
        #expect(brightness(dot) > brightness(background) + 0.08)
        #expect(abs(dot.redComponent - dot.greenComponent) < 0.03)
        let gap = dotX(from: theirsX + 20) + 1.5
        #expect(isSame(try color(of: canvas, at: NSPoint(x: gap, y: theirs.lowerBound - 0.5)), background))
    }

    @Test("Every difference has a ✓ on each side, green on the side in use; the faint one moves the choice")
    func ticksOnEveryDifference() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let canvas = shown.canvas
        let gutter = shown.columns.gutter
        let choices: [ThreeWayMerge.Side?] = [nil, .theirs, .theirs, nil, .mine, .mine]
        let pairs = ticks(in: shown)
        #expect(pairs.count == choices.count)
        for (index, pair) in pairs.enumerated() {
            for (column, button) in [(CompareLayout.Column.mine, pair.mine), (.theirs, pair.theirs)] {
                let chosen = choices[index] == column
                #expect(button.idle == (chosen ? Theme.Color.statusDone : Theme.Color.textFaint))
                #expect(button.accessibilityValue() as? String == (chosen ? "chosen" : nil))
                // In its slot of the gutter, on the side's first row; where the side has no line, the row after.
                let frame = button.convert(button.bounds, to: canvas)
                let slot = gutter.button(of: column)
                #expect(abs(frame.midX - (slot.lowerBound + slot.upperBound) / 2) <= 1)
                let row = try span(index, column, in: shown).lowerBound
                #expect(frame.midY == row + Dims.row / 2)
            }
        }
        // Drawn green on the agent's side of line 3, faint on yours.
        func greenest(_ button: IconButton) throws -> CGFloat {
            try pixels(of: canvas, in: button.convert(button.bounds, to: canvas))
                .map { $0.greenComponent - $0.redComponent }.max() ?? 0
        }
        #expect(try greenest(pairs[1].theirs) > 0.08)
        #expect(try greenest(pairs[1].mine) < 0.04)

        #expect(pairs[1].mine.accessibilityPerformPress())
        await Bench.drain()
        Bench.settle(shown.window)
        #expect(shown.document.merge?.choices[1] == .mine)
        #expect(shown.document.merge?.current == 1)
        #expect(pairs[1].mine.idle == Theme.Color.statusDone)
        #expect(pairs[1].theirs.idle == Theme.Color.textFaint)
        // The green one again does nothing, not even focus its difference.
        shown.files.focusDifference(3, in: shown.document)
        #expect(pairs[1].mine.accessibilityPerformPress())
        await Bench.drain()
        #expect(shown.document.merge?.choices[1] == .mine)
        #expect(shown.document.merge?.current == 3)
    }

    @Test("VoiceOver reads Use mine and the agent's or the disk's, and chosen on the side in use")
    func voiceOver() throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let pair = try #require(ticks(in: shown).last)
        #expect(pair.mine.accessibilityRole() == .button)
        #expect(pair.mine.accessibilityLabel() == "Use mine")
        #expect(pair.theirs.accessibilityLabel() == "Use claude's")
        #expect(pair.mine.accessibilityValue() as? String == "chosen")
        #expect(pair.theirs.accessibilityValue() as? String == nil)

        let disk = try show(Self.session(agent: nil), in: project)
        defer { disk.window.close() }
        let labels = Set(descendants(of: disk.canvas).compactMap { ($0 as? IconButton)?.accessibilityLabel() })
        #expect(labels == ["Use mine", "Use disk's"])
    }

    @Test("The agent writing the file again while comparing builds the rows and the ✓ anew")
    func agentWritesAgain() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let shown = try show(Self.session(), in: project)
        defer { shown.window.close() }
        let canvas = shown.canvas
        #expect(ticks(in: shown).count == 6)
        let oldRow = try span(0, .mine, in: shown).lowerBound + Dims.row / 2
        #expect(isRed(try color(of: canvas, at: NSPoint(x: 3, y: oldRow))))

        var mine = Self.base
        var disk = Self.base
        for line in [6, 12] {
            mine[line] = "let v\(line) = mine"
            disk[line] = "let v\(line) = disk"
        }
        shown.document.merge = FilesStore.mergeSession(
            base: Self.base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: disk.joined(separator: "\n"),
            agent: .claude
        )
        await Bench.drain()
        Bench.settle(shown.window)
        #expect(ticks(in: shown).count == 2)
        #expect(descendants(of: canvas).count { $0 is IconButton } == 4)
        #expect(!isRed(try color(of: canvas, at: NSPoint(x: 3, y: oldRow))))
        let newRow = try span(0, .mine, in: shown).lowerBound
        #expect(newRow == Dims.bodyPadding + 6 * Dims.row)
        #expect(isRed(try color(of: canvas, at: NSPoint(x: 3, y: newRow + Dims.row / 2))))
        #expect(shown.layout.differenceBands.count == 2)
    }
}
