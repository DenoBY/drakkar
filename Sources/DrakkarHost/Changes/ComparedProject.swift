import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ComparedProject: Sendable {
    let place: CopyProject
    let branch: String?
    /// `nil` for what is not committed.
    let comparedWith: String?
    let files: [FileChange]

    var target: DiffTarget { comparedWith.map { .sinceMergeBase(base: $0) } ?? .workingTree }

    var shownFiles: [FileChange] { files.map(place.prefixed) }

    /// The change of the file the folder's list names `path`, byte for byte: two spellings of a name are two files.
    func change(ofListed path: String) -> FileChange? {
        guard path.utf8.starts(with: place.prefix.utf8) else { return nil }
        let own = path.utf8.dropFirst(place.prefix.utf8.count)
        return files.first { $0.path.utf8.elementsEqual(own) }
    }
}
