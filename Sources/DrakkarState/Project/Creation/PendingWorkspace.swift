import DrakkarModel
import DrakkarServices
import Foundation

/// A workspace being created: its row says "creating…".
package struct PendingWorkspace: Sendable, Hashable, Identifiable {
    package let id: UUID
    /// The folder name, empty until the next free `ws-N` comes back.
    package var name: String
    package var agent: AgentKind
    /// How far copying files into it has got; `nil` before the first report.
    package var progress: CopyProgress?
    /// The workspace it is made under, as its request names it; `nil` for a top-level one.
    package var parent: URL?
    /// The name its row shows once made, such as `login-form`; `nil` shows the folder name.
    package var title: String?
    package var createdBy: WorkspaceCreator
    /// The agent that asked for it, which waits for it.
    package var requester: AgentRequester
    /// The first line of its setup while that runs, empty for a setup without one; `nil` while files
    /// are copied.
    package var setupCommand: String?
    var addedFolder: URL?
    var workspaceID: UUID?
    var awaited: AwaitedAgentRecord?

    package init(
        id: UUID = UUID(),
        name: String = "",
        agent: AgentKind,
        progress: CopyProgress? = nil,
        parent: URL? = nil,
        title: String? = nil,
        createdBy: WorkspaceCreator = .user,
        requester: AgentRequester = AgentRequester()
    ) {
        self.id = id
        self.name = name
        self.agent = agent
        self.progress = progress
        self.parent = parent
        self.title = title
        self.createdBy = createdBy
        self.requester = requester
    }

    /// The name of its row: the branch name asked for, else the folder name.
    package var rowName: String {
        title.flatMap { $0.isEmpty ? nil : $0 } ?? name
    }

    /// The second line of its row, with the files copied so far: `creating… 120 files · 4 MB`.
    package var note: String {
        guard let progress, progress.files > 0 else { return "creating…" }
        let size = ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file)
        return "creating… \(progress.files) files · \(size)"
    }
}
