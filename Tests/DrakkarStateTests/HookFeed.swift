import DrakkarModel
import DrakkarServices
import Foundation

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

extension PaneModel {
    /// The session the pane's agent runs, which its hooks carry: the one Drakkar launched it with, or the one
    /// a `/clear` or a resume moved it to; empty while it has none.
    var hookSession: String { sessionID ?? "" }
}

extension ProjectStore {
    /// A claude tab on the main checkout whose agent Drakkar launches on the new session `session`, a
    /// lowercase UUID as Drakkar writes it: hook inputs written ahead of time carry it.
    func newClaudeTab(session: String) -> TabModel {
        addTab(in: main.path, kind: .claude, start: .new(sessionID: UUID(uuidString: session) ?? UUID()))
    }
}
