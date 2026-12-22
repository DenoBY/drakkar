import Observation

@Observable
package final class SessionNames {
    /// Title the session got from the user or the agent.
    package internal(set) var title: String?
    /// What the session's transcript calls it, read once its turn ends: the title the agent gave it, or a rename its
    /// events have not told yet; `nil` until then.
    package internal(set) var transcriptTitle: String?
    /// The user's first prompt in the session as one line, its name until it has a title; `nil` before it.
    package internal(set) var firstPrompt: String?
    /// The name the session had when the app last quit, until the session's own names are known again.
    package internal(set) var saved: String?

    /// What the session is called: its rename, the title the agent gave it, its first prompt, or the name it had at
    /// the last quit; `nil` before any.
    package var shown: String? {
        [title, transcriptTitle, firstPrompt, saved].lazy.compactMap(\.self).first { !$0.isEmpty }
    }

    /// Forgets the names of the session the pane ran: it starts a new conversation.
    func forget() {
        title = nil
        transcriptTitle = nil
        firstPrompt = nil
        saved = nil
    }
}
