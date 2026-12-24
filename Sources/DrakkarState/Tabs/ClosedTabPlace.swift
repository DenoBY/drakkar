import Foundation

/// Where a closed tab stood in its strip, for ⇧⌘T to put it back.
struct ClosedTabPlace {
    /// The ids of the tabs on either side of it when it closed.
    var left: UUID?
    var right: UUID?
    var index: Int

    init(of id: UUID, among tabs: [UUID]) {
        index = tabs.firstIndex(of: id) ?? tabs.count
        left = index > 0 ? tabs[index - 1] : nil
        right = index + 1 < tabs.count ? tabs[index + 1] : nil
    }

    mutating func follow(_ id: UUID, reopenedAs reopened: UUID) {
        if left == id { left = reopened }
        if right == id { right = reopened }
    }

    /// Where in `tabs` the tab goes back.
    ///
    /// After the tab that was on its left; that one gone, before the one that was on its right; both gone, at its old
    /// index, clamped to how many there are now. The neighbours come first: tabs opened, closed or moved elsewhere
    /// since shift an index, not the tab next to it.
    func index(in tabs: [UUID]) -> Int {
        if let left, let at = tabs.firstIndex(of: left) { return at + 1 }
        if let right, let at = tabs.firstIndex(of: right) { return at }
        return min(index, tabs.count)
    }
}
