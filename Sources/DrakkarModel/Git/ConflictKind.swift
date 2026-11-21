#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A side of a stopped merge or rebase, named the same for both, whichever one git calls ours.
package enum ConflictSide: Codable, Sendable, Hashable, CaseIterable {
    /// The branch it runs on (``GitOperation/branch``): the one checked out for a merge, the one replayed
    /// for a rebase.
    case branch
    /// What comes in (``GitOperation/incoming``): the branch merged, or the one rebased onto.
    case incoming

    /// Returns the index stage that holds this side's version of a file `stop` could not merge.
    ///
    /// The one place where Drakkar's sides become git's: a merge and a cherry-pick keep the branch checked out,
    /// so it is ours (stage 2) and what comes in is theirs (stage 3); a rebase checks out what it replays onto and
    /// replays the branch's commits on top of it, so git calls that ours and the branch's commit theirs.
    package func stage(at stop: GitOperation) -> Int {
        switch (self, stop.isRebase) {
        case (.branch, false), (.incoming, true): 2
        case (.incoming, false), (.branch, true): 3
        }
    }

    /// Returns the side whose version index stage `stage` (2 or 3) holds at `stop`.
    package static func holding(stage: Int, at stop: GitOperation) -> ConflictSide {
        branch.stage(at: stop) == stage ? .branch : .incoming
    }

    /// The other side.
    package var other: ConflictSide {
        switch self {
        case .branch: .incoming
        case .incoming: .branch
        }
    }
}

/// What a conflict is when no edit of a file resolves it: which choices it offers and what they do.
package enum ConflictKind: Codable, Sendable, Hashable {
    /// The side deleted the file the other one kept or changed; also a file one side added under a name of its
    /// own, as after a rename the other side deleted.
    case deletedOnOneSide(ConflictSide)
    /// Both sides deleted the file, as when each renamed it apart.
    case deletedOnBoth
    /// A file only one side's version of can stay: binary, larger than is read as text, or not UTF-8.
    case whole
    /// A text file git merged without markers, as `.gitattributes` asks: the work tree holds one side.
    case unmarkedText
    /// A symbolic link both sides changed.
    case link
    /// A submodule both sides moved to commits of their own.
    case submodule
    /// One side has a file `name`, the other a folder `name/`: git moved the file aside to the path of the
    /// conflict, `name~<label>`, and staged the folder's files as they are.
    case fileAgainstFolder(name: String, fileSide: ConflictSide)
    /// One side has a file `name`, the other a link of that name: the link stays at `name` and the file moves
    /// to `name~<label>`; the two paths are one conflict.
    case fileAgainstLink(name: String, fileSide: ConflictSide)

    /// The choices that resolve it, in the order they are offered.
    package var choices: [ConflictChoice] {
        switch self {
        case .deletedOnOneSide: [.keep, .delete]
        case .deletedOnBoth: [.delete]
        case .whole, .unmarkedText, .link, .submodule: [.accept(.branch), .accept(.incoming)]
        case .fileAgainstFolder: [.keepFile, .keepFolder]
        case .fileAgainstLink: [.keepFile, .keepLink]
        }
    }

    /// Returns the choice that takes what `side` did: its deletion, its file, folder or link, its version.
    package func choice(accepting side: ConflictSide) -> ConflictChoice {
        switch self {
        case .deletedOnOneSide(let deleting): side == deleting ? .delete : .keep
        case .deletedOnBoth: .delete
        case .whole, .unmarkedText, .link, .submodule: .accept(side)
        case .fileAgainstFolder(_, let fileSide): side == fileSide ? .keepFile : .keepFolder
        case .fileAgainstLink(_, let fileSide): side == fileSide ? .keepFile : .keepLink
        }
    }
}

/// A way to resolve a conflict no edit of a file resolves.
package enum ConflictChoice: Codable, Sendable, Hashable {
    /// Keeps the file a side deleted, as the work tree holds it.
    case keep
    /// Deletes the file.
    case delete
    /// Takes the side's version: its file, link or submodule commit.
    case accept(ConflictSide)
    /// Keeps the file and removes the folder or link of its name.
    case keepFile
    /// Keeps the folder and removes the file.
    case keepFolder
    /// Keeps the link and removes the file.
    case keepLink
}

