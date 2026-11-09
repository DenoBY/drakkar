import DrakkarModel
import DrakkarServices
import DrakkarState

/// The Claude adapter's translator of one store, as the hook server keeps one for the app.
private final class HookFeed {
    weak var store: AppStore?
    var translator = ClaudeHookTranslator()

    init(store: AppStore) {
        self.store = store
    }
}

/// The feed of each store a harness or scenario played hooks to, by the store's identity.
private var feeds: [ObjectIdentifier: HookFeed] = [:]

extension AppStore {
    /// Plays a Claude Code hook event to the store through the Claude adapter, as the hook server does.
    func handle(_ hook: ClaudeHookEvent) {
        let key = ObjectIdentifier(self)
        // A store at the address of a gone one starts afresh.
        let feed = feeds[key].flatMap { $0.store === self ? $0 : nil } ?? HookFeed(store: self)
        if feeds[key] !== feed {
            // The feeds of gone stores go with the first event of a new one.
            feeds = feeds.filter { $0.value.store != nil }
            feeds[key] = feed
        }
        guard let event = feed.translator.translate(hook) else { return }
        handle(event)
    }
}
