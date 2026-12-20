import Observation

/// What Review keeps of each copy while Drakkar runs, by ``ReviewStore/key(_:)``: what it compares with, the base and
/// project picked, the commit it shows, the file shown last and its folded groups; nothing of it outlives the project.
@MainActor
@Observable
final class ReviewCopyMemory {
    /// The open UNVERSIONED groups of CHANGED FILES per copy key (``ReviewTreeRow/unversionedGroup``), kept
    /// while Drakkar runs; a group never opened starts closed.
    private(set) var unversionedFolds: [String: Set<String>] = [:]
    /// SYNCED FILES, open or closed per copy.
    private(set) var agentFilesFolds = CopyFolds()
    /// Bases picked in the base list, by branch; they last until the project closes.
    var pickedBases: [String: String] = [:]
    /// The project picked in the header of each copy of several repositories: its prefix.
    ///
    /// A copy not in it shows all its projects; a pick lasts until the project closes.
    var pickedProjects: [String: String] = [:]
    /// The comparison chosen per copy; a copy not in it starts from ``ReviewComparison/initial(kind:)``.
    @ObservationIgnored var comparisons: [String: ReviewComparison] = [:]
    /// Bases found per copy, so the switch shows at once when the review comes back to it.
    @ObservationIgnored var foundBases: [String: ReviewBase] = [:]
    /// The commit each copy shows instead of its changes, with the file last shown in it; it stays until the × of its
    /// chip or the project closes.
    @ObservationIgnored var openCommits: [String: OpenCommit] = [:]
    /// The file last selected in each copy the review left.
    @ObservationIgnored var lastFiles: [String: String] = [:]

    /// Opens or closes the UNVERSIONED group `group` of the copy keyed `copy`.
    func setUnversionedOpen(_ isOpen: Bool, group: String, in copy: String) {
        if isOpen {
            unversionedFolds[copy, default: []].insert(group)
        } else {
            unversionedFolds[copy]?.remove(group)
        }
    }

    /// Opens or closes SYNCED FILES of the copy keyed `copy`.
    func setAgentFilesOpen(_ isOpen: Bool, in copy: String) {
        agentFilesFolds.set(isOpen, in: copy)
    }

    /// Drops everything kept for the copy keyed `key`.
    func forget(_ key: String) {
        // A detached copy's picked base is kept by its path.
        if pickedBases[key] != nil { pickedBases[key] = nil }
        if pickedProjects[key] != nil { pickedProjects[key] = nil }
        if unversionedFolds[key] != nil { unversionedFolds[key] = nil }
        var agentFolds = agentFilesFolds
        agentFolds.forget(key)
        if agentFolds != agentFilesFolds { agentFilesFolds = agentFolds }
        comparisons[key] = nil
        foundBases[key] = nil
        lastFiles[key] = nil
        openCommits[key] = nil
    }
}
