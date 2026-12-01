import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The journal of a host's notices, kept on its disk: what a client that was away finds once it connects.
///
/// Each change takes the next place in the journal, which only grows, across restarts too: a client lists what changed
/// after the last place it knows, a page of ``pageLimit`` notices at a time, so a list always fits a frame. A dismissal
/// is kept as long as ``dismissalLimit`` allows; a client whose place is older, or of a journal lost since, gets all
/// the notices standing instead.
final class NoticeBook: Sendable {
    /// The name of the file in the host's data folder.
    static let fileName = "notices.json"
    /// The most notices kept standing: past it the oldest goes, as if dismissed.
    static let standingLimit = 256
    /// The most dismissals remembered for clients that come back.
    static let dismissalLimit = 1024
    /// The most notices of a page.
    static let pageLimit = 64

    private let file: URL?
    private let log: DrakkarLog
    private let journal: Mutex<NoticeJournalFile>

    /// Reads the journal from `folder`, `nil` to keep it only while the host runs.
    ///
    /// A file that does not read is set aside, and the journal starts empty.
    init(folder: URL?, log: DrakkarLog) {
        file = folder?.appending(path: Self.fileName)
        self.log = log
        journal = Mutex(Self.read(file, log: log))
    }

    /// Posts a notice: it takes the next place and replaces the one standing of its subject.
    ///
    /// - Returns: The changes, in order: the replaced notice's dismissal, then the notice.
    func post(_ notice: HostNotice) -> [NoticeChange] {
        change { journal in
            var changes: [NoticeChange] = []
            let replaced = journal.notices.filter { $0.subject == notice.subject }.map(\.id)
            if let dismissal = journal.dismiss(replaced) { changes.append(dismissal) }
            var posted = notice
            journal.head += 1
            posted.seq = journal.head
            journal.notices.append(posted)
            changes.append(.posted(posted))
            if journal.notices.count > Self.standingLimit {
                let oldest = journal.notices.prefix(journal.notices.count - Self.standingLimit).map(\.id)
                if let dismissal = journal.dismiss(oldest) { changes.append(dismissal) }
            }
            return changes
        }
    }

    /// Dismisses notices; one not standing is left out.
    ///
    /// - Returns: The dismissal, `nil` when none of them stood.
    func dismiss(_ ids: [UUID]) -> NoticeChange? {
        change { journal in journal.dismiss(ids).map { [$0] } ?? [] }.first
    }

    /// Whether a notice of `subject` stands.
    func stands(subject: String) -> Bool {
        journal.withLock { journal in journal.notices.contains { $0.subject == subject } }
    }

    /// Dismisses the notice standing of `subject`, if any.
    func dismiss(subject: String) -> NoticeChange? {
        change { journal in
            journal.dismiss(journal.notices.filter { $0.subject == subject }.map(\.id)).map { [$0] } ?? []
        }.first
    }

    /// A page of the notices changed after `position`, or of all those standing from the start.
    func page(after position: NoticePosition?) -> NoticesPage {
        journal.withLock { journal in
            let known =
                position.map { $0.journal == journal.id && $0.seq >= journal.floor && $0.seq <= journal.head } ?? false
            let after = known ? position?.seq ?? 0 : 0
            let newer = journal.notices.filter { $0.seq > after }
            let page = Array(newer.prefix(Self.pageLimit))
            let more = newer.count > page.count
            // The page ends at its last notice while more follow: what changed after it comes with the next.
            let end = more ? page.last?.seq ?? journal.head : journal.head
            return NoticesPage(
                position: NoticePosition(journal: journal.id, seq: end),
                complete: !known,
                more: more,
                notices: page,
                dismissed: known ? journal.dismissed.filter { $0.seq > after && $0.seq <= end }.map(\.id) : [],
                summary: NoticeSummary(of: newer)
            )
        }
    }

    /// Applies a change and writes the journal when it changed anything.
    private func change(_ body: (inout NoticeJournalFile) -> [NoticeChange]) -> [NoticeChange] {
        journal.withLock { journal in
            let changes = body(&journal)
            guard !changes.isEmpty else { return changes }
            if journal.dismissed.count > Self.dismissalLimit {
                let dropped = journal.dismissed.prefix(journal.dismissed.count - Self.dismissalLimit)
                journal.floor = dropped.last?.seq ?? journal.floor
                journal.dismissed.removeFirst(dropped.count)
            }
            write(journal)
            return changes
        }
    }

    private func write(_ journal: NoticeJournalFile) {
        guard let file else { return }
        do {
            try StoredFile.write(try StoredFile.encode(journal), to: file)
        } catch {
            log.error("The notices were not written", detail: String(describing: error))
        }
    }

    private static func read(_ file: URL?, log: DrakkarLog) -> NoticeJournalFile {
        guard let file else { return NoticeJournalFile() }
        do {
            guard let data = try StoredFile.read(file) else { return NoticeJournalFile() }
            return try JSONDecoder().decode(NoticeJournalFile.self, from: data)
        } catch {
            // Kept for a look, not lost: the next write would replace it.
            log.error(
                StoredFile.setAside(file)
                    ? "The notices did not read and were set aside" : "The notices did not read",
                detail: String(describing: error)
            )
            return NoticeJournalFile()
        }
    }
}

/// The journal of notices as its file keeps it.
struct NoticeJournalFile: Codable, Sendable {
    /// A dismissal remembered for clients that come back.
    struct Dismissal: Codable, Sendable {
        var id: UUID
        var seq: UInt64
    }

    var version = 1
    /// The journal, made with its file.
    var id = UUID()
    /// The last place taken.
    var head: UInt64 = 0
    /// The place from which every dismissal is remembered: a client listing from an older one gets all.
    var floor: UInt64 = 0
    /// The notices standing, oldest first.
    var notices: [HostNotice] = []
    /// The dismissals remembered, oldest first.
    var dismissed: [Dismissal] = []

    /// Dismisses the notices of `ids` that stand, under one place.
    mutating func dismiss(_ ids: [UUID]) -> NoticeChange? {
        let wanted = Set(ids)
        let gone = notices.filter { wanted.contains($0.id) }.map(\.id)
        guard !gone.isEmpty else { return nil }
        head += 1
        notices.removeAll { wanted.contains($0.id) }
        dismissed += gone.map { Dismissal(id: $0, seq: head) }
        return .dismissed(ids: gone, seq: head)
    }
}
