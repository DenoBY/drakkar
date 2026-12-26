import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `sessions.*` group: the sessions of the host's agents on its disk, all agents' together unless the
/// call names one.
///
/// The method is `sessions.<case>`; its params are the call itself. Paths are the host's.
package enum SessionsCall: Codable, Hashable, Sendable {
    /// The summaries of `scope`, newest first, on a stream: they can outgrow an RPC frame.
    case list(scope: SessionScope)
    /// The summaries of `scope` now and after every change, a live stream of JSON lines of them, until
    /// `stop` with `id`.
    case watch(scope: SessionScope, id: UUID)
    /// A whole transcript parsed, on a stream.
    case transcript(file: URL, agent: AgentKind)
    /// A live session's transcript, a live stream of ``TranscriptLine``s: the whole of it first, then again
    /// after every append, until `stop` with `id`.
    case follow(file: URL, agent: AgentKind, id: UUID)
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
    /// What a live session is called, from its transcript, looked for first in the folder it started in.
    case title(session: AgentSession, directory: URL)
    /// Writes what the host keeps of the sessions between runs now.
    case saveIndex
    /// The folders the agents have worked in that still exist, most recently active first, on a stream; none under
    /// `worktreesRoot`, the configured root of workspaces.
    case projects(worktreesRoot: URL?)
    /// The agents with sessions in `folders` or deeper, gone folders and copies of repositories included.
    case agents(folders: [URL])
    /// On the machine a workspace leaves: packs the sessions that ran in it as the bytes of the move's
    /// ``MovePart/sessions`` part, kept out of the agent's folder until the move is done (``SessionsExport``).
    case export(move: UUID, workspace: URL, workspaceID: UUID)
    /// On the machine it moves to: lays the move's sessions into the agent's folder of the workspace that will be
    /// at `workspace` (``SessionsImport``); each file must hash as `parts`, from ``SessionsExport``, say. None asks
    /// again for what was laid.
    case `import`(move: UUID, workspace: URL, workspaceID: UUID, parts: [MovedAgentSessions])
    /// On the machine it left, once the other took the workspace: removes the sessions that moved.
    case release(move: UUID)
    /// On either machine, before the move is committed: takes back what `export` or `import` did.
    case abort(move: UUID)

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
        case .title: "sessions.title"
        case .saveIndex: "sessions.saveIndex"
        case .projects: "sessions.projects"
        case .agents: "sessions.agents"
        case .export: "sessions.export"
        case .import: "sessions.import"
        case .release: "sessions.release"
        case .abort: "sessions.abort"
        }
    }

    /// True for the call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .rename, .export, .import, .release, .abort: true
        case .list, .watch, .transcript, .follow, .live, .watchLive, .stop, .hasTranscript, .title, .saveIndex,
            .projects, .agents:
            false
        }
    }
}

/// The sessions a move takes along, as `sessions.export` packed them.
package struct SessionsExport: Codable, Hashable, Sendable {
    package var parts: [MovedAgentSessions]
    /// The bytes of the move's sessions part, all agents' in one; `nil` when there are no sessions.
    package var package: MovePackage?

    package init(parts: [MovedAgentSessions], package: MovePackage?) {
        self.parts = parts
        self.package = package
    }
}

package struct MovedAgentSessions: Codable, Hashable, Sendable {
    package var agent: AgentKind
    package var sessions: [MovedSession]
    /// Their files by their path in the agent's folder, each with the SHA-256 of its bytes; in the move's sessions part
    /// they are under the agent's name.
    package var files: [String: String]

    package init(agent: AgentKind, sessions: [MovedSession], files: [String: String]) {
        self.agent = agent
        self.sessions = sessions
        self.files = files
    }
}

package struct MovedSession: Codable, Hashable, Sendable {
    package var id: String
    /// The name its agent keeps apart from its files; `nil` when they hold it, or it has none.
    package var name: String?
    package var isSubagent: Bool

    package init(id: String, name: String? = nil, isSubagent: Bool = false) {
        self.id = id
        self.name = name
        self.isSubagent = isSubagent
    }
}

/// The sessions as `sessions.import` laid them out on the machine a workspace moved to.
package struct SessionsImport: Codable, Hashable, Sendable {
    /// The transcript of each session by its id: what the agent resumes there.
    package var transcripts: [String: URL]

    package init(transcripts: [String: URL]) {
        self.transcripts = transcripts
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
