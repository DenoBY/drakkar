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

    package init(
        config: Data? = nil,
        configReadFailure: WorkspaceFilesError? = nil,
        copyList: CopyListFile? = nil,
        scripts: [String: String] = [:],
        present: Set<String> = []
    ) {
        self.config = config
        self.configReadFailure = configReadFailure
        self.copyList = copyList
        self.scripts = scripts
        self.present = present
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
}
