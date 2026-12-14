#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files of a project that hold its workspace settings, as the host of its machine read them.
package struct WorkspaceSettingsFiles: Codable, Sendable, Hashable {
    /// An agent's copy-list file (``AgentProfile/copyListFile``) and what it holds.
    package struct CopyListFile: Codable, Sendable, Hashable {
        /// Its path from the project root, such as `.worktreeinclude`.
        package var file: String
        /// Its text, invalid UTF-8 replaced.
        package var text: String

        package init(file: String, text: String) {
            self.file = file
            self.text = text
        }
    }

    /// The bytes of `.drakkar/workspace/workspace.json`; `nil` when there is none or it cannot be read.
    package var config: Data?
    /// Why `workspace.json` is there but could not be read (``WorkspaceFilesError/readFailed(path:reason:)``).
    package var configReadFailure: WorkspaceFilesError?
    /// The first of the copy-list files asked for that can be read.
    package var copyList: CopyListFile?
    /// The SHA-256 of every file of `.drakkar/workspace/` but `workspace.json`, by path from the root: what an
    /// approval of commands holds them to.
    package var scripts: [String: String]
    /// The files of settings there are, `workspace.json` and the copy-list files, readable or not, by path from the
    /// root.
    package var present: Set<String>
    /// The names of the root's `.env` files an app loads that name a database
    /// (``SharedDatabaseWarning/databaseEnvFiles(_:)``), for the shared database warning: their texts, secrets and
    /// all, stay on the machine.
    package var databaseEnvFiles: Set<String>

    package init(
        config: Data? = nil,
        configReadFailure: WorkspaceFilesError? = nil,
        copyList: CopyListFile? = nil,
        scripts: [String: String] = [:],
        present: Set<String> = [],
        databaseEnvFiles: Set<String> = []
    ) {
        self.config = config
        self.configReadFailure = configReadFailure
        self.copyList = copyList
        self.scripts = scripts
        self.present = present
        self.databaseEnvFiles = databaseEnvFiles
    }

    /// The bytes of `workspace.json` for a change that must find it unchanged.
    ///
    /// - Returns: `nil` when there is no file.
    /// - Throws: ``WorkspaceFilesError/readFailed(path:reason:)`` when the file is there but cannot be read.
    package func configToChange() throws(WorkspaceFilesError) -> Data? {
        if let configReadFailure { throw configReadFailure }
        return config
    }
}

/// A write of `.drakkar/workspace/workspace.json`, made only while the file holds the bytes the caller read.
package enum WorkspaceConfigWrite: Codable, Sendable, Hashable {
    /// Writes a new file; an existing one is left alone.
    case create(WorkspaceConfig)
    /// Changes the setup, teardown, full setup and copy list, both modes, keeping every other key; with no file
    /// read, a missing file is created.
    case replace(WorkspaceConfigEdit, expecting: Data?)
    /// Deletes the file; `.drakkar/workspace/` stays.
    case remove(expecting: Data)
    /// Puts back the file as it was before a change, for Undo: `nil` deletes the file that was not there.
    case restore(Data?, expecting: Data?)
}

/// What a ``WorkspaceConfigWrite/replace(_:expecting:)`` does to each key of `workspace.json`.
package struct WorkspaceConfigEdit: Codable, Sendable, Hashable {
    package var setup: WorkspaceConfigChange<String>
    package var teardown: WorkspaceConfigChange<String>
    package var fullSetup: WorkspaceConfigChange<String>
    package var copy: WorkspaceConfigChange<[String]>
    package var sync: WorkspaceConfigChange<[String]>
    package var removedPresets: WorkspaceConfigChange<[String]>

    package init(
        setup: WorkspaceConfigChange<String> = .unchanged,
        teardown: WorkspaceConfigChange<String> = .unchanged,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: WorkspaceConfigChange<[String]> = .unchanged,
        sync: WorkspaceConfigChange<[String]> = .unchanged,
        removedPresets: WorkspaceConfigChange<[String]> = .unchanged
    ) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.copy = copy
        self.sync = sync
        self.removedPresets = removedPresets
    }
}

/// Why a Workspace settings file could not be written.
package enum WorkspaceFilesError: Error, Codable, Sendable, Hashable {
    /// `.drakkar/workspace/workspace.json` appeared meanwhile; it is never overwritten.
    case configExists
    /// `.drakkar/workspace/workspace.json` no longer holds the bytes the caller read; it is left as it is.
    case changedMeanwhile
    /// Writing a file failed.
    case writeFailed(path: String, reason: String)
    /// A file that exists could not be read as text; it is left as it was.
    case readFailed(path: String, reason: String)
}

extension WorkspaceFilesError: UserFacingError {
    package var sentence: String {
        switch self {
        case .configExists: "\(WorkspaceConfig.relativePath) appeared meanwhile, so it was left as it is."
        case .changedMeanwhile: "\(WorkspaceConfig.relativePath) changed meanwhile, so it was left as it is."
        case .writeFailed(let path, let reason): "Could not write \(path): \(reason)"
        case .readFailed(let path, let reason): "Could not read \(path), so it was left as it was: \(reason)"
        }
    }
}

