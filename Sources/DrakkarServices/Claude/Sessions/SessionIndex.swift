import DrakkarCore
import Foundation
import os

/// Where `ClaudeSessionStore` keeps its index of transcripts between launches, and how often it writes it.
///
/// With the index, a launch lists the sessions from it and reads only the transcripts that changed
/// since: an entry counts only while its transcript has the size and date it was read at. A file
/// written by another build of the app is dropped, so a change to how summaries are made needs no
/// step by hand. Entries of transcripts deleted from a listed folder leave at once; those of a folder
/// no call has listed for ``forgetUnlisted`` leave at the next write.
package struct SessionIndexFile: Sendable {
    package static let fileName = "session-index.json"
    /// Structure of the file; raise it when the stored fields change.
    static let version = 3

    package var url: URL
    /// The build of the app that writes and reads the file, such as its version and the date of its executable.
    package var build: String
    /// Quiet time after a change before the index is written.
    package var quiet: Duration
    /// The shortest time between two writes; changes within it wait for it, or for quitting.
    package var minimumInterval: Duration
    /// How long the entries of a transcript folder stay while no call lists the folder.
    package var forgetUnlisted: TimeInterval

    package init(
        url: URL,
        build: String,
        quiet: Duration = .seconds(2),
        minimumInterval: Duration = .seconds(60),
        forgetUnlisted: TimeInterval = 30 * 24 * 60 * 60
    ) {
        self.url = url
        self.build = build
        self.quiet = quiet
        self.minimumInterval = minimumInterval
        self.forgetUnlisted = forgetUnlisted
    }

    /// The index in Drakkar's data folder.
    package static func inside(_ folder: AppSupportFolder, build: String) -> SessionIndexFile {
        SessionIndexFile(url: folder.file(fileName), build: build)
    }
}

/// What the index file holds.
struct SessionIndexContents: Sendable {
    var entries: [URL: SessionIndexEntry] = [:]
    /// When each transcript folder, by name, was last listed.
    var listedFolders: [String: Date] = [:]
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
    /// True for an entry from the index file of an earlier launch; not stored in the file.
    var fromIndex = false

    var summaries: [SessionSummary] {
        summary.map { [$0] } ?? []
    }

    /// True when this entry was read from a later state of the file: a later date, or a bigger
    /// size at the same date.
    ///
    /// An entry from the index file never is: a transcript restored from a backup or copied with
    /// its date may be dated before the state the index saw.
    func isNewer(than other: SessionIndexEntry) -> Bool {
        guard !fromIndex else { return false }
        return modified == other.modified ? size > other.size : modified > other.modified
    }
}

extension SessionIndexFile {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")

    /// The start of the file, read first: one of another format may not decode as ``Document``.
    private struct Header: Decodable {
        var version: Int
        var build: String?
    }

    private struct Document: Codable {
        var version: Int
        var build: String
        var folders: [String: Date]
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
        var headless: Bool
    }

    /// Reads the index; a missing or unreadable file, or one of another format or build, gives an empty one.
    func load() -> SessionIndexContents {
        let data: Data
        do {
            guard let read = try JSONFile.read(url) else { return SessionIndexContents() }
            data = read
        } catch {
            Self.log.error(
                "Session index not read, reading transcripts anew: \(String(describing: error), privacy: .private)"
            )
            return SessionIndexContents()
        }
        let document: Document
        do {
            let header = try JSONDecoder().decode(Header.self, from: data)
            guard header.version == Self.version, header.build == build else {
                Self.log.info(
                    "Session index of format \(header.version, privacy: .public) or of another build dropped, reading transcripts anew"
                )
                return SessionIndexContents()
            }
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            Self.log.error(
                "Broken session index, reading transcripts anew: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return SessionIndexContents()
        }
        var entries: [URL: SessionIndexEntry] = [:]
        entries.reserveCapacity(document.transcripts.count)
        for transcript in document.transcripts {
            let url = URL(filePath: transcript.path, directoryHint: .notDirectory)
            var summary: SessionSummary?
            if let saved = transcript.summary {
                // A title source this version does not know means the file is not what it claims.
                guard let source = Self.titleSource(saved.titleSource) else { return SessionIndexContents() }
                summary = SessionSummary(
                    id: saved.id,
                    agent: .claude,
                    cwd: URL(filePath: saved.cwd, directoryHint: .isDirectory),
                    title: saved.title,
                    titleSource: source,
                    branch: saved.branch,
                    messageCount: saved.messageCount,
                    startedAt: saved.startedAt,
                    updatedAt: saved.updatedAt,
                    isHeadless: saved.headless,
                    transcript: url
                )
            }
            entries[url] = SessionIndexEntry(
                size: transcript.size,
                modified: transcript.modified,
                counter: MessageCounter(count: transcript.count, pendingLine: transcript.pendingLine ?? Data()),
                edge: transcript.edge,
                summary: summary,
                fromIndex: true
            )
        }
        return SessionIndexContents(entries: entries, listedFolders: document.folders)
    }

    /// The contents of the file for `contents`.
    func encode(_ contents: SessionIndexContents) throws -> Data {
        let transcripts = contents.entries.map { url, entry in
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
                        titleSource: Self.name(of: summary.titleSource),
                        branch: summary.branch,
                        messageCount: summary.messageCount,
                        startedAt: summary.startedAt,
                        updatedAt: summary.updatedAt,
                        headless: summary.isHeadless
                    )
                }
            )
        }
        return try JSONEncoder().encode(
            Document(version: Self.version, build: build, folders: contents.listedFolders, transcripts: transcripts)
        )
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

    /// Replaces the file with `contents` in one step, unless a later snapshot is there already.
    ///
    /// A write that fails is not tried again: the index is a cache, and the next change writes it.
    ///
    /// - Parameters:
    ///   - contents: The whole index.
    ///   - snapshot: Grows with each snapshot the store takes.
    func write(_ contents: SessionIndexContents, snapshot: Int) {
        guard snapshot > written else { return }
        do {
            // Owner-only from the start: it holds first prompts, which may hold keys.
            try JSONFile.write(try file.encode(contents), to: file.url, permissions: 0o600)
            written = snapshot
        } catch {
            Self.log.error(
                "Session index not written: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
        }
    }
}
