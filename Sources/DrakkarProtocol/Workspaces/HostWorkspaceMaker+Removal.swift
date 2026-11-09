import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorkspaceRemover`` of a machine: its host removes the workspaces on its own disk and keeps its trash.
///
/// A removal or a purge goes on on the host whatever becomes of its call, and a repeat of the call follows the same
/// job; the caller waits for its outcome. Cancelling the caller tells the host to stop the job's teardowns. A machine
/// that cannot be asked removes nothing: every step fails with why, the trash comes back as it was, and what is read of
/// a folder is none.
extension HostWorkspaceMaker: WorkspaceRemover {
    package func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        let id = UUID()
        let call = WorkspaceCall.remove(
            id: id,
            steps: steps,
            project: project,
            preferences: preferences,
            trash: trash,
            projects: projects
        )
        do {
            return try await job(call, id: id, as: RemovalLine.self)
        } catch {
            // Not one step is known to have run: each says why, the first stops the plan as a failed step would.
            let reason = Self.unanswered(error)
            guard let first = steps.first else { return RemovalResult() }
            return RemovalResult(
                steps: [RemovalStepResult(step: first, outcome: .failed(reason: reason))],
                skipped: Array(steps.dropFirst())
            )
        }
    }

    package func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] {
        do {
            return try await streamed(.restore(trashed: trashed), as: [RestoreFailure].self)
        } catch {
            let reason = Self.unanswered(error)
            let notReached = Self.notReached(error)
            return trashed.map { RestoreFailure(record: $0, reason: reason, notReached: notReached) }
        }
    }

    package func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult {
        let id = UUID()
        do {
            return try await job(.purge(id: id, trashed: trashed, teardown: teardown), id: id, as: PurgeLine.self)
        } catch {
            let reason = Self.unanswered(error)
            return PurgeResult(failures: trashed.map { PurgeFailure(record: $0, reason: reason) })
        }
    }

    package func trashedWorktrees(root: URL?, projects: [URL]) async -> [TrashedWorktree] {
        // A trash that cannot be read purges nothing now; the next sweep asks again.
        (try? await streamed(.trashed(root: root, projects: projects), as: [TrashedWorktree].self)) ?? []
    }

    package func unlinkRootFiles(_ root: URL, in folder: URL) async throws {
        let _: Empty = try await value(.unlinkRootFiles(root: root, folder: folder))
    }

    package func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> {
        // Unknown links count as someone's work: nothing is removed over them.
        let links = try? await streamed(.rootLinks(paths: paths, folder: folder, root: root), as: [String].self)
        return Set(links ?? [])
    }

    package func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] {
        try await value(.groupFolderEntries(folder: folder, root: root))
    }

    package func unchangedRootCopies(in folder: URL) async -> [String] {
        // Copies not known to be unchanged are someone's work: they keep the folder.
        (try? await value(.unchangedRootCopies(folder: folder))) ?? []
    }

    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {
        let _: Empty = try await value(.removeOwnRootCopies(folder: folder, roots: roots))
    }

    package func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool {
        try await value(.removeGroupFolderIfEmpty(folder: folder))
    }

    package func groupCopyProjects(in folder: URL) async -> [URL] {
        // None found counts no copy on disk: a folder whose copies its stores list stays.
        (try? await value(.groupCopyProjects(folder: folder))) ?? []
    }

    package func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool {
        try await value(.removeGroupCopyFolderIfOnlyLinks(folder: folder))
    }

    /// Makes a removal or a purge and reads its lines to the outcome; cancelling the caller tells the host to stop the
    /// job's teardowns.
    private func job<Outcome: Codable & Sendable>(
        _ call: WorkspaceCall,
        id: UUID,
        as line: CreationLine<Never, Outcome, Never>.Type
    ) async throws -> Outcome {
        let outcome = try await withTaskCancellationHandler {
            try await lines(of: call, as: line, events: { _ in })
        } onCancel: {
            let maker = self
            // Unstructured: the stop goes out while the caller keeps waiting for the job's outcome.
            Task {
                let _: Empty? = try? await maker.value(.stopScript(id: id))
            }
        }
        switch outcome {
        case .done(let answer): return answer
        }
    }

    /// Whether `error` tells that the call never reached the host, which then did nothing.
    private static func notReached(_ error: any Error) -> Bool {
        switch error {
        case HostError.offline, HostError.versionMismatch, HostError.unauthorized: true
        default: false
        }
    }

    /// The reason a change whose host gave no answer reads with.
    private static func unanswered(_ error: any Error) -> String {
        switch error {
        case HostError.offline, HostError.versionMismatch, HostError.unauthorized:
            "not connected to its machine"
        case HostError.outcomeUnknown:
            "its machine did not say how it went; check the sidebar"
        default:
            String(describing: error)
        }
    }
}
