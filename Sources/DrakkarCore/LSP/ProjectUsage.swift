import Foundation
import SwiftTreeSitter

/// A declaration the editor can ask the language server about: whether anything in the project uses it.
package struct MemberDeclaration: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case constant
        case method
        case property
        /// A function of a module, outside any type.
        case function
        /// A global variable, as C has.
        case variable
    }

    /// Whether the declaration is asked about.
    package enum Verdict: Sendable, Hashable {
        case check
        /// Code outside the project's own calls reaches it, so no references do not mean unused.
        case excluded(Exclusion)
    }

    /// Why a declaration is not asked about.
    package enum Exclusion: Sendable, Hashable {
        case constructor
        /// It overrides a member of a supertype or implements one of an interface.
        case overrides
        /// It is part of a contract others implement: a member of an interface, or abstract.
        case contract
        /// An attribute, annotation or decorator: frameworks call such members.
        case annotated
        /// A name of the `__x` kind, which the language itself calls.
        case specialName
        /// A test in a test file, which the language's test runner finds by its name: Go's `TestX`
        /// in `x_test.go`, pytest's `test_x` and a fixture in `conftest.py`.
        case test
    }

    /// The name as the code writes it: `LOCK_NOWAIT`, `$timeout`.
    package var name: String
    package var kind: Kind
    /// Where the name starts, in buffer coordinates; references are asked there.
    package var start: BufferPosition
    package var end: BufferPosition
    /// The type that holds it; `nil` for a function of a module.
    package var container: String?
    package var verdict: Verdict
    /// True when its type names supertypes, or it is a method and the language lets a type meet an
    /// interface without naming it: only the server can tell whether it overrides something.
    package var mayOverride: Bool
    /// True when the name is written in the file's code elsewhere: a server that finds no
    /// references to it has not read the file.
    package var isNamedElsewhere: Bool

    package init(
        name: String,
        kind: Kind,
        start: BufferPosition,
        end: BufferPosition,
        container: String?,
        verdict: Verdict,
        mayOverride: Bool = false,
        isNamedElsewhere: Bool = false
    ) {
        self.name = name
        self.kind = kind
        self.start = start
        self.end = end
        self.container = container
        self.verdict = verdict
        self.mayOverride = mayOverride
        self.isNamedElsewhere = isNamedElsewhere
    }

    /// Tells the same declaration apart in two versions of a file, where its position may differ.
    package var key: String {
        "\(kind)\u{0}\(container ?? "")\u{0}\(name)"
    }

    /// The name as other code mentions it, without the sigil or the table a language writes it with.
    ///
    /// `timeout` for `$timeout`, `run` for Lua's `M.run` and `M:run`.
    package var bareName: String {
        Self.bare(name)
    }

    static func bare(_ name: String) -> String {
        let name = name.hasPrefix("$") ? Substring(name.dropFirst()) : Substring(name)
        guard name.first?.isLetter == true || name.first == "_" else { return String(name) }
        return name.split { $0 == "." || $0 == ":" }.last.map(String.init) ?? String(name)
    }

    /// The tooltip over it while nothing in the project uses it.
    package var unusedMessage: String {
        let noun =
            switch kind {
            case .constant: "Constant"
            case .method: "Method"
            case .property: "Property"
            case .function: "Function"
            case .variable: "Variable"
            }
        return "\(noun) '\(name)' is never used in the project"
    }
}

/// The declarations of a document that the editor checks for uses across the project, with the
/// text they were found in.
package struct MemberDeclarationsResult: Sendable, Hashable {
    package var declarations: [MemberDeclaration]
    /// The document as the server had it when it listed the symbols.
    package var text: String

    package init(declarations: [MemberDeclaration], text: String) {
        self.declarations = declarations
        self.text = text
    }
}

