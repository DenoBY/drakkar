import Foundation
import SwiftTreeSitter

/// Colours code by parsing it with the tree-sitter grammar of a ``SyntaxLanguage``, or line by line
/// for a language without one.
///
/// Embedded languages — code in Markdown fences, `<script>` in HTML, HTML around PHP — are parsed
/// with their own grammars and coloured over the host.
package enum SyntaxHighlighter {
    /// Texts longer than this (UTF-16 units) stay plain: they are generated or minified, not read.
    package static let maximumLength = 2_000_000

    /// Returns the coloured spans of `text` in order; plain text between them has no token.
    package static func tokens(in text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        let string = text as NSString
        guard string.length <= maximumLength else { return [] }
        let source = SourceText(string)
        var canvas = RoleCanvas(window: 0..<source.length)
        if case .lines(let painter) = language.colouring {
            SyntaxLayer.paintLines(painter, in: 0..<source.length, source: source, canvas: &canvas)
            return canvas.tokens()
        }
        let parser = Parser()
        guard let tree = SyntaxLayer.parse(source, language: language, ranges: nil, parser: parser) else { return [] }
        SyntaxLayer.paint(tree, language: language, source: source, canvas: &canvas, depth: 0)
        return canvas.tokens()
    }
}

/// A text as tree-sitter reads it: UTF-16 units, offsets in bytes twice the unit index.
struct SourceText {
    let string: NSString
    let units: [UInt16]

    init(_ string: NSString) {
        self.string = string
        var units = [UInt16](repeating: 0, count: string.length)
        units.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress {
                string.getCharacters(base, range: NSRange(location: 0, length: buffer.count))
            }
        }
        self.units = units
    }

    var length: Int { units.count }

    /// Feeds the parser chunks of the text from a byte offset.
    func read(byteOffset: Int) -> Data? {
        let start = byteOffset / 2
        guard start < units.count else { return nil }
        let end = min(units.count, start + 32_768)
        return units[start..<end].withUnsafeBytes { Data($0) }
    }

    func text(in range: NSRange) -> String? {
        guard range.location >= 0, NSMaxRange(range) <= units.count else { return nil }
        return string.substring(with: range)
    }

    /// The offset where the line holding `offset` starts.
    func lineStart(at offset: Int) -> Int {
        var start = min(offset, units.count)
        while start > 0, units[start - 1] != 0x0A { start -= 1 }
        return start
    }

    /// The offset after the line break that ends the line holding `offset`, or the end of the text.
    func lineEnd(at offset: Int) -> Int {
        var end = max(0, offset)
        while end < units.count, units[end] != 0x0A { end += 1 }
        return min(units.count, end + 1)
    }

    /// The tree-sitter position of a unit offset: zero-based row and the column in bytes.
    ///
    /// Counts from `anchor`, a known position at or before `offset`, so that a position near a node
    /// whose point the tree knows costs a short scan, not one from the start of the text.
    func point(at offset: Int, after anchor: (offset: Int, point: Point) = (0, .zero)) -> Point {
        let end = min(offset, units.count)
        let (rows, lineStart) = units.withUnsafeBufferPointer { buffer in
            var rows = 0
            var lineStart: Int?
            for index in anchor.offset..<max(anchor.offset, end) where buffer[index] == 0x0A {
                rows += 1
                lineStart = index + 1
            }
            return (rows, lineStart)
        }
        guard let lineStart else {
            return Point(row: Int(anchor.point.row), column: Int(anchor.point.column) + (end - anchor.offset) * 2)
        }
        return Point(row: Int(anchor.point.row) + rows, column: (end - lineStart) * 2)
    }

    /// The length of the common prefix of two strings and of their common suffix after it, read a
    /// chunk at a time: a keystroke in a long text costs no copy of it.
    static func commonEnds(_ old: NSString, _ new: NSString) -> (prefix: Int, suffix: Int) {
        let limit = min(old.length, new.length)
        let chunk = 1_024
        var left = [UInt16](repeating: 0, count: chunk)
        var right = [UInt16](repeating: 0, count: chunk)
        // How many units match from the start of the chunks (from their end with `fromEnd`); `nil`
        // when all `count` do.
        func matching(_ count: Int, _ oldStart: Int, _ newStart: Int, fromEnd: Bool) -> Int? {
            old.getCharacters(&left, range: NSRange(location: oldStart, length: count))
            new.getCharacters(&right, range: NSRange(location: newStart, length: count))
            if memcmp(left, right, count * 2) == 0 { return nil }
            var same = 0
            while same < count {
                let index = fromEnd ? count - 1 - same : same
                if left[index] != right[index] { break }
                same += 1
            }
            return same
        }
        var prefix = 0
        while prefix < limit {
            let count = min(chunk, limit - prefix)
            if let index = matching(count, prefix, prefix, fromEnd: false) {
                prefix += index
                break
            }
            prefix += count
        }
        var suffix = 0
        while suffix < limit - prefix {
            let count = min(chunk, limit - prefix - suffix)
            let oldStart = old.length - suffix - count
            let newStart = new.length - suffix - count
            if let index = matching(count, oldStart, newStart, fromEnd: true) {
                suffix += index
                break
            }
            suffix += count
        }
        return (prefix, suffix)
    }

    /// The length of the common prefix of two texts and of their common suffix after it.
    static func commonEnds(_ old: SourceText, _ new: SourceText) -> (prefix: Int, suffix: Int) {
        let limit = min(old.length, new.length)
        return old.units.withUnsafeBufferPointer { lhs in
            new.units.withUnsafeBufferPointer { rhs in
                guard let left = lhs.baseAddress, let right = rhs.baseAddress else { return (0, 0) }
                // Whole chunks by memcmp first: a keystroke leaves all but a few units equal.
                let chunk = 1_024
                var prefix = 0
                while prefix + chunk <= limit, memcmp(left + prefix, right + prefix, chunk * 2) == 0 { prefix += chunk }
                while prefix < limit, lhs[prefix] == rhs[prefix] { prefix += 1 }
                var suffix = 0
                let room = limit - prefix
                while suffix + chunk <= room,
                    memcmp(left + lhs.count - suffix - chunk, right + rhs.count - suffix - chunk, chunk * 2) == 0
                {
                    suffix += chunk
                }
                while suffix < room, lhs[lhs.count - 1 - suffix] == rhs[rhs.count - 1 - suffix] { suffix += 1 }
                return (prefix, suffix)
            }
        }
    }
}

