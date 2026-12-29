import DrakkarModel
import Observation

@Observable
package final class SessionNames {
    package internal(set) var naming = SessionNaming()

    package var title: String? { naming.title }
    package var transcriptTitle: String? { naming.transcriptTitle }
    package var shown: String? { naming.shown }
    /// The name the session had when the app last quit, until the session's own names are known again.
    var saved: String? {
        get { naming.saved }
        set { naming.saved = newValue }
    }

    func take(_ event: AgentEvent) {
        change { $0.take(event) }
    }

    func take(_ read: SessionTitle?) {
        change { $0.take(read) }
    }

    /// Forgets the names of the session the pane ran: it starts a new conversation.
    func forget() {
        change { $0 = SessionNaming() }
    }

    private func change(_ change: (inout SessionNaming) -> Void) {
        var changed = naming
        change(&changed)
        if changed != naming { naming = changed }
    }
}
