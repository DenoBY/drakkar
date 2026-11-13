#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A change of one element of a list kept in order, by the element's key: what one client changed, which the
/// host lays over what other clients changed meanwhile, so one client's edit never undoes another's.
package enum ListChange<Element: Codable & Sendable & Hashable, Key: Codable & Sendable & Hashable>: Codable,
    Sendable, Hashable
{
    /// A new element, after the element keyed `after`, or first for `nil`.
    case added(Element, after: Key?)
    /// The new value of an element.
    case updated(Element)
    /// The element keyed so is gone.
    case removed(Key)
}

extension ListChange {
    /// Returns the changes that turn `old` into `new`: removals, then additions in their order, then updates.
    ///
    /// - Parameters:
    ///   - old: The list before.
    ///   - new: The list after.
    ///   - key: An element's key, unique in each list.
    /// - Returns: No changes for equal lists.
    package static func between(_ old: [Element], _ new: [Element], key: (Element) -> Key) -> [Self] {
        let before = Dictionary(old.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let after = Set(new.map(key))
        var changes: [Self] = old.map(key).filter { !after.contains($0) }.map { .removed($0) }
        var updates: [Self] = []
        var previous: Key?
        for element in new {
            let id = key(element)
            if let was = before[id] {
                if was != element { updates.append(.updated(element)) }
            } else {
                changes.append(.added(element, after: previous))
            }
            previous = id
        }
        return changes + updates
    }

    /// Lays `changes` over `list` in their order.
    ///
    /// An element added after one that is gone goes last; an update of an element that is gone is dropped,
    /// as the removal wins.
    ///
    /// - Parameters:
    ///   - changes: What one client changed.
    ///   - list: The list as the host keeps it, other clients' changes in it.
    ///   - key: An element's key.
    ///   - rekey: For an added element whose key another element took meanwhile, the element under a new
    ///     key; `nil` replaces the other element, for keys no two clients make alike.
    ///   - isSame: Whether the element under the key is the added one, added before: then the change is laid
    ///     already, as a change sent again is.
    package static func apply(
        _ changes: [Self],
        to list: inout [Element],
        key: (Element) -> Key,
        rekey: ((Element) -> Element)? = nil,
        isSame: (Element, Element) -> Bool = { _, _ in false }
    ) {
        for change in changes {
            switch change {
            case .added(var element, let after):
                if let taken = list.firstIndex(where: { key($0) == key(element) }) {
                    if isSame(list[taken], element) { continue }
                    guard let rekey else {
                        list[taken] = element
                        continue
                    }
                    element = rekey(element)
                }
                let index =
                    if let after {
                        list.firstIndex { key($0) == after }.map { $0 + 1 } ?? list.count
                    } else {
                        0
                    }
                list.insert(element, at: index)
            case .updated(let element):
                guard let index = list.firstIndex(where: { key($0) == key(element) }) else { continue }
                list[index] = element
            case .removed(let id):
                list.removeAll { key($0) == id }
            }
        }
    }
}