/// Roles and styles of each UTF-16 unit of a window of the text, painted capture by capture.
///
/// A paint replaces the role of the units under it, and their style too, except inside a role that
/// passes its style on (``SyntaxRole/stylesInside``): a tag in a doc comment takes its own colour and
/// keeps the comment's italic.
struct RoleCanvas {
    let window: Range<Int>
    /// 0 is plain, otherwise the index of the role in `SyntaxRole.allCases` plus one.
    private var units: [UInt8]
    /// The whole style of each unit.
    private var styles: [UInt8]
    /// The part of each unit's style passed on by the roles it lies inside.
    private var inherited: [UInt8]

    init(window: Range<Int>) {
        self.window = window
        units = [UInt8](repeating: 0, count: window.count)
        styles = units
        inherited = units
    }

    /// Paints `range` in `role` and its own style.
    mutating func paint(_ range: Range<Int>, _ role: SyntaxRole?) {
        paint(range, role, style: role?.style ?? [])
    }

    /// Paints `range` in `role` and `style`; a `nil` role makes it plain, without style.
    mutating func paint(_ range: Range<Int>, _ role: SyntaxRole?, style: SyntaxStyle) {
        let lower = max(range.lowerBound, window.lowerBound)
        let upper = min(range.upperBound, window.upperBound)
        guard lower < upper else { return }
        let code = role.map { RoleCanvas.code(of: $0) } ?? 0
        for index in (lower - window.lowerBound)..<(upper - window.lowerBound) {
            guard code != 0 else {
                (units[index], styles[index], inherited[index]) = (0, 0, 0)
                continue
            }
            var passed = inherited[index]
            if Self.stylesInside[Int(units[index])] { passed |= styles[index] }
            units[index] = code
            styles[index] = style.rawValue | passed
            inherited[index] = passed
        }
    }

    /// Runs of one role in one style, in order; plain runs give no token.
    func tokens() -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        var start = 0
        while start < units.count {
            let code = units[start]
            let style = styles[start]
            var end = start + 1
            while end < units.count, units[end] == code, styles[end] == style { end += 1 }
            if code != 0 {
                let range = (start + window.lowerBound)..<(end + window.lowerBound)
                tokens.append(
                    SyntaxToken(
                        range: range,
                        role: Self.roles[Int(code) - 1],
                        style: SyntaxStyle(rawValue: style)
                    )
                )
            }
            start = end
        }
        return tokens
    }

    private static let roles = SyntaxRole.allCases
    /// By code: whether the role passes its style on to what lies inside it; plain does not.
    private static let stylesInside = [false] + roles.map(\.stylesInside)

    private static func code(of role: SyntaxRole) -> UInt8 {
        UInt8(roles.firstIndex(of: role) ?? 0) + 1
    }
}

