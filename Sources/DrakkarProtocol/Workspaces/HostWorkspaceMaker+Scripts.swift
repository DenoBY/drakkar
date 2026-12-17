import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorkspaceScripts`` of a machine: its host runs the setup and teardown of its workspaces.
///
/// A run goes on on the host whatever becomes of its call, and a repeat of the call follows the same run; the caller
/// waits for its outcome. Cancelling the caller tells the host to stop the run: the outcome is then `.cancelled`.
extension HostWorkspaceMaker: WorkspaceScripts {
    package func run(_ request: ScriptRequest, started: @escaping @Sendable (String) -> Void) async throws
        -> RanScript?
    {
        do {
            return try await script(.runScript(request: request), id: request.id) { event in
                if case .started(let command) = event { started(command) }
            }
        } catch let error as HostError {
            // Not reached, or no outcome: as ``WorkspaceScripts`` throws for a machine that cannot be asked.
            throw WorktreeError.host(error)
        }
    }

    package func readyTeardown(_ request: ScriptRequest, workspaceName: String) async throws -> ReadiedTeardown {
        try await value(.readyTeardown(request: request, workspaceName: workspaceName))
    }

    package func runReadied(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration?) async throws
        -> RanScript
    {
        let id = UUID()
        let call = WorkspaceCall.runReadiedTeardown(id: id, teardown: teardown, folder: folder, limit: limit)
        guard let ran = try await script(call, id: id, events: { _ in }) else { throw HostError.internal }
        return ran
    }

    package func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool {
        try await value(.holdsCopiedDrakkarFolder(workspace: workspace))
    }

    package func removeCopiedDrakkarFolder(in folder: URL) async throws {
        let _: Empty = try await value(.removeCopiedDrakkarFolder(folder: folder))
    }

    /// Makes a run and reads its lines to the outcome; cancelling the caller tells the host to stop the run `id` names.
    private func script(
        _ call: WorkspaceCall,
        id: UUID,
        events: @escaping @Sendable (ScriptEvent) -> Void
    ) async throws -> RanScript? {
        let outcome = try await stoppingOnCancel(id) { try await lines(of: call, as: ScriptLine.self, events: events) }
        switch outcome {
        case .done(let answer): return answer.ran
        case .event, .failed: throw HostError.internal
        }
    }

    /// Runs `body`; cancelling the caller tells the host to stop the run `id` names, while `body` waits for its
    /// outcome.
    func stoppingOnCancel<Value>(_ id: UUID, _ body: () async throws -> Value) async throws -> Value {
        try await withTaskCancellationHandler(operation: body) {
            let maker = self
            // Unstructured: the stop goes out while the caller keeps waiting for the run's outcome.
            Task {
                let _: Empty? = try? await maker.value(.stopScript(id: id))
            }
        }
    }
}
