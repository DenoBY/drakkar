import DrakkarModel
import Foundation

/// What agents did while the user did not look: an agent finished, needs them or failed out of sight.
///
/// Until the user looks, or the agent works again (a needs you: no longer needs them), the status dot of the row the
/// event came from and of its project's tab wear the event's colour, in a ring.
struct UnseenEvents: Equatable {
    private struct Event: Equatable {
        var status: AgentStatus
        /// The pane whose agent gave the event.
        var pane: UUID
    }

    /// One event per tab, by its id: the newest.
    private var events: [UUID: Event] = [:]

    /// The event `status` stands for: done, needs you, the usage limit whenever it starts over, or error,
    /// exited and not found counting as error; `nil` for a status that is no event.
    static func event(for status: AgentStatus) -> AgentStatus? {
        switch status.category {
        case .done: .done
        case .needsYou: .needsYou
        case .limit: .limit(resetsAt: nil)
        case .failure: .error
        case .idle, .working, .waiting: nil
        }
    }

    /// The event a change of an agent's status to `status` from `before` stands for: a finish counts after
    /// work, and a failure or the usage limit only when it is new; `nil` for no event.
    static func event(
        for status: AgentStatus,
        from before: AgentStatus,
        news: AgentTurnNews = AgentTurnNews()
    ) -> AgentStatus? {
        if news.answersUser, status == .done || status.isWaiting { return .done }
        if news.repeatsAnswer { return nil }
        guard let event = event(for: status) else { return nil }
        if event == .done, !before.isBusy { return nil }
        if event == .error, before.isFailure { return nil }
        if event.isLimit, before.isLimit { return nil }
        return event
    }

    static func isOver(_ event: AgentStatus, at status: AgentStatus, answerMayBeUnseen: Bool) -> Bool {
        if status == .working { return event != .done || !answerMayBeUnseen }
        return event == .needsYou && status != .needsYou
    }

    /// True when `status` makes an earlier event of its agent old news: the agent works again.
    static func isWork(_ status: AgentStatus) -> Bool {
        switch status {
        case .working, .waiting: true
        default: false
        }
    }

    /// The event of the tab `tab`, `nil` when there is none.
    func event(ofTab tab: UUID) -> AgentStatus? {
        events[tab]?.status
    }

    /// True when there is no event at all.
    var isEmpty: Bool { events.isEmpty }

    /// Notes what `status` of the agent in `pane` stands for at `tab`, in place of an older event there.
    ///
    /// - Returns: False when nothing changed: the status is no event, or the same one is there.
    @discardableResult
    mutating func note(_ status: AgentStatus, ofTab tab: UUID, pane: UUID) -> Bool {
        guard let status = Self.event(for: status) else { return false }
        let event = Event(status: status, pane: pane)
        guard events[tab] != event else { return false }
        events[tab] = event
        return true
    }

    /// Forgets the event of `tab`; with `pane`, only one that pane's agent gave.
    ///
    /// - Returns: False when there was none to forget.
    @discardableResult
    mutating func clear(tab: UUID, from pane: UUID? = nil) -> Bool {
        guard let event = events[tab], pane == nil || event.pane == pane else { return false }
        events[tab] = nil
        return true
    }

    /// The most important event among the tabs `isListed` keeps: error, then needs you, the usage limit, done.
    func top(where isListed: (UUID) -> Bool) -> AgentStatus? {
        let listed = events.filter { isListed($0.key) }.values.map(\.status)
        return listed.isEmpty ? nil : AgentStatus.rollup(listed)
    }
}

extension ProjectStore {
    // MARK: - Unseen events

    /// The event of `tab` the user has not seen yet, `nil` when there is none.
    package func unseenEvent(of tab: TabModel) -> AgentStatus? {
        unseen.event(ofTab: tab.id)
    }

