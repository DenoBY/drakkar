import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `workspace.*` group: the projects' workspaces on the host's disk and the files of their settings.
struct WorkspaceService: CallService {
    let settings: WorkspaceSettingsDisk

    var group: String { "workspace" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(WorkspaceCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .settingsGet(let project, let copyListFiles):
            return .streamed(await settings.files(of: project, copyListFiles: copyListFiles))
        case .settingsSave(let project, let write):
            let written: Data?
            do {
                written = try await settings.write(write, in: project)
            } catch {
                throw HostError.workspaceFiles(error)
            }
            call.changed(.workspaces, key: project.path(percentEncoded: false), naming: true)
            return .value(WorkspaceSettingsSaved(written: written))
        }
    }
}
