import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Compare with disk: the difference in focus")
struct MergeCurrentTests {
    private typealias Dims = MergeEditorMetrics

    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func filesStore(_ project: BenchProject) -> FilesStore {
        FilesStore(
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
    }

    /// A comparison of `count` lines where you and the agent changed each of `lines` differently: every difference
    /// waits for a side, the first in focus.
    private func conflicts(at lines: [Int], in count: Int) -> MergeSession {
        let base = (0..<count).map { "let v\($0) = \($0)" }
        var mine = base
        var disk = base
        for line in lines {
            mine[line] = "let v\(line) = mine"
            disk[line] = "let v\(line) = disk"
        }
        return FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: disk.joined(separator: "\n"),
            agent: "claude"
        )
    }

    private func canvas(in view: NSView) throws -> CompareCanvas {
        let scroll = try #require(descendants(of: view).compactMap { $0 as? NSScrollView }.first)
        return try #require(scroll.documentView as? CompareCanvas)
    }

    /// The pixels drawn in `rect` of `view`, in sRGB.
    private func pixels(of view: NSView, in rect: NSRect) throws -> [NSColor] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return (0..<rep.pixelsHigh).flatMap { y in
            (0..<rep.pixelsWide).compactMap { x in rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
        }
    }

    private func color(of view: NSView, at point: NSPoint) throws -> NSColor {
        let rect = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        return try #require(try pixels(of: view, in: rect).first)
    }

    /// How much redder than green a colour is.
    private func redness(_ color: NSColor) -> CGFloat {
        color.redComponent - color.greenComponent
    }

    /// The brightest pixel in a row's slot of numbers: the digits' colour.
    private func digits(of view: NSView, slot: Range<CGFloat>, rowTop top: CGFloat) throws -> CGFloat {
        let rect = NSRect(x: slot.lowerBound, y: top, width: slot.upperBound - slot.lowerBound, height: Dims.row)
        return try pixels(of: view, in: rect).map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }
            .max() ?? 0
    }

    @Test("The difference in focus is filled stronger than another waiting one, its first number in text-primary")
    func currentLook() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = filesStore(project)
        let document = EditorDocument(copy: project.root, path: "notes.txt")
        let session = conflicts(at: [3, 7], in: 12)
        #expect(session.choices == [nil, nil])
        #expect(session.current == 0)
        document.merge = session
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 900, height: 500))
        defer { window.close() }
        Bench.settle(window)
        let canvas = try canvas(in: view)
        let layout = CompareLayout(session.merge)
        let gutter = CompareColumns(width: canvas.bounds.width, maxNumber: 12).gutter
        let tops = try (0..<2).map { try #require(layout.span(ofDifference: $0, in: .mine)?.lowerBound) }
        // The fill's pixels: before the code starts in your column, and where it runs on into the gutter.
        func fills(_ top: CGFloat) throws -> [NSColor] {
            try [3, gutter.span.lowerBound + 1.5].map { try color(of: canvas, at: NSPoint(x: $0, y: top + 11)) }
        }
        let current = try fills(tops[0])
        let other = try fills(tops[1])
        for (strong, faint) in zip(current, other) {
            #expect(redness(faint) > 0.04)
            #expect(redness(strong) > redness(faint) + 0.03)
        }
        let currentDigits = try digits(of: canvas, slot: gutter.mineNumbers, rowTop: tops[0])
        let otherDigits = try digits(of: canvas, slot: gutter.mineNumbers, rowTop: tops[1])
        #expect(currentDigits > otherDigits + 0.2)
        #expect(try digits(of: canvas, slot: gutter.theirsNumbers, rowTop: tops[0]) > otherDigits + 0.2)

        files.moveDifference(by: 1, in: document)
        await Bench.drain()
        Bench.settle(window)
        #expect(document.merge?.current == 1)
        for (now, before) in zip(try fills(tops[1]), current) {
            #expect(abs(redness(now) - redness(before)) < 0.01)
        }
        for (now, before) in zip(try fills(tops[0]), other) {
            #expect(abs(redness(now) - redness(before)) < 0.01)
        }
        #expect(try digits(of: canvas, slot: gutter.mineNumbers, rowTop: tops[1]) > otherDigits + 0.2)
        #expect(try digits(of: canvas, slot: gutter.mineNumbers, rowTop: tops[0]) < otherDigits + 0.05)
    }

    @Test("The next difference out of sight comes into sight, its first rows in both columns at the anchor")
    func nextDifference() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = filesStore(project)
        let document = EditorDocument(copy: project.root, path: "notes.txt")
        document.merge = conflicts(at: [10, 100, 180], in: 200)
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 900, height: 400))
        defer { window.close() }
        Bench.settle(window)
        let canvas = try canvas(in: view)
        let clip = try #require(canvas.superview as? NSClipView)

        for (index, offset) in [(1, 1), (2, 1), (1, -1)] {
            files.moveDifference(by: offset, in: document)
            await Bench.drain()
            Bench.settle(window)
            #expect(document.merge?.current == index)
            let visible = clip.bounds
            for column in CompareLayout.columns {
                let top = try #require(canvas.top(ofDifference: index, in: column))
                #expect(visible.minY <= top && top + Dims.row <= visible.maxY)
                #expect(abs(top - (visible.minY + visible.height * Dims.anchor)) <= 1)
            }
        }
    }

    @Test("A click on a difference's lines focuses it; one on lines the same in both does nothing")
    func clickFocuses() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = filesStore(project)
        let document = EditorDocument(copy: project.root, path: "notes.txt")
        let session = conflicts(at: [3, 7], in: 12)
        document.merge = session
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 900, height: 500))
        defer { window.close() }
        Bench.settle(window)
        let canvas = try canvas(in: view)
        let layout = CompareLayout(session.merge)
        let columns = CompareColumns(width: canvas.bounds.width, maxNumber: 12)
        func click(column: CompareLayout.Column, y: CGFloat) throws {
            let point = canvas.convert(NSPoint(x: columns.codeX(column) + 40, y: y), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: point,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
            canvas.mouseDown(with: event)
        }
        let second = try #require(layout.span(ofDifference: 1, in: .theirs))
        try click(column: .theirs, y: second.lowerBound + 11)
        #expect(document.merge?.current == 1)
        try click(column: .mine, y: second.lowerBound - 11)
        #expect(document.merge?.current == 1)
        let first = try #require(layout.span(ofDifference: 0, in: .mine))
        try click(column: .mine, y: first.lowerBound + 11)
        #expect(document.merge?.current == 0)
    }
}
