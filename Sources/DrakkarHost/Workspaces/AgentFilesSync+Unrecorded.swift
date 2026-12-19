import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

extension AgentFilesSync {
    /// The synced files in `roots` of a copy without a record that `base` lacks or has otherwise: with no snapshot
    /// nothing tells whose edits they are, and no carry takes them.
    ///
    /// A file git tracks in the copy is left out, as its history holds it; git is asked only when files differ. When
    /// either side holds a link, both are compared by what their links lead to: a `.claude` the user points elsewhere
    /// holds the same files as the copy made through it, and an edit through a copy's link is already where it leads.
    ///
    /// - Throws: `AgentFilesError` when a side or git could not be read: edits may be there.
    package func unrecordedDifferences(of copy: URL, from base: URL, roots: [String]) async throws(AgentFilesError)
        -> [String]
    {
        guard let set = agents.fileSet(syncing: roots)?.with(roots: roots) else { return [] }
        let differing: [String]
        do throws(AgentFileTree.Failure) {
            var based = try tree.scan(base, roots: roots, set: set)
            var copied = try tree.scan(copy, roots: roots, set: set)
            if based.values.contains(where: \.isLink) || copied.values.contains(where: \.isLink) {
                based = try tree.scanFollowingLinks(base, roots: roots, set: set)
                copied = try tree.scanFollowingLinks(copy, roots: roots, set: set)
            }
            differing = AgentFileChange.changes(from: based, to: copied).filter { $0.kind != .deleted }.map(\.path)
        } catch {
            throw error == .tooManyFiles ? .tooManyFiles : .failed(Self.describe(error))
        }
        guard !differing.isEmpty else { return [] }
        let tracked = Set(try await gitCall { try await git.trackedFiles(under: differing, in: copy) })
        return differing.filter { !tracked.contains($0) }
    }
}

extension AgentFileState {
    fileprivate var isLink: Bool { kind == .link }
}

extension AgentFileTree {
    /// The agent files under `folder` in `roots` as ``scan(_:roots:set:)`` reads them, but each link followed to the
    /// files it leads to, which are read under the link's path; a link that leads nowhere is read as the link.
    ///
    /// Only for comparing: nothing is written, and what a link leads to may lie outside `folder`.
    ///
    /// - Throws: `Failure.tooManyFiles` past ``fileLimit``; `Failure.io` naming the first path that could not be read.
    func scanFollowingLinks(_ folder: URL, roots: [String], set: AgentFileSet) throws(Failure)
        -> [String: AgentFileState]
    {
        var found: [String: AgentFileState] = [:]
        for root in roots {
            try follow(root, in: folder, set: set, above: [], into: &found)
        }
        return found
    }

    /// Reads `relative` under `folder` through its links into `found`; `above` holds the real paths of the folders it
    /// lies in, as a link back to one of them would loop.
    private func follow(
        _ relative: String,
        in folder: URL,
        set: AgentFileSet,
        above: Set<String>,
        into found: inout [String: AgentFileState]
    ) throws(Failure) {
        guard set.carries(relative) else { return }
        let full = Self.path(relative, in: folder)
        guard let real = PathKey.realIfPresent(full) else {
            if let link = state(atPath: full) { try add(link, at: relative, to: &found) }
            return
        }
        var info = stat()
        guard lstat(real, &info) == 0 else { throw .io("cannot read \(relative): \(String(cString: strerror(errno)))") }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            guard !above.contains(real) else { return }
            for name in try Self.entries(of: real, at: relative) {
                try follow(relative + "/" + name, in: folder, set: set, above: above.union([real]), into: &found)
            }
        case S_IFREG:
            guard let file = state(atPath: real) else { throw .io("cannot read \(relative)") }
            try add(file, at: relative, to: &found)
        default:
            return
        }
    }

    /// The names in the folder at the real path `real`, sorted, but Drakkar's staged files; none for a repository of
    /// its own, as ``scan(_:roots:set:)`` leaves it.
    private static func entries(of real: String, at relative: String) throws(Failure) -> [String] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: real)
        } catch {
            throw .io("cannot read \(relative): \(ErrorText.of(error))")
        }
        guard !names.contains(".git") else { return [] }
        return names.filter { !$0.hasPrefix(stagingPrefix) }.sorted()
    }

    private func add(_ state: AgentFileState, at relative: String, to found: inout [String: AgentFileState])
        throws(Failure)
    {
        guard found.count < Self.fileLimit else { throw .tooManyFiles }
        found[relative] = state
    }
}
