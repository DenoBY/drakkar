#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A project's worktree of a workspace of several repositories as its Delete reads it: by the rules of its own
/// repository, its work measured against its own base.
package struct GroupRemovalPart: Sendable, Hashable, Codable {
    /// Root of the project's main checkout.
    package var projectRoot: URL
    /// The branch its work is measured against: the base it was made from.
    package var base: String
    /// The worktrees its removal takes, what keeps each busy and the work each holds.
    package var snapshot: RemovalSnapshot

    package init(projectRoot: URL, base: String, snapshot: RemovalSnapshot) {
        self.projectRoot = projectRoot
        self.base = base
        self.snapshot = snapshot
    }

    /// The repository's folder name, such as `frontend`.
    package var repository: String { projectRoot.standardizedFileURL.lastPathComponent }
}

/// What the Delete of a workspace of several repositories reads: each project's worktree, the root's own last, and what
/// keeps its folder.
package struct GroupRemovalRead: Sendable, Hashable, Codable {
    /// Every project's worktree but the root's own.
    package var members: [GroupRemovalPart]
    /// The root's own worktree, the folder itself, when the root is a repository.
    package var root: GroupRemovalPart?
    /// Files in the folder of a root without git that no project holds and that are no link to the root: they keep
    /// the folder.
    package var keptFiles: [String]

    package init(members: [GroupRemovalPart], root: GroupRemovalPart?, keptFiles: [String]) {
        self.members = members
        self.root = root
        self.keptFiles = keptFiles
    }

    /// Every removal in the order it runs: the projects first, the root's own worktree last.
    package var removals: [GroupRemovalPart] { members + (root.map { [$0] } ?? []) }

    /// Returns the steps of every project, the root's own last; why not when a project needs a confirmation `choice`
    /// lacks or is blocked.
    package func plans(_ choice: RemovalChoice) -> Result<[[RemovalStep]], DeleteRefusal> {
        var plans: [[RemovalStep]] = []
        for removal in removals {
            switch removal.snapshot.plan(choice) {
            case .success(.steps(let steps)):
                plans.append(steps)
            case .success(.needsConfirmation):
                return .failure(DeleteRefusal(reason: Self.confirmFirst))
            case .failure(let error):
                return .failure(DeleteRefusal(reason: "\(removal.repository): \(RemovalSnapshot.reason(error))"))
            }
        }
        return .success(plans)
    }

    /// Returns what got riskier in any project since `old` was read, `nil` when nothing did.
    package func change(since old: GroupRemovalRead, choice: RemovalChoice) -> String? {
        for removal in removals {
            guard let removed = removal.snapshot.targetMember else { continue }
            let key = PathKey.normalized(removed.path)
            guard
                let before = old.removals.first(where: {
                    $0.snapshot.targetMember.map { PathKey.normalized($0.path) } == key
                })
            else {
                return "\(removal.repository) is in it now."
            }
            if let change = removal.snapshot.change(since: before.snapshot, choice: choice) {
                return "\(removal.repository): \(change)"
            }
        }
        let added = Set(keptFiles).subtracting(old.keptFiles).sorted()
        return added.isEmpty ? nil : "New files in its folder: " + added.joined(separator: ", ")
    }

    /// Returns what the removal needs before it can run with `choice`: every project's confirmations in one summary,
    /// blocked when any project is.
    package func outcome(_ choice: RemovalChoice) -> DeleteOutcome {
        var merged: RemovalSummary?
        for outcome in removals.map({ $0.snapshot.outcome(choice) }) {
            switch outcome {
            case .ready:
                continue
            case .blocked:
                return outcome
            case .needsConfirmation(let summary):
                guard var combined = merged else {
                    merged = summary
                    continue
                }
                combined.entries += summary.entries
                combined.losesWork = combined.losesWork || summary.losesWork
                combined.isBusy = combined.isBusy || summary.isBusy
                merged = combined
            }
        }
        return merged.map(DeleteOutcome.needsConfirmation) ?? .ready
    }

    /// Why an agent's Delete with `choice` keeps the workspace by what it read, as no dialog asks the user: a project's
    /// uncommitted files or commits its base lacks, what the dialog would ask about, files no project holds in the
    /// folder; `nil` when nothing does.
    package func agentRefusal(_ choice: RemovalChoice) -> String? {
        for removal in removals {
            guard let removed = removal.snapshot.targetMember else { continue }
            if !removed.uncommitted.isEmpty {
                let files = removed.uncommitted.sorted().joined(separator: ", ")
                return "Uncommitted files in \(removal.repository): \(files)."
            }
            if !removed.mergedIntoBase {
                return "\(removal.repository) has commits not merged into \(removal.base). Ask the user to delete "
                    + "it from Review, confirming the loss."
            }
        }
        switch outcome(choice) {
        case .ready:
            break
        case .blocked(let reason):
            return reason
        case .needsConfirmation:
            return "Something in its folder would be lost or is in use. Ask the user to delete it from Review."
        }
        guard keptFiles.isEmpty else {
            return "Files no project holds are in its folder: " + keptFiles.joined(separator: ", ")
                + ". Ask the user to delete it from Review."
        }
        return nil
    }

    /// Why synced files with edits not carried keep a workspace from an agent's Delete; `nil` when `edits`, read in
    /// each of its folders, hold none.
    package static func agentFilesRefusal(_ edits: [AgentFileEdits]) -> String? {
        for edit in edits {
            switch edit {
            case .unreadable:
                return "Drakkar could not read whether its synced files hold edits. Ask the user to delete it from "
                    + "Review."
            case .files(let paths) where !paths.isEmpty:
                return "Synced files with edits not carried: " + paths.joined(separator: ", ")
                    + ". The user settles them in Drakkar's Review, under SYNCED FILES."
            case .files:
                continue
            }
        }
        return nil
    }

    /// Why a Delete waits when the choice does not agree to what it reads.
    package static let confirmFirst = "Confirm the work that would be lost and the worktrees in use first."
}

