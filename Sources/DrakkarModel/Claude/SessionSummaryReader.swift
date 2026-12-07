#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Reads the summary of a Claude Code session from the start and the end of its transcript.
///
/// Indexing hundreds of sessions must not parse whole files that run to tens of megabytes. The
/// first prompt, cwd and start time are near the start; Claude Code re-appends the titles near
/// the end, next to the last branch and time. Only the message count needs the whole file, and
/// `MessageCounter` gets it without decoding JSON.
///
/// Summaries outlive the launch in the session index (`SessionIndexFile`), until the app's build changes.
package enum SessionSummaryReader {
    /// Bytes to read from the start of a transcript.
    package static let headBytes = 64 * 1024
    /// Bytes to read from the end of a transcript.
    package static let tailBytes = 256 * 1024

    /// Builds the summary of a session.
    ///
    /// - Parameters:
    ///   - head: Bytes from the start of the transcript; a cut last line is ignored.
    ///   - tail: Bytes from the end; a cut first line is ignored. `nil` when `head` is the whole file.
    ///   - messageCount: User and assistant records in the whole file, from `MessageCounter`.
    ///   - transcript: Path of the `.jsonl`; its name is the session id, its folder the project.
    ///   - modifiedAt: Modification date of the file, used when no record has a timestamp.
    /// - Returns: The summary, or `nil` when no record says where the session ran.
    package static func summary(
        head: Data,
        tail: Data?,
        messageCount: Int,
        transcript: URL,
        modifiedAt: Date
    ) -> SessionSummary? {
        let (headRecords, records) = Self.records(head: head, tail: tail)

        let folder = transcript.deletingLastPathComponent().lastPathComponent
        let cwds = records.compactMap(\.cwd).filter { !$0.isEmpty }
        // A session that moved into a worktree started with the repository root as cwd, but its
        // transcript lives in the worktree's folder, and `claude --resume` looks for it there.
        guard let cwd = cwds.first(where: { ProjectFolderName.encode($0) == folder }) ?? cwds.first else {
            return nil
        }

        let (title, source) = title(of: records, firstPromptFrom: headRecords)
        return SessionSummary(
            id: transcript.deletingPathExtension().lastPathComponent,
            agent: .claude,
            cwd: URL(filePath: cwd, directoryHint: .isDirectory),
            title: title,
            titleSource: source,
            branch: records.last { $0.gitBranch?.isEmpty == false }?.gitBranch,
            messageCount: messageCount,
            startedAt: headRecords.lazy.compactMap { TranscriptDate.parse($0.timestamp) }.first,
            updatedAt: records.reversed().lazy.compactMap { TranscriptDate.parse($0.timestamp) }.first ?? modifiedAt,
            isHeadless: isHeadless(entrypoint: records.lazy.compactMap(\.entrypoint).first),
            transcript: transcript
        )
    }

    /// Reads what a live session is called: its last rename, the title Claude Code gave it, else its first prompt as one
    /// line without the files and pastes it starts with.
    ///
    /// - Parameters:
    ///   - head: Bytes from the start of the transcript; a cut last line is ignored.
    ///   - tail: Bytes from the end; a cut first line is ignored. `nil` when `head` is the whole file.
    /// - Returns: The title, `nil` while the session has none of them.
    package static func title(head: Data, tail: Data?) -> SessionTitle? {
        let (headRecords, records) = Self.records(head: head, tail: tail)
        if let name = name(of: records) { return name }
        let prompt = headRecords.lazy.filter(isPrompt).compactMap { TranscriptText.promptLine($0.text()) }.first
        return prompt.map { SessionTitle(text: $0, source: .firstPrompt) }
    }

    /// The records of the head and of the whole of what was read, the head's first.
    private static func records(head: Data, tail: Data?) -> (head: [TranscriptRecord], all: [TranscriptRecord]) {
        var splitter = JSONLineSplitter()
        var headLines = splitter.append(head)
        var tailLines: [Data] = []
        if let tail {
            tailLines = Array(JSONLineSplitter.lines(in: tail).dropFirst())
        } else if let last = splitter.finish() {
            headLines.append(last)
        }
        let headRecords = headLines.compactMap(decode)
        return (headRecords, headRecords + tailLines.compactMap(decode))
    }

    /// True for `sdk-cli`, `sdk-ts` and other entry points of the SDK and `claude -p`; `cli` and
    /// `claude-desktop` are not, and neither are old transcripts without one.
    private static func isHeadless(entrypoint: String?) -> Bool {
        entrypoint?.hasPrefix("sdk") ?? false
    }

    private static func decode(_ line: Data) -> TranscriptRecord? {
        JSONDecoder.decodeLine(TranscriptRecord.self, from: line)
    }

    /// The title by priority: the last `/rename`, the last generated title, the first prompt.
    private static func title(
        of records: [TranscriptRecord],
        firstPromptFrom head: [TranscriptRecord]
    ) -> (String, SessionSummary.TitleSource) {
        if let name = name(of: records) { return (name.text, name.source) }
        if let prompt = head.lazy.filter(isPrompt).compactMap(firstPrompt).first {
            return (prompt, .firstPrompt)
        }
        return ("(untitled)", .none)
    }

    /// The last `/rename`, else the last generated title; `nil` when the session has neither.
    private static func name(of records: [TranscriptRecord]) -> SessionTitle? {
        if let custom = records.last(where: { $0.customTitle?.isEmpty == false })?.customTitle {
            return SessionTitle(text: TranscriptText.singleLine(custom), source: .custom)
        }
        if let generated = records.last(where: { $0.aiTitle?.isEmpty == false })?.aiTitle {
            return SessionTitle(text: TranscriptText.singleLine(generated), source: .generated)
        }
        return nil
    }

    /// The prompt of a user's record as Sessions lists it, `nil` for pure noise.
    private static func firstPrompt(_ record: TranscriptRecord) -> String? {
        let text = TranscriptText.singleLine(TranscriptText.userDisplay(TranscriptText.sanitize(record.text())))
        return text.isEmpty ? nil : text
    }

    /// True for a record of what the user typed: no tool result, meta record, summary, subagent's prompt or interrupt.
    private static func isPrompt(_ record: TranscriptRecord) -> Bool {
        guard record.type == "user", !record.isMeta, !record.isCompactSummary, !record.isSidechain else { return false }
        let text = record.text().drop(while: \.isWhitespace)
        return !text.hasPrefix("[Request interrupted by user")
    }
}

