/// A line of a yellow Allow box: one thing that runs, and how it differs from what was allowed.
package struct AllowRow: Sendable, Hashable {
    /// How a line differs from the version last allowed; the box shows each under its name.
    package enum Group: String, Sendable, Hashable, CaseIterable {
        case added = "Added"
        case removed = "Removed"
        /// A file changed in place: neither added nor removed.
        case changed = "Changed"
    }

    package var text: String
    /// `nil` when no difference can be named and the box lists all that runs.
    package var group: Group?

    package init(_ text: String, in group: Group? = nil) {
        self.text = text
        self.group = group
    }

    /// `rows` in the order the box shows them: Added, Removed, Changed, each keeping its own order; the rows of no
    /// group stay before them.
    package static func ordered(_ rows: [AllowRow]) -> [AllowRow] {
        rows.filter { $0.group == nil } + Group.allCases.flatMap { group in rows.filter { $0.group == group } }
    }
}
