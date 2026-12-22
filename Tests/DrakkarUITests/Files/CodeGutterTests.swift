import AppKit
import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The editor's gutter")
struct CodeGutterTests {
    @Test("Rows asked for below the gutter are painted and numbered, as AppKit scrolls them in without asking again")
    func paintsRowsBelowItsBounds() async throws {
        let project = try BenchProject(name: "gutter")
        defer { project.remove() }
        let lineCount = 55
        let text = (1...lineCount).map { "export const value\($0) = \($0);" }.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: project.root.appending(path: "hard-stop.ts"))
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: DiskFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard(),
                        machine: NoLanguageServerMachine(),
                        files: DiskFiles(runner: SystemProcessRunner())
                    )
                }
            )
        )
        let document = files.open("hard-stop.ts", in: project.root)
        #expect(await eventually { document.content == .text })
        let pane = EditorPane(document: document, store: files, project: project.store)
        let window = Bench.window(with: pane, size: NSSize(width: 900, height: 500))
        defer { window.close() }
        Bench.settle(window)
        await Bench.drain()
        #expect(await eventually { pane.codeView.string == text })
        Bench.settle(window)
        let gutter = try #require(pane.scroll.verticalRulerView as? CodeGutter)
        let lineHeight = FilesMetrics.codeLineHeight
        let documentHeight = CGFloat(lineCount) * lineHeight
        #expect(gutter.bounds.height < documentHeight)

        let rows = try Self.draw(gutter, in: NSRect(x: 0, y: 0, width: gutter.bounds.width, height: documentHeight))

        let unpainted = (0..<lineCount).filter { rows.backgroundAlpha(line: $0, lineHeight: lineHeight) < 1 }
        #expect(unpainted.isEmpty, "lines without the gutter's background: \(unpainted.map { $0 + 1 })")
        let unnumbered = (0..<lineCount).filter { !rows.hasNumber(line: $0, lineHeight: lineHeight) }
        #expect(unnumbered.isEmpty, "lines without a number: \(unnumbered.map { $0 + 1 })")
    }

    /// What `gutter` paints in `rect`, in its own flipped coordinates, one pixel a point.
    private static func draw(_ gutter: CodeGutter, in rect: NSRect) throws -> GutterPicture {
        let width = Int(rect.width)
        let height = Int(rect.height)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        gutter.drawHashMarksAndLabels(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return GutterPicture(bitmap: NSBitmapImageRep(cgImage: try #require(context.makeImage())))
    }
}

/// A picture of the gutter, row 0 at the top.
private struct GutterPicture {
    let bitmap: NSBitmapImageRep

    func backgroundAlpha(line: Int, lineHeight: CGFloat) -> CGFloat {
        bitmap.colorAt(x: 1, y: middle(of: line, lineHeight: lineHeight))?.alphaComponent ?? 0
    }

    /// Whether a glyph's pixel, unlike the row's background, lies in the numbers' column on `line`.
    func hasNumber(line: Int, lineHeight: CGFloat) -> Bool {
        let top = Int(CGFloat(line) * lineHeight)
        guard let background = bitmap.colorAt(x: 1, y: middle(of: line, lineHeight: lineHeight)) else { return false }
        for y in top..<min(bitmap.pixelsHigh, top + Int(lineHeight)) {
            for x in 2..<Int(FilesMetrics.numberColumn) {
                guard let pixel = bitmap.colorAt(x: x, y: y) else { continue }
                if abs(pixel.redComponent - background.redComponent) > 0.1 { return true }
            }
        }
        return false
    }

    private func middle(of line: Int, lineHeight: CGFloat) -> Int {
        Int((CGFloat(line) + 0.5) * lineHeight)
    }
}
