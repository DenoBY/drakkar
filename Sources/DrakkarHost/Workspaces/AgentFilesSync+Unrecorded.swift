import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentFilesSync {
    /// The synced files in `roots` of a copy without a record that `base` lacks or has otherwise: with no snapshot
    /// nothing tells whose edits they are, and no carry takes them.
    ///
    /// A file git tracks in the copy is left out, as its history holds it; git is asked only when files differ.
    ///
    /// - Throws: `AgentFilesError` when a side or git could not be read: edits may be there.
    package func unrecordedDifferences(of copy: URL, from base: URL, roots: [String]) async throws(AgentFilesError)
        -> [String]
    {
        guard let set = agents.fileSet(syncing: roots)?.with(roots: roots) else { return [] }
        let differing: [String]
        do throws(AgentFileTree.Failure) {
            let based = try tree.scan(base, roots: roots, set: set)
            let copied = try tree.scan(copy, roots: roots, set: set)
            differing = AgentFileChange.changes(from: based, to: copied).filter { $0.kind != .deleted }.map(\.path)
        } catch {
            throw error == .tooManyFiles ? .tooManyFiles : .failed(Self.describe(error))
        }
        guard !differing.isEmpty else { return [] }
        let tracked = Set(try await gitCall { try await git.trackedFiles(under: differing, in: copy) })
        return differing.filter { !tracked.contains($0) }
    }
}