extension ConflictKind {
    /// Modes of a regular file, plain and executable.
    private static let regularFile: Set<String> = ["100644", "100755"]
    private static let linkMode = "120000"
    private static let submoduleMode = "160000"

    /// Returns the kind of each of `terminal`, the unmerged entries no edit of a file resolves, by path.
    ///
    /// - Parameters:
    ///   - terminal: The entries to tell apart.
    ///   - entries: Every unmerged entry of the stop: a file against a link is two of them.
    ///   - stop: The stop, which says whose side each stage is.
    ///   - folders: The names of ``ownerNames(of:)`` that are a folder in the work tree or in the index.
    ///   - texts: The paths both of whose sides read as text.
    /// - Returns: A kind for each of `terminal`.
    package static func kinds(
        of terminal: [UnmergedEntry],
        among entries: [UnmergedEntry],
        at stop: GitOperation,
        folders: Set<String>,
        texts: Set<String>
    ) -> [String: ConflictKind] {
        let byPath = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var kinds: [String: ConflictKind] = [:]
        // A pair is found from its file, whichever of the two comes first.
        for entry in terminal {
            guard let fileStage = onlySide(of: entry) else { continue }
            let fileSide = ConflictSide.holding(stage: fileStage, at: stop)
            // The longest name first: a label may hold `~` too, as a rebase's commit subject.
            for name in ownerNames(of: entry.path).reversed() {
                if folders.contains(name) {
                    kinds[entry.path] = .fileAgainstFolder(name: name, fileSide: fileSide)
                    break
                }
                if let link = byPath[name], let linkStage = onlySide(of: link), linkStage != fileStage,
                    link.mode(at: linkStage) == linkMode, regularFile.contains(entry.mode(at: fileStage))
                {
                    let kind = ConflictKind.fileAgainstLink(name: name, fileSide: fileSide)
                    kinds[entry.path] = kind
                    kinds[name] = kind
                    break
                }
            }
        }
        for entry in terminal where kinds[entry.path] == nil {
            kinds[entry.path] = kind(of: entry, at: stop, isText: texts.contains(entry.path))
        }
        return kinds
    }

    /// Returns the names a path of a file git moved aside may stand for: what comes before each of its `~`.
    ///
    /// git names the file `<name>~<label>`, the label a branch (`HEAD`, `feature_pty`) or a rebase's commit
    /// (`6b1d951 (Drop the legacy path)`); the name may hold a `~` of its own.
    package static func ownerNames(of path: String) -> [String] {
        path.indices.filter { path[$0] == "~" }.compactMap { tilde in
            let name = String(path[..<tilde])
            return name.isEmpty || name.hasSuffix("/") ? nil : name
        }
    }

    /// The kind of an entry that is no file against a folder or a link.
    private static func kind(of entry: UnmergedEntry, at stop: GitOperation, isText: Bool) -> ConflictKind {
        switch (entry.has(stage: 2), entry.has(stage: 3)) {
        case (false, false): return .deletedOnBoth
        case (false, true): return .deletedOnOneSide(.holding(stage: 2, at: stop))
        case (true, false): return .deletedOnOneSide(.holding(stage: 3, at: stop))
        case (true, true): break
        }
        let modes = [entry.oursMode, entry.theirsMode]
        if entry.isSubmodule || modes.contains(submoduleMode) { return .submodule }
        if modes.contains(linkMode) { return .link }
        return isText ? .unmarkedText : .whole
    }

    /// The one of stages 2 and 3 that holds the entry; `nil` when both or neither do.
    private static func onlySide(of entry: UnmergedEntry) -> Int? {
        switch (entry.has(stage: 2), entry.has(stage: 3)) {
        case (true, false): 2
        case (false, true): 3
        default: nil
        }
    }
}
