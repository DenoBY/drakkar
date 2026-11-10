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
        feed.engine?.queuePlayed(.event(event))
        handle(event)
    }

    /// Plays what an agent's status line reported, as the host tells it.
    func playUsage(_ usage: AgentUsage, ofAgent agentID: String?) {
        feed().engine?.queuePlayed(.usage(agentID: agentID, usage))
        noteUsage(usage, ofAgent: agentID)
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
