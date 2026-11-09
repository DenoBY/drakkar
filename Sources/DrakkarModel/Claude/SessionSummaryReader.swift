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
        var splitter = JSONLineSplitter()
        var headLines = splitter.append(head)
        var tailLines: [Data] = []
        if let tail {
            tailLines = Array(JSONLineSplitter.lines(in: tail).dropFirst())
        } else if let last = splitter.finish() {
            headLines.append(last)
        }
        let headRecords = headLines.compactMap(decode)
        let tailRecords = tailLines.compactMap(decode)
        let records = headRecords + tailRecords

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
        if let custom = records.last(where: { $0.customTitle?.isEmpty == false })?.customTitle {
            return (TranscriptText.singleLine(custom), .custom)
        }
        if let generated = records.last(where: { $0.aiTitle?.isEmpty == false })?.aiTitle {
            return (TranscriptText.singleLine(generated), .generated)
        }
        if let prompt = head.lazy.compactMap(firstPrompt).first {
            return (prompt, .firstPrompt)
        }
        return ("(untitled)", .none)
    }

    /// The prompt of a user record, `nil` for tool results, meta records and pure noise.
    private static func firstPrompt(_ record: TranscriptRecord) -> String? {
        guard record.type == "user", !record.isMeta, !record.isCompactSummary, !record.isSidechain else { return nil }
        let text = TranscriptText.singleLine(TranscriptText.userDisplay(TranscriptText.sanitize(record.text())))
        return text.isEmpty || text.hasPrefix("[Request interrupted by user") ? nil : text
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
