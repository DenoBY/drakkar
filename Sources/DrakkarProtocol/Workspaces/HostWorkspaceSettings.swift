import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorkspaceSettingsStore`` of a machine: `workspace.settings.*` its host runs on its own disk.
///
/// Errors come back as the host threw them: `WorkspaceFilesError` as is; anything else is the call's `HostError`,
/// such as `offline`.
package struct HostWorkspaceSettings: WorkspaceSettingsStore {
    private let client: HostClient

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func files(of project: URL, copyListFiles: [String]) async throws -> WorkspaceSettingsFiles {
        let call = WorkspaceCall.settingsGet(project: project, copyListFiles: copyListFiles)
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<WorkspaceCall, StreamedAnswer>(call.method, changesState: call.changesState),
                call
            )
            return try await StreamedAnswer.read(WorkspaceSettingsFiles.self, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }

    @discardableResult
    package func write(_ write: WorkspaceConfigWrite, in project: URL) async throws -> Data? {
        let call = WorkspaceCall.settingsSave(project: project, write: write)
        let client = client
        do {
            // A change runs to its end on the host: its outcome is waited for too, whatever the caller does.
            return try await toItsEnd {
                try await client.call(
                    RPCMethod<WorkspaceCall, WorkspaceSettingsSaved>(call.method, changesState: call.changesState),
                    call
                ).written
            }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }

    package func excludedDrakkarFolder(excludeFile: URL) async throws -> ExcludedDrakkarFolder {
        try await value(.excludeGet(excludeFile: excludeFile))
    }

    package func edit(_ edit: ExcludeEdit, excludeFile: URL) async throws {
        let _: Empty = try await value(.excludeEdit(excludeFile: excludeFile, edit: edit))
    }

    package func copyMatches(_ patterns: [String], in project: URL) async throws -> [String: CopyMatch] {
        try await value(.copyMatches(project: project, patterns: patterns))
    }

    package func drakkarFolderFiles(in project: URL) async throws -> [String] {
        let call = WorkspaceCall.drakkarFolderFiles(project: project)
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<WorkspaceCall, StreamedAnswer>(call.method, changesState: call.changesState),
                call
            )
            return try await StreamedAnswer.read([String].self, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }

    package func notCopied(in project: URL, copy: [String]) async throws -> [NotCopiedEntry] {
        try await value(.notCopied(project: project, copy: copy))
    }

    package func visibleToGit(_ paths: [String], in project: URL) async throws -> Set<String> {
        let visible: [String] = try await value(.visibleToGit(project: project, paths: paths))
        return Set(visible)
    }

    /// Makes a call whose answer is in the RPC response; a change runs to its end on the host, so its outcome is
    /// waited for too, whatever the caller does.
    private func value<Result: Codable & Sendable>(_ call: WorkspaceCall) async throws -> Result {
        let client = client
        do {
            let method = RPCMethod<WorkspaceCall, Result>(call.method, changesState: call.changesState)
            guard call.changesState else { return try await client.call(method, call) }
            return try await toItsEnd { try await client.call(method, call) }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }
}
