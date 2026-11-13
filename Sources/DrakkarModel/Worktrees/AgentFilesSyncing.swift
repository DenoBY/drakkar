#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a copy's agent files go back to: its base's folder and the branch Drakkar compares it with.
package struct AgentFilesBase: Sendable, Hashable, Codable {
    /// The main checkout or the parent workspace.
    package var folder: URL
    /// Its branch, or the commit it is on when detached.
    package var ref: String
    /// The folder of the parent workspace a child was made from when that parent is gone: a record that
    /// names it takes this base instead. `nil` otherwise.
    package var replacing: URL?

    package init(folder: URL, ref: String, replacing: URL? = nil) {
        self.folder = folder
        self.ref = ref
        self.replacing = replacing
    }
}

/// What one check of a copy found.
package enum AgentFilesCheck: Sendable, Hashable, Codable {
    /// The copy has no record: it was made with links, from a workspace without one, or by hand.
    case notSynced
    /// The copy has a record that does not decode, one a newer Drakkar wrote or a broken one: its files
    /// are synced but unread, so nothing goes by itself.
    case unreadRecord
    /// The copy's base is not the one it was made from (its parent went away): nothing goes by itself.
    /// The conflicts still open are given.
    case elsewhere([AgentFileConflict])
    /// No merge either way since the last check; the conflicts still open are given.
    case unchanged([AgentFileConflict])
    case carried(AgentFilesCarry)
    /// Git or the disk failed; the check said nothing about the files.
    case failed
}

/// Why a carry the user asked for did not run.
package enum AgentFilesError: Error, Sendable, Hashable, Codable {
    case notSynced
    /// The base asked for is not the one the copy was made from, at `base`.
    case elsewhere(base: String)
    /// More synced files than a copy may sync.
    case tooManyFiles
    /// Another Drakkar held the repository's carry lock too long.
    case busy
    /// No such conflict is open.
    case noConflict
    case failed(String)
}

/// Carries the edits of a copy's agent files into its base when its branch is merged there, and the
/// base's into the copy when the base's branch is merged into the copy's.
package protocol AgentFilesSyncing: Sendable {
    /// The record of `copy`; `nil` when it is not synced.
    func record(of copy: URL) async -> AgentFilesRecord?

    /// Checks whether a merge either way happened since the last sync and carries the files when one did.
    ///
    /// - Parameters:
    ///   - copy: The workspace or agent copy.
    ///   - base: Where its files go back to.
    ///   - mergedTip: The copy's tip Drakkar saw merged into the base, such as by Review's Merge.
    /// - Returns: What the check found or carried.
    func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck

    /// Carries now, merged or not: for a squash or rebase Drakkar cannot tell from git.
    ///
    /// - Throws: `AgentFilesError`.
    func carry(_ direction: AgentFilesDirection, copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry

    /// Settles one open conflict by joining the base's changes into the copy's file.
    ///
    /// The lines both changed go between conflict markers, whichever way the conflict went. The base's version
    /// becomes the agreed one, so once the user settles the markers a carry into the base takes the copy's file
    /// as it is.
    ///
    /// - Throws: `AgentFilesError`.
    func resolve(_ conflict: AgentFileConflict, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry

    /// Brings the base's edits of `paths` into the copy's files, the lines both changed between conflict
    /// markers, as ``resolve(_:copy:base:)`` does, whether a carry left them open or Merge's check
    /// found them overlapping before anything was carried.
    ///
    /// - Throws: `AgentFilesError`.
    func joinIntoCopy(_ paths: [String], copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry

    /// The copy's and the base's changes since the snapshot, and the agent files a side could not read,
    /// whose changes are left out.
    func summary(of copy: URL) async -> AgentFilesReading

    /// The copy's changes since the snapshot, read without its base; `nil` when the copy is not synced.
    ///
    /// - Throws: `AgentFilesError` when its files, the snapshot or its record could not be read.
    func copyChanges(of copy: URL) async throws(AgentFilesError) -> [AgentFileChange]?

    /// The snapshot's, the copy's and the base's version of one agent file of `copy`.
    func versions(of path: String, copy: URL) async -> AgentFileVersions?

    /// Writes what the user chose for agent files a merge stops on, in one step under the carry lock: each
    /// chosen content into the copy, or the file deleted there, and the base's version as the agreed one, so
    /// that the carry after the merge takes the copy's file as it is.
    ///
    /// Every file is checked before any is written, and nothing is written when the copy's or the base's
    /// file of any of them is no longer the one the choice was made against; a copy's file that already holds
    /// its choice counts as unchanged. A file written in the moment between its check and its write, or a
    /// failed write, stops the writes there: the files before it stay written, and the record says so.
    /// - Returns: The paths whose copy or base changed since; none when every choice was written.
    /// - Throws: `AgentFilesError`, as when a write failed.
    func resolveForMerge(_ resolutions: [AgentFileResolution], copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> [String]
}

/// What the user chose for one agent file a merge stops on, with the copy's and the base's file it was
/// chosen against.
package struct AgentFileResolution: Sendable, Hashable, Codable {
    package var path: String
    /// What the copy's file becomes; `nil` deletes it.
    package var contents: Data?
    /// The copy's file the choice was made against, `nil` when it had none.
    package var copy: Data?
    /// The base's file the choice was made against, `nil` when it had none.
    package var base: Data?

    package init(path: String, contents: Data?, copy: Data?, base: Data?) {
        self.path = path
        self.contents = contents
        self.copy = copy
        self.base = base
    }
}
