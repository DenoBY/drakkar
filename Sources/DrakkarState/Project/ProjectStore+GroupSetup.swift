import DrakkarCore
import DrakkarServices
import Foundation

/// How the setup of the projects of a workspace of several repositories goes, as the folder's store keeps it
/// by the workspace's folder (``ProjectStore/groupSetup(at:)``).
package struct GroupSetupState: Sendable, Hashable {
    package enum Phase: Sendable, Hashable {
        /// A project's setup runs, or waits for its turn.
        case running
        /// A project's setup waits for the user's answer to "Run this setup?".
        case waitingForApproval
        /// Every setup ended, and at least one of them failed or was stopped.
        case failed
    }

    package var phase: Phase
    /// The projects whose setup runs, waits or ran, in the folder's order.
    package var projects: [String]
    /// The projects whose setup failed or was stopped, in the folder's order.
    package var failures: [GroupSetupRun]
}

/// One project's setup in a workspace of several repositories.
package struct GroupSetupRun: Sendable, Hashable {
    /// The project's name, its folder's name.
    package var project: String
    /// Its run as the workspace run log keeps it; `nil` when it did not run, as when its worktree went.
    package var run: WorkspaceCommandRun?
}

/// A project of a workspace of several repositories whose setup the folder runs: its store and its worktree.
struct GroupSetupTarget {
    /// The project's name, its folder's name.
    let name: String
    /// The store that reads the project's git and keeps its settings.
    let store: ProjectStore
    let worktree: URL
}

extension ProjectStore {
    /// How the setup of the projects of the workspace of several repositories at `folder` goes; `nil` when
    /// none runs, waits or failed.
    package func groupSetup(at folder: URL) -> GroupSetupState? {
        groupSetups[PathKey.normalized(folder)]
    }

    /// Runs the setup of `projects` of the workspace of several repositories at `folder`, one after another
    /// in the order given, each in its own folder by its own store, as Run again does there.
    ///
    /// Each project and the workspace count as running their setup (``runsCommand(at:)``) as soon as this
    /// returns, so a second run, a strip's button or a Delete checked after it refuses. A setup that fails
    /// does not stop the next one: a project may not need the one before. Once all ended, the workspace's
    /// ``groupSetup(at:)`` names those that failed, or is gone when all passed.
    ///
    /// - Parameters:
    ///   - folder: The workspace's folder.
    ///   - projects: The projects to run, in the folder's order.
    /// - Returns: The task whose value is each project's run, in the order given; `nil` when one of them or
    ///   the workspace may not start a setup now, and then nothing runs.
    func runGroupSetup(at folder: URL, projects: [GroupSetupTarget]) -> Task<[GroupSetupRun], Never>? {
        let key = PathKey.normalized(folder)
        guard groupSetups[key]?.phase != .running, !removingWorktrees.contains(key) else { return nil }
        var marked: [GroupSetupTarget] = []
        for target in projects {
            guard target.store.markSetupRunning(at: target.worktree) else {
                for done in marked { done.store.runningSetups[PathKey.normalized(done.worktree)] = nil }
                return nil
            }
            marked.append(target)
        }
        groupSetups[key] = GroupSetupState(phase: .running, projects: projects.map(\.name), failures: [])
        // Unstructured: the setups must outlive the MCP request when they take longer than the answer may wait.
        return Task {
            var runs: [GroupSetupRun] = []
            for target in projects {
                let run = await target.store.setupAgain(in: target.worktree).value
                runs.append(GroupSetupRun(project: target.name, run: run))
            }
            finishGroupSetup(at: key, runs: runs)
            return runs
        }
    }

    /// Keeps how the setups of a workspace of several repositories ended: the failed ones, or nothing.
    private func finishGroupSetup(at key: String, runs: [GroupSetupRun]) {
        // A workspace deleted meanwhile keeps nothing.
        guard groupSetups[key] != nil else { return }
        let failures = runs.filter { entry in
            guard let run = entry.run else { return false }
            return !run.succeeded && run.result != .notApproved
        }
        let waits = runs.contains { $0.run?.result == .notApproved }
        let projects = runs.map(\.project)
        if !failures.isEmpty {
            groupSetups[key] = GroupSetupState(phase: .failed, projects: projects, failures: failures)
        } else if waits {
            groupSetups[key] = GroupSetupState(phase: .waitingForApproval, projects: projects, failures: [])
        } else {
            groupSetups[key] = nil
        }
    }
}
