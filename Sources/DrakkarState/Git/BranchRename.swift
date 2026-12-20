import DrakkarModel
import DrakkarServices
import Foundation

/// Why a rename changed nothing, shown under the Rename branch form.
package struct BranchRenameError: Error, Sendable, Hashable {
    package var message: String
    /// What git printed when it refused, when it printed more than one line.
    package var output: [String]

    init(_ message: String, output: [String] = []) {
        self.message = message
        self.output = output
    }

    /// git's refusal: its line, or for a long output the command and every line.
    @MainActor init(git error: any Error, command: String) {
        guard let long = ProjectGitState.longFailure(of: error) else {
            self.init(ErrorText.of(error))
            return
        }
        self.init("\(command) exited with \(long.status).", output: long.lines)
    }
}

/// What became of a renamed branch on origin in one repository.
package enum BranchRenameOrigin: Sendable, Hashable {
    /// The branch tracks no branch origin has: only the local branch has the new name.
    case notOnOrigin
    /// Rename on origin too was off: origin keeps the old branch, which the renamed one still tracks; `upstream`
    /// is its short name, `origin/feature/a`.
    case kept(upstream: String)
    /// origin has the new name, which the branch tracks now, and the old one is gone there.
    case renamed
    /// origin has the new name and keeps the old one, as that has commits the branch does not.
    case oldAhead
    /// origin refused: `message` is git's answer; `pushed` is true when the new name got there and only deleting
    /// the old one failed.
    case failed(message: String, pushed: Bool)

    /// True when Retry on origin has something to do.
    var retries: Bool {
        switch self {
        case .oldAhead, .failed: true
        case .notOnOrigin, .kept, .renamed: false
        }
    }

    /// True when origin has the new name.
    var isPushed: Bool {
        switch self {
        case .renamed, .oldAhead: true
        case .failed(_, let pushed): pushed
        case .notOnOrigin, .kept: false
        }
    }
}

/// One repository of a rename: the branch's own, or a project of a workspace of several repositories.
package struct BranchRenameEnd: Sendable, Hashable {
    /// The project in the Git log of a folder of several repositories; `nil` for a single repository.
    package var project: String?
    package var origin: BranchRenameOrigin
    /// The branch on origin Rename on origin too renames, its short name there: `feature/a`; `nil` without one.
    package var originBranch: String?
    /// The renamed branch's upstream as its config had it at the end, which Retry finds unchanged.
    package var tracking: BranchTracking?
}

/// What a rename did, for its notice.
package struct BranchRenameResult: Sendable, Hashable {
    /// The branch's name before: `feature/a`.
    package var oldName: String
    /// Its name now: `feature/b`.
    package var newName: String
    /// Each repository the branch was renamed in, in the projects' order.
    package var ends: [BranchRenameEnd]

    /// What Retry on origin does again; `nil` when origin took everything.
    package var retry: BranchRenameRetry? {
        let left = ends.filter(\.origin.retries)
        return left.isEmpty ? nil : BranchRenameRetry(oldName: oldName, newName: newName, ends: left)
    }

    /// The notice's title: `Renamed to feature/b`, with ` here only` when origin got nothing of it.
    package var title: String {
        let failed = ends.contains { if case .failed = $0.origin { true } else { false } }
        let onOrigin = ends.contains(where: \.origin.isPushed)
        return "Renamed to \(newName)" + (failed && !onOrigin ? " here only" : "")
    }

    /// The notice's text: `Was feature/a · here and on origin`; a workspace of several repositories names the
    /// projects where it differs: `Was feature/a · here and on origin in api; origin still has feature/a in web`.
    package var detail: String {
        var groups: [(phrase: String, projects: [String])] = []
        for end in ends {
            let phrase = phrase(of: end)
            if let index = groups.firstIndex(where: { $0.phrase == phrase }) {
                groups[index].projects += end.project.map { [$0] } ?? []
            } else {
                groups.append((phrase, end.project.map { [$0] } ?? []))
            }
        }
        let summary =
            groups.count == 1
            ? groups[0].phrase
            : groups.map { "\($0.phrase) in \($0.projects.joined(separator: ", "))" }.joined(separator: "; ")
        return "Was \(oldName) · \(summary)"
    }

    /// What origin answered when it refused, a line per project of several: `web: …`; `nil` when it refused
    /// nothing.
    package var alert: String? {
        let lines = ends.compactMap { end -> String? in
            guard case .failed(let message, _) = end.origin else { return nil }
            return end.project.map { "\($0): \(message)" } ?? message
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func phrase(of end: BranchRenameEnd) -> String {
        switch end.origin {
        case .notOnOrigin: "here only"
        case .kept(let upstream): "here only; it still tracks \(upstream)"
        case .renamed: "here and on origin"
        case .oldAhead: "origin has commits \(oldName) doesn't have"
        case .failed: "origin still has \(end.originBranch ?? oldName)"
        }
    }
}

/// What Retry on origin of a rename does again: the steps origin refused, project by project.
package struct BranchRenameRetry: Sendable, Hashable {
    package var oldName: String
    package var newName: String
    /// The repositories whose origin did not take the rename.
    package var ends: [BranchRenameEnd]
}

extension BranchRenameError: UserFacingError {
    package var sentence: String { message }
}
