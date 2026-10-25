import DrakkarCore
import Foundation
import os

/// Where `ClaudeSessionStore` keeps its index of transcripts between launches, and how often it writes it.
///
/// With the index, a launch lists the sessions from it and reads only the transcripts that changed
/// since: an entry counts only while its transcript has the size and date it was read at.
package struct SessionIndexFile: Sendable {
    package static let fileName = "session-index.json"
    /// Format of the file.
    ///
    /// Raise it with any change to what an entry holds or to how a summary or
    /// the message count is made from a transcript: an older file is then dropped, not shown.
    static let version = 1

    package var url: URL
    /// Quiet time after a change before the index is written.
    package var quiet: Duration
    /// The longest a change waits for its write while changes keep coming, as from a running agent.
    package var longest: Duration

    package init(url: URL, quiet: Duration = .seconds(2), longest: Duration = .seconds(60)) {
        self.url = url
        self.quiet = quiet
        self.longest = longest
    }

    /// The index in Drakkar's data folder.
    package static func inside(_ folder: AppSupportFolder) -> SessionIndexFile {
        SessionIndexFile(url: folder.file(fileName))
    }
}

/// The summary of a transcript and what is needed to update it after an append.
struct SessionIndexEntry: Sendable {
    /// Bytes kept from the end of what was read, to tell an append from a rewrite.
    static let edgeBytes = 64

    var size: UInt64
    var modified: Date
    /// Counter after exactly `size` bytes, before `finish()`, so it can resume.
    var counter: MessageCounter
    /// The last bytes before `size`; the count resumes only while the file still has them there.
    var edge: Data
    /// `nil` when no record says where the session ran.
    var summary: SessionSummary?

    var summaries: [SessionSummary] {
        summary.map { [$0] } ?? []
    }

    /// True when this entry was read from a later state of the file: a later date, or a bigger
    /// size at the same date.
    func isNewer(than other: SessionIndexEntry) -> Bool {
        modified == other.modified ? size > other.size : modified > other.modified
    }
}

extension SessionIndexFile {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")

    /// What the file holds.
    private struct Document: Codable {
        var version: Int
        var transcripts: [Transcript]
    }

    private struct Transcript: Codable {
        var path: String
        var size: UInt64
        var modified: Date
        var count: Int
        var pendingLine: Data?
        var edge: Data
        var summary: Summary?
    }

    private struct Summary: Codable {
        var id: String
        var cwd: String
        var title: String
        var titleSource: String
        var branch: String?
        var messageCount: Int
        var startedAt: Date?
        var updatedAt: Date
        var entrypoint: String?
    }

    /// Reads the index; a missing, unreadable or other-version file gives an empty one.
    func load() -> [URL: SessionIndexEntry] {
        let data: Data
        do {
            guard let read = try JSONFile.read(url) else { return [:] }
            data = read
        } catch {
            Self.log.error(
                "Session index not read, reading transcripts anew: \(String(describing: error), privacy: .private)"
            )
            return [:]
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            Self.log.error(
                "Broken session index, reading transcripts anew: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return [:]
        }
        guard document.version == Self.version else {
            Self.log.info(
                "Session index of format \(document.version, privacy: .public) dropped, reading transcripts anew"
            )
            return [:]
        }
        var entries: [URL: SessionIndexEntry] = [:]
        entries.reserveCapacity(document.transcripts.count)
        for transcript in document.transcripts {
            let url = URL(filePath: transcript.path, directoryHint: .notDirectory)
            var summary: SessionSummary?
            if let saved = transcript.summary {
                // A title source this version does not know means the file is not what it claims.
                guard let source = Self.titleSource(saved.titleSource) else { return [:] }
                summary = SessionSummary(
                    id: saved.id,
                    cwd: URL(filePath: saved.cwd, directoryHint: .isDirectory),
                    title: saved.title,
                    titleSource: source,
                    branch: saved.branch,
                    messageCount: saved.messageCount,
                    startedAt: saved.startedAt,
                    updatedAt: saved.updatedAt,
                    entrypoint: saved.entrypoint,
                    transcript: url
                )
            }
            entries[url] = SessionIndexEntry(
                size: transcript.size,
                modified: transcript.modified,
                counter: MessageCounter(count: transcript.count, pendingLine: transcript.pendingLine ?? Data()),
                edge: transcript.edge,
                summary: summary
            )
        }
        return entries
    }

    /// The contents of the file for `entries`.
    static func encode(_ entries: [URL: SessionIndexEntry]) throws -> Data {
        let transcripts = entries.map { url, entry in
            Transcript(
                path: url.path(percentEncoded: false),
                size: entry.size,
                modified: entry.modified,
                count: entry.counter.count,
                pendingLine: entry.counter.pendingLine.isEmpty ? nil : entry.counter.pendingLine,
                edge: entry.edge,
                summary: entry.summary.map { summary in
                    Summary(
                        id: summary.id,
                        cwd: summary.cwd.path(percentEncoded: false),
                        title: summary.title,
                        titleSource: name(of: summary.titleSource),
                        branch: summary.branch,
                        messageCount: summary.messageCount,
                        startedAt: summary.startedAt,
                        updatedAt: summary.updatedAt,
                        entrypoint: summary.entrypoint
                    )
                }
            )
        }
        return try JSONEncoder().encode(Document(version: version, transcripts: transcripts))
    }

    private static func name(of source: SessionSummary.TitleSource) -> String {
        switch source {
        case .custom: "custom"
        case .generated: "generated"
        case .firstPrompt: "firstPrompt"
        case .none: "none"
        }
    }

    private static func titleSource(_ name: String) -> SessionSummary.TitleSource? {
        switch name {
        case "custom": .custom
        case "generated": .generated
        case "firstPrompt": .firstPrompt
        case "none": SessionSummary.TitleSource.none
        default: nil
        }
    }
}

/// Writes the index of transcripts off the store's actor, the latest state last.
actor SessionIndexWriter {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")

    private let file: SessionIndexFile
    /// The snapshot last written; an older one that arrives later is not written over it.
    private var written = 0

    init(file: SessionIndexFile) {
        self.file = file
    }

    /// Replaces the file with `entries` in one step, unless a later snapshot is there already.
    ///
    /// - Parameters:
    ///   - entries: The whole index.
    ///   - snapshot: Grows with each snapshot the store takes.
    func write(_ entries: [URL: SessionIndexEntry], snapshot: Int) {
        guard snapshot > written else { return }
        do {
            // A temporary file renamed over the old one: a crash mid-write leaves the old index whole.
            try JSONFile.write(try SessionIndexFile.encode(entries), to: file.url)
            // It holds first prompts, which may hold keys.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.url.path(percentEncoded: false)
            )
            written = snapshot
        } catch {
            Self.log.error(
                "Session index not written: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
        }
    }
}
