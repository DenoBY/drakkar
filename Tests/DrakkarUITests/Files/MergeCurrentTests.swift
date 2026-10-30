import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Merge: the difference in focus")
struct MergeCurrentTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The `n of total` label of each strip, in order.
    private func stripNumbers(in view: NSView) -> [TextLabel] {
        descendants(of: view).compactMap { $0 as? TextLabel }.filter { $0.stringValue.hasSuffix(" of 3") }
    }

    /// The colour drawn at `x` in the middle of the row whose top is `top`, in sRGB.
    private func color(of view: NSView, x: CGFloat, rowTop top: CGFloat) throws -> NSColor {
        let rect = NSRect(x: 0, y: top, width: view.bounds.width, height: DesignTokens.Text.code.lineHeight)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        let scale = CGFloat(rep.pixelsWide) / rect.width
        let pixel = try #require(rep.colorAt(x: Int(x * scale), y: Int(rect.height / 2 * scale)))
        return try #require(pixel.usingColorSpace(.sRGB))
    }

    private func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        let tolerance = 1.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    @Test(
        "The next difference lights its strip and scrolls to it, rows keep their colours; a choice recolours its rows"
    )
    func nextDifference() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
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
        let base = (0..<200).map { "line \($0)" }
        var mine = base
        for line in [10, 100, 180] { mine[line] = "mine \(line)" }
        let document = EditorDocument(copy: project.root, path: "notes.txt")
        var session = FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: base.joined(separator: "\n"),
            agent: "claude"
        )
        session.choices = [nil, nil, nil]
        session.current = 0
        document.merge = session
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 900, height: 400))
        defer { window.close() }
        Bench.settle(window)
        let scroll = try #require(descendants(of: view).compactMap { $0 as? NSScrollView }.first)
        let canvas = try #require(scroll.documentView)
        let lineHeight = DesignTokens.Text.code.lineHeight
        // The changed line of the first difference, under its strip.
        let firstRow = DesignTokens.Space.s4 + 10 * lineHeight + FilesMetrics.mergeStrip
        let mineX: CGFloat = 3
        let theirsX = (canvas.bounds.width / 2).rounded() + 3
        let open = try color(of: canvas, x: mineX, rowTop: firstRow)
        #expect(isSame(try color(of: canvas, x: theirsX, rowTop: firstRow), open))
        #expect(open.redComponent > open.blueComponent)
        let muted = Theme.Color.textMuted
        #expect(stripNumbers(in: view).map(\.color) == [Theme.Color.textPrimary, muted, muted])

        files.moveDifference(by: 1, in: document)
        for _ in 0..<4 { await Task.yield() }
        Bench.settle(window)
        #expect(document.merge?.current == 1)
        #expect(stripNumbers(in: view).map(\.color) == [muted, Theme.Color.textPrimary, muted])
        let secondStrip = DesignTokens.Space.s4 + 100 * lineHeight + FilesMetrics.mergeStrip
        let visible = scroll.contentView.bounds
        #expect(visible.minY <= secondStrip && secondStrip + FilesMetrics.mergeStrip <= visible.maxY)
        #expect(isSame(try color(of: canvas, x: mineX, rowTop: firstRow), open))
        #expect(isSame(try color(of: canvas, x: theirsX, rowTop: firstRow), open))

        files.choose(.theirs, at: 0, in: document)
        for _ in 0..<4 { await Task.yield() }
        Bench.settle(window)
        #expect(document.merge?.current == 0)
        #expect(stripNumbers(in: view).map(\.color) == [Theme.Color.textPrimary, muted, muted])
        // Yours is dropped and goes red, the agent's is kept and goes green.
        let dropped = try color(of: canvas, x: mineX, rowTop: firstRow)
        let kept = try color(of: canvas, x: theirsX, rowTop: firstRow)
        #expect(dropped.redComponent > dropped.greenComponent + 0.02)
        #expect(kept.greenComponent > kept.redComponent + 0.01)

        files.moveDifference(by: 1, in: document)
        for _ in 0..<4 { await Task.yield() }
        Bench.settle(window)
        #expect(document.merge?.current == 1)
        #expect(isSame(try color(of: canvas, x: mineX, rowTop: firstRow), dropped))
        #expect(isSame(try color(of: canvas, x: theirsX, rowTop: firstRow), kept))
    }
}
