/// What a rename in the Files tree did to the references of what it renamed, as a reply to the user's own action.
package struct FileRenameOutcome: Sendable, Hashable {
    /// The dot: done, an edit that failed, or a server that had no part in it.
    package var tone: NoticeMessage.Tone
    /// `Updated 7 references in 3 files`.
    package var title: String
    /// `conn.py → link.py`.
    package var text: String
    /// Why a server had no part in it, a line each: `pyright did not answer in 5 s`.
    package var note: String?
    /// The edits that failed, red lines: `tests/test_conn.py: changed on disk`.
    package var alert: String?

    package init(tone: NoticeMessage.Tone, title: String, text: String, note: String? = nil, alert: String? = nil) {
        self.tone = tone
        self.title = title
        self.text = text
        self.note = note
        self.alert = alert
    }

    /// How long it stays: a plain success goes sooner, anything to read stays.
    package var lifetime: NoticeLifetime {
        tone == .done ? .reply : .standard
    }
}
