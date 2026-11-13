import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``AgentFilesSyncing`` of a machine: its host carries the synced files of its copies on its own disk.
///
/// A carry runs to its end on the host whatever the caller does. A machine that cannot be asked carries nothing: a
/// check is `failed`, a carry throws `AgentFilesError.failed` with why, and a read finds no record, no versions and a
/// summary that failed.
package struct HostAgentFiles: AgentFilesSyncing {
    private let maker: HostWorkspaceMaker

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        maker = HostWorkspaceMaker(client: client)
    }

    package func record(of copy: URL) async -> AgentFilesRecord? {
        try? await read(.agentFilesRecord(copy: copy), as: AgentFilesRecord?.self) ?? nil
    }

    package func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        let call = WorkspaceCall.agentFilesCheck(copy: copy, base: base, mergedTip: mergedTip)
        return (try? await maker.streamed(call, as: AgentFilesCheck.self)) ?? .failed
    }

    package func carry(_ direction: AgentFilesDirection, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        try await change(.agentFilesCarry(direction: direction, copy: copy, base: base), as: AgentFilesCarry.self)
    }

    package func resolve(_ conflict: AgentFileConflict, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        try await change(.agentFilesResolve(conflict: conflict, copy: copy, base: base), as: AgentFilesCarry.self)
    }

    package func joinIntoCopy(_ paths: [String], copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry
    {
        try await change(.agentFilesJoin(paths: paths, copy: copy, base: base), as: AgentFilesCarry.self)
    }

    package func summary(of copy: URL) async -> AgentFilesReading {
        do {
            return try await read(.agentFilesSummary(copy: copy), as: AgentFilesReading.self)
        } catch {
            return .failed(reason: Self.reason(error))
        }
    }

    package func copyChanges(of copy: URL) async throws(AgentFilesError) -> [AgentFileChange]? {
        do {
            return try await read(.agentFilesCopyChanges(copy: copy), as: [AgentFileChange]?.self)
        } catch let error as AgentFilesError {
            throw error
        } catch {
            throw .failed(Self.reason(error))
        }
    }

    package func versions(of path: String, copy: URL) async -> AgentFileVersions? {
        try? await read(.agentFilesVersions(path: path, copy: copy), as: AgentFileVersions?.self) ?? nil
    }

    package func resolveForMerge(_ resolutions: [AgentFileResolution], copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> [String]
    {
        let call = WorkspaceCall.agentFilesResolveForMerge(resolutions: resolutions, copy: copy, base: base)
        return try await change(call, as: [String].self)
    }

    /// Makes a call that reads, its answer on a stream.
    private func read<Result: Codable & Sendable>(_ call: WorkspaceCall, as type: Result.Type) async throws -> Result {
        try await maker.streamed(call, as: type)
    }

    /// Makes a carry, read to its end on the host whatever the caller does.
    private func change<Result: Codable & Sendable>(_ call: WorkspaceCall, as type: Result.Type)
        async throws(AgentFilesError) -> Result
    {
        do {
            return try await maker.streamed(call, as: type)
        } catch let error as AgentFilesError {
            throw error
        } catch {
            throw .failed(Self.reason(error))
        }
    }

    /// Why the host gave no answer, in the words of a failed carry.
    private static func reason(_ error: any Error) -> String {
        switch error {
        case HostError.offline, HostError.versionMismatch, HostError.unauthorized: "not connected to its machine"
        case HostError.outcomeUnknown: "its machine did not say how it went"
        default: String(describing: error)
        }
    }
}
