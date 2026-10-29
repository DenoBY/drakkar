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
/// The server knows what a name means — a function's declaration, a library type, a constant —
/// where the grammar sees only its shape. Only tokens with a ``SyntaxRole`` of their own count; the
/// server has no say over the rest, so tree-sitter's colours stay there.
package enum SemanticTokens {
    /// Decodes the `data` of a `textDocument/semanticTokens/full` result into coloured spans.
    ///
    /// - Parameters:
    ///   - data: Five numbers per token, positions relative to the token before.
    ///   - legend: The server's names for token types and modifiers.
    ///   - text: The text the server coloured.
    ///   - encoding: How the server counts characters in a line.
    ///   - language: The LSP language id of the document: `go`.
    /// - Returns: Spans in UTF-16 offsets of `text`, in order, only of tokens that have a role.
    package static func tokens(
        data: [Int],
        legend: SemanticTokensLegend,
        text: String,
        encoding: PositionEncoding,
        language: String
    ) -> [SyntaxToken] {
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
            let type = legend.tokenTypes[data[index + 3]]
            guard let paint = paint(type: type, modifiers: modifiers, language: language) else { continue }
            let start = encoding.column(ofCharacter: character, in: lines[line])
            let end = encoding.column(ofCharacter: character + data[index + 2], in: lines[line])
            guard end > start else { continue }
            tokens.append(
                SyntaxToken(
                    range: (lineStarts[line] + start)..<(lineStarts[line] + end),
                    role: paint.role,
                    style: paint.style
                )
            )
        }
        return tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The role of a semantic token and the style it is drawn in.
    package struct Paint: Sendable, Hashable {
        package var role: SyntaxRole
        package var style: SyntaxStyle

        /// A paint in `style`, by default the role's own.
        package init(_ role: SyntaxRole, style: SyntaxStyle? = nil) {
            self.role = role
            self.style = style ?? role.style
        }
    }

    /// The colour of a semantic token, as in Darcula, in a document of `language` (an LSP language
    /// id); `nil` when the editor has none for it.
    ///
    /// A function counts only where it is declared: a call is the grammar's to colour, in the
    /// languages that colour calls. A library type is a built-in one, coloured as a keyword. A field is
    /// a variable; a constant, a static field and an enum case are variables in italic; a local variable
    /// or a parameter has no colour (PHP's variables are coloured by the grammar, its server sends no
    /// tokens). A namespace is a package only in Go, a macro is one everywhere but in Rust, whose
    /// macro calls are plain.
    package static func paint(type: String, modifiers: Set<String>, language: String) -> Paint? {
        if let role = roles[type] { return Paint(role) }
        let isConstant =
            modifiers.contains("static") || modifiers.contains("constant")
            || (language == "go" && modifiers.contains("readonly"))
        return switch type {
        case "function", "method":
            modifiers.contains("declaration") || modifiers.contains("definition") ? Paint(.function) : nil
        case "type", "class", "struct", "enum", "interface":
            modifiers.contains("defaultLibrary") ? Paint(.keyword) : nil
        case "property":
            Paint(.variable, style: isConstant ? .italic : nil)
        case "variable":
            isConstant ? Paint(.variable, style: .italic) : nil
        case "enumMember":
            Paint(.variable, style: .italic)
        case "macro":
            language == "rust" ? nil : Paint(.macro)
        case "namespace":
            language == "go" ? Paint(.packageName) : nil
        case "comment":
            Paint(modifiers.contains("documentation") ? .docComment : .comment)
        default:
            nil
        }
    }

    /// Token types whose role does not depend on their modifiers or the language.
    private static let roles: [String: SyntaxRole] = [
        "keyword": .keyword, "modifier": .keyword, "escapeSequence": .keyword,
        "selfParameter": .selfReference, "clsParameter": .selfReference, "selfKeyword": .selfReference,
        "selfTypeKeyword": .selfReference, "typeParameter": .typeParameter, "decorator": .metadata,
        "lifetime": .lifetime, "string": .string, "regexp": .number, "number": .number,
    ]

    /// Lays `semantic` over `syntax`: inside a semantic token its role replaces tree-sitter's, except
    /// where tree-sitter knows more than the server.
    ///
    /// To a server `__init__` is just a method, an attribute a name, a doc comment with its tags and
    /// `TODO` a comment, an escape a part of its string. Those keep tree-sitter's colour: magic names,
    /// attributes, doc comments and what lies in them, `TODO`, and keywords inside a semantic string;
    /// the semantic token gives way around them.
    package static func overlay(_ semantic: [SyntaxToken], on syntax: [SyntaxToken]) -> [SyntaxToken] {
        guard !semantic.isEmpty else { return syntax }
        let kept = syntax.filter { $0.role == .keyword || keepsColour($0.role) }
        var laid: [SyntaxToken] = []
        var nextKept = 0
        for token in semantic {
            let cuts = { (syntax: SyntaxToken) in
                keepsColour(syntax.role) || (syntax.role == .keyword && token.role == .string)
            }
            for part in parts(of: token.range, outside: kept, from: &nextKept, where: cuts) {
                laid.append(SyntaxToken(range: part, role: token.role, style: token.style))
            }
        }
        var pieces: [SyntaxToken] = []
        var nextLaid = 0
        for token in syntax {
            for part in parts(of: token.range, outside: laid, from: &nextLaid, where: { _ in true }) {
                pieces.append(SyntaxToken(range: part, role: token.role, style: token.style))
            }
        }
        return (pieces + laid).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Whether a tree-sitter role keeps its colour under any semantic token.
    private static func keepsColour(_ role: SyntaxRole) -> Bool {
        switch role {
        case .magic, .metadata, .docComment, .docTag, .docTagValue, .docMarkup, .docTemplate, .todo: true
        default: false
        }
    }

    /// The parts of `range` outside the tokens of `cuts` that `isCut` picks.
    ///
    /// `cuts` are in order and do not overlap, and the ranges asked about come in order too: `start`
    /// moves past the cuts that end before `range`, so the next call begins there.
    private static func parts(
        of range: Range<Int>,
        outside cuts: [SyntaxToken],
        from start: inout Int,
        where isCut: (SyntaxToken) -> Bool
    ) -> [Range<Int>] {
        while start < cuts.count, cuts[start].range.upperBound <= range.lowerBound { start += 1 }
        var parts: [Range<Int>] = []
        var rest = range
        var index = start
        while index < cuts.count, cuts[index].range.lowerBound < rest.upperBound, !rest.isEmpty {
            let cut = cuts[index]
            index += 1
            guard isCut(cut) else { continue }
            if cut.range.lowerBound > rest.lowerBound { parts.append(rest.lowerBound..<cut.range.lowerBound) }
            rest = min(max(cut.range.upperBound, rest.lowerBound), rest.upperBound)..<rest.upperBound
        }
        if !rest.isEmpty { parts.append(rest) }
        return parts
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
