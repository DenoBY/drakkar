import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The latest macOS banner of a run of an agent's backlog changes, which a change soon after joins.
struct BacklogBanner {
    /// The changes the banner tells, joined.
    var notice: BacklogNotice
    /// Until when a later change joins it.
    var until: ContinuousClock.Instant
}

extension AppStore: NoticeDomain {
    package var noticeProblems: [NoticeProblem] {
        var problems: [NoticeProblem] = []
        if isHookServerDown { problems.append(.hookServerLost(agent: hookServerLostAgent)) }
        problems += failedTeardownEntries.map { .teardownFailed($0) }
        problems += sharedFiles.conflicts.values.sorted { $0.id < $1.id }.map { .sharedFilesConflict($0) }
        problems += connections.signIns.expired.map { .connectionSignInExpired($0) }
        return problems
    }

    private func canAct(onAutomation notice: AutomationNotice) -> Bool {
        switch notice {
        case .archived(let item, _, _): inbox.canUndoArchive(item)
        case .inboxDeleted(let deletion): inbox.canUndoDelete(deletion)
        case .archivedItems(let group): inbox.canUndoArchive(group)
        case .inboxDeletedItems(let group): inbox.canUndoDelete(group)
        case .connectionDeleted(let name, _): connections.canUndoDelete(name)
        default: true
        }
    }

    package func canAct(on content: NoticeContent) -> Bool {
        switch content {
        case .flow(let notices):
            notices.allSatisfy { $0.change == nil && !$0.awaitsAllow }
                || notices.contains { $0.awaitsAllow || $0.change.map(flows.canRevert) == true }
        case .workspace(let notice):
            if case .agentSaved(let change) = notice.kind { canRevertWorkspaceSettings(change) } else { true }
        case .teardown(let notice):
            notice.kind != .failed || failedTeardownEntries.contains { $0.recordFile == notice.entry.recordFile }
        case .project(.removedMerged(_, _, let undo)), .project(.removedCopies(_, _, let undo)):
            trash.holds(undo.batch)
        case .review(let notice):
            Self.trashUndo(of: notice).map(trash.holds) ?? true
        case .flowDeleted, .placeRemoved, .projectRemoved, .setupFailed, .sharedFiles:
            isStillThere(content)
        case .branchRenamed(let result):
            // Retry on origin checks the branch again itself and tells why it does nothing.
            result.retry != nil
        case .automation(let notice):
            canAct(onAutomation: notice)
        default:
            true
        }
    }

    /// Whether what the action works on is still there: the Undo of a deleted part of a flow or of a project's place
    /// on a server, Retry of a setup whose Setup failed strip still stands, Choose… of a shared line still changed on
    /// several machines.
    private func isStillThere(_ content: NoticeContent) -> Bool {
        switch content {
        case .sharedFiles(let conflict): sharedFiles.conflicts[conflict.id] != nil
        case .flowDeleted(let deletion): flows.deletions.holds(deletion.id)
        case .placeRemoved(let removed): placePurges[removed.id] != nil
        case .projectRemoved(let removed): canUndo(removed)
        case .setupFailed(let notice): canRetry(notice)
        default: true
        }
    }

    /// The trash batch the Undo of a Review notice brings back; `nil` for a notice without one.
    private static func trashUndo(of notice: ReviewNotice) -> UUID? {
        switch notice {
        case .deleted(_, _, _, _, let undo?): undo.batch
        case .merged(_, _, _, _, _, _, let undo?, _, _, _): undo.batch
        case .groupFinished(let report): report.undo?.batch
        default: nil
        }
    }
}

extension AppStore {
    /// Makes the notice center follow the settings and whether Drakkar is in front, and hands its sounds and
    /// banners to the app.
    func connectNoticeCenter() {
        noticeCenter.domain = self
        noticeCenter.settings = settings.notifications
        noticeCenter.isAppActive = isActive
        noticeCenter.onEffect = { [weak self] effect in self?.perform(effect) }
    }

    // MARK: - Windows

    /// The window that shows what an agent of `project` did or asks: the key one, where the user looks, else
    /// the project's own.
    ///
    /// macOS does not show the banners of the app in front, so an agent of another window is told in the
    /// window the user looks at.
    func noticeWindow(for project: ProjectStore) -> NoticeWindow? {
        if let keyWindowID, windows.contains(where: { $0.id == keyWindowID }) { return .project(keyWindowID) }
        return projectNoticeWindow(of: project)
    }

    /// The window that shows an outcome of `project`, such as a merge or a git error: the project's own, at
    /// once, whichever of its projects is in front.
    func projectNoticeWindow(of project: ProjectStore) -> NoticeWindow? {
        window(of: project.owner ?? project).map { .project($0.id) }
    }

    /// The window that shows a notice of Drakkar itself, such as the hook server's: the key one, else the first.
    package var appNoticeWindow: NoticeWindow? {
        if let keyWindowID, windows.contains(where: { $0.id == keyWindowID }) { return .project(keyWindowID) }
        return windows.first.map { .project($0.id) }
    }

    // MARK: - Sounds and banners

    private func perform(_ effect: NoticeEffect) {
        switch effect {
        case .sound(let sound): services.playSound(sound)
        case .banner(let notice, let sound): postBanner(of: notice, sound: sound)
        }
    }

