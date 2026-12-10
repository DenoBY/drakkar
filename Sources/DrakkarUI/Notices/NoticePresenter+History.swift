import AppKit
import DrakkarState

/// A row of the history: what it shows, for the one notice or more behind it.
struct NoticeHistoryRow {
    /// Stands for the row while it stays the same: its newest notice.
    let key: String
    var face: NoticeFace
    /// When its newest notice came, the time the row shows.
    let updatedAt: ContinuousClock.Instant
    var isMissed: Bool
}

/// The rows of the history: what it shows of the notices it keeps, which stay as they are.
extension NoticePresenter {
    /// Returns the rows of `notices`, newest first as they come: a removal of a merged workspace takes in the merge
    /// it follows, and rows that say the same one after another show as one with ×N.
    func historyRows(of notices: [Notice]) -> [NoticeHistoryRow] {
        var rows: [NoticeHistoryRow] = []
        // A machine's concern and what the servers did while this Mac was away have the bell's rows of their own
        // (``MachineBell``).
        let told = notices.filter { notice in
            switch notice.content {
            case .machine(.attention), .machine(.away): false
            default: true
            }
        }
        for row in rowsWithMergesTakenIn(told) {
            if let last = rows.last, Self.saySame(last.face, row.face) {
                rows[rows.count - 1].face.count += row.face.count
                rows[rows.count - 1].isMissed = last.isMissed || row.isMissed
            } else {
                rows.append(row)
            }
        }
        return rows
    }

    /// A row per notice, except that each removal takes in the nearest older merge of the workspace it removed.
    private func rowsWithMergesTakenIn(_ notices: [Notice]) -> [NoticeHistoryRow] {
        var takenIn: Set<UUID> = []
        var rows: [NoticeHistoryRow] = []
        for (index, notice) in notices.enumerated() where !takenIn.contains(notice.id) {
            let merge = notices[(index + 1)...].first { older in
                Self.isMerge(older, removedBy: notice) && !takenIn.contains(older.id)
            }
            if let merge, let face = mergeRemovedFace(merge: merge, removal: notice) {
                takenIn.insert(merge.id)
                rows.append(row(of: notice, face: face, isMissed: notice.isMissed || merge.isMissed))
            } else {
                rows.append(row(of: notice, face: face(of: notice, inHistory: true), isMissed: notice.isMissed))
            }
        }
        return rows
    }

    private func row(of notice: Notice, face: NoticeFace, isMissed: Bool) -> NoticeHistoryRow {
        NoticeHistoryRow(key: notice.id.uuidString, face: face, updatedAt: notice.updatedAt, isMissed: isMissed)
    }

    /// Whether `notice` tells the merge of the workspace `removal` tells the removal of.
    private static func isMerge(_ notice: Notice, removedBy removal: Notice) -> Bool {
        guard
            case .project(.removedMerged(_, let into, let undo)) = removal.content,
            case .review(.merged(let name, let target, _, _, _, _, _, _, _, _)) = notice.content
        else { return false }
        return name == undo.name && target == into
    }

    /// Whether two rows look alike but for their ×N, and neither has an Undo of its own to lose.
    private static func saySame(_ newer: NoticeFace, _ older: NoticeFace) -> Bool {
        var (newer, older) = (newer, older)
        newer.count = 1
        older.count = 1
        return newer.look == older.look && newer.links.allSatisfy(onlyLeadsSomewhere)
    }

    private static func onlyLeadsSomewhere(_ item: NoticeLinkItem) -> Bool {
        if case .link(let action, _) = item { action.role == .open } else { false }
    }
}
