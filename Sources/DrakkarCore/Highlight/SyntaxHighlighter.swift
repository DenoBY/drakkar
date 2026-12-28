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
            SyntaxLayer.paintTodos(source: source, canvas: &canvas)
            return canvas.tokens()
        }
        let parser = Parser()
        guard let tree = SyntaxLayer.parse(source, language: language, ranges: nil, parser: parser) else { return [] }
        SyntaxLayer.paint(tree, language: language, source: source, canvas: &canvas, depth: 0)
        return canvas.tokens()
    }

    /// Returns the coloured spans of a piece cut out of a file, such as one line of it.
    ///
    /// PHP is code only after its opening tag, and a line from the middle of a file has none: it
    /// is parsed behind one.
    package static func tokens(inFragment text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        guard language == .php else { return tokens(in: text, language: language) }
        let opening = "<?php "
        let shift = (opening as NSString).length
        return tokens(in: opening + text, language: language).compactMap { token in
            guard token.range.upperBound > shift else { return nil }
            var token = token
            token.range = max(token.range.lowerBound, shift) - shift..<token.range.upperBound - shift
            return token
        }
    }

    /// Returns the coloured spans of lines that may be cut from a PHP template: unlike
    /// ``tokens(inFragment:language:)``, HTML around the code stays HTML.
    package static func tokens(inExcerpt text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        language == .php && startsInsidePHPTags(text)
            ? tokens(inFragment: text, language: language) : tokens(in: text, language: language)
    }

    private static func startsInsidePHPTags(_ text: String) -> Bool {
        if let firstPHPTag = text.firstMatch(of: /<\?(?!xml)|\?>/) {
            return firstPHPTag.output == "?>"
        }
        let lineOpeningWithHTML = /(?m)^[ \t]*<[A-Za-z\/!]/
        return text.firstMatch(of: lineOpeningWithHTML) == nil
    }

    /// Returns the coloured spans of each line of `lines` from line `first` (one-based) on, each
    /// counted from its line's start.
    ///
    /// The lines above `first` are parsed with them, so a comment or string opened above is still one.
    package static func tokens(ofLines lines: ArraySlice<String>, from first: Int, language: SyntaxLanguage)
        -> [[SyntaxToken]]
    {
        let tokens = tokens(in: lines.joined(separator: "\n"), language: language)
        var result: [[SyntaxToken]] = []
        var offset = 0
        var next = 0
        for (number, line) in zip(1..., lines) {
            let end = offset + (line as NSString).length
            if number >= first {
                while next < tokens.count, tokens[next].range.upperBound <= offset { next += 1 }
                var own: [SyntaxToken] = []
                var index = next
                while index < tokens.count, tokens[index].range.lowerBound < end {
                    var token = tokens[index]
                    let lower = max(token.range.lowerBound, offset) - offset
                    token.range = lower..<min(token.range.upperBound, end) - offset
                    if !token.range.isEmpty { own.append(token) }
                    index += 1
                }
                result.append(own)
            }
            offset = end + 1
        }
        return result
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

    /// The role painted at `offset` of the text, an offset in the window; `nil` when it is plain.
    func role(at offset: Int) -> SyntaxRole? {
        let code = units[offset - window.lowerBound]
        return code == 0 ? nil : Self.roles[Int(code) - 1]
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

extension SyntaxToken {
    /// The token `offset` units later in the text.
    func moved(by offset: Int) -> SyntaxToken {
        SyntaxToken(range: (range.lowerBound + offset)..<(range.upperBound + offset), role: role, style: style)
    }
}

/// The colours of embedded code by its language and text, for a highlighter whose edits repaint the
/// whole text: the doc comments of a PHP template parse once, not on every keystroke.
///
/// Holds only what paints no `@plain`: a token can say what an embedded language painted, not what
/// it took back to plain from the host. Not thread-safe, as its highlighter.
final class InjectionCache {
    private struct Key: Hashable {
        let language: String
        let text: String
    }

    private var entries: [Key: [SyntaxToken]] = [:]
    private var used: Set<Key> = []

    /// The tokens of `text` in `language`, offsets from its start; `make` paints them when none are kept.
    func tokens(_ language: SyntaxLanguage, text: String, make: () -> [SyntaxToken]) -> [SyntaxToken] {
        let key = Key(language: language.name, text: text)
        used.insert(key)
        if let kept = entries[key] { return kept }
        let made = make()
        entries[key] = made
        return made
    }

    /// Forgets what the paints since the last sweep did not use: code no longer in the text.
    func sweep() {
        entries = entries.filter { used.contains($0.key) }
        used.removeAll(keepingCapacity: true)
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
    ///
    /// At the top, TODO goes over the comments last. A `cache` keeps the colours of embedded code for a
    /// paint of the whole text; `combined` are the text's combined injections when
    /// ``expand(_:tree:language:source:combinedBefore:)`` found them, `nil` searches the tree.
    static func paint(
        _ tree: MutableTree,
        language: SyntaxLanguage,
        source: SourceText,
        canvas: inout RoleCanvas,
        depth: Int,
        cache: InjectionCache? = nil,
        combined: [Injection]? = nil
    ) {
        guard let queries = language.grammar?.queries, let root = tree.rootNode else { return }
        paintHighlights(queries, root: root, tree: tree, source: source, canvas: &canvas)
        defer { if depth == 0 { paintTodos(source: source, canvas: &canvas) } }
        guard depth < maximumDepth else { return }
        let parser = Parser()
        let window = canvas.window
        for injection in injections(queries, root: root, tree: tree, source: source, window: window, known: combined) {
            if case .lines(let painter) = injection.language.colouring {
                for range in injection.ranges {
                    let units = Int(range.bytes.lowerBound / 2)..<Int(range.bytes.upperBound / 2)
                    paintLines(painter, in: units, source: source, canvas: &canvas)
                }
                continue
            }
            if let cache, !injection.combined, injection.ranges.count == 1,
                injection.language.grammar?.queries?.paintsPlain == false
            {
                paintKept(injection, source: source, canvas: &canvas, depth: depth, cache: cache)
                continue
            }
            guard let child = parse(source, language: injection.language, ranges: injection.ranges, parser: parser)
            else { continue }
            paint(
                child,
                language: injection.language,
                source: source,
                canvas: &canvas,
                depth: depth + 1,
                cache: cache
            )
        }
    }

    /// Paints a single injection with the colours `cache` keeps for its text, painting them first if
    /// it has none.
    private static func paintKept(
        _ injection: Injection,
        source: SourceText,
        canvas: inout RoleCanvas,
        depth: Int,
        cache: InjectionCache
    ) {
        let bytes = injection.ranges[0].bytes
        let units = Int(bytes.lowerBound / 2)..<Int(bytes.upperBound / 2)
        guard let text = source.text(in: NSRange(location: units.lowerBound, length: units.count)) else { return }
        let tokens = cache.tokens(injection.language, text: text) {
            // On a canvas of its own: what the language painted, without the host's colours.
            var own = RoleCanvas(window: units)
            if let child = parse(source, language: injection.language, ranges: injection.ranges, parser: Parser()) {
                paint(child, language: injection.language, source: source, canvas: &own, depth: depth + 1)
            }
            return own.tokens().map { $0.moved(by: -units.lowerBound) }
        }
        for token in tokens {
            let moved = token.moved(by: units.lowerBound)
            canvas.paint(moved.range, moved.role, style: moved.style)
        }
    }

    /// Returns `window` grown to the whole embedded code it touches, and the text's combined injections.
    ///
    /// An edit inside a fence can recolour the rest of the fence, which the host's tree does not see
    /// change. A combined injection grows it to the whole text; a PHP file without HTML around its
    /// code has none and recolours only around the edit.
    ///
    /// `combinedBefore` tells whether the text before the edit had a combined injection. Without one
    /// only `window` is searched for a new one: the nodes outside it are the ones the edit left alone,
    /// and a search of the whole tree costs more than the rest of a keystroke.
    static func expand(
        _ window: Range<Int>,
        tree: MutableTree,
        language: SyntaxLanguage,
        source: SourceText,
        combinedBefore: Bool = true
    ) -> (window: Range<Int>, combined: [Injection]) {
        guard let queries = language.grammar?.queries, let root = tree.rootNode else { return (window, []) }
        let scope = combinedBefore ? nil : window
        let combined = combinedInjections(queries, root: root, tree: tree, source: source, in: scope)
        if !combined.isEmpty { return (0..<source.length, combined) }
        var lower = window.lowerBound
        var upper = window.upperBound
        for injection in injections(queries, root: root, tree: tree, source: source, window: window, known: []) {
            for range in injection.ranges {
                lower = min(lower, Int(range.bytes.lowerBound / 2))
                upper = max(upper, Int(range.bytes.upperBound / 2))
            }
        }
        return (lower..<upper, [])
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

    /// Paints `TODO` and `FIXME` in the comments of the canvas window, in any case, from the word to the
    /// end of its line or of the comment.
    ///
    /// Over what the grammars painted, not by a grammar of its own: any language's comments, docstrings
    /// and doc comments take it, and a text without the words costs one pass over the window.
    static func paintTodos(source: SourceText, canvas: inout RoleCanvas) {
        let units = source.units
        let upper = canvas.window.upperBound
        var index = canvas.window.lowerBound
        while index < upper {
            let length = todoLength(units, at: index, upper: upper)
            guard length > 0, let role = canvas.role(at: index), role == .comment || role == .docComment else {
                index += max(1, length)
                continue
            }
            var end = index + length
            while end < upper, units[end] != 0x0A, let next = canvas.role(at: end), commentRoles.contains(next) {
                end += 1
            }
            canvas.paint(index..<end, .todo)
            index = end
        }
    }

    /// Roles a TODO runs on through to the end of its line: the comment and what a doc comment holds.
    private static let commentRoles: Set<SyntaxRole> = [
        .comment, .docComment, .docTag, .docTagValue, .docMarkup, .docTemplate,
    ]

    /// The length of the word `TODO` or `FIXME` in any case at `index`, a whole word; 0 when none starts there.
    private static func todoLength(_ units: [UInt16], at index: Int, upper: Int) -> Int {
        func isWord(_ unit: UInt16) -> Bool {
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: true
            default: false
            }
        }
        func asciiLowercased(_ unit: UInt16) -> UInt16 { (0x41...0x5A).contains(unit) ? unit | 0x20 : unit }
        let first = asciiLowercased(units[index])
        guard first == 0x74 || first == 0x66, index == 0 || !isWord(units[index - 1]) else { return 0 }
        for word in todoWords where word.first == first && index + word.count <= upper {
            let matches = word.indices.allSatisfy { asciiLowercased(units[index + $0]) == word[$0] }
            if matches, index + word.count == units.count || !isWord(units[index + word.count]) { return word.count }
        }
        return 0
    }

    /// `todo` and `fixme` in lower-case units.
    private static let todoWords: [[UInt16]] = ["todo", "fixme"].map { Array($0.utf16) }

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
        /// All the matches of a combined pattern, parsed as one document.
        let combined: Bool
    }

    /// One match of an injection query: its pattern, the language it names and the ranges of its content.
    private struct InjectionMatch {
        let pattern: Int
        let language: SyntaxLanguage
        let ranges: [TSRange]
    }

    /// Returns the injections that touch `window`.
    ///
    /// A combined injection — all PHP `text` as one HTML document — is collected over the whole tree,
    /// so that its parse sees the same document whatever the window; the others only in the window:
    /// a long Markdown file has one per paragraph, a PHP file one per doc comment.
    /// `known` are the text's combined injections when the caller has them; `nil` searches the tree.
    static func injections(
        _ queries: GrammarQueries,
        root: Node,
        tree: MutableTree,
        source: SourceText,
        window: Range<Int>,
        known: [Injection]? = nil
    ) -> [Injection] {
        let joined = known ?? combinedInjections(queries, root: root, tree: tree, source: source, in: nil)
        guard let query = queries.injections else { return joined }
        var single: [Injection] = []
        for found in matches(query, root: root, tree: tree, source: source, window: window) {
            let touches = found.ranges.contains { range in
                Int(range.bytes.lowerBound / 2) < window.upperBound
                    && Int(range.bytes.upperBound / 2) > window.lowerBound
            }
            if touches { single.append(Injection(language: found.language, ranges: found.ranges, combined: false)) }
        }
        return joined + single
    }

    /// The combined injections in `window`, or in the whole tree without one: each pattern's matches
    /// of one language as one injection.
    static func combinedInjections(
        _ queries: GrammarQueries,
        root: Node,
        tree: MutableTree,
        source: SourceText,
        in window: Range<Int>?
    ) -> [Injection] {
        guard let query = queries.combinedInjections else { return [] }
        var combined: [String: (language: SyntaxLanguage, ranges: [TSRange])] = [:]
        var order: [String] = []
        for found in matches(query, root: root, tree: tree, source: source, window: window) {
            let key = "\(found.pattern):\(found.language.name)"
            if combined[key] == nil {
                combined[key] = (found.language, [])
                order.append(key)
            }
            combined[key]?.ranges.append(contentsOf: found.ranges)
        }
        return order.compactMap { key in
            combined[key].map {
                Injection(
                    language: $0.language,
                    ranges: $0.ranges.sorted { $0.bytes.lowerBound < $1.bytes.lowerBound },
                    combined: true
                )
            }
        }
    }

    /// The matches of an injection query in `window`, or in the whole tree without one, with the
    /// language each names and the ranges of its content.
    private static func matches(
        _ query: Query,
        root: Node,
        tree: MutableTree,
        source: SourceText,
        window: Range<Int>?
    ) -> [InjectionMatch] {
        let cursor = query.execute(node: root, in: tree)
        if let window { cursor.setRange(NSRange(location: window.lowerBound, length: window.count)) }
        let context = Predicate.Context(textProvider: { range, _ in source.text(in: range) })
        var found: [InjectionMatch] = []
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
            found.append(InjectionMatch(pattern: match.patternIndex, language: language, ranges: ranges))
        }
        return found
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
