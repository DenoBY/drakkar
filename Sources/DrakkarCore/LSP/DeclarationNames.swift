import Foundation
import SwiftTreeSitter

/// Narrows a server's unused mark over a whole declaration to the name it declares.
///
/// intelephense marks `private const X = 1;` from `private` to `;` and a parameter with its type; the
/// editor fades only the name, as it does a member nothing in the project uses. The grammar finds the
/// name, so no server is named: a mark that is a name already, or over code that declares nothing, as
/// an unused `use` line, stays as it is.
package enum DeclarationNames {
    /// Returns `diagnostics` with each unnecessary mark over a declaration narrowed to its name.
    ///
    /// - Parameters:
    ///   - diagnostics: The server's diagnostics for `text`.
    ///   - text: The document they were published for.
    ///   - path: Its path, which tells its language.
    ///   - encoding: How the server counts characters.
    /// - Returns: The diagnostics in the same order; deprecated marks and the rest unchanged.
    package static func narrowingUnused(
        _ diagnostics: [LSPDiagnostic],
        text: String,
        path: String,
        encoding: PositionEncoding
    ) -> [LSPDiagnostic] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Only a mark over more than one word can hold a declaration: the file is parsed for none other.
        let wide = diagnostics.indices.filter { index in
            let tags = diagnostics[index].tags ?? []
            guard tags.contains(.unnecessary), !tags.contains(.deprecated) else { return false }
            return Self.text(of: diagnostics[index].range, in: lines, encoding: encoding)?
                .contains(where: \.isWhitespace) == true
        }
        guard !wide.isEmpty, let language = SyntaxLanguage.forPath(path) else { return diagnostics }
        let source = SourceText(text as NSString)
        guard let tree = SyntaxLayer.parse(source, language: language, ranges: nil, parser: Parser()),
            let root = tree.rootNode
        else { return diagnostics }
        let declarations = MemberSyntax.of(language)?.declarations ?? []
        var lineStarts: [Int] = []
        var offset = 0
        for line in lines {
            lineStarts.append(offset)
            offset += line.utf16.count + 1
        }
        let file = File(lines: lines, lineStarts: lineStarts, encoding: encoding)
        var narrowed = diagnostics
        for index in wide {
            guard let range = file.utf16Range(of: diagnostics[index].range),
                let covering = root.descendant(in: byteRange(range)),
                let declaration = [covering, covering.parent].compactMap({ $0 }).first(where: {
                    isDeclaration($0, declarations: declarations)
                }),
                let name = name(in: declaration),
                NSIntersectionRange(name.range, range) == name.range, name.range != range,
                let place = file.lspRange(of: name.range)
            else { continue }
            narrowed[index].range = place
        }
        return narrowed
    }

    /// Whether `node` declares something: a member the language's ``MemberSyntax`` knows, or a parameter.
    private static func isDeclaration(_ node: Node, declarations: Set<String>) -> Bool {
        guard let type = node.nodeType else { return false }
        return declarations.contains(type) || type.hasSuffix("parameter") || type.hasSuffix("parameter_declaration")
    }

    /// Children of a declaration that hold no name: its type, value, body and the like.
    private static let unnamedFields: Set<String> = [
        "type", "attributes", "value", "body", "parameters", "return_type", "default_value", "right",
    ]

    /// The name a declaration declares: its `name` or `declarator`, or the first word of its first part
    /// that is not a modifier, an attribute or a type.
    private static func name(in node: Node) -> Node? {
        if let field = node.child(byFieldName: "name") ?? node.child(byFieldName: "declarator") {
            let deeper = field.child(byFieldName: "name") ?? field.child(byFieldName: "declarator")
            return deeper == nil ? field : name(in: field) ?? field
        }
        for index in 0..<node.childCount {
            guard let child = node.child(at: index), child.isNamed, let type = child.nodeType else { continue }
            if let field = node.fieldNameForChild(at: index), unnamedFields.contains(field) { continue }
            if ["modifier", "attribute", "comment", "type"].contains(where: type.contains) { continue }
            if child.namedChildCount == 0 { return child }
            if let found = name(in: child) { return found }
        }
        return nil
    }

    private static func text(of range: LSPRange, in lines: [String], encoding: PositionEncoding) -> String? {
        guard range.start.line == range.end.line else { return "\n" }
        guard lines.indices.contains(range.start.line) else { return nil }
        let line = lines[range.start.line]
        let start = encoding.column(ofCharacter: range.start.character, in: line)
        let end = encoding.column(ofCharacter: range.end.character, in: line)
        guard end > start else { return nil }
        return (line as NSString).substring(with: NSRange(location: start, length: end - start))
    }

    private static func byteRange(_ range: NSRange) -> Range<UInt32> {
        UInt32(range.location * 2)..<UInt32(NSMaxRange(range) * 2)
    }

    /// The document's lines and where they start, for moving between server and UTF-16 positions.
    private struct File {
        let lines: [String]
        let lineStarts: [Int]
        let encoding: PositionEncoding

        func utf16Range(of range: LSPRange) -> NSRange? {
            guard let start = offset(of: range.start), let end = offset(of: range.end), end > start else { return nil }
            return NSRange(location: start, length: end - start)
        }

        func lspRange(of range: NSRange) -> LSPRange? {
            guard let start = position(at: range.location), let end = position(at: NSMaxRange(range)) else {
                return nil
            }
            return LSPRange(start: start, end: end)
        }

        private func offset(of position: LSPPosition) -> Int? {
            guard lines.indices.contains(position.line) else { return nil }
            return lineStarts[position.line]
                + encoding.column(ofCharacter: position.character, in: lines[position.line])
        }

        private func position(at offset: Int) -> LSPPosition? {
            guard let row = lineStarts.lastIndex(where: { $0 <= offset }) else { return nil }
            let column = offset - lineStarts[row]
            return LSPPosition(line: row, character: encoding.character(ofColumn: column, in: lines[row]))
        }
    }
}
