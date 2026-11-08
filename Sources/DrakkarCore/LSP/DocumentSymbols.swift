import DrakkarModel
import Foundation

/// What a symbol is, by the numbers LSP gives its kinds.
package struct SymbolKind: RawRepresentable, Sendable, Hashable {
    package var rawValue: Int

    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    package static let module = SymbolKind(rawValue: 2)
    package static let namespace = SymbolKind(rawValue: 3)
    package static let package = SymbolKind(rawValue: 4)
    package static let `class` = SymbolKind(rawValue: 5)
    package static let method = SymbolKind(rawValue: 6)
    package static let property = SymbolKind(rawValue: 7)
    package static let field = SymbolKind(rawValue: 8)
    package static let constructor = SymbolKind(rawValue: 9)
    package static let `enum` = SymbolKind(rawValue: 10)
    package static let interface = SymbolKind(rawValue: 11)
    package static let function = SymbolKind(rawValue: 12)
    package static let variable = SymbolKind(rawValue: 13)
    package static let constant = SymbolKind(rawValue: 14)
    package static let object = SymbolKind(rawValue: 19)
    package static let `struct` = SymbolKind(rawValue: 23)

    /// Kinds that hold members: classes, interfaces, enums, structs and objects.
    package var isType: Bool {
        [.class, .enum, .interface, .object, .struct].contains(self)
    }

    /// Kinds that group declarations without being a type: a namespace, a module, a package.
    package var isScope: Bool {
        [.module, .namespace, .package].contains(self)
    }
}

/// A declaration in a document, as `textDocument/documentSymbol` lists it.
package struct DocumentSymbol: Sendable, Hashable {
    package var name: String
    package var kind: SymbolKind
    /// The whole declaration.
    package var range: LSPRange
    /// The name in the declaration.
    package var selectionRange: LSPRange
    package var children: [DocumentSymbol]

    package init(
        name: String,
        kind: SymbolKind,
        range: LSPRange,
        selectionRange: LSPRange,
        children: [DocumentSymbol] = []
    ) {
        self.name = name
        self.kind = kind
        self.range = range
        self.selectionRange = selectionRange
        self.children = children
    }

    /// Reads a `documentSymbol` answer: the tree of `DocumentSymbol`s, or the flat list of
    /// `SymbolInformation`, nested here by which declaration holds which.
    package static func symbols(from result: JSONValue) -> [DocumentSymbol] {
        let items = result.arrayValue ?? []
        if items.contains(where: { $0["selectionRange"] != nil }) { return items.compactMap(tree) }
        let flat = items.compactMap { item -> DocumentSymbol? in
            guard let name = item["name"]?.stringValue, let kind = item["kind"]?.intValue,
                let range = try? item["location"]?["range"]?.decode(LSPRange.self)
            else { return nil }
            return DocumentSymbol(name: name, kind: SymbolKind(rawValue: kind), range: range, selectionRange: range)
        }
        return nested(flat.sorted { ($0.range.start, $1.range.end) < ($1.range.start, $0.range.end) })
    }

    private static func tree(_ item: JSONValue) -> DocumentSymbol? {
        guard let name = item["name"]?.stringValue, let kind = item["kind"]?.intValue,
            let range = try? item["range"]?.decode(LSPRange.self),
            let selection = try? item["selectionRange"]?.decode(LSPRange.self)
        else { return nil }
        return DocumentSymbol(
            name: name,
            kind: SymbolKind(rawValue: kind),
            range: range,
            selectionRange: selection,
            children: (item["children"]?.arrayValue ?? []).compactMap(tree)
        )
    }

    /// Puts each symbol under the closest one before it whose range holds it; `symbols` are in
    /// order of their starts, the wider first.
    private static func nested(_ symbols: [DocumentSymbol]) -> [DocumentSymbol] {
        var roots: [DocumentSymbol] = []
        var index = 0
        while index < symbols.count {
            var root = symbols[index]
            index += 1
            var inside: [DocumentSymbol] = []
            while index < symbols.count, root.range.contains(symbols[index].range) {
                inside.append(symbols[index])
                index += 1
            }
            root.children = nested(inside)
            roots.append(root)
        }
        return roots
    }
}

/// A symbol found across the project by `workspace/symbol`.
package struct WorkspaceSymbol: Sendable, Hashable {
    package var name: String
    package var kind: SymbolKind
    /// The declaration that holds it, as the server names it: `App\Base`, `Base`.
    package var containerName: String?

    package init(name: String, kind: SymbolKind, containerName: String?) {
        self.name = name
        self.kind = kind
        self.containerName = containerName
    }

    /// Reads a `workspace/symbol` answer, skipping entries without a name or kind.
    package static func symbols(from result: JSONValue) -> [WorkspaceSymbol] {
        (result.arrayValue ?? []).compactMap { item in
            guard let name = item["name"]?.stringValue, let kind = item["kind"]?.intValue else { return nil }
            let container = item["containerName"]?.stringValue
            return WorkspaceSymbol(name: name, kind: SymbolKind(rawValue: kind), containerName: container)
        }
    }
}

extension LSPRange {
    /// Whether `other` lies inside this range, ends included.
    func contains(_ other: LSPRange) -> Bool {
        start <= other.start && other.end <= end
    }
}
