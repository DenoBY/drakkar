import DrakkarCore
import DrakkarServices

@testable import DrakkarState

/// The Claude adapter's translator of one store, as the hook server keeps one for the app.
private final class HookFeed {
    weak var store: AppStore?
    var translator = ClaudeHookTranslator()

    init(store: AppStore) {
        self.store = store
    }
}

/// The feed of each store that was given hooks, by the store's identity.
@MainActor private var feeds: [ObjectIdentifier: HookFeed] = [:]

extension AppStore {
    /// Plays a Claude Code hook event to the store through the Claude adapter, as the hook server does.
    func handle(_ hook: ClaudeHookEvent) {
        let key = ObjectIdentifier(self)
        // A store at the address of a gone one starts afresh.
        let feed = feeds[key].flatMap { $0.store === self ? $0 : nil } ?? HookFeed(store: self)
        feeds[key] = feed
        guard let event = feed.translator.translate(hook) else { return }
        handle(event)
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
