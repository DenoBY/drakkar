import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Code marks")
struct CodeMarkTests {
    private func mark(
        _ location: Int,
        _ length: Int,
        unnecessary: Bool = false,
        deprecated: Bool = false,
        _ message: String = ""
    ) -> CodeMark {
        CodeMark(
            range: NSRange(location: location, length: length),
            squiggle: nil,
            isUnnecessary: unnecessary,
            isDeprecated: deprecated,
            message: message
        )
    }

    private func view(_ text: String) -> CodeTextView {
        let view = CodeTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
        view.string = text
        if let layout = view.textLayoutManager, let content = layout.textContentManager {
            layout.ensureLayout(for: content.documentRange)
        }
        return view
    }

    /// The colour the layout manager draws over the storage's at `offset`, `nil` for none.
    private func renderedColor(at offset: Int, in view: CodeTextView) -> NSColor? {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: offset)
        else { return nil }
        var color: NSColor?
        layout.enumerateRenderingAttributes(from: location, reverse: false) { _, attributes, range in
            if range.contains(location) { color = attributes[.foregroundColor] as? NSColor }
            return false
        }
        return color
    }

    /// True when the colour drawn at `point` of `view` is `token`.
    ///
    /// The token is drawn the way the view is, into a bitmap of the same kind: drawing converts colours.
    private func isDrawn(_ token: RGBA, at point: NSPoint, in view: NSView) throws -> Bool {
        let rect = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        let drawn = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: drawn)
        let filled = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: filled)
        token.nsColor.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        let one = try #require(drawn.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        let other = try #require(filled.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        let tolerance = 2.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    @Test("A hint has no squiggle, nor deprecated code short of an error; tags fade or strike the text")
    func fromDiagnostic() {
        let lines = LineIndex("$unused = 1;\n")
        let hint = EditorDiagnostic(
            start: BufferPosition(line: 0, column: 0),
            end: BufferPosition(line: 0, column: 7),
            severity: .hint,
            tags: [.unnecessary],
            message: "Symbol '$unused' is declared but not used."
        )
        let mark = CodeMark(hint, in: lines)
        #expect(mark.range == NSRange(location: 0, length: 7))
        #expect(mark.squiggle == nil)
        #expect(mark.isUnnecessary && !mark.isDeprecated)
        var warning = hint
        warning.severity = .warning
        warning.tags = [.deprecated]
        let struck = CodeMark(warning, in: lines)
        #expect(struck.squiggle == nil)
        #expect(struck.isDeprecated && !struck.isUnnecessary)
        warning.severity = .information
        #expect(CodeMark(warning, in: lines).squiggle == nil)
        warning.severity = .error
        let error = CodeMark(warning, in: lines)
        #expect(error.squiggle == Theme.Color.statusError.nsColor)
        #expect(error.isDeprecated)
        warning.tags = []
        warning.severity = .warning
        #expect(CodeMark(warning, in: lines).squiggle == Theme.Color.statusWaiting.nsColor)
    }

    @Test("The tooltip lists the messages of every mark on the character, one a line")
    func toolTip() {
        let marks = [
            mark(0, 10, deprecated: true, "'oldHelper' is deprecated."),
            mark(4, 2, "Undefined function."),
            mark(20, 3, unnecessary: true, "Symbol '$x' is declared but not used."),
        ]
        #expect(CodeMark.toolTip(at: 4, in: marks) == "'oldHelper' is deprecated.\nUndefined function.")
        #expect(CodeMark.toolTip(at: 9, in: marks) == "'oldHelper' is deprecated.")
        #expect(CodeMark.toolTip(at: 22, in: marks) == "Symbol '$x' is declared but not used.")
        #expect(CodeMark.toolTip(at: 10, in: marks) == nil)
        #expect(CodeMark.toolTip(at: nil, in: marks) == nil)
    }

    @Test("Unused code is drawn faded; the ⌘-hover link over it gives the fade back as it goes")
    func fadedUnderLink() {
        let view = view("use Foo\\Unused;\n$x = 1;\n")
        view.marks = [mark(0, 15, unnecessary: true)]
        let faint = Theme.Color.textFaint.nsColor
        #expect(renderedColor(at: 4, in: view) == faint)
        #expect(renderedColor(at: 16, in: view) == nil)
        view.definitionLink = NSRange(location: 4, length: 10)
        #expect(renderedColor(at: 4, in: view) == Theme.Color.codeLink.nsColor)
        #expect(renderedColor(at: 0, in: view) == faint)
        view.definitionLink = nil
        #expect(renderedColor(at: 4, in: view) == faint)
        view.marks = []
        #expect(renderedColor(at: 4, in: view) == nil)
    }

    @Test("Deprecated code is struck through in its own colour")
    func struck() throws {
        // Spaces have no glyphs: whatever is drawn across them is the line. The caret's line, the
        // first, has a band of its own.
        let view = view("x\na      b\n")
        let window = NSWindow(contentRect: view.frame, styleMask: [], backing: .buffered, defer: false)
        window.contentView = view
        let spaces = NSRange(location: 3, length: 6)
        let box = try #require(view.rects(for: spaces).first)
        let line = NSPoint(x: box.midX, y: box.minY + CodeTextView.strikeOffset)
        #expect(try isDrawn(Theme.Color.surfaceTerminal, at: line, in: view))
        view.marks = [mark(spaces.location, spaces.length, deprecated: true)]
        #expect(try isDrawn(Theme.Color.textTerminal, at: line, in: view))
        view.marks = [mark(spaces.location, spaces.length, unnecessary: true, deprecated: true)]
        #expect(try isDrawn(Theme.Color.textFaint, at: line, in: view))
    }
}
