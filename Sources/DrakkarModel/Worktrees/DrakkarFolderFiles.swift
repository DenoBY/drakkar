#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the repository's `.drakkar/workspace/` holds, and whether git keeps any of it.
package struct DrakkarFolderFiles: Sendable, Hashable {
    /// The files beside `workspace.json`, by path inside the folder (`lib.sh`), sorted: the scripts the
    /// commands run.
    package var scripts: [String]
    /// True when the folder holds a file, `workspace.json` included.
    package var hasFiles: Bool
    /// True when git tracks a file in the folder, `nil` when git could not tell.
    package var isTracked: Bool?
    /// True when git tracks `workspace.json`: deleting it is a change to commit.
    package var isConfigTracked: Bool
    /// True when the folder holds `workspace.json`, whether or not it reads: the settings are not on this Mac.
    package var hasConfig: Bool

    package init(
        scripts: [String] = [],
        hasFiles: Bool = false,
        isTracked: Bool? = false,
        isConfigTracked: Bool = false,
        hasConfig: Bool = false
    ) {
        self.scripts = scripts
        self.hasFiles = hasFiles
        self.isTracked = isTracked
        self.isConfigTracked = isConfigTracked
        self.hasConfig = hasConfig
    }

    /// True when the folder has files and git tracks none of them: Drakkar keeps such a folder out of git
    /// (unless the project's file is Committed) and brings it into every workspace and agent copy.
    package var isUntracked: Bool { hasFiles && isTracked == false }

    /// True when the folder has scripts git does not track and Drakkar keeps it out of git and brings it
    /// into every workspace and agent copy: the settings are on this Mac, or in the project's file Kept local.
    ///
    /// - Parameters:
    ///   - inProjectFile: True when the settings are in `.drakkar/workspace/workspace.json`.
    ///   - keptLocal: True when that file is Kept local.
    /// - Returns: Whether Drakkar carries the folder.
    package func isCarried(inProjectFile: Bool, keptLocal: Bool) -> Bool {
        isUntracked && !scripts.isEmpty && (!inProjectFile || keptLocal)
    }
}