/// Parsing and colouring of one language over the text or over the ranges another language left to it.
enum SyntaxLayer {
    /// How deep embedded languages nest: HTML in PHP, then JavaScript in that HTML, and one more.
    static let maximumDepth = 3

    /// Parses `source` with `language`; `ranges` limit it to the parts an injection gave it.
    static func parse(_ source: SourceText, language: SyntaxLanguage, ranges: [TSRange]?, parser: Parser)
        -> MutableTree?
    {
        guard let grammar = language.grammar, (try? parser.setLanguage(grammar.language)) != nil else { return nil }
        // A parser that never had ranges reads the whole text; only injections hand some in.
        if let ranges { parser.includedRanges = ranges }
        return parser.parse(tree: nil as Tree?) { offset, _ in source.read(byteOffset: offset) }
    }

    /// Paints the captures of `tree` that touch the canvas window, then the languages it embeds over
    /// them: what an embedded language leaves plain keeps the colour of the host, as a heading keeps
    /// its colour around a code span.
    static func paint(
        _ tree: MutableTree,
        language: SyntaxLanguage,
        source: SourceText,
        canvas: inout RoleCanvas,
        depth: Int
    ) {
        guard let queries = language.grammar?.queries, let root = tree.rootNode else { return }
        paintHighlights(queries, root: root, tree: tree, source: source, canvas: &canvas)
        guard depth < maximumDepth else { return }
        let parser = Parser()
        for injection in injections(queries, root: root, tree: tree, source: source, window: canvas.window) {
            if case .lines(let painter) = injection.language.colouring {
                for range in injection.ranges {
                    let units = Int(range.bytes.lowerBound / 2)..<Int(range.bytes.upperBound / 2)
                    paintLines(painter, in: units, source: source, canvas: &canvas)
                }
                continue
            }
            guard let child = parse(source, language: injection.language, ranges: injection.ranges, parser: parser)
            else { continue }
            paint(child, language: injection.language, source: source, canvas: &canvas, depth: depth + 1)
        }
    }

    /// Returns `window` grown to the whole embedded code it touches.
    ///
    /// An edit inside a fence can recolour the rest of the fence, which the host's tree does not see
    /// change. A combined injection grows it to the whole text.
    static func expand(_ window: Range<Int>, tree: MutableTree, language: SyntaxLanguage, source: SourceText)
        -> Range<Int>
    {
        guard let queries = language.grammar?.queries, queries.injections != nil, let root = tree.rootNode else {
            return window
        }
        if queries.combinesInjections { return 0..<source.length }
        var lower = window.lowerBound
        var upper = window.upperBound
        for injection in injections(queries, root: root, tree: tree, source: source, window: window) {
            for range in injection.ranges {
                lower = min(lower, Int(range.bytes.lowerBound / 2))
                upper = max(upper, Int(range.bytes.upperBound / 2))
            }
        }
        return lower..<upper
    }

    /// Paints the lines of `range` that touch the canvas window, each whole, with `painter`.
    static func paintLines(_ painter: LinePainter, in range: Range<Int>, source: SourceText, canvas: inout RoleCanvas) {
        let upper = min(range.upperBound, canvas.window.upperBound)
        var start = max(range.lowerBound, source.lineStart(at: max(range.lowerBound, canvas.window.lowerBound)))
        while start < upper {
            var end = start
            while end < range.upperBound, source.units[end] != 0x0A { end += 1 }
            painter(source.units[start..<end], &canvas)
            start = end + 1
        }
    }

    private static func paintHighlights(
        _ queries: GrammarQueries,
        root: Node,
        tree: MutableTree,
        source: SourceText,
        canvas: inout RoleCanvas
    ) {
        let cursor = queries.highlights.execute(node: root, in: tree)
        cursor.setRange(NSRange(location: canvas.window.lowerBound, length: canvas.window.count))
        let context = Predicate.Context(textProvider: { range, _ in source.text(in: range) })
        var paints: [Paint] = []
        while let match = cursor.next() {
            guard match.predicates.isEmpty || match.allowed(in: context) else { continue }
            for capture in match.captures where capture.index < queries.paints.count {
                guard let paint = queries.paints[capture.index] else { continue }
                let range = capture.node.range
                paints.append(
                    Paint(range: range.location..<NSMaxRange(range), paint: paint, pattern: match.patternIndex)
                )
            }
        }
        // Inner nodes over outer ones; of captures of one node the first pattern wins, as in
        // tree-sitter's own highlighter.
        paints.sort { lhs, rhs in
            if lhs.range.count != rhs.range.count { return lhs.range.count > rhs.range.count }
            if lhs.range.lowerBound != rhs.range.lowerBound { return lhs.range.lowerBound < rhs.range.lowerBound }
            return lhs.pattern > rhs.pattern
        }
        for (index, paint) in paints.enumerated() {
            // Only the winner of one node paints: a loser under it would pass on its style as an outer node.
            if index + 1 < paints.count, paints[index + 1].range == paint.range { continue }
            canvas.paint(paint.range, paint.paint.role, style: paint.paint.style)
        }
    }

