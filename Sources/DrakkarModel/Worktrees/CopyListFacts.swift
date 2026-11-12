#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A preset as the project's main checkout has it, for the copy list of Workspace settings.
package struct PresetFacts: Sendable, Hashable {
    package var preset: SyncPreset
    /// True when the main checkout has a file or folder there.
    package var exists: Bool
    /// True when git ignores it, so it may be synced.
    package var isIgnored: Bool

    package init(preset: SyncPreset, exists: Bool, isIgnored: Bool) {
        self.preset = preset
        self.exists = exists
        self.isIgnored = isIgnored
    }

    /// True when the project has it out of git: the list shows it, synced unless the user changed that.
    package var isAvailable: Bool { exists && isIgnored }
}

/// What the main checkout says about the lines of a copy list and the presets, as the Mac's window and a server's
/// engine read them of a project on its machine's disk.
package struct CopyListFacts: Sendable, Hashable {
    /// The lines asked about that may be synced, as given: one path (no glob, no `!`) git ignores.
    package var syncable: Set<String>
    /// Every preset, in the agents' order.
    package var presets: [PresetFacts]
    /// The presets and one-path lines git sees: synced, new workspaces do not get them.
    ///
    /// Their normalized paths, of those asked about that the main checkout has and git neither tracks nor
    /// ignores. A copied line's own files are
    /// ``copyVisibleToGit``.
    package var visibleToGit: Set<String>
    /// The files git sees of each copied line, by the line as written: an agent may commit them.
    ///
    /// The untracked files and folders the line brings into new workspaces that git does not ignore
    /// (as a workspace's copy finds them). A line without such files is not here.
    package var copyVisibleToGit: [String: [String]]
    /// Those of ``visibleToGit`` that are synced lines an agent saved
    /// (``WorkspaceSettingsSnapshot/pendingSync``): they wait for the user's Allow.
    package var awaitingAllow: Set<String>
    /// The copied lines of ``copyVisibleToGit`` an agent saved (``WorkspaceSettingsSnapshot/pendingCopy``),
    /// as written: they wait for the user's Allow.
    package var copyAwaitingAllow: Set<String>

    package init(
        syncable: Set<String> = [],
        presets: [PresetFacts] = [],
        visibleToGit: Set<String> = [],
        copyVisibleToGit: [String: [String]] = [:],
        awaitingAllow: Set<String> = [],
        copyAwaitingAllow: Set<String> = []
    ) {
        self.syncable = syncable
        self.presets = presets
        self.visibleToGit = visibleToGit
        self.copyVisibleToGit = copyVisibleToGit
        self.awaitingAllow = awaitingAllow
        self.copyAwaitingAllow = copyAwaitingAllow
    }

    /// True when the main checkout has `path` and git neither tracks nor ignores it.
    package func isVisibleToGit(_ path: String) -> Bool {
        visibleToGit.contains(WorkspaceCopyList.normalizedPath(path))
    }

    /// The files of the copied line `line`, as written, that git sees: none when it has none or was not
    /// asked about.
    package func visiblePaths(copyLine line: String) -> [String] {
        copyVisibleToGit[line] ?? []
    }

    /// True when the synced line `path` an agent saved waits for the user's Allow: git still sees it.
    package func awaitsAllow(_ path: String) -> Bool {
        awaitingAllow.contains(WorkspaceCopyList.normalizedPath(path))
    }

    /// True when the copied line `line` an agent saved, compared as written, waits for the user's Allow:
    /// git still sees files it names.
    package func awaitsAllow(copyLine line: String) -> Bool {
        copyAwaitingAllow.contains(line)
    }

    /// True when the line `path` may be synced; a line not asked about may not.
    package func canSync(_ path: String) -> Bool {
        syncable.contains(path)
    }

    /// The preset at `path`, normalized or not; `nil` for a line that is none.
    package func preset(_ path: String) -> PresetFacts? {
        let normalized = WorkspaceCopyList.normalizedPath(path)
        return presets.first { $0.preset.path == normalized }
    }

    /// The presets synced without a line that the project has untracked: the list shows them as synced
    /// lines, those git does not ignore with a warning.
    package func shownPresets(of list: WorkspaceCopyList) -> [SyncPreset] {
        let implicit = Set(list.implicitPresets.map(\.path))
        return presets.filter {
            ($0.isAvailable || visibleToGit.contains($0.preset.path)) && implicit.contains($0.preset.path)
        }
        .map(\.preset)
    }

    /// The presets Add file or folder suggests: the project has them out of git, and they are not in the
    /// list, as lines or synced without one, such as one the user removed.
    package func suggestedPresets(for list: WorkspaceCopyList) -> [SyncPreset] {
        let removed = Set(list.removedPresets)
        return presets.filter { $0.isAvailable && removed.contains($0.preset.path) }.map(\.preset)
    }
}

/// A copied line of the copy list and the files of the main checkout it names that git sees.
package struct CopyLinePaths: Sendable, Hashable {
    /// The line as the list keeps it, such as `.env*`.
    package var line: String
    /// Paths relative to the root, sorted; a folder matched whole ends with `/`.
    package var paths: [String]

    package init(line: String, paths: [String]) {
        self.line = line
        self.paths = paths
    }
}
