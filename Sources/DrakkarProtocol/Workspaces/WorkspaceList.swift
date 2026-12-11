import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The answer to `workspace.list`: a project's workspaces as its host lists them.
package struct WorkspaceList: Codable, Hashable, Sendable {
    /// The classified worktrees of the project's repository, the main checkout first.
    package var inventory: Inventory
    /// How far the work of each workspace an agent created in the project is, as the host's last count of what holds
    /// its agents found it; `nil` from a host that does not count them.
    package var work: [WorkspaceWorkStatus]?

    package init(inventory: Inventory, work: [WorkspaceWorkStatus]? = nil) {
        self.inventory = inventory
        self.work = work
    }

    /// Work a newer host words in a way this client does not know, such as another phase, reads as none: the list
    /// stays readable.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inventory = try container.decode(Inventory.self, forKey: .inventory)
        work = try? container.decodeIfPresent([WorkspaceWorkStatus].self, forKey: .work)
    }
}

/// How far the work of a workspace an agent created is, as its host last counted it.
package struct WorkspaceWorkStatus: Codable, Hashable, Sendable {
    /// Where its work is.
    package enum Phase: String, Codable, Sendable {
        /// Being created, its setup runs or waits for Allow, or its agent's start has not gone out.
        case preparing
        /// Its setup failed.
        case setupFailed = "setup_failed"
        /// An agent in it is busy.
        case working
        /// No agent in it is busy.
        case idle
    }

    /// Its folder.
    package var workspace: URL
    package var phase: Phase
    /// The pane of the agent it holds, `nil` while it holds none.
    package var holding: String?
    /// How its last report went, `nil` before its work first ended or paused.
    package var report: WorkspaceReport.Outcome?

    package init(workspace: URL, phase: Phase, holding: String?, report: WorkspaceReport.Outcome?) {
        self.workspace = workspace
        self.phase = phase
        self.holding = holding
        self.report = report
    }

    /// A report a newer host words with an outcome this client does not know reads as none, the rest as told.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try container.decode(URL.self, forKey: .workspace)
        phase = try container.decode(Phase.self, forKey: .phase)
        holding = try container.decodeIfPresent(String.self, forKey: .holding)
        report = try? container.decodeIfPresent(WorkspaceReport.Outcome.self, forKey: .report)
    }
}

/// An event of the topic `workspaces` that tells a workspace of a project came, changed or went; its key is the
/// workspace's path, its kind a ``Kind``.
package struct WorkspaceListEvent: Codable, Hashable, Sendable {
    /// What happened to the workspace.
    package enum Kind: String, Codable, Sendable, CaseIterable {
        case created
        case changed
        case removed
    }

    /// The project as the client laid it out (`workspace.layout`).
    package var project: URL
    package var workspace: URL
    /// The connection whose `workspace.list` found the change; `nil` for one the host saw on its disk.
    package var origin: String?

    package init(project: URL, workspace: URL, origin: String?) {
        self.project = project
        self.workspace = workspace
        self.origin = origin
    }
}

extension HostError.RefusalReason {
    /// `workspace.list` of a project the host was never told the layout of (`workspace.layout`).
    package static let notLaidOut = HostError.RefusalReason(rawValue: "notLaidOut")
}

/// The lists of workspaces of a machine's projects, as its host follows them: what changed, project by project.
package struct HostWorkspaceLists: Sendable {
    private let sent: StoreChanges<WorkspaceCall, Empty>

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        sent = StoreChanges(client: client, method: \.method, failed: { _, _ in })
    }

    /// The projects whose workspaces came, changed or went, unless the change was found by this client's own
    /// `workspace.list`; `nil` when any may have, as when the following starts.
    package func changes() -> AsyncStream<URL?> {
        let keys = sent.changes(of: .workspaces) { event in
            guard WorkspaceListEvent.Kind(rawValue: event.kind) != nil,
                let data = try? JSONEncoder().encode(event.payload),
                let told = try? JSONDecoder().decode(WorkspaceListEvent.self, from: data)
            else { return nil }
            return told.project.path(percentEncoded: false)
        }
        return AsyncStream { continuation in
            let task = Task {
                for await key in keys {
                    continuation.yield(key.map { URL(filePath: $0, directoryHint: .isDirectory) })
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
