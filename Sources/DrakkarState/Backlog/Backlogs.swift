import DrakkarModel
import DrakkarProtocol
import Foundation

/// What the backlogs need from the app: the windows their notices show in.
@MainActor
protocol BacklogsDelegate: AnyObject {
    func noticeWindow(for project: ProjectStore) -> NoticeWindow?
    var appNoticeWindow: NoticeWindow? { get }
}

/// The backlogs of the project roots, open or not, and the notices of what agents changed in them.
package final class Backlogs {
    /// The backlogs, by normalized root (``backlog(for:)``).
    private(set) var stores: [String: BacklogStore] = [:]
    /// The latest macOS banner of each run of an agent's backlog changes, by its replacement key: a change
    /// soon after joins it, so one banner tells them all.
    var banners: [String: BacklogBanner] = [:]
    /// Keeps the backlogs between launches; `nil` keeps them only while Drakkar runs.
    private let storage: (any BacklogStorage)?
    /// Deleted worktrees waiting for Undo or the purge: a task's Delete can be undone while its batch waits.
    private let trash: TrashKeeper
    let noticeCenter: NoticeCenter
    /// The open projects and their windows.
    let appWindows: AppWindows
    /// The app, which knows the windows of the notices.
    weak var delegate: (any BacklogsDelegate)?

    init(storage: (any BacklogStorage)?, trash: TrashKeeper, noticeCenter: NoticeCenter, appWindows: AppWindows) {
        self.storage = storage
        self.trash = trash
        self.noticeCenter = noticeCenter
        self.appWindows = appWindows
    }

    /// Returns the backlog of the store's root, created and read on first use; one per root.
    ///
    /// - Returns: `nil` for a hidden member of a folder of several repositories: the folder's own store
    ///   holds the one backlog of the folder.
    package func backlog(for store: ProjectStore) -> BacklogStore? {
        guard store.owner == nil else { return nil }
        return backlog(atRoot: store.project.root)
    }

    /// Returns the backlog of a project root, open or not, created and read on first use; one per root.
    func backlog(atRoot root: URL) -> BacklogStore {
        let key = PathKey.normalized(root)
        if let backlog = stores[key] { return backlog }
        let backlog = BacklogStore(
            root: key,
            storage: storage,
            isListed: { [weak self] path in self?.listedWorkspaces(atRoot: root).contains(path) ?? false },
            isUndoable: { [weak self] batch in self?.trash.keeps(batch) ?? false }
        )
        stores[key] = backlog
        backlog.startLoading()
        return backlog
    }

    /// The workspaces of the open project at `root` on any of its machines, normalized; empty for a closed project.
    ///
    /// Each holds its task: links name it by its path there.
    func listedWorkspaces(atRoot root: URL) -> [String] {
        appWindows.project(at: root)?.placeGroup.flatMap { $0.workspaces.map { PathKey.normalized($0.path) } } ?? []
    }

    /// What the backlog tools of the agent of Scratch need of the project at `root` that this Mac's host does not
    /// know, `nil` for a closed one.
    func backlogToolFacts(at root: URL) -> BacklogToolFacts.OpenProject? {
        guard let project = appWindows.project(at: root) else { return nil }
        let workspaces = project.workspaces.map { (PathKey.normalized($0.path), project.toolName(of: $0)) }
        return BacklogToolFacts.OpenProject(
            root: root.path(percentEncoded: false),
            workspaces: Dictionary(workspaces) { first, _ in first },
            listed: listedWorkspaces(atRoot: root),
            projectNames: project.backlogProjectNames
        )
    }

    /// Reads the backlog of the normalized `root` again after another client changed it, or every backlog for
    /// `nil`.
    func reload(atRoot root: String?) async {
        let backlogs = root.map { stores[$0].map { [$0] } ?? [] } ?? Array(stores.values)
        for backlog in backlogs { await backlog.reload() }
    }

    /// Writes the backlogs waiting to be kept for the next launch, before the app quits.
    func save() async {
        await storage?.flush()
    }

    /// Brings the tasks of the Delete of `batch` back in progress, once its Undo restored the workspaces.
    func noteDeletionUndone(_ batch: UUID) {
        for backlog in stores.values { backlog.record(.deletionUndone(batch: batch)) }
    }

    /// Forgets the Delete of `batch` in the tasks it sent back to Todo, once it can no longer be undone.
    func noteBatchPurged(_ batch: UUID) {
        for backlog in stores.values { backlog.record(.batchPurged(batch)) }
    }
}

extension Backlogs: ProjectBacklogsApp {}
