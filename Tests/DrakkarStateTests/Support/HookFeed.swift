import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The Claude adapter's translator of one store, as the hook server keeps one for the app.
private final class HookFeed {
    weak var store: AppStore?
    var translator = ClaudeHookTranslator()
    /// This Mac's host, whose turns of the agents take what is played too; `nil` for a store of a fixture without
    /// one, whose hooks only the store takes.
    var host: EngineHookRelay?
    /// What waits for the start of each pane's agent to reach the host, by pane.
    var held: [String: [DrakkarProtocol.AgentNotice]] = [:]

    init(store: AppStore) {
        self.store = store
    }
}

/// The feed of each store that was given hooks, by the store's identity.
@MainActor private var feeds: [ObjectIdentifier: HookFeed] = [:]

extension AppStore {
    /// Plays what this store is played into the engine of `host` too, as the hook server hands the hooks to it: the
    /// host's turns of the agents follow, and tell the store what their waits and checks find.
    func playHooks(into host: EngineHookRelay) {
        feed().host = host
    }

    /// Plays a Claude Code hook event to the store through the Claude adapter, as the hook server does.
    func handle(_ hook: ClaudeHookEvent) {
        var hook = hook
        // As the host's hook reader has it: the store and the host take the event at one time, on the clock the host's
        // turns go by.
        if hook.receivedAt == nil { hook.receivedAt = now() }
        guard let event = feed().translator.translate(hook) else { return }
        play(event)
    }

    /// Plays an agent's event to the store and to this Mac's host, as the hook server hands it over.
    func play(_ event: AgentEvent) {
        var event = event
        if event.receivedAt == nil { event.receivedAt = now() }
        let feed = feed()
        if let host = feed.host {
            let notice = DrakkarProtocol.AgentNotice.event(event)
            let pane = event.paneID.flatMap { agentRuns.runningAgent($0)?.pane }
            if let pane, let held = feed.held[pane.agentID] {
                feed.held[pane.agentID] = held + [notice]
            } else if let pane, pane.isStarting, pane.command == nil {
                // A real agent's hooks come once its program started: a start the host takes after them would reset
                // its turn. They wait for the start to reach the host, in order.
                feed.held[pane.agentID] = [notice]
                holdUntilStarted(pane, feed: feed, host: host)
            } else {
                host.play(notice)
            }
        }
        agentRuns.handle(event)
    }

    /// Hands the host what was held for `pane` once its start reached the host: the answer to its start, which gives
    /// the pane its command, comes after the host queued it.
    private func holdUntilStarted(_ pane: PaneModel, feed: HookFeed, host: EngineHookRelay) {
        let agentID = pane.agentID
        Task { [weak self] in
            _ = await eventually {
                pane.command != nil || pane.launch.unlaunched != nil || self?.agentRuns.runningAgent(agentID) == nil
            }
            for notice in feed.held.removeValue(forKey: agentID) ?? [] { host.play(notice) }
        }
    }

    /// True while events played wait for the start of their pane's agent to reach the host.
    var holdsPlayedHooks: Bool {
        !feed().held.isEmpty
    }

    /// Plays what an agent's status line reported, as the host tells it.
    func playUsage(_ usage: AgentUsage, by agent: AgentKind = .claude, ofAgent agentID: String?) {
        feed().host?.play(DrakkarProtocol.AgentNotice.usage(agentID: agentID, agent: agent, usage))
        agentRuns.noteUsage(usage, by: agent, ofAgent: agentID)
    }

    private func feed() -> HookFeed {
        let key = ObjectIdentifier(self)
        // A store at the address of a gone one starts afresh.
        let feed = feeds[key].flatMap { $0.store === self ? $0 : nil } ?? HookFeed(store: self)
        feeds[key] = feed
        return feed
    }
}

extension SubagentActivity {
    /// Takes a hook event that starts no background task through the Claude adapter; what the adapter keeps
    /// between events is not needed for it.
    mutating func record(_ hook: ClaudeHookEvent) {
        var translator = ClaudeHookTranslator()
        if let event = translator.translate(hook) { record(event) }
    }

    /// The subagent of the copy with `marker` that the main agent's turn `hook` ends shows never started.
    func unstartedAgent(of marker: DrakkarWorktreeMarker, endingTurn hook: ClaudeHookEvent) -> String? {
        var translator = ClaudeHookTranslator()
        return translator.translate(hook).flatMap { unstartedAgent(of: marker, endingTurn: $0) }
    }
}

extension PaneModel {
    /// The session the pane's agent runs, which its hooks carry: the one Drakkar launched it with, or the one
    /// a `/clear` or a resume moved it to; an id of the agent's own choosing while the pane has none.
    var hookSession: String { sessionID ?? agentID }
}

extension ProjectStore {
    /// A claude tab on the main checkout whose agent Drakkar launches on the new session `session`, a
    /// lowercase UUID as Drakkar writes it: hook inputs written ahead of time carry it.
    func newClaudeTab(session: String) -> TabModel {
        tabState.addTab(in: main.path, kind: .claude, start: .new(sessionID: session))
    }
}