extension RemovalResult {
    /// True when a step the rest depends on failed, so the worktree stayed: the Delete's notice says it was not
    /// deleted.
    package var failedToRemove: Bool {
        stopReason != nil
    }

    /// What the step that failed and stopped the rest said; `nil` when none did.
    package var stopReason: String? {
        for done in steps {
            if case .failed(let reason) = done.outcome, !done.step.continuesOnFailure { return reason }
        }
        return nil
    }

    /// The folders the removal took or skipped, in order: those that stay get their retired agents back.
    package var folders: [URL] {
        (steps.map(\.step) + skipped).compactMap { step in
            switch step {
            case .remove(let folder, _, _), .dropStaleEntry(let folder): folder
            case .teardown, .unlock, .deleteBranch, .keepBranch: nil
            }
        }
    }
}

/// Why a Delete did not run, or kept the workspace.
package struct DeleteRefusal: Error, Codable, Hashable, Sendable {
    /// One sentence for the agent, naming the workspace.
    package var reason: String
    /// The synced agent files that keep it, when they do: the notice opens the first in Review.
    package var agentFiles: KeptAgentFiles?
    /// What keeps the workspace, when a hold does.
    package var hold: WorkspaceHold?

    package init(reason: String, agentFiles: KeptAgentFiles? = nil, hold: WorkspaceHold? = nil) {
        self.reason = reason
        self.agentFiles = agentFiles
        self.hold = hold
    }

    /// The refusal `hold` gives about the workspace `name`.
    package init(_ hold: WorkspaceHold, of name: String) {
        self.init(reason: hold.sentence(of: name), hold: hold)
    }

    /// The sentence under a notice whose title names the workspace: the hold's without the name, else ``reason``.
    package var notice: String { hold?.notice ?? reason }
}

/// The synced agent files not carried that keep a workspace from a Delete.
package struct KeptAgentFiles: Codable, Hashable, Sendable {
    /// The worktree whose files the notice opens: the workspace's own, else the first copy inside with some.
    package var worktree: URL
    /// The first file the notice opens, `nil` when they could not be read.
    package var file: String?

    package init(worktree: URL, file: String?) {
        self.worktree = worktree
        self.file = file
    }
}

extension DeleteRefusal: UserFacingError {
    package var sentence: String { reason }
}
