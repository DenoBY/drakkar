import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `sessions.*` group: an agent's sessions on the host's disk.
///
/// The method is `sessions.<case>`; its params are the call itself. Paths are the host's.
package enum SessionsCall: Codable, Hashable, Sendable {
    /// The summaries of `scope`, newest first, on a stream: they can outgrow an RPC frame.
    case list(scope: SessionScope)
    /// The summaries of `scope` now and after every change, a live stream of JSON lines of them, until
    /// `stop` with `id`.
    case watch(scope: SessionScope, id: UUID)
    /// A whole transcript parsed, on a stream.
    case transcript(file: URL)
    /// A live session's transcript, a live stream of ``TranscriptLine``s: the whole of it first, then again
    /// after every append, until `stop` with `id`.
    case follow(file: URL, id: UUID)
    /// The running agent processes, on a stream.
    case live
    /// The running agent processes now and after every change, a live stream of JSON lines of them, until
    /// `stop` with `id`.
    case watchLive(id: UUID)
    /// Ends the live stream the client named `id`.
    case stop(id: UUID)
    /// Renames a session the way the agent's own rename does.
    case rename(session: SessionSummary, title: String)
    /// Whether the transcript of a session is anywhere among the agent's sessions.
    case hasTranscript(sessionID: String)
    /// Writes what the host keeps of the sessions between runs now.
    case saveIndex
    /// The folders the agent has worked in that still exist, most recently active first, on a stream; none under
    /// `worktreesRoot`, the configured root of workspaces.
    case projects(worktreesRoot: URL?)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "sessions.list"
        case .watch: "sessions.watch"
        case .transcript: "sessions.transcript"
        case .follow: "sessions.follow"
        case .live: "sessions.live"
        case .watchLive: "sessions.watchLive"
        case .stop: "sessions.stop"
        case .rename: "sessions.rename"
        case .hasTranscript: "sessions.hasTranscript"
        case .saveIndex: "sessions.saveIndex"
        case .projects: "sessions.projects"
        }
    }

    /// True for the call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        if case .rename = self { true } else { false }
    }
}

/// A line of `sessions.follow`: the transcript as it is now, by the items that changed since the line before.
package enum TranscriptLine: Codable, Hashable, Sendable {
    /// The first `kept` items of the line before stay; `items` follow them.
    case items(kept: Int, items: [TranscriptItem])
    /// The transcript could not be followed; the stream ends after it.
    case failed(SessionStoreError)

    /// The line that turns `previous` into `latest`.
    package init(from previous: [TranscriptItem], to latest: [TranscriptItem]) {
        let kept = zip(previous, latest).prefix { $0 == $1 }.count
        self = .items(kept: kept, items: Array(latest[kept...]))
    }

    /// The items after this line, given those after the line before.
    ///
    /// - Returns: `nil` for a failure, or a line that keeps more items than there were.
    package func applied(to previous: [TranscriptItem]) -> [TranscriptItem]? {
        guard case .items(let kept, let items) = self, kept <= previous.count else { return nil }
        return previous.prefix(kept) + items
    }
}
