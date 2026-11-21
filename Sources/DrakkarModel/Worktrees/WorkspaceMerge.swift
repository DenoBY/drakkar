#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Merge into main puts the branch in.
package enum MergeWay: String, Sendable, Hashable, CaseIterable, Codable {
    case mergeCommit
    case squash
    case rebase
}

/// A file the merge stops on.
package struct ConflictFile: Sendable, Hashable, Codable {
    package var path: String
    /// Conflicting places in the file, `nil` when unknown.
    package var conflicts: Int?
    /// True for an agent file (`CLAUDE.md`, `.claude/…`), which git does not merge: Drakkar carries it.
    package var isAgentFile = false

    package init(path: String, conflicts: Int?, isAgentFile: Bool = false) {
        self.path = path
        self.conflicts = conflicts
        self.isAgentFile = isAgentFile
    }
}

/// Why Merge does not run.
package enum MergeRefusal: Sendable, Hashable, Codable {
    /// The parent workspace holds uncommitted changes. Its agent may be working there, so they are not
    /// put aside as the main checkout's are.
    case parentHasUncommittedChanges
    /// The branch adds a symbolic link at an agent root, such as `.claude`, that the target does not
    /// have: git would put it in place of the target's own ignored files there, which would be lost.
    case addsAgentFileLink(path: String, target: String)
    /// A merge, rebase or cherry-pick (`noun`, as ``GitOperation/Kind/noun`` says) stopped halfway in the parent
    /// workspace `parent`: git would merge into it unfinished.
    case parentStopped(parent: String, noun: String)
    /// The branch the workspace was made from is checked out in `place`, another workspace or folder: moving
    /// it would leave that folder's files behind, and merging there would go under its agent.
    case checkedOutElsewhere(branch: String, place: String)
    /// An agent works in the main checkout, named `name`, and the merge would put its files into the stash for
    /// `stash`: gone from the folder meanwhile, they would not come back over what it writes there.
    case targetAgentWorking(name: String, stash: MergeStashReason)

    /// The reason shown in the Merge dialog and its notice.
    package var reason: String {
        switch self {
        case .parentHasUncommittedChanges: "Parent has uncommitted changes — commit first"
        case .addsAgentFileLink(let path, let target):
            "The branch adds \(path) as a link — merging it would replace \(target)'s own \(path) and lose "
                + "its files. Remove the link from the branch first"
        case .parentStopped(let parent, let noun):
            "\(parent) is in the middle of a \(noun) — finish or abort it first"
        case .checkedOutElsewhere(let branch, let place): "\(branch) is checked out in \(place)"
        case .targetAgentWorking(let name, .changes(let paths)):
            "\(name)'s agent is working on \(Self.listed(paths)), which this merge changes — try again "
                + "when it stops"
        case .targetAgentWorking(let name, .staged(let paths)):
            "\(name)'s agent is working, and the merge would put \(name)'s staged changes "
                + "(\(Self.listed(paths))) aside under it — try again when it stops"
        }
    }

    /// Up to three paths, then how many more.
    private static func listed(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? "\(shown) and \(paths.count - 3) more" : shown
    }

    /// The short reason on the right of the Merge row of Review's menu.
    package var note: String {
        switch self {
        case .parentHasUncommittedChanges: "Commit parent first"
        case .addsAgentFileLink: "Remove the link first"
        case .parentStopped(_, let noun):
            switch noun {
            case "merge": "Parent is merging"
            case "rebase": "Parent is rebasing"
            default: "Parent is cherry-picking"
            }
        case .checkedOutElsewhere(_, let place): "Checked out in \(place)"
        case .targetAgentWorking: "Agent is working"
        }
    }
}

extension AgentFileVersions {
    /// The places both sides changed differently, `nil` when their changes join cleanly; a side that is not text, or
    /// gone, overlaps as a whole.
    package var overlaps: Int? {
        guard copy != base else { return nil }
        guard let copy, let base, let mine = Self.text(of: copy), let theirs = Self.text(of: base) else { return 1 }
        var agreed = ""
        if let snapshot {
            guard let read = Self.text(of: snapshot) else { return 1 }
            agreed = read
        }
        let merge = ThreeWayMerge(
            base: DiffDocument.lines(of: agreed),
            mine: DiffDocument.lines(of: mine),
            theirs: DiffDocument.lines(of: theirs)
        )
        let both = merge.differences.count(where: { $0.origin == .both })
        return both > 0 ? both : nil
    }

    /// The largest file read as text, as Review reads a new file.
    package static let largestText = 2_000_000

    /// `data` as text, `nil` when it is larger than ``largestText``, holds a NUL byte or is not UTF-8.
    package static func text(of data: Data) -> String? {
        guard data.count <= largestText, !data.contains(0) else { return nil }
        return String(validating: data, as: UTF8.self)
    }
}

extension AgentFilesError {
    /// Why the synced files were not carried or written, in one sentence for a notice or an agent.
    package var explanation: String {
        switch self {
        case .notSynced: "It has no synced files of its own: it was made before they were copied."
        case .elsewhere(let base): "They belong to \(base), which is not where it merges now."
        case .tooManyFiles: "There are too many synced files to compare."
        case .busy: "Another Drakkar is carrying synced files in this repository. Try again."
        case .noConflict: "The conflict was settled already."
        case .failed(let reason): reason
        }
    }
}
