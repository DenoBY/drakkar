#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The Files editor's gutter on a file longer than the window: every line has its number and the gutter's background
/// down to the end of the file, the rows below the editor too, which AppKit draws ahead and scrolls into sight
/// without drawing again; in a window made taller, every line on screen has its number.
enum FilesGutterScenario {
    static let file = "hard-stop.ts"
    static let lineCount = 60
    static let text =
        (1...lineCount).map { "export const hardStop\($0) = \($0);" }.joined(separator: "\n") + "\n"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/CodeGutter.swift",
            "Sources/DrakkarUI/Files/EditorPane.swift",
        ),
        summary: "A file longer than the window: the gutter numbers every line down to the file's end, the rows below "
            + "the editor too, and every line on screen in a taller window"
    ) { s in
        let task = "Make shop with \(file): \(lineCount) lines, more than the window shows"
        let window = try await s.openNewFile(file, holding: text, task: task) { editor in
            let clip = try FilesWideLineScenario.scrollView(of: editor).contentView
            try s.check(
                editor.frame.height > clip.bounds.height,
                "the text taller than the editor, \(clip.bounds.height) points",
                got: "\(editor.frame.height) points"
            )
        }

        try await s.step("Look at the gutter down to the end of \(file)") {
        } expect: {
            try requireNumbered(in: window, s: s)
        }
        await s.shot("opened", of: window)

        try await s.useWholeScreen(window)
        try await s.step("Look at the gutter of the taller window") {
        } expect: {
            try requireNumbered(in: window, s: s)
        }
        await s.shot("taller", of: window)
    }

    /// Fails unless the gutter paints its background and a number on every line from the first on screen to the
    /// file's end, as AppKit asks it to for the rows below the editor.
    private static func requireNumbered(in window: NSWindow, s: ScenarioContext) throws {
        let editor = try s.ui.editorText(in: window)
        let scroll = try FilesWideLineScenario.scrollView(of: editor)
        let gutter = try s.found(scroll.verticalRulerView, "the editor's gutter")
        let layout = try s.found(editor.textLayoutManager, "the editor's layout")
        let firstLine = try s.found(
            layout.textLayoutFragment(for: layout.documentRange.location),
            "the first line laid out"
        )
        let lineHeight = firstLine.layoutFragmentFrame.height
        let top = scroll.contentView.bounds.minY
        let first = Int(top / lineHeight)
        let origin = editor.textContainerOrigin.y - top
        let picture = GutterPicture(gutter, height: origin + CGFloat(lineCount) * lineHeight)
        let missing = (first..<lineCount).filter { line in
            !picture.isNumbered(rowAt: origin + CGFloat(line) * lineHeight, height: lineHeight)
        }
        try s.check(
            missing.isEmpty,
            "lines \(first + 1)…\(lineCount) numbered on the gutter's background",
            got: "without: \(missing.map { String($0 + 1) }.joined(separator: ", "))"
        )
    }
}

/// What a gutter draws from its top down to `height`, the rows below its bounds too.
private struct GutterPicture {
    /// Points at the gutter's right edge left out of the search for a number: the change bars and the divider.
    private static let barsWidth = 8
    private let bitmap: NSBitmapImageRep?

    init(_ gutter: NSRulerView, height: CGFloat) {
        let width = Int(gutter.bounds.width)
        let pixelsHigh = Int(ceil(height))
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: pixelsHigh,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            bitmap = nil
            return
        }
        context.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        gutter.drawHashMarksAndLabels(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(pixelsHigh)))
        NSGraphicsContext.restoreGraphicsState()
        bitmap = context.makeImage().map(NSBitmapImageRep.init(cgImage:))
    }

    /// Whether the row from `y` down `height` points is painted, its left edge opaque, and holds a glyph unlike it.
    func isNumbered(rowAt y: CGFloat, height: CGFloat) -> Bool {
        guard let bitmap else { return false }
        let top = max(0, Int(y))
        let bottom = min(bitmap.pixelsHigh, Int(y + height))
        guard top < bottom, let background = bitmap.colorAt(x: 1, y: (top + bottom) / 2),
            background.alphaComponent == 1
        else { return false }
        for row in top..<bottom {
            for x in 2..<(bitmap.pixelsWide - Self.barsWidth) {
                guard let pixel = bitmap.colorAt(x: x, y: row) else { continue }
                if abs(pixel.redComponent - background.redComponent) > 0.1 { return true }
            }
        }
        return false
    }
}
#endif
