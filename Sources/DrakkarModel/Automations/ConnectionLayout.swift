#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An item of the top level of the connections list: a connection outside folders, or a folder.
package enum ConnectionListItem: Sendable, Hashable {
    case connection(String)
    case folder(String)

    package var isConnection: Bool {
        if case .connection = self { true } else { false }
    }
}

extension ConnectionListItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case connection, folder
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let name = try container.decodeIfPresent(String.self, forKey: .connection) {
            self = .connection(name)
        } else {
            self = .folder(try container.decode(String.self, forKey: .folder))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .connection(let name): try container.encode(name, forKey: .connection)
        case .folder(let name): try container.encode(name, forKey: .folder)
        }
    }
}

/// Where a connection or a folder goes in the list.
package struct ConnectionListPlace: Sendable, Hashable, Codable {
    /// The folder a connection goes into, `nil` for the top level, the only level a folder goes to.
    package var folder: String?
    /// What it goes before at that level, `nil` for the end of it.
    package var before: ConnectionListItem?

    package init(folder: String? = nil, before: ConnectionListItem? = nil) {
        self.folder = folder
        self.before = before
    }
}

/// The order of the list in Settings › Connections: the top level, the connections outside folders before the
/// folders, and the order inside each folder.
///
/// It only sorts the page and what agents list, never what runs.
package struct ConnectionLayout: Sendable, Hashable {
    /// The top level, top to bottom: each connection outside folders, then each folder, once.
    package var order: [ConnectionListItem]
    /// The folders in the order they were made, each with its connections top to bottom.
    package var folders: [ConnectionFolder]

    package init(order: [ConnectionListItem] = [], folders: [ConnectionFolder] = []) {
        self.order = order
        self.folders = folders
    }

    /// Returns the order as a file may give it, made to hold exactly `connections` and the folders.
    ///
    /// What the order does not name goes to the end of its part: connections in the order given, folders in the order
    /// they were made. Names of connections that are gone go. Connections outside folders come before the folders,
    /// each part in the order kept.
    ///
    /// - Parameters:
    ///   - order: The top level as kept, `nil` for a file from before the order was kept: that list showed
    ///     connections outside folders by kind and name, then the folders by name, each sorted inside.
    ///   - folders: The folders as kept.
    ///   - connections: Every connection the page shows.
    ///   - names: How names sort when `order` is `nil`.
    /// - Returns: The layout.
    package static func resolved(
        order: [ConnectionListItem]?,
        folders: [ConnectionFolder],
        connections: [Connection],
        sortingNames names: NameOrder = .caseless
    ) -> ConnectionLayout {
        var seen = Set<String>()
        let known = connections.filter { seen.insert($0.name).inserted }
        var filed = Set<String>()
        var kept = ConnectionFolder.normalized(folders).map { folder in
            ConnectionFolder(
                name: folder.name,
                connections: folder.connections.filter { seen.contains($0) && filed.insert($0).inserted }
            )
        }
        let unfiled = known.filter { !filed.contains($0.name) }
        guard let order else {
            let ranked = sorted(known, sortingNames: names).enumerated().map { ($1.name, $0) }
            let rank = Dictionary(ranked) { first, _ in first }
            for index in kept.indices {
                kept[index].connections.sort { rank[$0, default: 0] < rank[$1, default: 0] }
            }
            let byName = kept.map(\.name).sorted(by: names.precedes)
            let top =
                sorted(unfiled, sortingNames: names).map { ConnectionListItem.connection($0.name) }
                + byName.map { .folder($0) }
            return ConnectionLayout(order: top, folders: kept)
        }
        let folderNames = Set(kept.map(\.name))
        var top: [ConnectionListItem] = []
        var placed = Set<ConnectionListItem>()
        let rest = unfiled.map { ConnectionListItem.connection($0.name) } + kept.map { .folder($0.name) }
        for item in order + rest {
            switch item {
            case .connection(let name): guard seen.contains(name), !filed.contains(name) else { continue }
            case .folder(let name): guard folderNames.contains(name) else { continue }
            }
            if placed.insert(item).inserted { top.append(item) }
        }
        return ConnectionLayout(order: unfiledFirst(top), folders: kept)
    }

    /// Returns connections in the order the list had before the user could set it: servers, then SSH, then plain
    /// secrets, each by name in the order `names` gives.
    package static func sorted(_ connections: [Connection], sortingNames names: NameOrder = .caseless) -> [Connection] {
        connections.sorted { left, right in
            let (leftRank, rightRank) = (rank(of: left.kind), rank(of: right.kind))
            guard leftRank == rightRank else { return leftRank < rightRank }
            return names.precedes(left.name, right.name)
        }
    }

    /// Returns `order` with the connections before the folders, each in the order they had.
    private static func unfiledFirst(_ order: [ConnectionListItem]) -> [ConnectionListItem] {
        order.filter(\.isConnection) + order.filter { !$0.isConnection }
    }

    private static func rank(of kind: ConnectionKind) -> Int {
        switch kind {
        case .mcpStdio, .mcpHTTP: 0
        case .ssh: 1
        case .secret: 2
        }
    }

    // MARK: - Reading

    /// The folder that holds the connection `name`, `nil` for one at the top level.
    package func folder(of name: String) -> String? {
        folders.first { $0.connections.contains(name) }?.name
    }

    /// The names of the connections top to bottom, every folder open.
    package var connectionNames: [String] {
        order.flatMap { item in
            switch item {
            case .connection(let name): [name]
            case .folder(let name): folders.first { $0.name == name }?.connections ?? []
            }
        }
    }

    /// Where `item` stands now: its level and what follows it there; `nil` when the list has no such item.
    package func place(of item: ConnectionListItem) -> ConnectionListPlace? {
        if case .connection(let name) = item, let folder = folders.first(where: { $0.connections.contains(name) }) {
            let next = folder.connections.drop { $0 != name }.dropFirst().first
            return ConnectionListPlace(folder: folder.name, before: next.map { .connection($0) })
        }
        guard let index = order.firstIndex(of: item) else { return nil }
        return ConnectionListPlace(before: order.indices.contains(index + 1) ? order[index + 1] : nil)
    }

    /// The place right under the folder `name` at the top level.
    package func place(under folder: String) -> ConnectionListPlace {
        guard let index = order.firstIndex(of: .folder(folder)) else { return ConnectionListPlace() }
        return ConnectionListPlace(before: order.indices.contains(index + 1) ? order[index + 1] : nil)
    }

    private func contains(_ item: ConnectionListItem) -> Bool {
        switch item {
        case .connection(let name): order.contains(item) || folder(of: name) != nil
        case .folder(let name): folders.contains { $0.name == name }
        }
    }

    // MARK: - Changes

    /// Puts `item` at `place`: a connection not in the list yet comes in there, a folder stays at the top level.
    ///
    /// A folder that is gone sends a connection to the top level, an item to go before that is not at that level
    /// sends it to the end. At the top level a connection stays above the folders and a folder below the connections.
    ///
    /// - Parameters:
    ///   - item: A connection, or a folder of the list.
    ///   - place: Where it goes.
    /// - Returns: Whether the list changed.
    @discardableResult
    package mutating func move(_ item: ConnectionListItem, to place: ConnectionListPlace) -> Bool {
        if case .folder = item, !contains(item) { return false }
        guard place.before != item else { return false }
        let was = self
        take(item)
        let into = place.folder.flatMap { name in folders.firstIndex { $0.name == name } }
        if case .connection(let name) = item, let into {
            let connections = folders[into].connections
            let index = place.before.flatMap { before in connections.firstIndex { .connection($0) == before } }
            folders[into].connections.insert(name, at: index ?? connections.endIndex)
        } else {
            let index = place.before.flatMap { order.firstIndex(of: $0) }
            order.insert(item, at: index ?? order.endIndex)
            order = Self.unfiledFirst(order)
        }
        return self != was
    }

    /// Takes a connection or a folder out of the list; the connections of a folder go to the end of those outside
    /// folders.
    package mutating func remove(_ item: ConnectionListItem) {
        guard case .folder(let name) = item, let folder = folders.first(where: { $0.name == name }) else {
            take(item)
            return
        }
        let index = order.firstIndex(of: item) ?? order.endIndex
        take(item)
        order.insert(contentsOf: folder.connections.map { .connection($0) }, at: index)
        order = Self.unfiledFirst(order)
        folders.removeAll { $0.name == name }
    }

    /// Adds an empty folder at the end of the list.
    package mutating func addFolder(_ name: String) {
        folders.append(ConnectionFolder(name: name))
        order.append(.folder(name))
    }

    /// Gives a connection or a folder a new name where it stands.
    package mutating func rename(_ item: ConnectionListItem, to newName: String) {
        switch item {
        case .connection(let name):
            for index in folders.indices {
                folders[index].connections = folders[index].connections.map { $0 == name ? newName : $0 }
            }
            order = order.map { $0 == item ? .connection(newName) : $0 }
        case .folder(let name):
            for index in folders.indices where folders[index].name == name { folders[index].name = newName }
            order = order.map { $0 == item ? .folder(newName) : $0 }
        }
    }

    private mutating func take(_ item: ConnectionListItem) {
        order.removeAll { $0 == item }
        guard case .connection(let name) = item else { return }
        for index in folders.indices { folders[index].connections.removeAll { $0 == name } }
    }
}
