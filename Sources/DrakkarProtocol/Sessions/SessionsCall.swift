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
///
/// A change of more than ``partBytes`` goes in several lines, each a part of it: the transcript is whole only after
/// the last.
package enum TranscriptLine: Codable, Hashable, Sendable {
    /// The first `kept` items of the line before stay; `items` follow them, and the transcript is whole.
    case items(kept: Int, items: [TranscriptItem])
    /// As ``items(kept:items:)``, with more lines of the same change to come.
    case part(kept: Int, items: [TranscriptItem])
    /// The transcript could not be followed; the stream ends after it.
    case failed(SessionStoreError)

    /// About how many bytes of items one line carries.
    package static let partBytes = 1 << 20

    /// The lines that turn `previous` into `latest`, each with about `partBytes` of items.
    ///
    /// - Parameters:
    ///   - previous: What the client has.
    ///   - latest: What it is to have.
    ///   - partBytes: About how many bytes of items one line carries; an item larger than it goes alone.
    /// - Returns: The parts, the last one an ``items(kept:items:)``.
    package static func lines(
        from previous: [TranscriptItem],
        to latest: [TranscriptItem],
        partBytes: Int = partBytes
    ) -> [TranscriptLine] {
        var kept = zip(previous, latest).prefix { $0 == $1 }.count
        var lines: [TranscriptLine] = []
        var part: [TranscriptItem] = []
        var bytes = 0
        let encoder = RPCCoding.encoder
        for item in latest[kept...] {
            let size = (try? encoder.encode(item).count) ?? 0
            if !part.isEmpty, bytes + size > partBytes {
                lines.append(.part(kept: kept, items: part))
                kept += part.count
                part = []
                bytes = 0
            }
            part.append(item)
            bytes += size
        }
        lines.append(.items(kept: kept, items: part))
        return lines
    }

    /// True when the transcript is whole after the line.
    package var isWhole: Bool {
        if case .part = self { false } else { true }
    }

    /// The items after this line, given those after the line before.
    ///
    /// - Returns: `nil` for a failure, or a line that keeps more items than there were.
    package func applied(to previous: [TranscriptItem]) -> [TranscriptItem]? {
        switch self {
        case .items(let kept, let items), .part(let kept, let items):
            guard kept <= previous.count else { return nil }
            return previous.prefix(kept) + items
        case .failed:
            return nil
        }
    }
}
