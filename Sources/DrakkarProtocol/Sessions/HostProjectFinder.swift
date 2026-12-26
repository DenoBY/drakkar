import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``AgentProjectFinder`` of a machine: `sessions.projects` on its host, which reads the agents' sessions on its
/// own disk.
package struct HostProjectFinder: AgentProjectFinder {
    private let client: HostClient
    private let worktreesRoot: @Sendable () async -> URL?
    private let failed: CallFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - worktreesRoot: Reads the workspace root setting; asked at every listing, as the setting changes.
    ///   - failed: Told of a listing that failed, which finds no projects.
    package init(
        client: HostClient,
        worktreesRoot: @escaping @Sendable () async -> URL? = { nil },
        failed: @escaping CallFailure = { _, _ in }
    ) {
        self.client = client
        self.worktreesRoot = worktreesRoot
        self.failed = failed
    }

    package func projects() async -> [AgentProject] {
        let call = SessionsCall.projects(worktreesRoot: await worktreesRoot())
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<SessionsCall, StreamedAnswer>(call.method, changesState: false),
                call
            )
            return try await StreamedAnswer.read([AgentProject].self, from: opened.stream)
        } catch {
            if error != .cancelled { failed(call.method, error) }
            return []
        }
    }

    /// The agents with sessions in `folders` or deeper, in the order of ``AgentKind/agents``.
    package func agents(in folders: [URL]) async throws(HostError) -> [AgentKind] {
        let call = SessionsCall.agents(folders: folders)
        return try await client.call(RPCMethod<SessionsCall, [AgentKind]>(call.method, changesState: false), call)
    }
}
