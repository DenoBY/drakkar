import DrakkarCore
import Foundation

/// The entries of a menu as groups and folders with rows nested under them: which show, and which are folded.
struct MenuOutline {
    private(set) var entries: [MenuEntry]

    init(_ entries: [MenuEntry]) { self.entries = entries }

    /// The entries shown, top to bottom: while searching, the matching items and the groups and
    /// folders they sit in; otherwise every entry outside a folded group but the search-only ones.
    func visible(query: String) -> [Int] {
        let parents = foldingParents()
        guard !query.isEmpty else {
            return entries.indices.filter { !parents[$0].contains(where: isCollapsed) && !isOnlyFound($0) }
        }
        let matches = matches(of: query, parents: parents)
        return entries.indices.filter { matches.contains($0) }
    }

    mutating func toggle(_ index: Int) {
        guard case .item(var item) = entries[index] else { return }
        item.nesting.isCollapsed.toggle()
        entries[index] = .item(item)
    }

    /// Takes `newEntries`; a group that was there stays folded or open, found again by its key.
    mutating func replace(with newEntries: [MenuEntry]) {
        let oldKeys = keys
        let foldable = Set(entries.indices.filter(isCollapsible).map { oldKeys[$0] })
        let folded = Set(entries.indices.filter(isCollapsed).map { oldKeys[$0] })
        entries = newEntries
        let keys = keys
        for index in entries.indices {
            guard case .item(var item) = entries[index], foldable.contains(keys[index]) else { continue }
            item.nesting.isCollapsed = folded.contains(keys[index])
            entries[index] = .item(item)
        }
    }

    /// What finds each entry again in other entries: the titles of the groups and folders it sits in, then
    /// its own; empty for a divider or header.
    var keys: [[String]] {
        let titles = entries.map { entry -> String? in
            guard case .item(let item) = entry else { return nil }
            return item.search.text ?? item.title
        }
        return zip(titles, foldingParents()).map { title, parents in
            title.map { parents.compactMap { titles[$0] } + [$0] } ?? []
        }
    }

    /// The entries a search shows: matching rows and every group and folder they sit in.
    private func matches(of query: String, parents: [[Int]]) -> Set<Int> {
        var matches = Set<Int>()
        for (index, entry) in entries.enumerated() {
            guard case .item(let item) = entry, !item.nesting.isCollapsible,
                (item.search.text ?? item.title).localizedCaseInsensitiveContains(query)
            else { continue }
            matches.insert(index)
            matches.formUnion(parents[index])
        }
        return matches
    }

    /// For each entry, the foldable rows it is nested under: earlier rows with a smaller indent,
    /// back to the last divider or header.
    private func foldingParents() -> [[Int]] {
        var result: [[Int]] = []
        var open: [(index: Int, indent: CGFloat)] = []
        for (index, entry) in entries.enumerated() {
            guard case .item(let item) = entry else {
                open = []
                result.append([])
                continue
            }
            while let last = open.last, last.indent >= item.nesting.indent { open.removeLast() }
            result.append(open.map(\.index))
            if item.nesting.isCollapsible { open.append((index, item.nesting.indent)) }
        }
        return result
    }

    private func isCollapsed(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.nesting.isCollapsed
    }

    private func isCollapsible(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.nesting.isCollapsible
    }

    private func isOnlyFound(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.search.isOnlyFound
    }
}
