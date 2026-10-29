import Foundation
import SwiftTreeSitter

/// Colours one changing text, an editor's buffer: each update re-parses only what the edit touched
/// and recolours only where the syntax changed.
///
/// Not thread-safe: one owner calls it from one place.
package final class IncrementalHighlighter {
    package let language: SyntaxLanguage
    /// The coloured spans of the last text, in order.
    package private(set) var tokens: [SyntaxToken] = []
    private let parser = Parser()
    private var tree: MutableTree?
    private var source: SourceText?
    private let injections = InjectionCache()
    /// Whether the text has a combined injection, the HTML around PHP: then every edit repaints it all.
    private var hasCombined = true

    package init(language: SyntaxLanguage) {
        self.language = language
    }

    /// Brings the colours up to date with `text`.
    ///
    /// - Returns: The UTF-16 range of `text` whose colours may have changed; empty when none did.
    @discardableResult
    package func update(_ text: String) -> Range<Int> {
        let string = text as NSString
        guard string.length <= SyntaxHighlighter.maximumLength else {
            tree = nil
            source = nil
            tokens = []
            return 0..<string.length
        }
        let new = SourceText(string)
        guard let old = source else { return parseAll(new) }
        if case .lines(let painter) = language.colouring {
            guard let edit = Self.edit(from: old, to: new, tree: nil) else { return new.length..<new.length }
            // Each line colours on its own: only the lines the edit touched change.
            let window = new.lineStart(at: edit.start)..<new.lineEnd(at: edit.newEnd)
            var canvas = RoleCanvas(window: window)
            SyntaxLayer.paintLines(painter, in: 0..<new.length, source: new, canvas: &canvas)
            SyntaxLayer.paintTodos(source: new, canvas: &canvas)
            tokens = Self.splice(canvas.tokens(), into: tokens, edit: edit, window: window)
            source = new
            return window
        }
        guard let tree else { return parseAll(new) }
        guard let edit = Self.edit(from: old, to: new, tree: tree) else { return new.length..<new.length }
        tree.edit(edit.input)
        guard let newTree = parser.parse(tree: tree, readBlock: { offset, _ in new.read(byteOffset: offset) }) else {
            return parseAll(new)
        }
        var lower = max(0, edit.start - 1)
        var upper = min(new.length, edit.newEnd + 1)
        for range in newTree.changedRanges(from: tree) {
            lower = min(lower, Int(range.bytes.lowerBound / 2))
            upper = max(upper, Int(range.bytes.upperBound / 2))
        }
        // Whole lines: the changed ranges stop at the last token that changed, while a node that changed
        // around it — a paragraph turned heading — also takes the line break after it.
        let lines = new.lineStart(at: lower)..<new.lineEnd(at: min(upper, new.length))
        let (window, combined) = SyntaxLayer.expand(
            lines,
            tree: newTree,
            language: language,
            source: new,
            combinedBefore: hasCombined
        )
        hasCombined = !combined.isEmpty
        var canvas = RoleCanvas(window: window)
        // A combined injection repaints the whole text: embedded code the edit left alone keeps its colours.
        SyntaxLayer.paint(
            newTree,
            language: language,
            source: new,
            canvas: &canvas,
            depth: 0,
            cache: combined.isEmpty ? nil : injections,
            combined: combined
        )
        if !combined.isEmpty { injections.sweep() }
        tokens = Self.splice(canvas.tokens(), into: tokens, edit: edit, window: window)
        self.tree = newTree
        source = new
        return window
    }

    private func parseAll(_ new: SourceText) -> Range<Int> {
        source = new
        hasCombined = true
        tree = SyntaxLayer.parse(new, language: language, ranges: nil, parser: parser)
        tokens = []
        var canvas = RoleCanvas(window: 0..<new.length)
        if case .lines(let painter) = language.colouring {
            SyntaxLayer.paintLines(painter, in: 0..<new.length, source: new, canvas: &canvas)
            SyntaxLayer.paintTodos(source: new, canvas: &canvas)
            tokens = canvas.tokens()
        } else if let tree {
            SyntaxLayer.paint(tree, language: language, source: new, canvas: &canvas, depth: 0, cache: injections)
            injections.sweep()
            tokens = canvas.tokens()
        }
        return 0..<new.length
    }

    /// One edit that turns `old` into `new`: what lies between their common prefix and suffix.
    struct Edit {
        let start: Int
        let oldEnd: Int
        let newEnd: Int
        let input: InputEdit

        var delta: Int { newEnd - oldEnd }
    }

    /// The edit between two texts; `nil` when they are the same.
    ///
    /// - Parameters:
    ///   - old: The text `tree` was parsed from.
    ///   - new: The text now.
    ///   - tree: The tree of `old`, whose nodes know their positions; `nil` counts them from the start.
    /// - Returns: The span between the texts' common prefix and suffix.
    static func edit(from old: SourceText, to new: SourceText, tree: MutableTree?) -> Edit? {
        let (prefix, suffix) = SourceText.commonEnds(old, new)
        if prefix == old.length, old.length == new.length { return nil }
        let oldEnd = old.length - suffix
        let newEnd = new.length - suffix
        var anchor = (offset: 0, point: Point.zero)
        let byte = UInt32(prefix * 2)
        if let node = tree?.rootNode?.descendant(in: byte..<byte), node.byteRange.lowerBound <= byte {
            anchor = (Int(node.byteRange.lowerBound / 2), node.pointRange.lowerBound)
        }
        let startPoint = old.point(at: prefix, after: anchor)
        let input = InputEdit(
            startByte: prefix * 2,
            oldEndByte: oldEnd * 2,
            newEndByte: newEnd * 2,
            startPoint: startPoint,
            oldEndPoint: old.point(at: oldEnd, after: (prefix, startPoint)),
            newEndPoint: new.point(at: newEnd, after: (prefix, startPoint))
        )
        return Edit(start: prefix, oldEnd: oldEnd, newEnd: newEnd, input: input)
    }

    /// The old tokens moved by `edit`, cut out of `window`, with the window's new tokens in their place.
    static func splice(_ painted: [SyntaxToken], into old: [SyntaxToken], edit: Edit, window: Range<Int>)
        -> [SyntaxToken]
    {
        func moved(_ offset: Int) -> Int {
            offset <= edit.start ? offset : offset >= edit.oldEnd ? offset + edit.delta : edit.newEnd
        }
        // In order without sorting: old tokens before the window, the window's, old tokens after it.
        var before: [SyntaxToken] = []
        var after: [SyntaxToken] = []
        before.reserveCapacity(old.count)
        for token in old {
            let range = moved(token.range.lowerBound)..<moved(token.range.upperBound)
            if range.lowerBound < window.lowerBound {
                before.append(
                    SyntaxToken(
                        range: range.lowerBound..<min(range.upperBound, window.lowerBound),
                        role: token.role,
                        style: token.style
                    )
                )
            }
            if range.upperBound > window.upperBound {
                after.append(
                    SyntaxToken(
                        range: max(range.lowerBound, window.upperBound)..<range.upperBound,
                        role: token.role,
                        style: token.style
                    )
                )
            }
        }
        var merged: [SyntaxToken] = []
        merged.reserveCapacity(before.count + painted.count + after.count)
        for piece in [before, painted, after].joined() where !piece.range.isEmpty {
            if let last = merged.last, last.role == piece.role, last.style == piece.style,
                last.range.upperBound == piece.range.lowerBound
            {
                merged[merged.count - 1].range = last.range.lowerBound..<piece.range.upperBound
            } else {
                merged.append(piece)
            }
        }
        return merged
    }
}
