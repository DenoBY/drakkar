import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A notice about the teardown the trash purge runs for a deleted workspace, shown in the window of its
/// project, else in the window in front.
///
/// `ws-3 · teardown failed` stays an unsolved problem while the folder waits in the trash. Run teardown again
/// ends in `ws-3 erased` or the failure again, Erase anyway in `ws-3 erased`; while they run, the corner of the
/// status bar shows them.
package struct TeardownNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The teardown failed (``TrashedWorktree/failedTeardown``): the entry stays in the trash.
        case failed
        /// The entry is erased: after its teardown passed, or without it (Erase anyway).
        case erased(tornDown: Bool)
        /// The purge left something of the entry, with why, such as a branch that got new commits.
        case leftover(reason: String)
    }

    package let id: UUID
    /// The trash entry as it was last read.
    package let entry: TrashedWorktree
    package let kind: Kind

    package init(id: UUID = UUID(), entry: TrashedWorktree, kind: Kind) {
        self.id = id
        self.entry = entry
        self.kind = kind
    }

    /// The main checkout of the project the workspace belonged to.
    package var project: URL {
        URL(filePath: entry.projectRoot, directoryHint: .isDirectory)
    }

    package var name: String {
        entry.workspaceName
    }

    package var title: String {
        switch kind {
        case .failed: "\(name) · teardown failed"
        case .erased: "\(name) erased"
        case .leftover: "\(name) · not fully erased"
        }
    }

    /// The second line: why the teardown failed with its last line of output, or what the erase left.
    package var detail: String {
        switch kind {
        case .failed: entry.failedTeardown.map(Self.failure) ?? "The folder stays in the trash until teardown succeeds."
        case .erased(let tornDown):
            tornDown ? "Teardown finished." : "Teardown did not finish; what it cleans up is still there."
        case .leftover(let reason): reason.prefix(1).uppercased() + reason.dropFirst() + "."
        }
    }

    /// `Exited with code 1; the folder stays in the trash until teardown succeeds.` and the last line the
    /// teardown printed.
    package static func failure(_ run: WorkspaceCommandRun) -> String {
        let stays = "the folder stays in the trash until teardown succeeds."
        let how =
            switch run.result {
            case .failed(let status): "Exited with code \(status); "
            case .couldNotStart(let reason): "Did not start (\(reason)); "
            case .succeeded, .cancelled, .keptChanges, .notApproved: "Did not finish; "
            }
        let last = run.output.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return how + stays + (last.map { " \($0)" } ?? "")
    }
}

/// What runs on a trash entry whose teardown failed.
package enum TrashEntryWork: Sendable, Hashable {
    /// Run teardown again.
    case teardown
    /// Erase anyway.
    case erase
}

extension TrashedWorktree {
    /// The workspace's name, as Drakkar's tools called it: `ws-3`, or the folder's name.
    package var workspaceName: String {
        teardown?.workspace ?? name
    }
}

/// What the trash of deleted workspaces needs from the app: the windows of its notices.
@MainActor
protocol WorkspaceTrashDelegate: AnyObject {
    var appNoticeWindow: NoticeWindow? { get }
    func projectNoticeWindow(of project: ProjectStore) -> NoticeWindow?
}

