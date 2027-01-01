import DrakkarLocalFiles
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
/// after the last place it knows, a page of ``pageLimit`` notices and ``pageByteLimit`` bytes at a time, so a list
/// always fits a frame. A dismissal is kept as long as ``dismissalLimit`` allows; a client whose place is older, or of
/// a journal lost since, gets all the notices standing instead.
final class NoticeBook: Sendable {
    /// The name of the file in the host's data folder.
    static let fileName = "notices.json"
    /// The most notices kept standing: past it the oldest goes, as if dismissed.
    static let standingLimit = 256
    /// The most dismissals remembered for clients that come back.
    static let dismissalLimit = 1024
    /// The most notices of a page.
    static let pageLimit = 64
    /// The most bytes of a page's notices: half a frame leaves room for the dismissals beside them.
    static let pageByteLimit = Frame.maximumRPCBytes / 2

    private let files: StateFiles
    private let journal: Mutex<NoticeJournalFile>

    /// Reads the journal from `folder`, `nil` to keep it only while the host runs.
    ///
    /// A file that does not read is set aside, and the journal starts empty; one from a newer Drakkar is neither read
    /// nor written over, and the journal is kept in memory.
    init(folder: URL?, log: DrakkarLog) {
        var files = StateFiles(folder: folder, log: log)
        var read = files.read(NoticeJournalFile.self, from: Self.fileName) ?? NoticeJournalFile()
        // An earlier build kept an ask whole.
        for index in read.notices.indices {
            read.notices[index].ask = read.notices[index].ask.map(HostNotice.limited)
        }
        self.files = files
        journal = Mutex(read)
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
    func dismissByClient(_ ids: [UUID]) -> NoticeChange? {
        change { journal in journal.dismiss(ids, areSeen: true).map { [$0] } ?? [] }.first
    }

    var standing: [HostNotice] { journal.withLock { $0.notices } }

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
            let page = Self.firstPage(of: newer)
            let more = newer.count > page.count
            // The page ends at its last notice while more follow: what changed after it comes with the next.
            let end = more ? page.last?.seq ?? journal.head : journal.head
            let gone = known ? journal.dismissed.filter { $0.seq > after && $0.seq <= end } : []
            return NoticesPage(
                position: NoticePosition(journal: journal.id, seq: end),
                complete: !known,
                more: more,
                notices: page,
                dismissed: gone.map(\.id),
                seen: gone.compactMap { gone in gone.seenAgent.map { SeenNotice(id: gone.id, agentID: $0) } },
                summary: NoticeSummary(of: newer)
            )
        }
    }

    /// The first notices of `notices` within ``pageLimit`` and ``pageByteLimit``; one at least.
    private static func firstPage(of notices: [HostNotice]) -> [HostNotice] {
        let encoder = JSONEncoder()
        var page: [HostNotice] = []
        var bytes = 0
        for notice in notices.prefix(pageLimit) {
            bytes += (try? encoder.encode(notice).count) ?? 0
            guard page.isEmpty || bytes <= pageByteLimit else { break }
            page.append(notice)
        }
        return page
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
            files.write(journal, to: Self.fileName)
            return changes
        }
    }
}

/// The journal of notices as its file keeps it.
struct NoticeJournalFile: StateFileContent {
    /// A dismissal remembered for clients that come back.
    struct Dismissal: Codable, Sendable {
        var id: UUID
        var seq: UInt64
        var seenAgent: String?
    }

    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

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
    mutating func dismiss(_ ids: [UUID], areSeen: Bool = false) -> NoticeChange? {
        let wanted = Set(ids)
        let gone = notices.filter { wanted.contains($0.id) }
        guard !gone.isEmpty else { return nil }
        head += 1
        notices.removeAll { wanted.contains($0.id) }
        dismissed += gone.map { Dismissal(id: $0.id, seq: head, seenAgent: areSeen ? $0.agentID : nil) }
        return .dismissed(ids: gone.map(\.id), seq: head)
    }
}
