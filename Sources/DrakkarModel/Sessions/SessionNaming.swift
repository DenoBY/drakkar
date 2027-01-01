package struct SessionNaming: Hashable, Sendable {
    package var title: String?
    package var transcriptTitle: String?
    package var firstPrompt: String?
    package var saved: String?

    /// True when the user may have prompted before anyone listened: a prompt heard may not be the first then.
    private let missedStart: Bool

    package init(missedStart: Bool = false) {
        self.missedStart = missedStart
    }

    package var shown: String? {
        [title, transcriptTitle, firstPrompt, saved].lazy.compactMap(\.self).first { !$0.isEmpty }
    }

    package var hasTitle: Bool { title != nil || transcriptTitle != nil }

    package mutating func take(_ event: AgentEvent) {
        if let line = event.userPromptLine, firstPrompt == nil {
            if !missedStart { firstPrompt = line } else if saved == nil { saved = line }
        }
        if let title = event.sessionTitle, !title.isEmpty { self.title = title }
    }

    package mutating func take(_ read: SessionTitle?) {
        guard let read, !read.text.isEmpty else { return }
        switch read.source {
        case .custom where title != nil: title = read.text
        case .custom, .generated: transcriptTitle = read.text
        case .firstPrompt: if firstPrompt == nil { firstPrompt = read.text }
        case .none: break
        }
    }
}

extension AgentEvent {
    /// True when the session's transcript may have a title now: a turn ended, after which the agent titles it, or the
    /// agent resumed it.
    package var mayHaveTitled: Bool { subagentID == nil && (endsTurn || resumesSession) }

    package var startsConversation: Bool {
        switch kind {
        case .sessionStarted(.startup, _), .sessionStarted(.clear, _): true
        default: false
        }
    }
}