/// Counts user and assistant records of a transcript read in chunks, without decoding JSON.
///
/// A record is counted when its line contains `"type":"user"` or `"type":"assistant"`. Inside JSON
/// strings quotes are escaped, so the pattern only matches a real key; on real transcripts this
/// count equals the one from decoding every line.
package struct MessageCounter: Sendable {
    /// Records counted so far.
    package private(set) var count = 0
    private var splitter = JSONLineSplitter()

    private static let user = Data(#""type":"user""#.utf8)
    private static let assistant = Data(#""type":"assistant""#.utf8)

    package init() {}

    /// Creates a counter that resumes where another one stopped.
    ///
    /// - Parameters:
    ///   - count: Records counted in the earlier bytes.
    ///   - pendingLine: The start of a line the earlier bytes cut, from ``pendingLine``.
    package init(count: Int, pendingLine: Data) {
        self.count = count
        splitter = JSONLineSplitter(pending: pendingLine)
    }

    /// The start of the last line, not counted until it ends or ``finish()`` runs.
    package var pendingLine: Data {
        splitter.pending
    }

    /// Counts the records of a whole transcript.
    package static func count(in data: Data) -> Int {
        var counter = MessageCounter()
        counter.append(data)
        counter.finish()
        return counter.count
    }

    /// Feeds the next bytes of the file.
    package mutating func append(_ chunk: Data) {
        for line in splitter.append(chunk) {
            countLine(line)
        }
    }

    /// Counts the last line when the file does not end with a newline.
    package mutating func finish() {
        if let line = splitter.finish() {
            countLine(line)
        }
    }

    private mutating func countLine(_ line: Data) {
        if Self.contains(Self.user, in: line) || Self.contains(Self.assistant, in: line) {
            count += 1
        }
    }

    /// Byte search with `memmem`; `Data.range(of:)` is an order of magnitude slower on large files.
    private static func contains(_ pattern: Data, in line: Data) -> Bool {
        line.withUnsafeBytes { haystack in
            pattern.withUnsafeBytes { needle in
                guard let lineBase = haystack.baseAddress, let patternBase = needle.baseAddress else { return false }
                return memmem(lineBase, haystack.count, patternBase, needle.count) != nil
            }
        }
    }
}
