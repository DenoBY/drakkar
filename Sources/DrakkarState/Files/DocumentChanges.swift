import Observation

/// The lines of an open file changed since the version its copy is compared with.
@Observable
package final class DocumentChanges {
    /// Lines changed against the base the copy is compared with.
    package internal(set) var summary: FileChangeSummary?

    /// What ``summary`` compares the buffer with; `nil` outside git or when git could not say.
    @ObservationIgnored var base: ChangeBase?
    @ObservationIgnored var baseReads = LatestWins()
    /// The commits a refresh of the tree last read ``base`` at.
    @ObservationIgnored var baseCommits: ChangeBaseCommits?
    @ObservationIgnored var runs = LatestWins()
    /// The pending diff of the buffer, coalescing a burst of keystrokes.
    @ObservationIgnored var task: Task<Void, Never>?
}