/// The deleted workspaces this Mac's trash keeps for Undo or the purge, and those whose teardown failed at the purge,
/// which Run teardown again or Erase anyway end.
@Observable
package final class WorkspaceTrash {
    /// Deleted worktrees waiting for Undo or the purge.
    @ObservationIgnored let trash: TrashKeeper
    /// The trashed worktrees whose teardown failed at the purge, newest first, as last read or purged.
    package internal(set) var failedTeardownEntries: [TrashedWorktree] = []
    /// Counts the changes of ``failedTeardownEntries`` other than a read of the trash: a read that started
    /// before one is older than the list.
    @ObservationIgnored var failedTeardownChanges = 0
    /// What runs on trash entries whose teardown failed, by record file: the teardown again, or an erase.
    package internal(set) var trashEntryWork: [URL: TrashEntryWork] = [:]
    @ObservationIgnored let activities: ActivityCenter
    @ObservationIgnored let noticeCenter: NoticeCenter
    @ObservationIgnored let appSettings: AppSettings
    /// The open projects, whose failed teardowns the trash reads.
    @ObservationIgnored let appWindows: AppWindows
    /// The app, which knows the windows of the notices.
    @ObservationIgnored weak var delegate: (any WorkspaceTrashDelegate)?

    init(
        services: StoreServices,
        client: HostClient,
        activities: ActivityCenter,
        noticeCenter: NoticeCenter,
        appSettings: AppSettings,
        appWindows: AppWindows
    ) {
        trash = TrashKeeper(services: services, host: HostWorkspaceDeletes(client: client))
        self.activities = activities
        self.noticeCenter = noticeCenter
        self.appSettings = appSettings
        self.appWindows = appWindows
    }
}

extension WorkspaceTrash {
    /// The trashed worktrees of the project at `root` whose teardown failed, newest first, as last read.
    package func failedTeardowns(of root: URL) -> [TrashedWorktree] {
        let key = PathKey.normalized(root)
        return failedTeardownEntries.filter {
            PathKey.normalized(URL(filePath: $0.projectRoot, directoryHint: .isDirectory)) == key
        }
    }

    /// True while Run teardown again or Erase anyway works on `entry`: its actions wait.
    package func isRunningTeardown(_ entry: TrashedWorktree) -> Bool {
        trashEntryWork[entry.recordFile] != nil
    }

    /// Reads the trashed worktrees whose teardown failed at the purge, newest first: they stay in the trash
    /// until ``runTeardownAgain(_:)`` passes or ``eraseWithoutTeardown(_:)`` erases them.
    ///
    /// A read that a purge's failure, Run teardown again or Erase anyway overtook leaves
    /// ``failedTeardownEntries`` as they made it.
    ///
    /// - Returns: The entries as read.
    @discardableResult
    package func failedTeardowns() async -> [TrashedWorktree] {
        let changes = failedTeardownChanges
        let entries = await readFailedTeardowns()
        // Re-check after await: a change made meanwhile is newer than this read.
        if changes == failedTeardownChanges { failedTeardownEntries = entries }
        return entries
    }

    /// Runs the teardown of a trashed worktree again and erases the worktree when it passes; when it fails
    /// again, the entry stays, marked with the new run.
    ///
    /// The corner of the status bar shows it meanwhile; its notice then says `erased` or `teardown failed` again.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    @discardableResult
    package func runTeardownAgain(_ entry: TrashedWorktree) async -> PurgeResult? {
        await work(.teardown, on: entry)
    }

    /// Erases a trashed worktree whose teardown failed without running it: what it cleans up stays.
    ///
    /// The corner of the status bar shows it meanwhile; its notice then says `erased`.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    @discardableResult
    package func eraseWithoutTeardown(_ entry: TrashedWorktree) async -> PurgeResult? {
        await work(.erase, on: entry)
    }

    /// Shows a notice for each teardown that failed at a purge Drakkar started by itself, after the Undo
    /// window or at a sweep, such as the first after launch; teardowns that passed show nothing.
    func notePurge(_ result: PurgeResult) {
        let ran = Set(result.teardowns.map(\.record.recordFile))
        for failure in result.failures where failure.record.failedTeardown != nil {
            guard ran.contains(failure.record.recordFile) else { continue }
            keepFailed(failure.record)
            postTeardown(TeardownNotice(entry: failure.record, kind: .failed))
        }
    }

