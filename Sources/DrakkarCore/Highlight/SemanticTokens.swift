import Foundation

/// The names a language server gives the numbers in its semantic tokens.
package struct SemanticTokensLegend: Sendable, Hashable {
    package var tokenTypes: [String]
    package var tokenModifiers: [String]

    package init(tokenTypes: [String], tokenModifiers: [String]) {
        self.tokenTypes = tokenTypes
        self.tokenModifiers = tokenModifiers
    }
}

/// Colours from a language server's semantic tokens, laid over tree-sitter's.
///
/// The server knows what a name means — a function's declaration, a library type — where the
/// grammar sees only its shape. Only tokens with a ``SyntaxRole`` of their own count; the server has
/// no say over the rest, so tree-sitter's colours stay there.
package enum SemanticTokens {
    /// Decodes the `data` of a `textDocument/semanticTokens/full` result into coloured spans.
    ///
    /// - Parameters:
    ///   - data: Five numbers per token, positions relative to the token before.
    ///   - legend: The server's names for token types and modifiers.
    ///   - text: The text the server coloured.
    ///   - encoding: How the server counts characters in a line.
    /// - Returns: Spans in UTF-16 offsets of `text`, in order, only of tokens that have a role.
    package static func tokens(data: [Int], legend: SemanticTokensLegend, text: String, encoding: PositionEncoding)
        -> [SyntaxToken]
    {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lineStarts: [Int] = []
        var offset = 0
        for line in lines {
            lineStarts.append(offset)
            offset += line.utf16.count + 1
        }
        var tokens: [SyntaxToken] = []
        var line = 0
        var character = 0
        for index in stride(from: 0, to: data.count - 4, by: 5) {
            if data[index] > 0 {
                line += data[index]
                character = data[index + 1]
            } else {
                character += data[index + 1]
            }
            guard line < lines.count, legend.tokenTypes.indices.contains(data[index + 3]) else { continue }
            let modifiers = Set(
                legend.tokenModifiers.indices.filter { data[index + 4] & (1 << $0) != 0 }.map {
                    legend.tokenModifiers[$0]
                }
            )
            guard let role = role(type: legend.tokenTypes[data[index + 3]], modifiers: modifiers) else { continue }
            let start = encoding.column(ofCharacter: character, in: lines[line])
            let end = encoding.column(ofCharacter: character + data[index + 2], in: lines[line])
            guard end > start else { continue }
            tokens.append(SyntaxToken(range: (lineStarts[line] + start)..<(lineStarts[line] + end), role: role))
        }
        return tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The role of a semantic token; `nil` when the editor has none for it.
    ///
    /// A function counts only where it is declared, as in the grammars' colours; a library type is a
    /// built-in one, which the editor colours as a keyword.
    package static func role(type: String, modifiers: Set<String>) -> SyntaxRole? {
        switch type {
        case "function", "method":
            modifiers.contains("declaration") || modifiers.contains("definition") ? .function : nil
        case "keyword", "modifier":
            .keyword
        case "type", "class", "struct", "enum", "interface", "typeParameter":
            modifiers.contains("defaultLibrary") ? .keyword : nil
        case "selfParameter", "clsParameter", "selfKeyword", "selfTypeKeyword":
            .selfReference
        case "string", "regexp":
            .string
        case "number":
            .number
        case "comment":
            .comment
        default:
            nil
        }
    }

    /// Lays `semantic` over `syntax`: inside a semantic token its role replaces tree-sitter's.
    ///
    /// A magic name keeps its colour: to a server `__init__` is just a method.
    package static func overlay(_ semantic: [SyntaxToken], on syntax: [SyntaxToken]) -> [SyntaxToken] {
        guard !semantic.isEmpty else { return syntax }
        let magic = syntax.filter { $0.role == .magic }.map(\.range)
        var nextMagic = 0
        let laid = semantic.filter { token in
            while nextMagic < magic.count, magic[nextMagic].upperBound <= token.range.lowerBound { nextMagic += 1 }
            return nextMagic == magic.count || !magic[nextMagic].overlaps(token.range)
        }
        var pieces: [SyntaxToken] = []
        var next = 0
        for token in syntax {
            var rest = token.range
            while next < laid.count, laid[next].range.upperBound <= rest.lowerBound { next += 1 }
            var index = next
            while index < laid.count, laid[index].range.lowerBound < rest.upperBound, !rest.isEmpty {
                let cut = laid[index].range
                if cut.lowerBound > rest.lowerBound {
                    pieces.append(
                        SyntaxToken(range: rest.lowerBound..<cut.lowerBound, role: token.role, style: token.style)
                    )
                }
                rest = min(max(cut.upperBound, rest.lowerBound), rest.upperBound)..<rest.upperBound
                index += 1
            }
            if !rest.isEmpty { pieces.append(SyntaxToken(range: rest, role: token.role, style: token.style)) }
        }
        return (pieces + laid).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Moves tokens of `old` onto `new`: those before the change stay, those after it shift, those it
    /// touched or borders go until the server colours the new text — a letter typed after a name
    /// makes another name.
    package static func moved(_ tokens: [SyntaxToken], from old: String, to new: String) -> [SyntaxToken] {
        guard !tokens.isEmpty else { return tokens }
        let before = old as NSString
        let after = new as NSString
        let (prefix, suffix) = SourceText.commonEnds(before, after)
        if prefix == before.length, before.length == after.length { return tokens }
        let oldEnd = before.length - suffix
        let delta = after.length - before.length
        return tokens.compactMap { token in
            if token.range.upperBound < prefix { return token }
            guard token.range.lowerBound > oldEnd else { return nil }
            return SyntaxToken(
                range: (token.range.lowerBound + delta)..<(token.range.upperBound + delta),
                role: token.role,
                style: token.style
            )
        }
    }
}
