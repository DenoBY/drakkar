#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a side holds at a conflict no edit of a file resolves.
package enum ConflictSideContent: Codable, Sendable, Hashable {
    /// No file there: the side deleted it or never had it.
    case deleted
    /// Text changed from the common version; with none, every line counts as added.
    case changed(added: Int, removed: Int)
    /// A file kept whole: binary, larger than is read as text, or not UTF-8.
    case whole(bytes: Int)
    /// A symbolic link to `target`.
    case link(target: String)
    /// A submodule at `hash`; `subject` is the commit's first line when the submodule's folder has it.
    case commit(hash: String, subject: String?)
    /// The file of a file against a folder or a link: its lines when it is text.
    case file(lines: Int?, bytes: Int)
    /// The folder of a file against a folder, with the files staged in it.
    case folder(files: Int)
}

/// The work tree at a conflict as it was when the user was shown it: a choice goes ahead only while it is
/// still so.
package struct ConflictDisk: Codable, Sendable, Hashable {
    /// Each path of the conflict there is in the work tree, by path, with the mode and the object git would
    /// stage for it: a link is read, never followed.
    package var workTree: [String: IndexEntry]
    /// The commit checked out in a submodule's folder; `nil` for no submodule or one not checked out.
    package var submoduleHead: String?
    /// True when a submodule's folder holds changes or files git does not track.
    package var submoduleChanged: Bool
    /// Tracked files of a file-against-folder conflict's folder edited since the stop.
    package var folderEdited: [String]
    /// Files of that folder git does not track, ignored ones too.
    package var folderUntracked: [String]
    /// Repositories of their own in that folder: removing the folder would take their history along.
    package var folderRepositories: [String]

    package init(
        workTree: [String: IndexEntry],
        submoduleHead: String? = nil,
        submoduleChanged: Bool = false,
        folderEdited: [String] = [],
        folderUntracked: [String] = [],
        folderRepositories: [String] = []
    ) {
        self.workTree = workTree
        self.submoduleHead = submoduleHead
        self.submoduleChanged = submoduleChanged
        self.folderEdited = folderEdited
        self.folderUntracked = folderUntracked
        self.folderRepositories = folderRepositories
    }
}

/// A conflict no edit of a file resolves, read for the user to choose how it is resolved: what each side
/// holds and what the work tree does.
///
/// The choice is made against it, so a change since then is caught rather than lost.
package struct ConflictDetails: Codable, Sendable, Hashable {
    package var kind: ConflictKind
    /// The unmerged entries of the conflict as they were read: one, or a link and a file for
    /// ``ConflictKind/fileAgainstLink(name:fileSide:)``.
    package var entries: [UnmergedEntry]
    /// What the branch's side holds.
    package var branch: ConflictSideContent
    /// What the incoming side holds.
    package var incoming: ConflictSideContent
    package var onDisk: ConflictDisk

    package init(
        kind: ConflictKind,
        entries: [UnmergedEntry],
        branch: ConflictSideContent,
        incoming: ConflictSideContent,
        onDisk: ConflictDisk
    ) {
        self.kind = kind
        self.entries = entries
        self.branch = branch
        self.incoming = incoming
        self.onDisk = onDisk
    }

    /// The paths of the conflict, as status lists them.
    package var paths: [String] { entries.map(\.path) }

    /// Returns what `side` holds.
    package func content(on side: ConflictSide) -> ConflictSideContent {
        switch side {
        case .branch: branch
        case .incoming: incoming
        }
    }

    /// The path of the file a file against a folder or a link moved aside, `name~<label>`; `nil` for other kinds.
    package var movedFile: String? {
        switch kind {
        case .fileAgainstFolder: entries.first?.path
        case .fileAgainstLink(let name, _): entries.first { $0.path != name }?.path
        default: nil
        }
    }

    /// Returns the work `choice` loses: paths whose content git keeps nowhere and which the choice moves to the
    /// Trash.
    ///
    /// Empty when nothing is lost, so the choice needs no question.
    ///
    /// A path of the conflict counts when the work tree holds none of its stages, as after an edit since the
    /// stop; a folder given up for its file counts its edited tracked files and every file git does not
    /// track. Keep takes the file as it is, and a submodule's folder is never removed: neither loses anything.
    package func losses(choosing choice: ConflictChoice) -> [String] {
        switch (choice, kind) {
        case (.keep, _), (.accept, .submodule): return []
        case (.keepFile, .fileAgainstFolder): return (onDisk.folderEdited + onDisk.folderUntracked).sorted()
        case (.keepFile, .fileAgainstLink(let name, _)): return unsaved([name])
        default: return unsaved(paths)
        }
    }

    /// The ones of `paths` the work tree holds with content none of their stages has.
    private func unsaved(_ paths: [String]) -> [String] {
        paths.filter { path in
            guard let file = onDisk.workTree[path], let entry = entries.first(where: { $0.path == path }) else {
                return false
            }
            return !entry.stageObjects.contains(file.object)
        }
    }
}