    /// Runs `work` on `entry` with its activity and row marked meanwhile, then shows what it did.
    private func work(_ work: TrashEntryWork, on entry: TrashedWorktree) async -> PurgeResult? {
        let file = entry.recordFile
        guard trashEntryWork[file] == nil else { return nil }
        trashEntryWork[file] = work
        let activity = activities.begin(
            work == .teardown ? "Running teardown of \(entry.workspaceName)" : "Erasing \(entry.workspaceName)",
            on: .thisMac,
            place: URL(filePath: entry.projectRoot, directoryHint: .isDirectory).lastPathComponent,
            detail: work == .teardown ? entry.teardown?.command ?? "" : "without teardown",
            by: .user,
            afterQuit: .resumesOnRetry
        )
        defer { activity.end() }
        let teardown: TeardownAtPurge = work == .teardown ? .run(limit: TrashKeeper.teardownLimit) : .skip
        let result = await trash.retry(entry, teardown: teardown)
        guard let result else {
            trashEntryWork[file] = nil
            return nil
        }
        let left = await readFailedTeardowns()
        trashEntryWork[file] = nil
        if let outcome = outcome(of: result, for: entry, left: left.first { $0.recordFile == file }) {
            postTeardown(outcome)
        }
        return result
    }

    /// Keeps the list of failed teardowns as Run teardown again or Erase anyway left `entry`, and returns
    /// what they did to it; `left` is the entry as the trash holds it now, `nil` when it is gone.
    ///
    /// `erased` only when the folder went; an entry the purge found gone or moved back by hand goes from
    /// the list without a word: `nil`.
    private func outcome(
        of result: PurgeResult,
        for entry: TrashedWorktree,
        left: TrashedWorktree?
    ) -> TeardownNotice? {
        let file = entry.recordFile
        if let left { keepFailed(left) } else { forgetFailed(entry) }
        let failure = result.failures.first { $0.record.recordFile == file }
        let ran = result.teardowns.first { $0.record.recordFile == file }
        let erased = result.erased.contains { $0.recordFile == file }
        if erased, failure == nil {
            return TeardownNotice(entry: entry, kind: .erased(tornDown: ran?.run.succeeded == true))
        } else if let failure {
            // A teardown that ran and failed again, or ran past its limit: the purge marked the entry with
            // the run. Anything else, such as one stopped by quitting, left something for another reason.
            let failedAgain = ran.map { !$0.run.succeeded && failure.record.failedTeardown == $0.run } ?? false
            let kind: TeardownNotice.Kind = failedAgain ? .failed : .leftover(reason: failure.reason)
            return TeardownNotice(entry: failure.record, kind: kind)
        }
        return nil
    }

    /// The trashed worktrees whose teardown failed, newest first, as the trash holds them now.
    private func readFailedTeardowns() async -> [TrashedWorktree] {
        await trash.failedTeardowns(
            settings: appSettings.settings,
            projects: appWindows.allStores.map(\.project.root)
        )
    }

    /// Posts `notice` in place of the entry's earlier one, in the window of its project, else the window in
    /// front.
    ///
    /// - Returns: The notice's id in the center.
    @discardableResult
    private func postTeardown(_ notice: TeardownNotice) -> UUID {
        let project = appWindows.projects.first {
            PathKey.normalized($0.project.root) == PathKey.normalized(notice.project)
        }
        // A project that is not open has no group of its own in the history: Drakkar's holds it, by name.
        let source = project?.noticeSource ?? NoticeSource(projectName: notice.project.lastPathComponent)
        return noticeCenter.post(
            .teardown(notice),
            category: .app,
            from: source,
            in: project.flatMap { delegate?.projectNoticeWindow(of: $0) } ?? delegate?.appNoticeWindow
        )
    }

    /// Keeps `entry` among the failed teardowns, in place of what was read of it before, newest first.
    private func keepFailed(_ entry: TrashedWorktree) {
        forgetFailed(entry)
        failedTeardownEntries.append(entry)
        failedTeardownEntries.sort { $0.deletedAt > $1.deletedAt }
    }

    private func forgetFailed(_ entry: TrashedWorktree) {
        failedTeardownChanges += 1
        failedTeardownEntries.removeAll { $0.recordFile == entry.recordFile }
    }
}

extension WorkspaceTrash: ProjectTeardownsApp {}
