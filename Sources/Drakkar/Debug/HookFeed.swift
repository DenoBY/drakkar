#if DEBUG
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

/// The Claude adapter's translator of one store, as the hook server keeps one for the app.
private final class HookFeed {
    weak var store: AppStore?
    var translator = ClaudeHookTranslator()
    /// This Mac's host, whose turns of the agents take what is played too; `nil` for a harness's store: what only
    /// the host's waits and checks find, such as an agent's wake that never came, never comes there.
    var engine: HostEngine?
    /// What waits for the start of each pane's agent to reach the host, by pane.
    var held: [String: [AgentNotice]] = [:]

    init(store: AppStore) {
        self.store = store
    }
}

/// The feed of each store a harness or scenario played hooks to, by the store's identity.
private var feeds: [ObjectIdentifier: HookFeed] = [:]

extension AppStore {
    /// Plays what this store is played into `engine` too, as the hook server hands the hooks to it: the host's turns
    /// of the agents follow, and tell the store what their waits and checks find.
    func playHooks(into engine: HostEngine) {
        feed().engine = engine
    }

    /// Plays a Claude Code hook event to the store through the Claude adapter, as the hook server does.
    func handle(_ hook: ClaudeHookEvent) {
        var hook = hook
        // As the host's hook reader has it: the store and the host take the event at one time.
        if hook.receivedAt == nil { hook.receivedAt = Date() }
        let feed = feed()
        guard let event = feed.translator.translate(hook) else { return }
        if let engine = feed.engine { play(.event(event), of: event.paneID, into: engine, feed: feed) }
        agentRuns.handle(event)
    }

    /// Hands `notice` of the pane `agentID` to `engine` in order with the ones before it: a real agent's hooks come
    /// once its program started, and a start the host takes after them would reset its turn, so those of a pane
    /// whose start is still on its way wait for it.
    private func play(_ notice: AgentNotice, of agentID: String?, into engine: HostEngine, feed: HookFeed) {
        guard let agentID else {
            engine.queuePlayed(notice)
            return
        }
        if let held = feed.held[agentID] {
            feed.held[agentID] = held + [notice]
            return
        }
        guard let pane = agentPane(agentID), pane.isStarting, pane.command == nil else {
            engine.queuePlayed(notice)
            return
        }
        feed.held[agentID] = [notice]
        Task { [weak self] in
            // The answer to the start, which gives the pane its command, comes once the host queued the start.
            for _ in 0..<200 {
                guard let pane = self?.agentPane(agentID), pane.command == nil, pane.launch.agentMissing == nil else {
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            for notice in feed.held.removeValue(forKey: agentID) ?? [] { engine.queuePlayed(notice) }
        }
    }

    /// The pane of the agent `agentID`, in a tab, Scratch or the Inbox.
    private func agentPane(_ agentID: String) -> PaneModel? {
        let panes = appWindows.projects.flatMap(\.tabs).flatMap(\.orderedPanes) + scratch.panes
        return (panes + inboxPanes.allPanes).first { $0.agentID == agentID }
    }

    /// Plays what an agent's status line reported, as the host tells it.
    func playUsage(_ usage: AgentUsage, by agent: AgentKind = .claude, ofAgent agentID: String?) {
        feed().engine?.queuePlayed(.usage(agentID: agentID, agent: agent, usage))
        agentRuns.noteUsage(usage, by: agent, ofAgent: agentID)
    }

    private func feed() -> HookFeed {
        let key = ObjectIdentifier(self)
        // A store at the address of a gone one starts afresh.
        let feed = feeds[key].flatMap { $0.store === self ? $0 : nil } ?? HookFeed(store: self)
        if feeds[key] !== feed {
            // The feeds of gone stores go with the first event of a new one.
            feeds = feeds.filter { $0.value.store != nil }
            feeds[key] = feed
        }
        return feed
    }
}
#endif