    /// Posts the macOS banner of `notice`; an agent's backlog change soon after the last one of the same kind
    /// joins its banner, so a run of them leaves one.
    private func postBanner(of notice: Notice, sound: NotificationSound) {
        guard let category = notice.category else { return }
        var (title, body) = notice.bannerLines
        var replacing: String?
        if case .backlog(let backlog) = notice.content, let tab = notice.source.tab {
            let key = "backlog.\(backlog.change).\(tab.uuidString)"
            let now = noticeCenter.now
            backlogBanners = backlogBanners.filter { now < $0.value.until }
            var joined = backlog
            if let earlier = backlogBanners[key] { joined.items = earlier.notice.items + backlog.items }
            let until = now + BacklogNotice.joinWindow(of: backlog.change)
            backlogBanners[key] = BacklogBanner(notice: joined, until: until)
            body = joined.notificationBody
            replacing = key
        }
        if title.isEmpty { (title, body) = (body, "") }
        var countsInBadge = false
        if case .agent(let agent) = notice.content { countsInBadge = agent.kind.countsInBadge }
        let banner = BannerNotification(
            category: category,
            tabID: notice.source.tab?.uuidString,
            title: title,
            body: body,
            sound: sound,
            notice: notice.id,
            replacing: replacing,
            countsInBadge: countsInBadge
        )
        Task { [services] in await services.notifier.post(banner) }
    }

    /// Answers a click on a macOS banner: an agent's state opens its tab; anything else brings its window
    /// forward with the history open, where its actions wait.
    func open(_ activation: BannerNotification.Activation) {
        let notice = activation.notice.flatMap(noticeCenter.notice)
        if let notice, case .automation(let told) = notice.content {
            show(told)
            return
        }
        // The background program's banner: its `notice` names an item or an automation, not a notice.
        if notice == nil, activation.tabID == nil, let id = activation.notice {
            if inbox.showKnownFromBanner(id) { return }
            Task { [weak self] in
                guard let self, await !inbox.showFromBanner(id) else { return }
                openElsewhere(activation, notice: nil)
            }
            return
        }
        openElsewhere(activation, notice: notice)
    }

    /// Answers a click on a banner that names no automation's item: its tab, or the history.
    private func openElsewhere(_ activation: BannerNotification.Activation, notice: Notice?) {
        if let notice, case .agent = notice.content, let tab = notice.source.tab {
            showTab(id: tab.uuidString)
        } else if notice == nil, let tab = activation.tabID {
            // A banner of an earlier run: the history no longer has it.
            showTab(id: tab)
        } else {
            showHistory(of: notice)
        }
    }

    /// Takes the user to what an automation's notice tells of.
    package func show(_ told: AutomationNotice) {
        switch told {
        case .changed(let automation, _):
            automations.show(automation, page: .general)
        case .inboxItem(let item, _, _, _), .archived(let item, _, _):
            inbox.show(item)
        case .foldersRenamed:
            connections.showPage()
        case .callFailed(let connection, _):
            connections.showPage(connection)
        case .signInExpired(let key, _):
            connections.showPage(key.connection)
        case .inboxDeleted, .archivedItems, .inboxDeletedItems, .deleted, .filesDeleted, .connectionDeleted, .bound,
            .movedIntoBound:
            break
        }
    }

    /// Brings forward the window of the notice's project, else the key or first window, and asks the UI to
    /// open its history.
    package func showHistory(of notice: Notice? = nil) {
        let project = notice?.source.project.flatMap(project(at:))
        if let project, let window = window(of: project) {
            select(project)
            historyToOpen = window.id
            return
        }
        guard case .project(let id)? = appNoticeWindow else { return }
        windowToFocus = id
        historyToOpen = id
    }

    /// The UI opened the history ``historyToOpen`` asked for.
    package func historyRequestHandled() {
        historyToOpen = nil
    }

    /// Go to tab on a notice of an agent's tab: opens the tab and takes the notice off the stack.
    package func goToTab(of notice: Notice) {
        noticeCenter.acted(on: notice.id)
        guard let tab = notice.source.tab else { return }
        goToTab(tab)
    }

    private func goToTab(_ tabID: UUID) {
        // A server's agent with no pane here: its project opens, and its place there shows the tab.
        if hostNotices.goToUnplaced(tabID) { return }
        // Go to tab is looking at it, even while its window is still on its way to the front.
        for project in projects.flatMap(\.placeGroup) {
            if let tab = project.tab(id: tabID) { project.markSeen(tab) }
        }
        showTab(id: tabID.uuidString)
    }
}

extension AppStore {
    /// Tells that a shared line changed on several machines: Choose… leads to the project's Workspace settings.
    func tellSharedFilesConflict(_ conflict: SharedFilesConflict, of tab: ProjectStore) {
        let project =
            projects.first { $0 === tab }
            ?? projects.first {
                PathKey.normalized($0.project.root) == PathKey.normalized(conflict.project)
            }
        noticeCenter.post(
            .sharedFiles(conflict),
            category: .app,
            from: project?.noticeSource ?? NoticeSource(projectName: conflict.projectName),
            in: project.flatMap(projectNoticeWindow) ?? appNoticeWindow
        )
    }
}