    /// The unseen event the row of `workspace` (or the main row) shows: that of its only tab.
    ///
    /// With several tabs their own rows show theirs.
    package func unseenEvent(ofRow workspace: WorkspaceModel) -> AgentStatus? {
        let own = tabs(for: workspace)
        guard own.count == 1, let tab = own.first else { return nil }
        return unseenEvent(of: tab)
    }

    /// The most important event the user has not seen in the project, for its tab in the title bar:
    /// error, then needs you, then done; `nil` once no row has one.
    package var unseenEvent: AgentStatus? {
        guard !unseen.isEmpty else { return nil }
        return unseen.top { tab(id: $0) != nil }
    }

    /// Notes what the agent in `pane` of `tab` did out of the user's sight.
    func noteUnseen(_ status: AgentStatus, of tab: TabModel, from pane: PaneModel) {
        unseen.note(status, ofTab: tab.id, pane: pane.id)
    }

    /// Takes the ring off `tab`: the user sees it, or it closed.
    func markSeen(_ tab: TabModel) {
        for pane in tab.orderedPanes { pane.answeredSinceSeen = false }
        // Observers wake on every write, even one that changes nothing.
        if unseen.event(ofTab: tab.id) != nil { unseen.clear(tab: tab.id) }
    }

    func markSeen(_ pane: PaneModel, of tab: TabModel) {
        pane.answeredSinceSeen = false
        forgetUnseen(of: tab, from: pane)
    }

    func forgetUnseen(of tab: TabModel, from pane: PaneModel) {
        var kept = unseen
        // Observers wake on every write, even one that changes nothing.
        if kept.clear(tab: tab.id, from: pane.id) { unseen = kept }
    }

    /// Takes every ring off, as if the user had looked at each row: the harness screenshots that show
    /// no events.
    package func markAllSeen() {
        if !unseen.isEmpty { unseen = UnseenEvents() }
    }

    // MARK: - Notice titles

    /// Where an agent's notice comes from: the project, the copy and the tab, such as
    /// `backend · ws-2 · Fix login redirect`.
    ///
    /// The tab is named only by a name of its own or its session's title, else it would repeat the
    /// copy; several unnamed tabs of the main checkout go by their place among its tabs:
    /// `backend · main · tab 2`. The main checkout of a folder without git has no branch and goes by the
    /// project alone, `ivroshe · tab 2`, not by its name twice.
    package func noticeTitle(of tab: TabModel) -> String {
        ([project.name] + tabNoticeParts(of: tab)).joined(separator: " · ")
    }

    /// Where a notice of `tab` comes from inside the project: the copy and the tab, such as `ws-2 · Fix login
    /// redirect`; `nil` when the project alone names it.
    func tabNoticeTitle(of tab: TabModel) -> String? {
        let parts = tabNoticeParts(of: tab)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The source of a notice of `tab`, whose agent is `agent`.
    package func noticeSource(of tab: TabModel, agent: AgentKind? = nil) -> NoticeSource {
        NoticeSource(
            project: (owner ?? self).project.root,
            projectName: (owner ?? self).project.name,
            tab: tab.id,
            tabTitle: tabNoticeTitle(of: tab),
            agent: agent ?? tab.agentPane?.kind
        )
    }

    /// The source of a notice of the whole project.
    package var noticeSource: NoticeSource {
        NoticeSource(project: (owner ?? self).project.root, projectName: (owner ?? self).project.name)
    }

    private func tabNoticeParts(of tab: TabModel) -> [String] {
        let workspace = workspace(of: tab)
        var parts = [project.name]
        if !workspace.isMain || repository.isGit { parts.append(workspace.isMain ? mainName : workspace.name) }
        let own = [tab.customTitle, tab.agentPane?.names.title].compactMap(\.self).first { !$0.isEmpty }
        if let own {
            // A workspace named after its session is not named twice.
            if own != parts.last { parts.append(own) }
        } else if workspace.isMain, mainTabs.count > 1, let index = mainTabs.firstIndex(where: { $0 === tab }) {
            parts.append("tab \(index + 1)")
        }
        return Array(parts.dropFirst())
    }
}
