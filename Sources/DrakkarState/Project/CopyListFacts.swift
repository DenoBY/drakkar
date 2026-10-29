import DrakkarCore
import Foundation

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

/// What the main checkout says about the lines of a copy list and the presets
/// (``ProjectStore/copyListFacts(for:)``).
package struct CopyListFacts: Sendable, Hashable {
    /// The lines asked about that may be synced, as given: one path (no glob, no `!`) git ignores.
    package var syncable: Set<String>
    /// Every preset, in the agents' order.
    package var presets: [PresetFacts]
    /// The normalized paths of the presets and lines asked about that the main checkout has and git
    /// neither tracks nor ignores: synced, new workspaces do not get them.
    package var visibleToGit: Set<String>
    /// Those of ``visibleToGit`` that are synced lines an agent saved
    /// (``WorkspaceSettingsSnapshot/pendingSync``): they wait for the user's Allow.
    package var awaitingAllow: Set<String>

    package init(
        syncable: Set<String> = [],
        presets: [PresetFacts] = [],
        visibleToGit: Set<String> = [],
        awaitingAllow: Set<String> = []
    ) {
        self.syncable = syncable
        self.presets = presets
        self.visibleToGit = visibleToGit
        self.awaitingAllow = awaitingAllow
    }

    /// True when the main checkout has `path` and git neither tracks nor ignores it.
    package func isVisibleToGit(_ path: String) -> Bool {
        visibleToGit.contains(WorkspaceCopyList.normalizedPath(path))
    }

    /// True when the synced line `path` an agent saved waits for the user's Allow: git still sees it.
    package func awaitsAllow(_ path: String) -> Bool {
        awaitingAllow.contains(WorkspaceCopyList.normalizedPath(path))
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
