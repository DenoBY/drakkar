import DrakkarCore

/// Whether every file of a group is checked: the box of a folder or a section.
package enum GroupCheck: Sendable, Hashable {
    case all
    case some
    case none
}

/// The rules of a file tree with check boxes, shared by Rollback Changes and the Commit window.
package enum FileChecks {
    /// The box of a group of files: ticked when every one is checked, dashed when some are.
    package static func state(of paths: some Sequence<String>, checked: Set<String>) -> GroupCheck {
        var total = 0
        var count = 0
        for path in paths {
            total += 1
            if checked.contains(path) { count += 1 }
        }
        if count == 0 { return .none }
        return count == total ? .all : .some
    }

    /// A click on a group's box: checks every file, or clears them all when every one already is.
    package static func toggled(_ paths: [String], in checked: Set<String>) -> Set<String> {
        paths.allSatisfy(checked.contains) ? checked.subtracting(paths) : checked.union(paths)
    }

    /// The checks after the files were read again: a path seen before keeps its box, a new one takes
    /// its default.
    ///
    /// - Parameters:
    ///   - checked: The checked paths before.
    ///   - known: Every path listed before.
    ///   - paths: Every path listed now.
    ///   - defaults: The paths checked when first seen.
    /// - Returns: The checked paths among `paths`.
    package static func carried(
        _ checked: Set<String>,
        known: Set<String>,
        into paths: [String],
        defaults: Set<String>
    ) -> Set<String> {
        Set(paths.filter { known.contains($0) ? checked.contains($0) : defaults.contains($0) })
    }
}

extension ReviewFile {
    /// The entry of a Git screen as the Review trees show it; one without line counts is binary.
    package init(_ entry: GitFileEntry) {
        self.init(
            path: entry.path,
            oldPath: entry.oldPath,
            kind: entry.kind,
            additions: entry.additions ?? 0,
            deletions: entry.deletions ?? 0,
            unreadable: entry.additions == nil ? .binary : nil
        )
    }
}