/// Finds the members a project may not use: constants, methods and properties wider than private,
/// and the functions of a module where the language has them, with the exceptions that no
/// references cannot tell apart — constructors, overrides, contracts, annotated members, `__x` names
/// and the tests a test runner calls.
///
/// The server lists the symbols; the tree-sitter grammar of the language tells visibility, attributes
/// and supertypes, so no framework is named anywhere.
package enum ProjectUsage {
    /// Whether the editor checks members of `language` at all.
    package static func supports(_ language: SyntaxLanguage) -> Bool {
        MemberSyntax.of(language) != nil
    }

    /// Returns the declarations among `symbols` worth asking about, in document order.
    ///
    /// - Parameters:
    ///   - symbols: The server's `documentSymbol` answer for `text`.
    ///   - text: The document.
    ///   - language: Its language; one without a ``MemberSyntax`` has no declarations.
    ///   - encoding: How the server counts characters.
    ///   - fileName: The document's file name, which tells a test file; `nil` for none.
    /// - Returns: The declarations, each with its verdict.
    package static func declarations(
        in symbols: [DocumentSymbol],
        text: String,
        language: SyntaxLanguage,
        encoding: PositionEncoding,
        fileName: String? = nil
    ) -> [MemberDeclaration] {
        guard let syntax = MemberSyntax.of(language) else { return [] }
        let string = text as NSString
        let source = SourceText(string)
        let parser = Parser()
        guard let tree = SyntaxLayer.parse(source, language: language, ranges: nil, parser: parser),
            let root = tree.rootNode
        else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lineStarts: [Int] = []
        var offset = 0
        for line in lines {
            lineStarts.append(offset)
            offset += line.utf16.count + 1
        }
        let file = ParsedFile(
            syntax: syntax,
            source: source,
            root: root,
            lines: lines,
            lineStarts: lineStarts,
            encoding: encoding,
            names: codeNames(under: root, source: source),
            tests: fileName.map { testFile($0, runner: syntax.tests) } ?? .none
        )
        var found: [MemberDeclaration] = []
        visit(symbols, type: nil, inFunction: false, file: file, into: &found)
        return found.sorted { $0.start < $1.start }
    }

    /// A parsed document and what the walk over its symbols reads from it.
    private struct ParsedFile {
        let syntax: MemberSyntax
        let source: SourceText
        let root: Node
        let lines: [String]
        /// The UTF-16 offset where each line starts.
        let lineStarts: [Int]
        let encoding: PositionEncoding
        /// How many times each name is written in code, comments and strings left out.
        let names: [String: Int]
        let tests: TestFile
    }

    /// What the language's test runner reads in a file.
    private enum TestFile {
        case none
        /// The tests the runner finds by name.
        case tests(MemberSyntax.TestRunner)
        /// Every declaration, as pytest's `conftest.py`.
        case everything
    }

    private static func testFile(_ name: String, runner: MemberSyntax.TestRunner?) -> TestFile {
        guard let runner else { return .none }
        if runner.runnerFiles.contains(name) { return .everything }
        let isTest =
            runner.filePrefixes.contains(where: name.hasPrefix) || runner.fileSuffixes.contains(where: name.hasSuffix)
        return isTest ? .tests(runner) : .none
    }

    /// Whether the test runner calls `declaration` by its name.
    private static func isTest(_ declaration: MemberDeclaration, in file: TestFile) -> Bool {
        switch file {
        case .none:
            return false
        case .everything:
            return true
        case .tests(let runner):
            if let container = declaration.container, runner.typePrefixes.contains(where: container.hasPrefix) {
                return true
            }
            let name = declaration.bareName
            return [.function, .method].contains(declaration.kind)
                && runner.functionPrefixes.contains(where: name.hasPrefix)
        }
    }

    private static func visit(
        _ symbols: [DocumentSymbol],
        type: DocumentSymbol?,
        inFunction: Bool,
        file: ParsedFile,
        into found: inout [MemberDeclaration]
    ) {
        for symbol in symbols {
            if !inFunction, let declaration = declaration(symbol, type: type, file: file) {
                found.append(declaration)
            }
            let isFunction = [.method, .function, .constructor].contains(symbol.kind)
            visit(
                symbol.children,
                type: symbol.kind.isType ? symbol : symbol.kind.isScope ? type : nil,
                inFunction: inFunction || isFunction,
                file: file,
                into: &found
            )
        }
    }

    /// Where a declaration is in the tree, and what stands before its name.
    private struct Site {
        let node: Node
        /// The declaration with what wraps it, as a decorated definition.
        let outer: Node
        /// From the start of `outer` to the name.
        let head: NSRange
        /// The tokens in `head`: modifiers and keywords.
        let words: [String]
        let typeNode: Node?
    }

    private static func declaration(_ symbol: DocumentSymbol, type: DocumentSymbol?, file: ParsedFile)
        -> MemberDeclaration?
    {
        let syntax = file.syntax
        guard Self.memberKinds.contains(symbol.kind),
            let start = file.encoding.bufferPosition(of: symbol.selectionRange.start, in: file.lines),
            let end = file.encoding.bufferPosition(of: symbol.selectionRange.end, in: file.lines),
            let range = utf16Range(from: start, to: end, in: file),
            let nameNode = file.root.descendant(in: byteRange(range)),
            let name = file.source.text(in: range)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
            // A type's own name, or a field of a C struct, is no member's: the walk stops at the type.
            let node = ancestor(of: nameNode, in: syntax.declarations.union(syntax.types)),
            node.nodeType.map(syntax.declarations.contains) == true,
            !isBetween(nameNode, and: node, oneOf: syntax.definedElsewhere)
        else { return nil }
        // The grammar knows a member of a type even where the server lists it outside one, as a
        // method of an `impl` block.
        let typeNode = ancestor(of: node, in: syntax.types, levels: 12)
        var outer = node
        while let parent = outer.parent, let type = parent.nodeType, syntax.wrappers.contains(type) {
            outer = parent
        }
        let head = NSRange(location: outer.range.location, length: max(0, range.location - outer.range.location))
        let words = leaves(of: outer, in: head, source: file.source)
        let site = Site(node: node, outer: outer, head: head, words: words, typeNode: typeNode)
        let place = Place(
            inType: type != nil || typeNode != nil,
            isField: isBetween(nameNode, and: node, oneOf: syntax.fieldAccess)
        )
        guard let kind = kind(of: symbol, at: place, words: words, syntax: syntax),
            isVisible(name: name, site: site, file: file)
        else { return nil }
        let typeName = typeNode?.child(byFieldName: "name").flatMap { file.source.text(in: $0.range) }
        var declaration = MemberDeclaration(
            name: name,
            kind: kind,
            start: start,
            end: end,
            container: type?.name ?? typeName,
            verdict: .check
        )
        declaration.verdict = verdict(symbol, declaration: declaration, site: site, type: type, file: file)
        // A property or a constant can override the parent's too, as a model's `$fillable` does.
        let inherits = typeNode.map { hasSupertypes($0, syntax: syntax) } ?? false
        declaration.mayOverride = inherits || (kind == .method && syntax.implicitInterfaces)
        let bare = declaration.bareName
        declaration.isNamedElsewhere = file.names[bare, default: 0] > 1
        return declaration
    }

    private static let memberKinds: Set<SymbolKind> = [
        .constant, .method, .constructor, .property, .field, .variable, .function,
    ]

    /// Where a declaration stands: in a type, or as a field of a table.
    private struct Place {
        let inType: Bool
        let isField: Bool
    }

    private static func kind(of symbol: DocumentSymbol, at place: Place, words: [String], syntax: MemberSyntax)
        -> MemberDeclaration.Kind?
    {
        var kind: MemberDeclaration.Kind
        switch symbol.kind {
        case .constant: kind = .constant
        case .method: kind = .method
        case .constructor: kind = .method
        case .property, .field: kind = .property
        case .variable where place.inType && syntax.typeVariablesAreMembers: kind = .property
        case .variable where !place.inType: kind = place.isField ? .property : .variable
        case .function: kind = place.inType ? .method : .function
        default: return nil
        }
        if kind == .property || kind == .variable, words.contains(where: syntax.constantWords.contains) {
            kind = .constant
        }
        if place.inType { return kind }
        // Outside a type only what the language exports as a module's own counts.
        return syntax.moduleMembers.contains(kind) ? kind : nil
    }

    private static func verdict(
        _ symbol: DocumentSymbol,
        declaration: MemberDeclaration,
        site: Site,
        type: DocumentSymbol?,
        file: ParsedFile
    ) -> MemberDeclaration.Verdict {
        let syntax = file.syntax
        let name = declaration.name
        let node = site.node
        let words = site.words
        let nodeType = node.nodeType ?? ""
        let isConstructor =
            symbol.kind == .constructor || syntax.constructors.contains(nodeType) || name.hasPrefix("~")
            || name == "constructor"
            || (declaration.kind == .method
                && (syntax.constructorNames.contains(name) || name == declaration.container))
        if isConstructor { return .excluded(.constructor) }
        if isSpecial(declaration.bareName)
            || (declaration.kind == .function && syntax.runtimeNames.contains(name))
        {
            return .excluded(.specialName)
        }
        if isTest(declaration, in: file.tests) { return .excluded(.test) }
        if hasAttribute(site.outer, in: site.head, syntax: syntax) { return .excluded(.annotated) }
        if words.contains("override") || isInTraitImplementation(node, syntax: syntax)
            || hasMarker(node, of: syntax.overrideMarkers, saying: "override", source: file.source)
        {
            return .excluded(.overrides)
        }
        if words.contains(where: syntax.contractWords.contains) || type?.kind == .interface
            || site.typeNode.flatMap(\.nodeType).map(syntax.contracts.contains) == true
            || ancestor(of: node, in: syntax.contracts) != nil
        {
            return .excluded(.contract)
        }
        return .check
    }

    /// Whether the language calls `name` by itself: an `__x` name, or an operator, which code calls
    /// by its sign, as `==` and C++'s `operator==`.
    private static func isSpecial(_ name: String) -> Bool {
        name.hasPrefix("__") || name.contains { !($0.isLetter || $0.isNumber || "_$?!".contains($0)) }
    }

    /// Whether `symbol`, found across the project by the declaration's name, is a member of the
    /// same name in another type, which the declaration may override.
    package static func mayBeOverridden(by declaration: MemberDeclaration, symbol: WorkspaceSymbol) -> Bool {
        guard Self.memberKinds.contains(symbol.kind), bare(symbol.name) == declaration.bareName else { return false }
        return lastComponent(symbol.containerName) != lastComponent(declaration.container)
    }

    /// A symbol's name as code calls it: `lock` for `lock()`, `run` for `(*Job).run`, `p` for `$p`.
    private static func bare(_ name: String) -> String {
        var name = Substring(name)
        if name.hasPrefix("$") { name = name.dropFirst() }
        if name.hasPrefix("("), let close = name.firstIndex(of: ")") { name = name[name.index(after: close)...] }
        if let paren = name.firstIndex(of: "(") { name = name[..<paren] }
        if let dot = name.lastIndex(of: ".") { name = name[name.index(after: dot)...] }
        return String(name)
    }

    /// `Base` for `App\Base`, `pkg.Base` or `Outer::Base`.
    private static func lastComponent(_ name: String?) -> String? {
        guard let name else { return nil }
        let parts = name.split { "\\./:".contains($0) }
        return parts.last.map(String.init) ?? name
    }

    // MARK: - Tree

    /// The closest node at or above `node` of one of `types`, a few levels up at most: a name
    /// deeper than that is not the name of a declaration.
    private static func ancestor(of node: Node, in types: Set<String>, levels: Int = 8) -> Node? {
        var current: Node? = node
        var level = 0
        while let candidate = current, level <= levels {
            if let type = candidate.nodeType, types.contains(type) { return candidate }
            current = candidate.parent
            level += 1
        }
        return nil
    }

    /// The texts of the tokens of `node` that lie in `range`, comments left out: the words before a
    /// declaration's name, its modifiers and keywords.
    private static func leaves(of node: Node, in range: NSRange, source: SourceText) -> [String] {
        var words: [String] = []
        func walk(_ node: Node) {
            guard NSIntersectionRange(node.range, range).length > 0 || node.range.length == 0 else { return }
            if node.nodeType?.contains("comment") == true { return }
            if node.childCount == 0 {
                if let text = source.text(in: node.range), !text.isEmpty { words.append(text) }
                return
            }
            node.enumerateChildren(block: walk)
        }
        walk(node)
        return words
    }

    /// Whether an attribute, annotation or decorator stands before the name, or right before the
    /// declaration as Rust's `#[…]` does.
    private static func hasAttribute(_ outer: Node, in head: NSRange, syntax: MemberSyntax) -> Bool {
        var found = false
        func walk(_ node: Node) {
            guard !found, NSIntersectionRange(node.range, head).length > 0 else { return }
            if let type = node.nodeType, syntax.attributes.contains(type) {
                found = true
                return
            }
            node.enumerateChildren(block: walk)
        }
        walk(outer)
        if found { return true }
        var sibling = outer.previousNamedSibling
        while let node = sibling, let type = node.nodeType {
            if syntax.attributes.contains(type) { return true }
            guard type.contains("comment") else { return false }
            sibling = node.previousNamedSibling
        }
        return false
    }

    private static func hasSupertypes(_ type: Node, syntax: MemberSyntax) -> Bool {
        var found = false
        type.enumerateChildren { child in
            guard !found, let kind = child.nodeType else { return }
            if syntax.heritage.contains(kind) { found = child.namedChildCount > 0 }
        }
        return found
    }

    /// Whether the declaration is inside an implementation of a trait for a type: `impl Display for Job`.
    private static func isInTraitImplementation(_ node: Node, syntax: MemberSyntax) -> Bool {
        guard let impl = ancestor(of: node, in: syntax.traitImplementations, levels: 4) else { return false }
        return impl.child(byFieldName: "trait") != nil
    }

    /// How many times each name is written in code: leaves outside comments and strings.
    private static func codeNames(under root: Node, source: SourceText) -> [String: Int] {
        var names: [String: Int] = [:]
        func walk(_ node: Node) {
            guard let type = node.nodeType, !type.contains("comment"), !type.contains("string") else { return }
            if node.childCount == 0 {
                guard node.isNamed, var text = source.text(in: node.range), !text.isEmpty else { return }
                if text.hasPrefix("$") { text.removeFirst() }
                names[text, default: 0] += 1
                return
            }
            node.enumerateChildren(block: walk)
        }
        walk(root)
        return names
    }

    private static func isVisible(name: String, site: Site, file: ParsedFile) -> Bool {
        let syntax = file.syntax
        let words = site.words
        if name.hasPrefix("#") { return false }
        if site.typeNode == nil {
            if words.contains(where: syntax.fileWords.contains) { return false }
            if isInFileScope(site.node, syntax: syntax) { return false }
        }
        switch syntax.visibility {
        case .always:
            return true
        case .unlessMarked(let hidden):
            return !words.contains(where: hidden.contains)
        case .whenMarked(let shown):
            return words.contains(where: shown.contains)
        case .exported:
            let bare = name.split(separator: ".").last.map(String.init) ?? name
            return bare.first?.isUppercase == true
        case .sections(let sections):
            return isVisible(name: name, site: site, sections: sections, source: file.source)
        }
    }

    /// Whether the section a member stands in, or a call naming it, leaves it visible.
    private static func isVisible(name: String, site: Site, sections: MemberSyntax.Sections, source: SourceText)
        -> Bool
    {
        if site.words.contains(where: sections.hidden.contains) { return false }
        if isHiddenByCall(MemberDeclaration.bare(name), site: site, sections: sections, source: source) {
            return false
        }
        guard let typeNode = site.typeNode,
            sections.members.isEmpty || site.node.nodeType.map(sections.members.contains) == true
        else { return true }
        if let word = section(before: site.outer, sections: sections, source: source) {
            return sections.shown.contains(word)
        }
        return typeNode.nodeType.map(sections.hiddenByDefault.contains) != true
    }

    /// The word of the closest section opened before `node` in its type's body, if any.
    private static func section(before node: Node, sections: MemberSyntax.Sections, source: SourceText) -> String? {
        var sibling = node.previousNamedSibling
        while let current = sibling {
            if let type = current.nodeType, sections.markers.contains(type),
                let text = source.text(in: current.range)?.trimmingCharacters(in: CharacterSet(charactersIn: ": \t\n")),
                sections.shown.contains(text) || sections.hidden.contains(text)
            {
                return text
            }
            sibling = current.previousNamedSibling
        }
        return nil
    }

    /// Whether a call in the declaration's body, as Ruby's `private :run`, hides `name`.
    private static func isHiddenByCall(
        _ name: String,
        site: Site,
        sections: MemberSyntax.Sections,
        source: SourceText
    ) -> Bool {
        guard !sections.hidingCalls.isEmpty, let body = site.outer.parent else { return false }
        for call in namedChildren(of: body) {
            guard let type = call.nodeType, sections.hidingCalls.contains(type),
                let method = call.child(byFieldName: "method").flatMap({ source.text(in: $0.range) }),
                sections.hidingCallNames.contains(method),
                let arguments = call.child(byFieldName: "arguments")
            else { continue }
            for argument in namedChildren(of: arguments) {
                guard let text = source.text(in: argument.range) else { continue }
                let named = text.trimmingCharacters(in: CharacterSet(charactersIn: ":\"'"))
                if named == name { return true }
            }
        }
        return false
    }

    /// Whether the declaration is in a scope without a name that keeps it to the file.
    private static func isInFileScope(_ node: Node, syntax: MemberSyntax) -> Bool {
        var current = node.parent
        while let scope = current {
            if let type = scope.nodeType, syntax.fileScopes.contains(type), scope.child(byFieldName: "name") == nil {
                return true
            }
            current = scope.parent
        }
        return false
    }

    private static func namedChildren(of node: Node) -> [Node] {
        (0..<node.namedChildCount).compactMap { node.namedChild(at: $0) }
    }

    /// Whether a node from `name` up to `declaration`, both included, is of one of `types`.
    private static func isBetween(_ name: Node, and declaration: Node, oneOf types: Set<String>) -> Bool {
        guard !types.isEmpty else { return false }
        var current: Node? = name
        while let node = current {
            if let type = node.nodeType, types.contains(type) { return true }
            if node.range == declaration.range, node.nodeType == declaration.nodeType { return false }
            current = node.parent
        }
        return false
    }

    /// Whether a node of one of `types` saying `word` is in the declaration outside its body, as C++'s
    /// `override` after the parameters.
    private static func hasMarker(_ node: Node, of types: Set<String>, saying word: String, source: SourceText)
        -> Bool
    {
        guard !types.isEmpty else { return false }
        var found = false
        func walk(_ node: Node) {
            guard !found, let type = node.nodeType, !type.contains("compound_statement") else { return }
            if types.contains(type), source.text(in: node.range)?.contains(word) == true {
                found = true
                return
            }
            namedChildren(of: node).forEach(walk)
        }
        walk(node)
        return found
    }

    // MARK: - Positions

    private static func utf16Range(from start: BufferPosition, to end: BufferPosition, in file: ParsedFile)
        -> NSRange?
    {
        guard file.lineStarts.indices.contains(start.line), file.lineStarts.indices.contains(end.line) else {
            return nil
        }
        let lower = file.lineStarts[start.line] + start.column
        let upper = file.lineStarts[end.line] + end.column
        return upper > lower ? NSRange(location: lower, length: upper - lower) : nil
    }

    private static func byteRange(_ range: NSRange) -> Range<UInt32> {
        UInt32(range.location * 2)..<UInt32(NSMaxRange(range) * 2)
    }
}
