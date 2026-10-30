import DrakkarCore
import DrakkarServices

/// What Resolve conflict and its questions say about a conflict no edit of a file resolves.
extension OperationText {
    /// A piece of a sentence of Resolve conflict, which the window sets in its own font.
    package enum Part: Sendable, Hashable {
        case words(String)
        /// A path, a link's target or a size, set in mono: `config/`, `docs/start.md`, `21 B`.
        case name(String)
        /// A commit's short hash, in muted mono.
        case hash(String)
        /// Lines added and removed, in green and red: `+1 −1`.
        case counts(added: Int, removed: Int)
    }

    /// Returns the path the window names the conflict by: a file against a folder or a link by the name both
    /// want, not by the one git moved the file to.
    package static func conflictPath(_ details: ConflictDetails) -> String {
        switch details.kind {
        case .fileAgainstFolder(let name, _), .fileAgainstLink(let name, _): name
        default: details.paths.first ?? ""
        }
    }

    /// Returns what the conflict is, naming each side by its branch.
    ///
    /// `main deleted it; feature/pty changed it.`
    package static func conflictLead(_ details: ConflictDetails, of operation: GitOperation) -> [Part] {
        let name = { (side: ConflictSide) in sideName(side, of: operation) }
        switch details.kind {
        case .deletedOnOneSide(let side):
            return [.words("\(name(side)) deleted it; \(name(side.other)) changed it.")]
        case .deletedOnBoth:
            return [.words("\(name(.branch)) and \(name(.incoming)) both deleted it.")]
        case .whole:
            return [.words("Both changed it. It is binary, so git can’t combine the two.")]
        case .unmarkedText:
            return [.words("Both changed it.")]
        case .link:
            return [.words("Both changed where this link points.")]
        case .submodule:
            return [.words("Both moved the submodule \(conflictPath(details)), to different commits.")]
        case .fileAgainstFolder(let file, let side):
            return [
                .words("\(name(side)) has a file "), .name(file), .words(", \(name(side.other)) a folder "),
                .name(file + "/"), .words(". Only one can stay."),
            ]
        case .fileAgainstLink(let file, let side):
            return [
                .words("\(name(side)) has a file "), .name(file), .words(", \(name(side.other)) a link "),
                .name(file), .words(". Only one can stay."),
            ]
        }
    }

    /// Returns what a side holds at a conflict of `kind`: `deleted`, `changed +1 −1`, `binary · 21 B`,
    /// `link → docs/start.md`, `commit 6b1d951 Drop the legacy socket path`, `file config · 1 line`,
    /// `folder config/ · 1 file`.
    package static func sideContent(_ content: ConflictSideContent, in kind: ConflictKind) -> [Part] {
        let name =
            switch kind {
            case .fileAgainstFolder(let name, _), .fileAgainstLink(let name, _): name
            default: ""
            }
        switch content {
        case .deleted:
            return [.words("deleted")]
        case .changed(let added, let removed):
            return [.words("changed "), .counts(added: added, removed: removed)]
        case .whole(let bytes):
            return [.words("binary · "), .name(size(bytes))]
        case .link(let target):
            return [.words("link → "), .name(target)]
        case .commit(let hash, let subject):
            return [.words("commit "), .hash(GitText.short(hash))] + (subject.map { [.words(" " + $0)] } ?? [])
        case .file(let lines?, _):
            return [.words("file "), .name(name), .words(" · " + GitText.count(lines, "line"))]
        case .file(nil, let bytes):
            return [.words("file "), .name(name), .words(" · "), .name(size(bytes))]
        case .folder(let files):
            return [.words("folder "), .name(name + "/"), .words(" · " + GitText.count(files, "file"))]
        }
    }

    /// Returns the button of `choice`: `Keep`, `Delete`, `Accept main`, `Keep file`, `Keep folder`, `Keep link`.
    package static func choiceTitle(_ choice: ConflictChoice, of operation: GitOperation) -> String {
        switch choice {
        case .keep: "Keep"
        case .delete: "Delete"
        case .accept(let side): "Accept \(sideName(side, of: operation))"
        case .keepFile: "Keep file"
        case .keepFolder: "Keep folder"
        case .keepLink: "Keep link"
        }
    }

