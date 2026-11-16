#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The lines of the copy list every machine of a project keeps the same, such as its skills: the replica of the shared
/// settings brings them to each machine, whose own list holds the rest (``ProjectPreferences/copyPaths``).
///
/// A file of these lines on two machines is compared, and Send or Update puts one machine's version on the others; a
/// line of a machine's own list is never compared.
package struct SharedCopyList: Sendable, Hashable, Codable {
    /// Gitignore patterns cloned once into each new workspace and agent copy.
    package var copy: [String]
    /// Paths synced, normalized (``WorkspaceCopyList/normalizedPath(_:)``).
    package var sync: [String]
    /// Presets no machine syncs on its own any more: a shared preset line removed, or kept on one machine only.
    package var removedPresets: [String]
    /// True when `.drakkar/workspace/` is among the files kept the same: its row stands with the shared lines.
    ///
    /// Only where it shows changes: Drakkar brings the folder into every copy itself.
    package var drakkarFolder: Bool

    package init(copy: [String] = [], sync: [String] = [], removedPresets: [String] = [], drakkarFolder: Bool = false) {
        self.copy = copy
        self.sync = sync
        self.removedPresets = removedPresets
        self.drakkarFolder = drakkarFolder
    }

    private enum CodingKeys: String, CodingKey {
        case copy, sync, removedPresets, drakkarFolder
    }

    /// Reads what it can: a field this Drakkar cannot read is empty, not a lost list.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        copy = (try? container.decodeIfPresent([String].self, forKey: .copy)) ?? []
        sync = (try? container.decodeIfPresent([String].self, forKey: .sync)) ?? []
        removedPresets = (try? container.decodeIfPresent([String].self, forKey: .removedPresets)) ?? []
        drakkarFolder = (try? container.decodeIfPresent(Bool.self, forKey: .drakkarFolder)) ?? false
    }

    /// True when no line is shared and nothing is removed.
    package var isEmpty: Bool {
        copy.isEmpty && sync.isEmpty && removedPresets.isEmpty && !drakkarFolder
    }

    /// The lines with their modes, the synced first, each in the list's order.
    package var rows: [CopyRow] {
        sync.map { CopyRow(path: $0, mode: .sync) } + copy.map { CopyRow(path: $0, mode: .copy) }
    }

    /// Makes the list of `rows`, synced paths normalized, a line named twice once.
    package init(rows: [CopyRow], removedPresets: [String] = [], drakkarFolder: Bool = false) {
        var copy: [String] = []
        var sync: [String] = []
        for row in rows {
            switch row.mode {
            case .copy where !copy.contains(row.path): copy.append(row.path)
            case .sync:
                let path = WorkspaceCopyList.normalizedPath(row.path)
                if !path.isEmpty, !sync.contains(path) { sync.append(path) }
            default: break
            }
        }
        var removed: [String] = []
        for path in removedPresets.map(WorkspaceCopyList.normalizedPath) where !removed.contains(path) {
            removed.append(path)
        }
        self.init(
            copy: copy.filter { !sync.contains(WorkspaceCopyList.normalizedPath($0)) },
            sync: sync,
            removedPresets: removed,
            drakkarFolder: drakkarFolder
        )
    }

    /// True when the list has the line `line`: the same pattern, or the same path once normalized for a synced one.
    package func contains(_ line: String) -> Bool {
        copy.contains(line) || sync.contains(WorkspaceCopyList.normalizedPath(line))
            || copy.contains { WorkspaceCopyList.normalizedPath($0) == WorkspaceCopyList.normalizedPath(line) }
    }

    /// The copy list a machine works with: these lines, then those of its own list that are not among them.
    ///
    /// A preset either list removed is removed, unless a line of either names it.
    ///
    /// - Parameter own: The machine's own list.
    /// - Returns: The lines new workspaces and agent copies there get.
    package func joined(with own: WorkspaceCopyList) -> WorkspaceCopyList {
        let mine = own.without(self)
        return WorkspaceCopyList(
            copied: copy + mine.copied,
            synced: sync + mine.synced,
            removedPresets: removedPresets + own.removedPresets,
            presets: own.presets
        )
    }
}

extension WorkspaceCopyList {
    /// The list without the lines `shared` has: a machine's own list never holds a line all machines share, so a
    /// line shared while another machine kept one of its name is one line there.
    package func without(_ shared: SharedCopyList) -> WorkspaceCopyList {
        guard !shared.isEmpty else { return self }
        return WorkspaceCopyList(
            copied: copied.filter { !shared.contains($0) },
            synced: synced.filter { !shared.contains($0) },
            removedPresets: removedPresets,
            presets: presets
        )
    }
}
