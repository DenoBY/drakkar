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
}