    /// Paths a question lists before it counts the rest.
    private static let listedLosses = 10

    /// Returns the question `choice` asks before it removes `losses`, work no side keeps.
    ///
    /// - Parameters:
    ///   - choice: The choice that asks.
    ///   - losses: What it loses (``ConflictDetails/losses(choosing:)``), not empty.
    ///   - details: The conflict.
    ///   - operation: The stop.
    /// - Returns: `Delete daemon/helper.py?`, `Replace assets/Drakkar.icns?` or `Delete folder config/?`, what
    ///   is lost and the red button.
    package static func question(
        choosing choice: ConflictChoice,
        losing losses: [String],
        in details: ConflictDetails,
        of operation: GitOperation
    ) -> ConflictQuestion {
        let stopped = "after the \(operation.isMerge ? "merge" : "rebase") stopped"
        let file = losses.count == 1 ? losses[0] : conflictPath(details)
        switch (choice, details.kind) {
        case (.accept(let side), _):
            let name = sideName(side, of: operation)
            return ConflictQuestion(
                title: "Replace \(file)?",
                lead: "It was changed \(stopped). Accept \(name) writes \(name)’s version over it.",
                button: choiceTitle(choice, of: operation)
            )
        case (.keepFile, .fileAgainstFolder(let folder, _)):
            let untracked = !details.onDisk.folderUntracked.isEmpty
            let edited = !details.onDisk.folderEdited.isEmpty
            let holds =
                switch (untracked, edited) {
                case (true, true): "files that are not in git or were changed \(stopped)"
                case (false, true): "files changed \(stopped)"
                default: "files that are not in git"
                }
            let rest = losses.count - listedLosses
            return ConflictQuestion(
                title: "Delete folder \(folder)/?",
                lead: "It holds \(holds). Keep file deletes them with the folder:",
                files: Array(losses.prefix(listedLosses)),
                more: rest > 0 ? "and \(GitText.count(rest, "more file"))" : nil,
                button: "Delete folder"
            )
        default:
            return ConflictQuestion(
                title: "Delete \(file)?",
                lead: "It was changed \(stopped). The changes are lost.",
                button: choiceTitle(choice, of: operation)
            )
        }
    }

    /// Why a choice changed nothing: the conflict's files changed since the window read them, as by an agent.
    package static func choiceChangedOnDisk(_ path: String) -> String {
        "\(path) changed on disk since Resolve conflict opened, so nothing was changed. Open it again."
    }

    /// The notice of a submodule whose folder stayed where it was while it records the commit `choice` took.
    package static func submoduleLeft(
        _ path: String,
        reason: SubmoduleLeft,
        choice: ConflictChoice,
        of operation: GitOperation
    ) -> (title: String, detail: String) {
        let commit =
            if case .accept(let side) = choice { "\(sideName(side, of: operation))’s commit" } else { "the commit" }
        let detail =
            switch reason {
            case .notCheckedOut: "Its folder is not checked out, so nothing in it changed."
            case .changed: "Its folder holds changes or new files, so it stays at the commit it was on."
            case .ownCommits: "Its folder is at a commit of its own, so it stays there."
            case .missingCommit: "Its folder does not have that commit, so it stays at the commit it was on."
            }
        return ("\(path) records \(commit)", detail)
    }

    /// The branch or ref `side` stands for: the left or right name of Merge….
    private static func sideName(_ side: ConflictSide, of operation: GitOperation) -> String {
        side == .branch ? mergeLeft(operation).name : mergeRight(operation).name
    }

    /// A size as the sides show it: `21 B` under a kilobyte, `3.1 MB` above.
    private static func size(_ bytes: Int) -> String {
        bytes < 1000 ? "\(bytes) B" : UnreadableText.size(bytes)
    }
}

/// The question a choice asks before it removes work no side of a conflict keeps: `Delete daemon/helper.py?`.
package struct ConflictQuestion: Sendable, Hashable {
    package var title: String
    /// What is lost, and how.
    package var lead: String
    /// The files lost with a folder, listed under the lead; empty when the title names the one file.
    package var files: [String] = []
    /// How many more are lost than listed: `and 3 more files`.
    package var more: String?
    /// The red button that goes ahead: `Delete`, `Accept main`, `Delete folder`.
    package var button: String
}
