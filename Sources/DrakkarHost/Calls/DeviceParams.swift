import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct DeviceParams: Sendable {
    let projects: @Sendable () async -> [URL]
    let workspaces: @Sendable (_ project: URL) async -> [URL]

    func check(_ call: HostCall) async throws {
        switch call.method.prefix(while: { $0 != "." }) {
        case "agent", AgentSetupCall.group[...], "places", "terminal", "projects", "conversations", "changes":
            break
        case "workspace":
            guard case .list(let project) = try call.params(WorkspaceCall.self) else { throw HostError.unauthorized }
            _ = try await root(PathKey.plain(project))
        case "backlog":
            try await check(try call.params(BacklogCall.self))
        case "review":
            try await check(try call.params(ReviewNotesCall.self))
        case "inbox":
            // The host compares the path it gave by its text, then moves the file the system finds.
            guard case .restore(_, let trashed) = try call.params(InboxCall.self) else { break }
            guard trashed == PathKey.lexical(trashed) else { throw HostError.unauthorized }
        case "automation":
            try check(try call.params(AutomationCall.self))
        default:
            throw HostError.unauthorized
        }
    }

    private func check(_ call: BacklogCall) async throws {
        _ = try await root(call.project)
        guard case .change(_, let changes) = call else { return }
        let added = changes.tasks.map { if case .added(let task, _) = $0 { task.number } else { 0 } }
        guard (added + [changes.nextNumber]).allSatisfy({ $0 <= DeviceRights.highestTaskNumber }) else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "invalid params")
        }
    }

    private func check(_ call: ReviewNotesCall) async throws(HostError) {
        let root = try await root(call.project)
        guard case .change(_, let changes) = call else { return }
        let known = await workspaces(root)
        guard changes.copies.keys.allSatisfy({ Self.find($0, in: known) != nil }) else { throw .notFound }
    }

    private func check(_ call: AutomationCall) throws(HostError) {
        switch call {
        case .request(let action) where !DeviceRights.mayAsk(action): throw .unauthorized
        // `data/` holds what the scripts keep, tokens too.
        case .read(_, let path) where path != Automation.promptFileName: throw .unauthorized
        default: break
        }
    }

    private func root(_ project: String) async throws(HostError) -> URL {
        guard let root = Self.find(project, in: await projects()) else { throw .notFound }
        return root
    }

    /// Finds the folder `path` spells as the host or the windows' keys do, byte for byte: Swift takes two Unicode
    /// spellings for one string, but the file kept for a project is named by its bytes.
    private static func find(_ path: String, in folders: [URL]) -> URL? {
        folders.first { folder in
            [PathKey.plain(folder), PathKey.normalized(folder)].contains { $0.utf8.elementsEqual(path.utf8) }
        }
    }
}