    /// One capture to paint.
    private struct Paint {
        let range: Range<Int>
        let paint: CapturePaint
        let pattern: Int
    }

    /// Code of another language inside this one, with the ranges it covers.
    struct Injection {
        let language: SyntaxLanguage
        let ranges: [TSRange]
    }

    /// Returns the injections that touch `window`.
    ///
    /// A combined injection — all PHP `text` as one HTML document — is collected over the whole tree,
    /// so that its parse sees the same document whatever the window.
    static func injections(
        _ queries: GrammarQueries,
        root: Node,
        tree: MutableTree,
        source: SourceText,
        window: Range<Int>
    ) -> [Injection] {
        guard let query = queries.injections else { return [] }
        let cursor = query.execute(node: root, in: tree)
        // Without a combined pattern only matches in the window count: a long Markdown file has one
        // per paragraph.
        if !queries.combinesInjections {
            cursor.setRange(NSRange(location: window.lowerBound, length: window.count))
        }
        let context = Predicate.Context(textProvider: { range, _ in source.text(in: range) })
        var single: [Injection] = []
        var combined: [String: (language: SyntaxLanguage, ranges: [TSRange])] = [:]
        var combinedOrder: [String] = []
        while let match = cursor.next() {
            guard match.predicates.isEmpty || match.allowed(in: context) else { continue }
            let named = match.captures(named: "injection.language").first.flatMap { source.text(in: $0.node.range) }
            guard let name = match.metadata["injection.language"] ?? named,
                let language = SyntaxLanguage.forInjection(name.trimmingCharacters(in: .whitespaces))
            else { continue }
            let includeChildren = match.metadata["injection.include-children"] != nil
            let ranges = match.captures(named: "injection.content").flatMap { capture in
                contentRanges(capture.node, includeChildren: includeChildren)
            }
            guard !ranges.isEmpty else { continue }
            if match.metadata["injection.combined"] != nil {
                let key = "\(match.patternIndex):\(language.name)"
                if combined[key] == nil {
                    combined[key] = (language, [])
                    combinedOrder.append(key)
                }
                combined[key]?.ranges.append(contentsOf: ranges)
            } else {
                let touches = ranges.contains { range in
                    Int(range.bytes.lowerBound / 2) < window.upperBound
                        && Int(range.bytes.upperBound / 2) > window.lowerBound
                }
                if touches { single.append(Injection(language: language, ranges: ranges)) }
            }
        }
        let joined = combinedOrder.compactMap { key in
            combined[key].map {
                Injection(language: $0.language, ranges: $0.ranges.sorted { $0.bytes.lowerBound < $1.bytes.lowerBound })
            }
        }
        return joined + single
    }

    /// Returns the text of `node` without its named children, unless the injection takes them too.
    ///
    /// Named children belong to the host language: the `> ` of a fence in a quote. Anonymous children
    /// stay: the Markdown grammar splits fence content into punctuation tokens.
    private static func contentRanges(_ node: Node, includeChildren: Bool) -> [TSRange] {
        guard !includeChildren, node.namedChildCount > 0 else { return [node.tsRange] }
        var ranges: [TSRange] = []
        var start = (byte: node.byteRange.lowerBound, point: node.pointRange.lowerBound)
        for index in 0..<node.namedChildCount {
            guard let child = node.namedChild(at: index) else { continue }
            if child.byteRange.lowerBound > start.byte {
                ranges.append(
                    TSRange(
                        points: start.point..<child.pointRange.lowerBound,
                        bytes: start.byte..<child.byteRange.lowerBound
                    )
                )
            }
            start = (child.byteRange.upperBound, child.pointRange.upperBound)
        }
        if node.byteRange.upperBound > start.byte {
            ranges.append(
                TSRange(points: start.point..<node.pointRange.upperBound, bytes: start.byte..<node.byteRange.upperBound)
            )
        }
        return ranges
    }
}
