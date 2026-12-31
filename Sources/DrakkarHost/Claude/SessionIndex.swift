import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where ``ClaudeSessions`` keeps its index of transcripts between launches, and how often it writes it.
///
/// With the index, a launch lists the sessions from it and reads only the transcripts that changed
/// since: an entry counts only while its transcript has the size and date it was read at. A file
/// written by another build of the app is dropped, so a change to how summaries are made needs no
/// step by hand. Entries of transcripts deleted from a listed folder leave at once; those of a folder
/// no call has listed for ``forgetUnlisted`` leave at the next write.
package struct SessionIndexFile: Sendable {
    package static let fileName = "session-index.json"
    /// The shortest time between two writes; changes within it wait for it, or for quitting.
    static let minimumInterval: Duration = .seconds(60)
    /// How long the entries of a transcript folder stay while no call lists the folder.
    static let forgetUnlisted: TimeInterval = 30 * 24 * 60 * 60

    package var url: URL
    /// The build of the app that writes and reads the file, such as its version and the date of its executable.
    package var build: String
    /// Quiet time after a change before the index is written.
    package var quiet: Duration

    package init(url: URL, build: String, quiet: Duration = .seconds(2)) {
        self.url = url
        self.build = build
        self.quiet = quiet
    }

    /// The index in the host's data folder, Claude Code's alone (``AgentSessionsCache``).
    package static func inside(_ folder: URL, build: String) -> SessionIndexFile {
        SessionIndexFile(url: folder.appending(path: fileName, directoryHint: .notDirectory), build: build)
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
    /// The file, owner-only from the start: it holds first prompts, which may hold keys.
    var stored: VersionedFile<Document> {
        VersionedFile(
            url: url,
            versions: Versions.self,
            mode: 0o600,
            coding: .compact.dates(.secondsSince2001),
            replacesNewer: true
        )
    }

    enum Versions: Int, DataFileVersions {
        case v3 = 3

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v3: nil
            }
        }
    }

    struct Document: Codable, Sendable {
        var build: String
        var folders: [String: Date]
        var transcripts: [Transcript]
    }

    struct Transcript: Codable, Sendable {
        var path: String
        var size: UInt64
        var modified: Date
        var count: Int
        var pendingLine: Data?
        var edge: Data
        var summary: Summary?
    }

    struct Summary: Codable, Sendable {
        var id: String
        var cwd: String
        var title: String
        var titleSource: String
        var branch: String?
        var messageCount: Int?
        var startedAt: Date?
        var updatedAt: Date
        var headless: Bool
    }

    /// Reads the index; a missing or unreadable file, or one of another format or build, gives an empty one.
    ///
    /// A broken file is set aside first, so the next write does not erase what may show why it broke.
    func load(log: DrakkarLog) -> SessionIndexContents {
        let document: Document
        switch stored.read() {
        case .content(let read, _) where read.build == build:
            document = read
        case .missing, .content, .newer, .older:
            // An index of another format or build is dropped as a matter of course: not worth a line in the log.
            return SessionIndexContents()
        case .unreadable(let reason):
            log.error("Session index not read, reading transcripts anew", detail: reason)
            return SessionIndexContents()
        case .broken(let error):
            log.error("Broken session index, reading transcripts anew", error: error)
            _ = stored.setAside()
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

    /// Replaces the file with `contents`, whatever build wrote it.
    func write(_ contents: SessionIndexContents) throws(VersionedFileError) {
        try stored.write(document(of: contents))
    }

    private func document(of contents: SessionIndexContents) -> Document {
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
        return Document(build: build, folders: contents.listedFolders, transcripts: transcripts)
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
    private let file: SessionIndexFile
    private let log: DrakkarLog
    /// The snapshot last written; an older one that arrives later is not written over it.
    private var written = 0

    init(file: SessionIndexFile, log: DrakkarLog) {
        self.file = file
        self.log = log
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
        do throws(VersionedFileError) {
            try file.write(contents)
            written = snapshot
        } catch {
            log.error("Session index not written", error: error)
        }
    }
}
