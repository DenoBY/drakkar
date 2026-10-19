import DrakkarCore
import Foundation

/// Where an event the user has not seen came from.
enum UnseenOrigin: Hashable {
    case tab(UUID)
    /// An agent's copy, by its normalized path.
    case copy(String)
}

/// What agents did while the user did not look: an agent finished, needs them or failed out of sight,
/// or a subagent finished in its copy.
///
/// Until the user looks, the status dot of the row the event came from and of its project's tab take
/// the event's colour, in a ring (`AppDialogs.dc.html`, "Точка „не видели“").
struct UnseenEvents: Equatable {
    /// One event per origin: the newest.
    private var events: [UnseenOrigin: AgentStatus] = [:]

    /// The event `status` stands for: done, needs you or error, exited and not found counting as error;
    /// `nil` for a status that is no event.
    static func event(for status: AgentStatus) -> AgentStatus? {
        switch status {
        case .done: .done
        case .needsYou: .needsYou
        case .error, .exited, .notFound: .error
        case .idle, .working, .waitingForAgents, .stopped: nil
        }
    }

    /// The event at `origin`, `nil` when there is none.
    func event(at origin: UnseenOrigin) -> AgentStatus? {
        events[origin]
    }

    /// True when there is no event at all.
    var isEmpty: Bool { events.isEmpty }

    /// Notes what `status` stands for at `origin`, in place of an older event there.
    ///
    /// - Returns: False when nothing changed: the status is no event, or the same one is there.
    @discardableResult
    mutating func note(_ status: AgentStatus, at origin: UnseenOrigin) -> Bool {
        guard let event = Self.event(for: status), events[origin] != event else { return false }
        events[origin] = event
        return true
    }

    /// Forgets the event at `origin`; false when there was none.
    @discardableResult
    mutating func clear(_ origin: UnseenOrigin) -> Bool {
        events.removeValue(forKey: origin) != nil
    }

    /// Forgets the events of the copies whose normalized paths `listed` leaves out.
    ///
    /// - Returns: False when there was none to forget.
    @discardableResult
    mutating func keepCopies(_ listed: Set<String>) -> Bool {
        let gone = events.keys.filter { origin in
            if case .copy(let key) = origin { !listed.contains(key) } else { false }
        }
        gone.forEach { events[$0] = nil }
        return !gone.isEmpty
    }

    /// True when an event of some copy is noted.
    var hasCopies: Bool {
        events.keys.contains { if case .copy = $0 { true } else { false } }
    }

    /// The most important event among the origins `isListed` keeps: error, then needs you, then done.
    func top(where isListed: (UnseenOrigin) -> Bool) -> AgentStatus? {
        let listed = events.filter { isListed($0.key) }.values
        return listed.isEmpty ? nil : AgentStatus.rollup(listed)
    }
}

extension ProjectStore {
    // MARK: - Unseen events

    /// The event of `tab` the user has not seen yet, `nil` when there is none.
    package func unseenEvent(of tab: TabModel) -> AgentStatus? {
        unseen.event(at: .tab(tab.id))
    }

    /// The unseen event the row of `workspace` (or the main row) shows: that of its only tab.
    ///
    /// With several tabs their own rows show theirs.
    package func unseenEvent(ofRow workspace: WorkspaceModel) -> AgentStatus? {
        let own = tabs(for: workspace)
        guard own.count == 1, let tab = own.first else { return nil }
        return unseenEvent(of: tab)
    }

    /// True when a subagent finished in the agent's copy `copy` and the user has not opened it in Review.
    package func isUnseen(copy: WorkspaceModel) -> Bool {
        unseen.event(at: .copy(PathKey.normalized(copy.path))) != nil
    }

    /// True when a copy of the `⑂` row under `parentPath` (and its tab `tab`, when the row is a tab's)
    /// holds an unseen finish: the closed row shows it.
    package func hasUnseenCopy(under parentPath: URL, tab: UUID?) -> Bool {
        !unseen.isEmpty && agentWorktrees(under: parentPath, tab: tab).contains(where: isUnseen(copy:))
    }

    /// The most important event the user has not seen in the project, for its tab in the title bar:
    /// error, then needs you, then done; `nil` once no row has one.
    package var unseenEvent: AgentStatus? {
        guard !unseen.isEmpty else { return nil }
        let copies = Set(agentWorktrees.values.joined().map { PathKey.normalized($0.path) })
        return unseen.top { origin in
            switch origin {
            case .tab(let id): tab(id: id) != nil
            case .copy(let key): copies.contains(key)
            }
        }
    }

    /// Notes what the agent of `tab` did out of the user's sight.
    func noteUnseen(_ status: AgentStatus, of tab: TabModel) {
        unseen.note(status, at: .tab(tab.id))
    }

    /// Notes that a subagent finished in `copy` while the user did not look at it in Review.
    func noteUnseenFinish(in copy: WorkspaceModel) {
        unseen.note(.done, at: .copy(PathKey.normalized(copy.path)))
    }

    /// Takes the ring off `tab`: the user sees it, or it closed.
    func markSeen(_ tab: TabModel) {
        let origin = UnseenOrigin.tab(tab.id)
        // Observers wake on every write, even one that changes nothing.
        if unseen.event(at: origin) != nil { unseen.clear(origin) }
    }

    /// Takes the ring off `copy`: the user sees it in Review.
    func markSeen(copy: WorkspaceModel) {
        let origin = UnseenOrigin.copy(PathKey.normalized(copy.path))
        if unseen.event(at: origin) != nil { unseen.clear(origin) }
    }

    /// Forgets the finishes of copies no longer listed: removed, or gone from git's list.
    func forgetUnseenOfGoneCopies() {
        guard unseen.hasCopies else { return }
        let listed = Set(agentWorktrees.values.joined().map { PathKey.normalized($0.path) })
        var kept = unseen
        // Observers wake on every write, even one that changes nothing.
        if kept.keepCopies(listed) { unseen = kept }
    }

    /// Takes every ring off, as if the user had looked at each row: the harness pictures of the boards
    /// that draw no events.
    package func markAllSeen() {
        if !unseen.isEmpty { unseen = UnseenEvents() }
    }

    // MARK: - Notice titles

    /// Where an agent's notice comes from: the project, the copy and the tab, such as
    /// `backend · ws-2 · Fix login redirect`.
    ///
    /// The tab is named only by a name of its own or its session's title, else it would repeat the
    /// copy; several unnamed tabs of the main checkout go by their place among its tabs:
    /// `backend · main · tab 2`.
    package func noticeTitle(of tab: TabModel) -> String {
        let workspace = workspace(of: tab)
        var parts = [project.name, workspace.isMain ? mainName : workspace.name]
        let own = [tab.customTitle, tab.agentPane?.sessionTitle].compactMap(\.self).first { !$0.isEmpty }
        if let own {
            parts.append(own)
        } else if workspace.isMain, mainTabs.count > 1, let index = mainTabs.firstIndex(where: { $0 === tab }) {
            parts.append("tab \(index + 1)")
        }
        return parts.joined(separator: " · ")
    }
}