/// The files of the projects' workspace settings on a machine.
package protocol WorkspaceSettingsStore: Sendable {
    /// Reads the files of a project's workspace settings.
    ///
    /// - Parameters:
    ///   - project: The project's root.
    ///   - copyListFiles: The agents' copy-list files to look for, in order (``AgentRegistry/copyListFiles``).
    /// - Returns: What the files hold.
    /// - Throws: When the machine cannot be asked.
    func files(of project: URL, copyListFiles: [String]) async throws -> WorkspaceSettingsFiles

    /// Writes `.drakkar/workspace/workspace.json` of a project while it holds what the write expects.
    ///
    /// Writes of the file run one at a time, so of two that read the same bytes only the first is written.
    ///
    /// - Parameters:
    ///   - write: What to write.
    ///   - project: The project's root.
    /// - Returns: The bytes written, `nil` when the file was deleted.
    /// - Throws: ``WorkspaceFilesError``; when the machine cannot be asked, its error.
    @discardableResult
    func write(_ write: WorkspaceConfigWrite, in project: URL) async throws -> Data?

    /// Reads whether a repository's `info/exclude` keeps `.drakkar/workspace/` out of git ("Kept local").
    ///
    /// - Parameter excludeFile: The repository's `info/exclude`, as its git names it; it may not exist.
    /// - Returns: What the file says; a file that cannot be read says nothing.
    /// - Throws: When the machine cannot be asked.
    func excludedDrakkarFolder(excludeFile: URL) async throws -> ExcludedDrakkarFolder

    /// Edits a repository's `info/exclude`, leaving every other line as it was.
    ///
    /// Edits run one at a time. A symlinked file is written at its target, with the target's permissions. A file
    /// that exists but is no UTF-8 text, or that changes between the read and the write, is not touched.
    ///
    /// - Parameters:
    ///   - edit: What to add or remove.
    ///   - excludeFile: The repository's `info/exclude`, as its git names it; it may not exist.
    /// - Throws: ``WorkspaceFilesError/readFailed(path:reason:)`` or ``WorkspaceFilesError/writeFailed(path:reason:)``;
    ///   when the machine cannot be asked, its error.
    func edit(_ edit: ExcludeEdit, excludeFile: URL) async throws

    /// Looks up what each copy pattern finds in the main checkout, for the counts in the list.
    ///
    /// A glob is matched in its own folder only (`.env*` → the root's `.env` files); that is what the list shows,
    /// while the copy itself lets git match the patterns.
    ///
    /// - Throws: When the machine cannot be asked.
    func copyMatches(_ patterns: [String], in project: URL) async throws -> [String: CopyMatch]

    /// Returns the files under a project's `.drakkar/workspace/`, by path from the root (`.drakkar/workspace/lib.sh`),
    /// `workspace.json` too, sorted.
    ///
    /// Links are followed; the list stops at a thousand files. Finder's `.DS_Store` is no file of the folder's.
    ///
    /// - Throws: When the machine cannot be asked.
    func drakkarFolderFiles(in project: URL) async throws -> [String]

    /// Returns the usual heavy untracked folders and files (`vendor`, `node_modules`, `.env`, `.venv`) of the main
    /// checkout that git ignores and `copy` does not name, with their sizes when counted in time.
    ///
    /// - Parameters:
    ///   - project: Root of the main checkout.
    ///   - copy: The project's copy list.
    /// - Returns: The entries in that order; none when git cannot tell.
    /// - Throws: When the machine cannot be asked.
    func notCopied(in project: URL, copy: [String]) async throws -> [NotCopiedEntry]

    /// Returns those of `paths`, relative to the project, that its main checkout has and git neither tracks nor
    /// ignores.
    ///
    /// A folder with any tracked file counts as tracked. When git cannot tell, none is.
    ///
    /// - Throws: When the machine cannot be asked.
    func visibleToGit(_ paths: [String], in project: URL) async throws -> Set<String>
}

/// A folder or file of the main checkout a new workspace does not get: git ignores it and the copy
/// list does not name it.
package struct NotCopiedEntry: Sendable, Hashable, Codable {
    /// The name as it is on disk, such as `Vendor`.
    package var name: String
    package var isFolder: Bool
    /// The size of its files, `nil` when they could not be counted in time.
    package var bytes: Int64?

    package init(name: String, isFolder: Bool, bytes: Int64?) {
        self.name = name
        self.isFolder = isFolder
        self.bytes = bytes
    }
}

/// An edit of a repository's `info/exclude`.
package enum ExcludeEdit: Sendable, Hashable, Codable {
    /// Adds or removes the line that keeps `.drakkar/workspace/` out of git; removing takes every line that names it
    /// or the whole `.drakkar`.
    case drakkarFolder(excluded: Bool)
    /// Removes the exact line Drakkar writes for `.drakkar/workspace/`; the user's own lines stay.
    case removeDrakkarLine
    /// Adds `/<folder>/` unless an equivalent line is there: a folder relative to the root, such as `.worktrees`.
    case folder(String)
    /// Adds the line that names exactly the file or folder at a path of the root, such as `CLAUDE.local.md`; a path
    /// with a line break is refused.
    case path(String)
    /// Adds the line that keeps the folders a teardown moves `.drakkar/workspace/` aside into out of git.
    case setAsideScripts
}

/// What a repository's `info/exclude` says of `.drakkar/workspace/`.
package struct ExcludedDrakkarFolder: Sendable, Hashable, Codable {
    /// True when a line keeps the folder out of git.
    package var isExcluded: Bool
    /// True when a line of the user's own does: any line naming the folder or the whole `.drakkar` but the exact one
    /// Drakkar writes.
    package var byOwnLine: Bool

    package init(isExcluded: Bool, byOwnLine: Bool) {
        self.isExcluded = isExcluded
        self.byOwnLine = byOwnLine
    }
}
